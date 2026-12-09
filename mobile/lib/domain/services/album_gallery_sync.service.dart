import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/album_gallery_sync_compute.dart';
import 'package:immich_mobile/domain/services/album_original_download.dart';
import 'package:immich_mobile/domain/services/backup_album_name.dart';
import 'package:immich_mobile/domain/services/gallery_sync_state.dart';
import 'package:immich_mobile/domain/services/sync_linked_album.service.dart';
import 'package:immich_mobile/domain/services/sync_progress_notification.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/network_capability_extensions.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/album_api_repository.dart';
import 'package:immich_mobile/repositories/asset_api.repository.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

enum AlbumGallerySyncStatus {
  idle,
  running,
  complete,
  pending,
  waitingForWifi,
  needsPhotoAccess,
  needsMoveAccess,
  failed,
}

typedef AlbumGallerySyncResult = ({
  AlbumGallerySyncStatus status,
  int downloaded,
  int changed,
  int failed,
  int localCount,
  int? total,
});

enum PhoneTrashDecision { keepCloud, moveToTrash }

typedef PhoneTrashPhoto = ({String phoneId, String checksum, String cloudId, String name});

class PhoneTrashReview {
  const PhoneTrashReview._(this._session, this._server, this.photos);

  final GallerySyncState _session;
  final String _server;
  final List<PhoneTrashPhoto> photos;
}

class PhoneTrashReviewBusy implements Exception {
  const PhoneTrashReviewBusy();
}

class PhoneTrashUnavailable implements Exception {
  const PhoneTrashUnavailable();
}

typedef _TrashSnapshot = ({Map<String, String> remote, Map<String, String> ignored});

typedef _DownloadOriginal =
    Future<void> Function({
      required Uri endpoint,
      required String id,
      required String checksum,
      required File target,
      required Completer<void> stop,
    });

const _unfiledAlbumId = 'immich-unfiled';
const _galleryRoot = 'DCIM/';
const _unfiledPath = 'DCIM/Immich/';
const _legacyUnfiledPath = 'Pictures/Immich/';
const _progressEventInterval = Duration(milliseconds: 250);

class ProgressEventThrottle<T> {
  ProgressEventThrottle({required this.interval, required this.emit});

  final Duration interval;
  final void Function(T) emit;
  Timer? _timer;
  T? _pending;
  bool _isActive = false;
  bool _hasPending = false;

  void add(T value, {bool immediate = false}) {
    if (immediate) {
      _timer?.cancel();
      _timer = null;
      _pending = null;
      _hasPending = false;
      _isActive = false;
      emit(value);
      return;
    }

    if (_isActive) {
      _pending = value;
      _hasPending = true;
      return;
    }

    emit(value);
    _startWindow();
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _pending = null;
    _hasPending = false;
    _isActive = false;
  }

  void _startWindow() {
    _isActive = true;
    _timer = Timer(interval, () {
      _timer = null;
      if (!_hasPending) {
        _isActive = false;
        return;
      }

      final pending = _pending as T;
      _pending = null;
      _hasPending = false;
      emit(pending);
      _startWindow();
    });
  }
}

const AlbumGallerySyncResult albumGalleryIdle = (
  status: AlbumGallerySyncStatus.idle,
  downloaded: 0,
  changed: 0,
  failed: 0,
  localCount: 0,
  total: null,
);

final albumGallerySyncProvider = Provider((ref) {
  final connectivity = ref.watch(connectivityApiProvider);
  final service = AlbumGallerySyncService(
    ref.watch(driftProvider).remoteAlbumRepository,
    ref.watch(albumApiRepositoryProvider),
    ref.watch(driftProvider).remoteAssetRepository,
    ref.watch(assetApiRepositoryProvider),
    () async => (await connectivity.getCapabilities()).isUnmetered,
    prepareCloudAlbums: (userId, stop) async {
      if (!galleryMirrorEnabled) {
        return;
      }
      final links = ref.read(syncLinkedAlbumServiceProvider);
      await links.prepareBackupAlbums(userId, cancellation: stop);
      if (!stop.isCompleted) {
        await links.syncLinkedAlbums(userId, cancellation: stop);
      }
    },
  );
  ref.onDispose(service.dispose);
  return service;
});

Future<File> _snapshotFile(String server, String userId) async {
  final support = await getApplicationSupportDirectory();
  final key = crypto.sha256.convert(utf8.encode(jsonEncode([server, userId]))).toString();
  return File('${support.path}/album-gallery-$key.json');
}

/// When the server removed a previously paired membership, the upload sync
/// must not put it back while the corresponding phone move needs permission.
Future<Map<String, Set<String>>> pairedPhotoChecksums() async {
  final user = Store.tryGet(StoreKey.currentUser);
  final endpoint = Store.tryGet(StoreKey.serverEndpoint);
  if (!Platform.isAndroid ||
      user == null ||
      endpoint == null ||
      !SettingsRepository.instance.appConfig.backup.downloadAlbums) {
    return const {};
  }
  final file = await _snapshotFile(Store.get(StoreKey.serverUrl, endpoint), user.id);
  final links = await _readGalleryState(file);
  return links.map((id, link) => MapEntry(id, link.photos.keys.toSet()));
}

Future<Map<String, _AlbumLink>> _readGalleryState(File file) async {
  try {
    final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    return data.map((id, item) => MapEntry(id, _AlbumLink.fromJson(item as Map<String, dynamic>)));
  } on PathNotFoundException {
    return {};
  }
}

class AlbumGallerySyncService {
  AlbumGallerySyncService(
    this._albums,
    this._api,
    this._assets,
    this._assetApi,
    this._onWifi, {
    this._syncState = GallerySyncState.new,
    this._prepareCloudAlbums,
    this._downloadOriginal = downloadVerifiedOriginal,
  });

  final RemoteAlbumRepository _albums;
  final AlbumApiRepository _api;
  final RemoteAssetRepository _assets;
  final AssetApiRepository _assetApi;
  final Future<bool> Function() _onWifi;
  final GallerySyncState Function(Uri, String) _syncState;
  final Future<void> Function(String, Completer<void>)? _prepareCloudAlbums;
  final _DownloadOriginal _downloadOriginal;
  final _logger = Logger('AlbumGallerySync');
  final _events = StreamController<AlbumGallerySyncResult>.broadcast();
  late final _progressEventThrottle = ProgressEventThrottle<AlbumGallerySyncResult>(
    interval: _progressEventInterval,
    emit: (event) {
      if (!_events.isClosed) {
        _events.add(event);
      }
    },
  );
  Future<AlbumGallerySyncResult>? _active;
  Completer<void>? _stop;
  bool _awaitingMoveConsent = false;
  AlbumGallerySyncResult state = albumGalleryIdle;
  Stream<AlbumGallerySyncResult> get updates => _events.stream;

  void dispose() {
    cancel();
    _progressEventThrottle.dispose();
    unawaited(_events.close());
  }

  void cancel({bool includeConsent = true}) {
    if (!includeConsent && _awaitingMoveConsent) {
      return;
    }
    final stop = _stop;
    if (stop != null && !stop.isCompleted) {
      stop.complete();
    }
  }

  Future<AlbumGallerySyncResult> run({bool requestMoveAccess = false, Future<void>? cancellation}) {
    if (!CurrentPlatform.isAndroid || !SettingsRepository.instance.appConfig.backup.downloadAlbums) {
      return Future.value(albumGalleryIdle);
    }
    return _active ??= _run(requestMoveAccess, cancellation).whenComplete(() => _active = null);
  }

  AlbumGallerySyncResult _report(AlbumGallerySyncResult result) {
    state = result;
    _progressEventThrottle.add(result, immediate: result.status != .running || result.total == null);
    unawaited(_updateProgressNotification(result));
    return state;
  }

  Future<void> _updateProgressNotification(AlbumGallerySyncResult result) async {
    if (!CurrentPlatform.isAndroid || result.status == .idle) {
      return;
    }

    final isChinese = PlatformDispatcher.instance.locale.languageCode == 'zh';
    final saved = result.localCount;
    final total = result.total;
    if (result.status == .running) {
      final title = isChinese ? '正在同步照片和视频' : 'Syncing photos and videos';
      final body = total == null
          ? (isChinese ? '正在检查相册…' : 'Checking albums…')
          : isChinese
          ? '已保存 $saved / $total 项'
          : '$saved of $total saved';
      final progress = total == null
          ? null
          : total == 0
          ? 100
          : (saved * 100 ~/ total).clamp(0, 100);
      await SyncProgressNotification.show(title: title, body: body, progress: progress);
      return;
    }

    final (title, body) = switch (result.status) {
      .complete => (
        isChinese ? '相册同步完成' : 'Album sync complete',
        total == null
            ? (isChinese ? '照片和视频已同步到手机' : 'Photos and videos are synced to your phone')
            : isChinese
            ? '已保存 $saved / $total 项'
            : '$saved of $total saved',
      ),
      .waitingForWifi => (
        isChinese ? '等待 Wi-Fi' : 'Waiting for Wi-Fi',
        isChinese ? '连接 Wi-Fi 后会继续同步' : 'Sync will resume on Wi-Fi',
      ),
      .pending => (
        isChinese ? '同步将继续' : 'Sync will continue',
        isChinese ? '还有照片和视频待同步' : 'More photos and videos are waiting to sync',
      ),
      .needsPhotoAccess => (
        isChinese ? '需要照片权限' : 'Photo access needed',
        isChinese ? '允许访问照片和视频后才能继续同步' : 'Allow photo access to continue syncing',
      ),
      .needsMoveAccess => (
        isChinese ? '需要媒体管理权限' : 'Media access needed',
        isChinese ? '允许管理媒体后才能整理照片' : 'Allow media access to organize photos',
      ),
      .failed => (
        isChinese ? '相册同步未完成' : 'Photo sync incomplete',
        isChinese ? '部分照片或视频未能保存' : 'Some photos could not be saved',
      ),
      .idle || .running => throw StateError('Unexpected notification status: ${result.status}'),
    };
    await SyncProgressNotification.complete(title: title, body: body);
  }

  Future<AlbumGallerySyncResult> _run(bool requestMoveAccess, Future<void>? cancellation) async {
    final user = Store.tryGet(StoreKey.currentUser);
    final endpoint = Store.tryGet(StoreKey.serverEndpoint);
    if (user == null || endpoint == null) {
      return albumGalleryIdle;
    }
    final stop = _stop = Completer<void>();
    unawaited(
      cancellation?.then((_) {
        if (!stop.isCompleted) {
          stop.complete();
        }
      }),
    );
    var downloaded = 0;
    var changed = 0;
    var failed = 0;
    var denied = false;
    var existingCount = 0;
    int? total;
    AlbumGallerySyncResult report(AlbumGallerySyncStatus status) => _report((
      status: status,
      downloaded: downloaded,
      changed: changed,
      failed: failed,
      localCount: existingCount + downloaded,
      total: total,
    ));
    String? lease;
    final background = cancellation != null;
    var waitingForWifi = false;
    try {
      if (!await _onWifi()) {
        return report(.waitingForWifi);
      }
      report(.running);
      // WorkManager and the foreground use separate Flutter engines.
      lease = await albumGalleryChannel.invokeMethod<String>('syncAcquire');
      if (lease == null && !background) {
        report(.pending);
        for (var attempt = 0; attempt < 12 && lease == null && !stop.isCompleted; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          lease = await albumGalleryChannel.invokeMethod<String>('syncAcquire');
        }
      }
      if (lease == null) {
        return report(stop.isCompleted ? .idle : .pending);
      }
      report(.running);
      final server = Store.get(StoreKey.serverUrl, endpoint);
      final file = await _snapshotFile(server, user.id);
      final key = file.uri.pathSegments.last;
      final mirror = galleryMirrorEnabled;
      bool shouldStop() =>
          stop.isCompleted ||
          !SettingsRepository.instance.appConfig.backup.downloadAlbums ||
          (mirror && !galleryMirrorEnabled) ||
          Store.tryGet(StoreKey.currentUser)?.id != user.id ||
          Store.tryGet(StoreKey.serverEndpoint) != endpoint;
      if (shouldStop()) {
        return report(.idle);
      }

      await _prepareCloudAlbums?.call(user.id, stop);
      if (shouldStop()) {
        return report(.idle);
      }
      final previous = await _readGalleryState(file);
      final syncState = _syncState(Uri.parse(endpoint), user.id);
      final deleted = mirror ? await syncState.deletedPhotos() : <String, Set<String>>{};
      final phone = await _scanDevice(mirror);
      var photosForMatching = phone;
      final phoneTrashHashes = {
        for (final photo in phone)
          if (photo.state == 'trash') photo.hash,
      };
      final remote = (await _albums.getAll())..sort((a, b) => a.id.compareTo(b.id));
      final remotePhotos = <String, Map<String, RemoteAsset>>{};
      for (final album in remote) {
        if (shouldStop()) {
          return report(.idle);
        }
        final photos = await _albums.getAssets(album.id);
        remotePhotos[album.id] = {
          for (final asset in photos)
            if ((asset.isImage || asset.isVideo) &&
                !asset.isTrashed &&
                asset.visibility != AssetVisibility.locked &&
                _validChecksum(asset.checksum) &&
                !(deleted[asset.checksum]?.contains(asset.id) ?? false))
              asset.checksum!: asset,
        };
      }

      if (mirror && !shouldStop()) {
        final trashSnapshot = File('${file.path}.trash');
        final history = await _readTrashSnapshot(trashSnapshot);
        final previouslyTrashed = history?.remote ?? const <String, String>{};
        // Enabling mirroring must not replay photos the user had already removed
        // locally while using upload or download as a separate operation.
        final ignoredLocalTrash =
            history?.ignored ??
            {
              for (final photo in phone)
                if (photo.state == 'trash') photo.id: photo.hash,
            };
        final allOwned = await _assets.getOwnedTimelineAssets(user.id);
        final filed = {for (final photos in remotePhotos.values) ...photos.keys};
        final unfiled = {
          for (final asset in allOwned)
            if (_validChecksum(asset.checksum) &&
                !filed.contains(asset.checksum) &&
                !(deleted[asset.checksum]?.contains(asset.id) ?? false))
              asset.checksum!: asset,
        };
        final now = DateTime.now();
        final unfiledAlbum = RemoteAlbum(
          id: _unfiledAlbumId,
          name: 'Immich',
          ownerId: user.id,
          ownerName: user.name,
          description: '',
          createdAt: now,
          updatedAt: now,
          order: AlbumAssetOrder.asc,
          isActivityEnabled: false,
          isShared: false,
          assetCount: unfiled.length,
        );
        remote.add(unfiledAlbum);
        remotePhotos[_unfiledAlbumId] = unfiled;
        final owned = <String, RemoteAsset>{
          for (final photos in remotePhotos.values)
            for (final entry in photos.entries)
              if (entry.value.ownerId == user.id) entry.key: entry.value,
        };
        final restoreRemotely = <String, String>{};
        for (final photo in phone) {
          final candidates = deleted[photo.hash];
          if (photo.state != 'present' ||
              previouslyTrashed[photo.id] != photo.hash ||
              candidates == null ||
              candidates.length != 1) {
            continue;
          }
          final asset = await _assets.get(candidates.single);
          if (asset != null && asset.isTrashed && asset.ownerId == user.id) {
            restoreRemotely[photo.hash] = asset.id;
          }
        }
        if (restoreRemotely.isNotEmpty && !shouldStop()) {
          try {
            final ids = restoreRemotely.values.toList();
            await _assetApi.restoreTrash(ids);
            await _assets.restoreTrash(ids);
            restoreRemotely.keys.forEach(deleted.remove);
            changed += ids.length;
          } on Exception catch (error, stack) {
            failed++;
            _logger.warning('Could not sync phone restore', error, stack);
          }
        }

        final changes = <Map<String, Object>>[];
        for (final photo in phone) {
          final trash = deleted.containsKey(photo.hash) && !owned.containsKey(photo.hash);
          if (trash && photo.state == 'present' ||
              !trash &&
                  photo.state == 'trash' &&
                  owned.containsKey(photo.hash) &&
                  previouslyTrashed[photo.id] == photo.hash) {
            changes.add({'id': photo.id, 'hash': photo.hash, 'trash': trash});
          }
        }
        if (changes.isNotEmpty && !shouldStop()) {
          final blocked = await _applyDeviceChanges('syncTrash', changes, requestMoveAccess, shouldStop);
          denied = blocked.isNotEmpty;
          changed += changes.length - blocked.length;
        }
        if (!shouldStop()) {
          final reconciled = changes.isEmpty ? phone : await _scanDevice(true);
          photosForMatching = reconciled;
          final acknowledged = {
            for (final photo in reconciled)
              if (photo.state == 'trash' &&
                  (deleted.containsKey(photo.hash) || previouslyTrashed[photo.id] == photo.hash))
                photo.id: photo.hash,
          };
          final stillIgnored = {
            for (final photo in reconciled)
              if (photo.state == 'trash' && ignoredLocalTrash[photo.id] == photo.hash) photo.id: photo.hash,
          };
          await _writeTrashSnapshot(trashSnapshot, remote: acknowledged, ignored: stillIgnored);
        }
      }

      final prepared = await prepareAlbumGallerySync(
        photos: photosForMatching,
        albums: [for (final album in remote) (id: album.id, name: album.name)],
        previous: {
          for (final entry in previous.entries) entry.key: (path: entry.value.path, photos: entry.value.photos),
        },
        unfiledAlbumId: _unfiledAlbumId,
        unfiledPath: _unfiledPath,
        galleryRoot: _galleryRoot,
      );
      var local = prepared.folders;
      final pairs = <String, _AlbumPair>{
        for (final album in remote) album.id: _AlbumPair(album, prepared.albumPaths[album.id]!),
      };
      final moves = <Map<String, String>>[];
      final movedOnServer = <String, Set<String>>{};
      final movedOnDevice = <String, Set<String>>{};
      final renames = <String, String>{};
      final backup = SettingsRepository.instance.appConfig.backup;
      final canUpload = backup.enabled && backup.syncAlbums;

      for (final pair in pairs.values) {
        if (shouldStop()) {
          return report(.idle);
        }
        final old = previous[pair.album.id];
        if (old == null || pair.album.id == _unfiledAlbumId) {
          continue;
        }
        final oldLocalName = _nameOf(old.path);
        final newName = _nameOf(pair.path);
        final backupName = backupAlbumName(newName);
        final serverRenamed = old.name != pair.album.name;
        final phoneRenamed = oldLocalName != newName && !local.containsKey(old.path) && local.containsKey(pair.path);
        if (phoneRenamed &&
            !serverRenamed &&
            canUpload &&
            pair.album.ownerId == user.id &&
            backupName != pair.album.name) {
          // A server album with the new name already exists. Preserve both albums.
          if (!remote.any((a) => a.id != pair.album.id && a.ownerId == user.id && _key(a.name) == _key(backupName))) {
            try {
              final updated = await _api.updateAlbum(pair.album.id, user, name: backupName);
              await _albums.updateAlbum(updated);
              pair.album = updated;
              changed++;
            } on Exception catch (error, stack) {
              failed++;
              _logger.warning('Could not rename synced album', error, stack);
            }
          }
        } else if (serverRenamed && ((mirror && phoneRenamed) || pair.path == old.path)) {
          final target = _selectPath(
            pair.album.name,
            local,
            preferredParent: old.path.startsWith(_galleryRoot) ? _parentOf(old.path) : null,
          );
          if (target != pair.path &&
              pairs.values.every((p) => p == pair || p.path != pair.path) &&
              _linkedPhotos(pair, local).values.every((photo) => photo.hash.isNotEmpty)) {
            renames[pair.album.id] = target;
            for (final photo in _linkedPhotos(pair, local).values) {
              if (photo.path != target && !(local[target]?.containsKey(photo.hash) ?? false)) {
                moves.add({'id': photo.id, 'source': photo.path, 'target': target, 'hash': photo.hash});
              }
            }
          }
        }
      }

      if (canUpload) {
        final existingTargets = {
          for (final pair in pairs.values) ...[pair.path, _downloadPath(pair, local)],
          _legacyUnfiledPath,
        };
        final candidates = <String, Set<String>>{};
        for (final pair in pairs.values) {
          final old = previous[pair.album.id];
          if (old == null || pair.album.ownerId != user.id) {
            continue;
          }
          final linked = _linkedPhotos(pair, local);
          for (final entry in old.photos.entries) {
            if (linked.containsKey(entry.key)) {
              continue;
            }
            for (final folder in local.entries) {
              if (existingTargets.contains(folder.key) || folder.value[entry.key]?.id != entry.value) {
                continue;
              }
              (candidates[folder.key] ??= {}).add(entry.key);
            }
          }
        }
        for (final path in candidates.keys) {
          if (shouldStop()) {
            break;
          }
          final name = backupAlbumName(_nameOf(path));
          if (pairs.values.any((pair) => _key(pair.album.name) == _key(name))) {
            continue;
          }
          try {
            final album = await _api.createDriftAlbum(name, user, assetIds: []);
            await _albums.create(album, []);
            pairs[album.id] = _AlbumPair(album, path);
            remotePhotos[album.id] = {};
            changed++;
          } on Exception catch (error, stack) {
            failed++;
            _logger.warning('Could not create destination album', error, stack);
          }
        }
      }

      final linked = {for (final pair in pairs.values) pair.album.id: _linkedPhotos(pair, local)};
      final destinations = {
        for (final pair in pairs.values) pair.album.id: renames[pair.album.id] ?? _downloadPath(pair, local),
      };
      final memberships = <String, List<_AlbumPair>>{};
      final previousMemberships = <String, Set<String>>{};
      final localMemberships = <String, List<_AlbumPair>>{};
      for (final pair in pairs.values) {
        for (final hash in remotePhotos[pair.album.id]!.keys) {
          (memberships[hash] ??= []).add(pair);
        }
        for (final hash in previous[pair.album.id]?.photos.keys ?? const <String>[]) {
          (previousMemberships[hash] ??= {}).add(pair.album.id);
        }
        for (final hash in linked[pair.album.id]!.keys) {
          (localMemberships[hash] ??= []).add(pair);
        }
      }

      for (final pair in pairs.values) {
        if (shouldStop()) {
          return report(.idle);
        }
        final old = previous[pair.album.id];
        if (old == null || renames.containsKey(pair.album.id)) {
          continue;
        }
        final remoteHere = remotePhotos[pair.album.id]!;
        final localHere = linked[pair.album.id]!;
        final removedOnPhone = <String>[];
        for (final entry in old.photos.entries) {
          final hash = entry.key;
          final before = previousMemberships[hash]!;
          final photoHere = localHere[hash];
          final there = remoteHere[hash];
          if (photoHere != null && there == null) {
            final targets = (memberships[hash] ?? const <_AlbumPair>[])
                .where((p) => !before.contains(p.album.id) && p.path != pair.path)
                .toList();
            // Only move a physical file when a single new destination is unambiguous.
            if (targets.length == 1 && (localMemberships[hash]?.length ?? 0) == 1) {
              final target = destinations[targets.single.album.id]!;
              if (target != photoHere.path && !(local[target]?.containsKey(hash) ?? false)) {
                moves.add({'id': photoHere.id, 'source': photoHere.path, 'target': target, 'hash': hash});
              }
              (movedOnServer[targets.single.album.id] ??= {}).add(hash);
            }
          } else if (photoHere == null && there != null && canUpload && pair.album.ownerId == user.id) {
            final localTargets = (localMemberships[hash] ?? const <_AlbumPair>[])
                .where((p) => !before.contains(p.album.id) && p.album.ownerId == user.id && p.path != pair.path)
                .where((p) => linked[p.album.id]![hash]?.id == entry.value)
                .toList();
            if (!shouldStop() &&
                localTargets.length == 1 &&
                (memberships[hash] ?? const <_AlbumPair>[]).every(
                  (p) => before.contains(p.album.id) || p == localTargets.single,
                )) {
              final target = localTargets.single;
              try {
                if (target.album.id != _unfiledAlbumId && !remotePhotos[target.album.id]!.containsKey(hash)) {
                  final add = await _api.addAssets(target.album.id, [there.id], abortTrigger: stop.future);
                  if (add.failed.isNotEmpty) {
                    throw const HttpException('Could not add photo to album');
                  }
                  await _albums.addAssets(target.album.id, [there.id]);
                  remotePhotos[target.album.id]![hash] = there;
                }
                if (pair.album.id != _unfiledAlbumId) {
                  removedOnPhone.add(there.id);
                } else {
                  remoteHere.remove(hash);
                }
                (movedOnDevice[pair.album.id] ??= {}).add(hash);
              } on Exception catch (error, stack) {
                failed++;
                _logger.warning('Could not add photo to its new album', error, stack);
              }
            }
          }
        }
        if (removedOnPhone.isNotEmpty && !shouldStop()) {
          try {
            final result = await _api.removeAssets(pair.album.id, removedOnPhone);
            await _albums.removeAssets(pair.album.id, result.removed);
            remoteHere.removeWhere((_, asset) => result.removed.contains(asset.id));
            changed += result.removed.length;
            failed += result.failed.length;
          } on Exception catch (error, stack) {
            failed++;
            _logger.warning('Could not remove old album membership', error, stack);
          }
        }
      }

      // Refile app-downloaded originals when the cloud has a single destination.
      final migrating = <String, List<({_PhonePhoto photo, String target})>>{};
      for (final path in local.keys) {
        for (final photo in local[path]?.values ?? const <_PhonePhoto>[]) {
          if (shouldStop()) {
            return report(.idle);
          }
          final targets = {
            for (final pair in memberships[photo.hash] ?? const <_AlbumPair>[])
              if (remotePhotos[pair.album.id]!.containsKey(photo.hash)) destinations[pair.album.id]!,
          };
          if (targets.length == 1 && targets.first != path) {
            (migrating[photo.hash] ??= []).add((photo: photo, target: targets.first));
          }
        }
      }
      final migration = [
        for (final candidates in migrating.values)
          if (candidates case [final candidate]) candidate,
      ];
      final redundantCopies = <Map<String, String>>[];
      for (var start = 0; start < migration.length && !shouldStop(); start += 250) {
        final batch = {for (final candidate in migration.skip(start).take(250)) candidate.photo.id: candidate};
        final downloadedIds =
            await albumGalleryChannel.invokeListMethod<String>('syncDownloadedIds', {
              for (final candidate in batch.values) candidate.photo.id: candidate.photo.hash,
            }) ??
            [];
        for (final id in downloadedIds) {
          if (batch[id] case final candidate?) {
            final kept = local[candidate.target]?[candidate.photo.hash];
            if (kept != null) {
              redundantCopies.add({'id': id, 'keepId': kept.id, 'hash': candidate.photo.hash});
            } else {
              moves.add({
                'id': id,
                'source': candidate.photo.path,
                'target': candidate.target,
                'hash': candidate.photo.hash,
              });
            }
          }
        }
      }

      if (redundantCopies.isNotEmpty && !shouldStop()) {
        final blocked = await _applyDeviceChanges('syncPruneCopies', redundantCopies, requestMoveAccess, shouldStop);
        denied |= blocked.isNotEmpty;
        changed += redundantCopies.length - blocked.length;
        local = await _photoFolders(await _scanDevice(false));
      }

      final uniqueMoves = <String, Map<String, String>>{};
      final conflictingIds = <String>{};
      for (final move in moves) {
        final id = move['id']!;
        final seen = uniqueMoves[id];
        if (seen != null && seen['target'] != move['target']) {
          conflictingIds.add(id);
        }
        uniqueMoves[id] = move;
      }
      uniqueMoves.removeWhere((id, _) => conflictingIds.contains(id));
      if (uniqueMoves.isNotEmpty && !shouldStop()) {
        try {
          final blocked = await _applyDeviceChanges('syncMove', uniqueMoves.values, requestMoveAccess, shouldStop);
          denied |= blocked.isNotEmpty;
          changed += uniqueMoves.length - blocked.length;
          local = await _photoFolders(await _scanDevice(false));
        } on Exception catch (error, stack) {
          failed++;
          _logger.warning('Could not move phone photos', error, stack);
          local = await _photoFolders(await _scanDevice(false));
        }
      }

      for (final entry in renames.entries) {
        final pair = pairs[entry.key]!;
        final target = entry.value;
        if (_linkedPhotos(pair, local).values.every((photo) => local[target]?.containsKey(photo.hash) ?? false)) {
          pair.path = target;
        }
      }

      final tempDir = await getTemporaryDirectory();
      final knownPhoneHashes = {for (final photos in local.values) ...photos.keys};
      final downloadStop = Completer<void>();
      void stopDownloads() {
        if (!downloadStop.isCompleted) {
          downloadStop.complete();
        }
      }

      unawaited(stop.future.then((_) => stopDownloads()));
      var leaseLost = false;
      var retryDownloads = false;
      final existingHashes = <String>{};
      final pending = <String, ({RemoteAsset asset, String hash, String destination})>{};
      final datesToRestore = <String, Map<String, Object>>{};
      for (final pair in pairs.values) {
        final destination = _downloadPath(pair, local);
        for (final entry in remotePhotos[pair.album.id]!.entries) {
          if (shouldStop()) {
            return report(.idle);
          }
          final hash = entry.key;
          if (knownPhoneHashes.contains(hash)) {
            existingHashes.add(hash);
            final photo = local[destination]?[hash];
            // RemoteAsset.createdAt holds the server's fileCreatedAt (capture time).
            final date = entry.value.createdAt.millisecondsSinceEpoch;
            final downloadedAt = photo?.downloadDate;
            if (photo != null && downloadedAt != null && (date / 1000).floor() != downloadedAt) {
              datesToRestore[photo.id] = {'id': photo.id, 'hash': hash, 'date': date};
            }
            continue;
          }
          if (phoneTrashHashes.contains(hash) ||
              (movedOnServer[pair.album.id]?.contains(hash) ?? false) ||
              (movedOnDevice[pair.album.id]?.contains(hash) ?? false)) {
            continue;
          }
          pending.putIfAbsent(hash, () => (asset: entry.value, hash: hash, destination: destination));
        }
      }

      existingCount = existingHashes.length;
      total = existingCount + pending.length;
      report(.running);

      final dateUpdates = datesToRestore.values.toList();
      for (var start = 0; start < dateUpdates.length && !shouldStop(); start += 250) {
        failed +=
            await albumGalleryChannel.invokeMethod<int>(
              'syncRestoreDates',
              dateUpdates.skip(start).take(250).toList(),
            ) ??
            0;
      }

      await runAlbumDownloads(
        pending.values,
        concurrency: albumDownloadConcurrency(
          configured: SettingsRepository.instance.appConfig.backup.downloadConcurrency,
          appInForeground: switch (WidgetsBinding.instance.lifecycleState) {
            AppLifecycleState.resumed || AppLifecycleState.inactive => true,
            _ => false,
          },
        ),
        shouldStop: () => shouldStop() || downloadStop.isCompleted,
        download: (job) async {
          if (!await _onWifi()) {
            waitingForWifi = true;
            stopDownloads();
            return;
          }
          final renewed = await albumGalleryChannel.invokeMethod<bool>('syncRenew', lease);
          if (renewed != true) {
            leaseLost = true;
            stopDownloads();
            return;
          }
          if (shouldStop() || downloadStop.isCompleted) {
            return;
          }

          final asset = job.asset;
          final part = File('${tempDir.path}/immich-gallery-$key-${asset.id}.part');
          try {
            await _downloadOriginal(
              endpoint: Uri.parse(endpoint),
              id: asset.id,
              checksum: job.hash,
              target: part,
              stop: downloadStop,
            );
            if (shouldStop() || downloadStop.isCompleted) {
              return;
            }
            final saved = await albumGalleryChannel.invokeMapMethod<String, String>('syncSave', {
              'destination': job.destination,
              'path': part.path,
              'checksum': job.hash,
              'type': asset.isVideo ? 'VIDEO' : 'IMAGE',
              'name': safeAlbumFileName(asset.name),
              'suffix': asset.id.substring(0, 8),
              'date': asset.createdAt.millisecondsSinceEpoch,
            });
            final savedId = saved?['id'];
            final destination = saved?['path'] ?? job.destination;
            if (savedId != null) {
              final folder = local.putIfAbsent(destination, () => {});
              folder[job.hash] = (id: savedId, hash: job.hash, path: destination, state: 'present', downloadDate: null);
              downloaded++;
              report(.running);
            } else {
              failed++;
            }
          } on Exception catch (error, stack) {
            if (!shouldStop() && !downloadStop.isCompleted) {
              failed++;
              retryDownloads |= isRetryableDownloadError(error);
              _logger.warning('Could not download album photo', error, stack);
            }
          } finally {
            try {
              await part.delete();
            } on FileSystemException {
              // The network may have failed before creating the temporary file.
            }
          }
        },
      );

      if (leaseLost) {
        return report(.pending);
      }

      if (!shouldStop()) {
        final snapshot = <String, _AlbumLink>{};
        for (final pair in pairs.values) {
          final old = previous[pair.album.id];
          final remoteHere = remotePhotos[pair.album.id]!;
          final localHere = _linkedPhotos(pair, local);
          final retained = <String, String>{
            for (final entry in old?.photos.entries ?? const <MapEntry<String, String>>[])
              if (localHere.containsKey(entry.key) || remoteHere.containsKey(entry.key)) entry.key: entry.value,
            for (final hash in remoteHere.keys)
              if (localHere[hash] case final photo?) hash: photo.id,
          };
          final pending = renames.containsKey(pair.album.id) && pair.path != renames[pair.album.id];
          final name = pending ? old!.name : pair.album.name;
          snapshot[pair.album.id] = _AlbumLink(path: pair.path, name: name, photos: retained);
        }
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(jsonEncode(snapshot.map((id, link) => MapEntry(id, link.toJson()))), flush: true);
        await temporary.rename(file.path);
      }

      return report(
        shouldStop()
            ? .idle
            : denied
            ? .needsMoveAccess
            : waitingForWifi
            ? .waitingForWifi
            : retryDownloads
            ? .pending
            : failed > 0
            ? .failed
            : .complete,
      );
    } on PlatformException catch (error, stack) {
      _logger.warning('Could not access phone albums', error, stack);
      return report(error.code == 'photos_permission' ? .needsPhotoAccess : .failed);
    } on Exception catch (error, stack) {
      _logger.warning('Could not sync albums', error, stack);
      failed++;
      return report(.failed);
    } finally {
      _stop = null;
      if (lease != null) {
        await albumGalleryChannel.invokeMethod<void>('syncRelease', lease);
      }
    }
  }

  /// Foreground review is separate from scheduled and websocket-driven sync.
  Future<PhoneTrashReview?> findPhoneTrashForReview() async {
    if (!galleryMirrorEnabled) {
      return null;
    }
    final current = GallerySyncState.current();
    if (current == null) {
      return null;
    }
    final session = _syncState(current.endpoint, current.userId);
    final server = Store.get(StoreKey.serverUrl, session.endpoint.toString());
    final file = await _snapshotFile(server, session.userId);
    final history = await _readTrashSnapshot(File('${file.path}.trash'));
    if (history == null) {
      return null;
    }
    final photos = await _findPhoneTrash(session.userId, file, history);
    return photos.isEmpty || !_isCurrentReviewSession(session, server)
        ? null
        : PhoneTrashReview._(session, server, List.unmodifiable(photos));
  }

  Future<int> resolvePhoneTrash(PhoneTrashReview review, PhoneTrashDecision decision) async {
    final session = review._session;
    bool isCurrent() => _isCurrentReviewSession(session, review._server);
    if (!isCurrent()) {
      return 0;
    }
    // Use the same lock as sync before updating the shared trash snapshot.
    String? lease;
    for (var attempt = 0; attempt < 8 && isCurrent(); attempt++) {
      lease = await albumGalleryChannel.invokeMethod<String>('syncAcquire');
      if (lease != null) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (lease == null) {
      throw const PhoneTrashReviewBusy();
    }
    try {
      final file = await _snapshotFile(review._server, session.userId);
      final trashSnapshot = File('${file.path}.trash');
      final history = await _readTrashSnapshot(trashSnapshot);
      if (history == null || !isCurrent()) {
        return 0;
      }
      final approved = {for (final photo in review.photos) (photo.phoneId, photo.checksum, photo.cloudId)};
      final photos = (await _findPhoneTrash(
        session.userId,
        file,
        history,
      )).where((photo) => approved.contains((photo.phoneId, photo.checksum, photo.cloudId))).toList();
      if (photos.isEmpty || !isCurrent()) {
        return 0;
      }

      if (decision == .moveToTrash) {
        if (!await session.serverTrashEnabled()) {
          throw const PhoneTrashUnavailable();
        }
        if (!isCurrent()) {
          return 0;
        }
        final ids = photos.map((photo) => photo.cloudId).toList();
        await _assetApi.delete(ids, false);
        await _assets.trash(ids);
        history.remote.addEntries(photos.map((photo) => MapEntry(photo.phoneId, photo.checksum)));
      } else {
        history.ignored.addEntries(photos.map((photo) => MapEntry(photo.phoneId, photo.checksum)));
      }
      await _writeTrashSnapshot(trashSnapshot, remote: history.remote, ignored: history.ignored);
      return photos.length;
    } finally {
      await albumGalleryChannel.invokeMethod<void>('syncRelease', lease);
    }
  }

  bool _isCurrentReviewSession(GallerySyncState session, String server) {
    final current = GallerySyncState.current();
    return galleryMirrorEnabled &&
        current?.userId == session.userId &&
        current?.endpoint == session.endpoint &&
        Store.get(StoreKey.serverUrl, session.endpoint.toString()) == server;
  }

  Future<List<PhoneTrashPhoto>> _findPhoneTrash(String userId, File file, _TrashSnapshot history) async {
    final previous = await _readGalleryState(file);
    if (previous.isEmpty) {
      return [];
    }
    final linked = {
      for (final album in previous.values)
        for (final entry in album.photos.entries) (entry.value, entry.key),
    };
    final phone = await _scanDevice(true);
    final presentHashes = phone.where((photo) => photo.state == 'present').map((photo) => photo.hash).toSet();
    final ignoredHashes = {
      for (final photo in phone)
        if (photo.state == 'trash' && history.ignored[photo.id] == photo.hash) photo.hash,
    };
    final candidates = <String, _PhonePhoto>{};
    for (final photo in phone) {
      if (photo.state == 'trash' &&
          !presentHashes.contains(photo.hash) &&
          !ignoredHashes.contains(photo.hash) &&
          history.remote[photo.id] != photo.hash &&
          linked.contains((photo.id, photo.hash))) {
        candidates.putIfAbsent(photo.hash, () => photo);
      }
    }
    if (candidates.isEmpty) {
      return [];
    }
    final owned = await _assets.getOwnedAssetsByChecksums(userId, candidates.keys);
    return [
      for (final asset in owned)
        if (candidates[asset.checksum] case final photo?)
          (phoneId: photo.id, checksum: photo.hash, cloudId: asset.id, name: asset.name),
    ];
  }

  Future<void> _writeTrashSnapshot(
    File file, {
    required Map<String, String> remote,
    required Map<String, String> ignored,
  }) async {
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode({'remote': remote, 'ignored': ignored}), flush: true);
    await temporary.rename(file.path);
  }

  Future<_TrashSnapshot?> _readTrashSnapshot(File file) async {
    try {
      final saved = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return (
        remote: (saved['remote'] as Map<String, dynamic>).cast<String, String>(),
        ignored: (saved['ignored'] as Map<String, dynamic>).cast<String, String>(),
      );
    } on PathNotFoundException {
      return null;
    }
  }

  Future<Set<String>> _applyDeviceChanges(
    String method,
    Iterable<Map<String, Object>> changes,
    bool requestMoveAccess,
    bool Function() shouldStop,
  ) async {
    final batch = changes.toList();
    final blocked = (await albumGalleryChannel.invokeListMethod<String>(method, batch) ?? []).toSet();
    if (blocked.isEmpty || shouldStop()) {
      return blocked;
    }
    _awaitingMoveConsent = true;
    try {
      final requested = blocked.take(2000).toSet();
      final approved =
          await albumGalleryChannel.invokeMethod<bool>('syncAuthorize', {
            'ids': requested.toList(),
            'automatic': galleryMirrorEnabled || !requestMoveAccess,
          }) ??
          false;
      if (approved && !shouldStop()) {
        blocked.removeAll(requested);
        blocked.addAll(
          await albumGalleryChannel.invokeListMethod<String>(
                method,
                batch.where((item) => requested.contains(item['id'])).toList(),
              ) ??
              [],
        );
      }
    } finally {
      _awaitingMoveConsent = false;
    }
    return blocked;
  }

  Future<List<_PhonePhoto>> _scanDevice(bool includeTrash) async {
    final rows = await albumGalleryChannel.invokeListMethod<Map<dynamic, dynamic>>('syncScan', includeTrash) ?? [];
    return [
      for (final row in rows)
        (
          id: row['id'] as String,
          hash: row['hash'] as String,
          path: row['path'] as String,
          state: row['state'] as String? ?? 'present',
          downloadDate: int.tryParse(row['downloadDate'] as String? ?? ''),
        ),
    ];
  }

  Future<Map<String, Map<String, _PhonePhoto>>> _photoFolders(List<_PhonePhoto> photos) =>
      indexAlbumGalleryPhotos(photos);

  static String _downloadPath(_AlbumPair pair, Map<String, Map<String, _PhonePhoto>> local) =>
      pair.path.startsWith(_galleryRoot) ? pair.path : _selectPath(pair.album.name, local);

  // Existing phone folders remain linked even when the download path has moved to DCIM.
  static Map<String, _PhonePhoto> _linkedPhotos(_AlbumPair pair, Map<String, Map<String, _PhonePhoto>> local) {
    final path = _downloadPath(pair, local);
    if (pair.album.id == _unfiledAlbumId) {
      return {...?local[_legacyUnfiledPath], ...?local[path]};
    }
    if (path == pair.path) {
      return local[path] ?? const {};
    }
    return {...?local[path], ...?local[pair.path]};
  }

  static String _selectPath(
    String name,
    Map<String, Map<String, _PhonePhoto>> local, {
    String? preferredParent,
    bool includeLegacy = false,
  }) => selectGalleryFolderPath(
    name,
    local,
    galleryRoot: _galleryRoot,
    preferredParent: preferredParent,
    includeLegacy: includeLegacy,
  );

  static String _nameOf(String path) => path.substring(0, path.length - 1).split('/').last;
  static String _parentOf(String path) => path.substring(0, path.lastIndexOf('/', path.length - 2) + 1);
  static String _key(String name) => name.trim().toLowerCase();
  static bool _validChecksum(String? checksum) =>
      checksum != null && RegExp(r'^[A-Za-z0-9+/]{27}=$').hasMatch(checksum);
}

typedef _PhonePhoto = AlbumGallerySyncPhoto;

class _AlbumPair {
  _AlbumPair(this.album, this.path);
  RemoteAlbum album;
  String path;
}

class _AlbumLink {
  const _AlbumLink({required this.path, required this.name, required this.photos});

  factory _AlbumLink.fromJson(Map<String, dynamic> data) => _AlbumLink(
    path: data['path'] as String,
    name: data['name'] as String,
    photos: (data['photos'] as Map<String, dynamic>).cast<String, String>(),
  );

  final String path;
  final String name;
  final Map<String, String> photos;
  Map<String, Object> toJson() => {'path': path, 'name': name, 'photos': photos};
}
