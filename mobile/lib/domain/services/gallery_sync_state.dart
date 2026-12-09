import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:path_provider/path_provider.dart';

bool get galleryMirrorEnabled =>
    CurrentPlatform.isAndroid && SettingsRepository.instance.appConfig.backup.isTwoWaySyncActive;

bool get galleryMirrorRequested =>
    CurrentPlatform.isAndroid && SettingsRepository.instance.appConfig.backup.mirrorAlbums;

BackupConfig? _profileFromJson(Object? data, {required bool device}) {
  if (data case {'upload': final bool upload, 'download': final bool download, 'mirror': final bool mirror}) {
    return BackupConfig(
      enabled: upload,
      downloadAlbums: download,
      mirrorAlbums: device ? mirror : mirror && upload && download,
      includeNewAlbums: switch (data['allAlbums']) {
        final bool value => value,
        _ => device && upload,
      },
      syncAlbums: switch (data['keepAlbumFolders']) {
        final bool value => value,
        _ => upload,
      },
    );
  }
  return null;
}

class GallerySyncState {
  const GallerySyncState(this.endpoint, this.userId);

  final Uri endpoint;
  final String userId;

  static GallerySyncState? current() {
    final user = Store.tryGet(StoreKey.currentUser);
    final endpoint = Store.tryGet(StoreKey.serverEndpoint);
    return user == null || endpoint == null ? null : GallerySyncState(Uri.parse(endpoint), user.id);
  }

  Future<bool> serverTrashEnabled() async {
    final response = await NetworkRepository.client
        .get(
          endpoint.replace(
            pathSegments: [...endpoint.pathSegments.where((part) => part.isNotEmpty), 'server', 'features'],
          ),
        )
        .timeout(const Duration(seconds: 12));
    return response.statusCode == 200 && (jsonDecode(response.body) as Map<String, dynamic>)['trash'] == true;
  }

  Future<BackupConfig?> loadProfile() async =>
      _profileFromJson((await _request('GET', {'profile': '1'}))['profile'], device: false);

  Future<void> saveProfile(BackupConfig backup) async {
    await _request('PUT', {}, {
      'upload': backup.enabled,
      'download': backup.downloadAlbums,
      'mirror': backup.isTwoWaySyncActive,
    });
  }

  Future<Map<String, Set<String>>> deletedPhotos() async {
    final result = <String, Set<String>>{};
    String? after;
    do {
      final page = await _request('GET', {'after': ?after});
      final rows = page['deleted'] as List<dynamic>;
      for (final row in rows.cast<Map<String, dynamic>>()) {
        (result[row['hash'] as String] ??= {}).add(row['id'] as String);
      }
      final next = page['next'] as String?;
      if (next != null && next == after) {
        throw const FormatException('Sync state cursor did not advance');
      }
      after = next;
    } while (after != null);
    return result;
  }

  Future<Map<String, dynamic>> _request(String method, Map<String, String> query, [Map<String, Object>? body]) async {
    final path = endpoint.pathSegments.where((segment) => segment.isNotEmpty).toList();
    if (path.isEmpty || path.removeLast() != 'api') {
      throw const FormatException('Invalid Immich API root');
    }
    final uri = endpoint.replace(
      pathSegments: [...path, 'album-download', 'api', 'sync-state'],
      queryParameters: query,
    );
    final request = http.Request(method, uri);
    if (body != null) {
      request.headers[HttpHeaders.contentTypeHeader] = 'application/json';
      request.body = jsonEncode(body);
    }
    final response = await http.Response.fromStream(
      await NetworkRepository.client.send(request),
    ).timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      throw HttpException('Gallery sync state returned HTTP ${response.statusCode}');
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<File> _setupFile() async {
    final support = await getApplicationSupportDirectory();
    final server = Store.get(StoreKey.serverUrl, endpoint.toString());
    final key = crypto.sha256.convert(utf8.encode(jsonEncode([server, userId])));
    return File('${support.path}/gallery-sync-setup-$key.json');
  }

  Future<BackupConfig?> deviceProfile() async {
    try {
      return _profileFromJson(jsonDecode(await (await _setupFile()).readAsString()), device: true);
    } on PathNotFoundException {
      return null;
    }
  }

  Future<void> markConfigured(BackupConfig backup) async {
    final file = await _setupFile();
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      jsonEncode({
        'upload': backup.enabled,
        'download': backup.downloadAlbums,
        'mirror': backup.mirrorAlbums,
        'allAlbums': backup.includeNewAlbums,
        'keepAlbumFolders': backup.syncAlbums,
      }),
      flush: true,
    );
    await temp.rename(file.path);
  }
}

/// Only the device stores its album selection policy. Account defaults remain
/// compatible with servers and other clients that accept the three sync choices.
Future<void> saveGallerySyncChoices(BackupConfig backup, {required GallerySyncState? state}) async {
  final live = GallerySyncState.current();
  if (state != null && (live?.userId != state.userId || live?.endpoint != state.endpoint)) {
    throw StateError('The signed-in account or server changed');
  }
  final settings = SettingsRepository.instance;
  if (backup.isTwoWaySyncActive && !settings.appConfig.backup.isTwoWaySyncActive && state != null) {
    await state.saveProfile(backup);
  }
  final current = GallerySyncState.current();
  if (state != null && (current?.userId != state.userId || current?.endpoint != state.endpoint)) {
    throw StateError('The signed-in account or server changed');
  }
  await settings.writeBackupSync(backup);
  if (state != null) {
    await state.markConfigured(backup);
  }
}

Future<void> saveGalleryAccountDefaults(BackupConfig backup, GallerySyncState state) async {
  try {
    await state.saveProfile(backup);
  } on Exception {
    // Automatic upload and download also work with the standard Immich API.
  }
}
