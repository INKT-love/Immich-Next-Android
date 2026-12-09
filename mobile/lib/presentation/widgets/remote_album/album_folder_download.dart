import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/album_original_download.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

const _folder = albumGalleryChannel;
final _assetId = RegExp(r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$', caseSensitive: false);

String _safeName(String value) {
  var clean = value.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f]'), '_').replaceAll(RegExp(r'^[ .]+|[ .]+$'), '');
  if (clean.isEmpty) {
    return 'Immich';
  }
  if (RegExp(r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|$)', caseSensitive: false).hasMatch(clean)) {
    clean = '_$clean';
  }
  final extension = RegExp(r'\.[A-Za-z0-9]{1,10}$').firstMatch(clean);
  final characters = clean.runes.toList();
  if (characters.length > 75) {
    clean =
        String.fromCharCodes(characters.take(75 - (extension?.group(0)?.length ?? 0))) + (extension?.group(0) ?? '');
  }
  return clean;
}

class _Original {
  final String id;
  final String name;
  final String checksum;
  final int? size;
  final String? type;
  final DateTime? date;

  _Original(Map<String, dynamic> json)
    : id = json['id'] as String,
      name = _safeName(json['name'] as String),
      checksum = json['checksum'] as String? ?? '',
      size = (json['size'] as int? ?? 0) > 0 ? json['size'] as int : null,
      type = json['type'] as String?,
      date = DateTime.tryParse(json['date'] as String? ?? '') {
    if (!_assetId.hasMatch(id)) {
      throw const FormatException('Invalid asset ID');
    }
  }
}

class _AlbumFolderText {
  final bool zh;
  _AlbumFolderText(BuildContext context) : zh = Localizations.localeOf(context).languageCode == 'zh';

  String get label => zh ? '下载相册' : 'Download album';
  String get selected => zh ? '保存所选原片' : 'Save selected originals';
  String get reading => zh ? '正在检查本机文件…' : 'Checking files on this device…';
  String get loading => zh ? '正在读取相册…' : 'Loading album…';
  String get location => zh ? '手动下载位置' : 'Manual download location';
  String get gallery => zh ? '手机相册' : 'Phone photo library';
  String get choose => zh ? '选择文件夹' : 'Choose folder';
  String get phoneSettings => zh ? '打开系统设置' : 'Open system settings';
  String get permissionFailure => zh ? '请在系统设置中允许照片访问，再重试。' : 'Allow photo access in system settings, then retry.';
  String get folderFailure => zh
      ? '文件夹无法访问。请在「设置 → 偏好设置 → 手动下载位置」重新选择。'
      : 'Folder unavailable. Choose it again in Settings → Preferences → Manual download location.';
  String get stop => zh ? '停止' : 'Stop';
  String get close => zh ? '关闭' : 'Close';
  String get retry => zh ? '重试' : 'Retry';
  String get retryFiles => zh ? '重试失败项' : 'Retry failed files';
  String get resume => zh ? '继续下载' : 'Continue downloading';
  String get empty => zh ? '没有可下载的原片。' : 'No originals are available.';
  String get alreadySaved => zh ? '原片已在本机' : 'Originals already on this device';
  String downloaded(int count) => zh ? '已保存 $count 项' : '$count saved';
  String get failure =>
      zh ? '没能保存。请检查连接、文件夹权限和剩余空间。' : 'Could not save. Check the connection, folder access and available storage.';
  String get stopped => zh ? '已停止。' : 'Stopped.';
  String target(String name) => zh ? '保存到「$name」' : 'Save to $name';

  String progress(int saved, int skipped, int failed) {
    final count = zh ? '已保存 $saved 项，已有 $skipped 项' : '$saved saved, $skipped already present';
    if (failed == 0) {
      return count;
    }
    return count + (zh ? '，失败 $failed 项' : ', $failed failed');
  }
}

String albumFolderLabel(BuildContext context) => _AlbumFolderText(context).label;

class AlbumDownloadLocationSetting extends StatefulWidget {
  const AlbumDownloadLocationSetting({super.key});

  @override
  State<AlbumDownloadLocationSetting> createState() => _AlbumDownloadLocationSettingState();
}

class _AlbumDownloadLocationSettingState extends State<AlbumDownloadLocationSetting> {
  String? _folderName;
  bool _busy = true;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    unawaited(_setLocation('downloadLocation'));
  }

  Future<void> _setLocation(String method) async {
    setState(() {
      _busy = true;
      _error = false;
    });
    try {
      final result = await _folder.invokeMethod<String>(method);
      if (mounted && (result != null || method != 'chooseDownloadFolder')) {
        setState(() => _folderName = result);
      }
    } on PlatformException {
      if (mounted) {
        setState(() => _error = true);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = _AlbumFolderText(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingGroupTitle(title: text.location, icon: Icons.download_outlined),
        if (!_busy)
          ListTile(
            title: Text(_folderName ?? text.gallery),
            subtitle: _error ? Text(text.folderFailure) : null,
            trailing: IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: text.location,
              onPressed: _showChoices,
            ),
            onTap: _showChoices,
          ),
      ],
    );
  }

  Future<void> _showChoices() async {
    final text = _AlbumFolderText(context);
    final method = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(text.gallery),
              onTap: () => Navigator.of(context).pop('useGallery'),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(text.choose),
              onTap: () => Navigator.of(context).pop('chooseDownloadFolder'),
            ),
          ],
        ),
      ),
    );
    if (mounted && method != null) {
      await _setLocation(method);
    }
  }
}

class AlbumFolderSelectionAction extends AssetActionBuilder {
  final String albumId;
  final String albumName;

  const AlbumFolderSelectionAction({required this.albumId, required this.albumName})
    : super(source: ActionSource.timeline);

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final ids = ref.watch(assetsActionProvider(source)).remote().map((asset) => asset.id).toSet();
    if (ids.isEmpty) {
      return null;
    }
    return ActionItem(
      icon: Icons.download_outlined,
      label: _AlbumFolderText(context).selected,
      onAction: () => downloadRemoteAlbumToFolder(context, albumId, albumName, selectedIds: ids),
    );
  }
}

Future<void> downloadRemoteAlbumToFolder(
  BuildContext context,
  String albumId,
  String albumName, {
  Set<String>? selectedIds,
}) async {
  final saved = await showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _AlbumFolderDialog(albumId: albumId, albumName: albumName, selectedIds: selectedIds),
  );
  if (saved != null && context.mounted) {
    final text = _AlbumFolderText(context);
    ImmichToast.show(context: context, msg: saved == 0 ? text.alreadySaved : text.downloaded(saved));
  }
}

class _AlbumFolderDialog extends StatefulWidget {
  final String albumId;
  final String albumName;
  final Set<String>? selectedIds;

  const _AlbumFolderDialog({required this.albumId, required this.albumName, required this.selectedIds});

  @override
  State<_AlbumFolderDialog> createState() => _AlbumFolderDialogState();
}

class _AlbumFolderDialogState extends State<_AlbumFolderDialog> {
  Completer<void>? _abort;
  String? _destination;
  String? _message;
  List<_Original> _remaining = [];
  bool _stopped = false;
  bool _retryAll = false;
  bool _permissionDenied = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_run());
      }
    });
  }

  void _update(String message) {
    if (mounted) {
      setState(() => _message = message);
    }
  }

  @override
  void dispose() {
    final abort = _abort;
    if (abort != null && !abort.isCompleted) {
      abort.complete();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = _AlbumFolderText(context);
    final abort = _abort;
    return PopScope(
      canPop: abort == null,
      child: AlertDialog(
        title: Text(widget.selectedIds == null ? text.label : text.selected),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.albumName),
            if (_destination case final destination?) Text(text.target(destination)),
            if (_message case final message?) Padding(padding: const EdgeInsets.only(top: 10), child: Text(message)),
            if (abort != null) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
          ],
        ),
        actions: abort != null
            ? [TextButton(onPressed: abort.isCompleted ? null : () => setState(abort.complete), child: Text(text.stop))]
            : [
                TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(text.close)),
                if (_permissionDenied)
                  TextButton(onPressed: () => unawaited(openAppSettings()), child: Text(text.phoneSettings)),
                if (_remaining.isNotEmpty || _retryAll)
                  FilledButton(
                    onPressed: () => _run(files: _remaining.isEmpty ? null : List.of(_remaining)),
                    child: Text(
                      _stopped
                          ? text.resume
                          : _remaining.isEmpty
                          ? text.retry
                          : text.retryFiles,
                    ),
                  ),
              ],
      ),
    );
  }

  Future<List<_Original>> _load(Uri endpoint, Future<void> abort) async {
    final segments = endpoint.pathSegments.where((segment) => segment.isNotEmpty).toList();
    if (segments.isEmpty || segments.removeLast() != 'api') {
      throw const FormatException('Invalid API root');
    }
    final url = endpoint.replace(
      pathSegments: [...segments, 'album-download', 'api', 'plan'],
      queryParameters: {'album': widget.albumId},
    );
    final request = http.AbortableRequest('GET', url, abortTrigger: abort);
    final reply = await http.Response.fromStream(await NetworkRepository.client.send(request));
    if (reply.statusCode != 200) {
      throw HttpException('HTTP ${reply.statusCode}');
    }
    final manifest = jsonDecode(utf8.decode(reply.bodyBytes)) as Map<String, dynamic>;
    final aliases = (manifest['duplicates'] as Map<String, dynamic>?) ?? const {};
    final selected = widget.selectedIds?.map((id) => aliases[id] as String? ?? id).toSet();
    final files = <String, _Original>{};
    for (final item in (manifest['items'] as List).cast<Map<String, dynamic>>()) {
      final original = _Original(item);
      if (selected != null && !selected.contains(original.id)) {
        continue;
      }
      files[original.id] = original;
      if (item['motionFile'] case final Map<String, dynamic> motion) {
        final original = _Original(motion);
        files[original.id] = original;
      }
    }
    return files.values.toList(growable: false);
  }

  Future<void> _run({List<_Original>? files}) async {
    if (_abort != null) {
      return;
    }
    final text = _AlbumFolderText(context);
    final abort = Completer<void>();
    setState(() {
      _abort = abort;
      _stopped = false;
      _retryAll = false;
      _permissionDenied = false;
      _message = null;
    });
    Directory? temporary;
    int? completed;
    try {
      final endpoint = Uri.parse(Store.get(StoreKey.serverEndpoint));
      final account = Store.get(StoreKey.currentUser).id;
      final server = Store.get(StoreKey.serverUrl, endpoint.toString());
      final key = crypto.sha256.convert(utf8.encode(jsonEncode([server, account, widget.albumId]))).toString();
      final name = '${_safeName(widget.albumName)} (${widget.albumId.substring(0, 12)})';
      final args = {'key': key, 'name': name};
      String? destination;
      try {
        destination = await _folder.invokeMethod<String>('openDestination', args);
      } on PlatformException catch (error) {
        if (error.code != 'legacy_storage') {
          rethrow;
        }
        if (!(await Permission.storage.request()).isGranted) {
          throw PlatformException(code: 'photos_permission');
        }
        destination = await _folder.invokeMethod<String>('openDestination', args);
      }
      if (!mounted || abort.isCompleted) {
        return;
      }
      _destination = destination;
      _update(text.loading);
      final originals = files ?? await _load(endpoint, abort.future);
      _remaining = [...originals];
      if (originals.isEmpty) {
        _update(text.empty);
        return;
      }
      _update(text.reading);
      final wanted = <String, int?>{
        for (final original in originals)
          if (original.checksum.isNotEmpty) original.checksum: original.size,
      };
      final existing = (await _folder.invokeListMethod<String>('existing', wanted) ?? []).toSet();
      temporary = await (await getTemporaryDirectory()).createTemp('immich-album-');
      var saved = 0;
      var skipped = 0;
      final failed = <_Original>[];
      final remaining = originals.toSet();
      final groups = <String, List<_Original>>{};
      for (final file in originals) {
        if (existing.contains(file.checksum)) {
          remaining.remove(file);
          skipped++;
        } else if (file.checksum.isEmpty) {
          failed.add(file);
        } else {
          (groups[file.checksum] ??= []).add(file);
        }
      }
      _update(text.progress(saved, skipped, failed.length));
      final cache = temporary;
      await runAlbumDownloads(
        groups.values,
        concurrency: SettingsRepository.instance.appConfig.backup.downloadConcurrency,
        shouldStop: () => abort.isCompleted,
        download: (samePhoto) async {
          for (final file in samePhoto) {
            if (abort.isCompleted) {
              return;
            }
            final part = File('${cache.path}/${file.id}.part');
            try {
              final didSave = await _save(endpoint, file, part, abort);
              remaining.removeAll(samePhoto);
              if (didSave) {
                saved++;
                skipped += samePhoto.length - 1;
              } else {
                skipped += samePhoto.length;
              }
              _update(text.progress(saved, skipped, failed.length));
              return;
            } on Exception {
              if (abort.isCompleted) {
                return;
              }
            } finally {
              try {
                await part.delete();
              } on FileSystemException {
                // The network may have failed before creating the temporary file.
              }
            }
          }
          failed.addAll(samePhoto);
          _update(text.progress(saved, skipped, failed.length));
        },
      );
      _remaining = remaining.toList();
      _stopped = abort.isCompleted;
      if (!_stopped && failed.isEmpty) {
        completed = saved;
      }
      final counts = text.progress(saved, skipped, failed.length);
      _update(_stopped ? '${text.stopped} $counts' : counts);
    } on PlatformException catch (error) {
      _permissionDenied = error.code == 'photos_permission';
      _retryAll = true;
      _update(switch (error.code) {
        'photos_permission' => text.permissionFailure,
        'download_folder' => text.folderFailure,
        _ => text.failure,
      });
    } on Exception {
      _stopped = abort.isCompleted;
      _retryAll = _remaining.isEmpty;
      _update(_stopped ? text.stopped : text.failure);
    } finally {
      if (temporary != null) {
        try {
          await temporary.delete(recursive: true);
        } on FileSystemException {
          // Temporary data remains in the app cache.
        }
      }
      try {
        await _folder.invokeMethod<void>('close');
      } on PlatformException {
        // The platform may already have closed the folder.
      }
      if (mounted) {
        if (completed != null) {
          Navigator.of(context).pop(completed);
        } else {
          setState(() => _abort = null);
        }
      }
    }
  }

  Future<bool> _save(Uri endpoint, _Original file, File part, Completer<void> abort) async {
    await downloadVerifiedOriginal(
      endpoint: endpoint,
      id: file.id,
      checksum: file.checksum,
      target: part,
      stop: abort,
      expectedSize: file.size,
    );
    if (abort.isCompleted) {
      throw const HttpException('Download stopped');
    }
    return await _folder.invokeMethod<bool>('save', {
          'path': part.path,
          'name': file.name,
          'suffix': file.id.substring(0, 8),
          'checksum': file.checksum,
          'type': file.type,
          'date': file.date?.millisecondsSinceEpoch,
        }) ??
        false;
  }
}
