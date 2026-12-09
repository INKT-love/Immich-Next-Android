import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/domain/services/album_gallery_sync.service.dart';
import 'package:immich_mobile/domain/services/gallery_sync_state.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/backup/backup_sync_progress.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:immich_mobile/widgets/settings/backup_settings/gallery_sync_options.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:logging/logging.dart';

class AlbumGallerySetting extends ConsumerStatefulWidget {
  const AlbumGallerySetting({super.key});

  @override
  ConsumerState<AlbumGallerySetting> createState() => _AlbumGallerySettingState();
}

class _AlbumGallerySettingState extends ConsumerState<AlbumGallerySetting> {
  final _log = Logger('AlbumGallerySettings');
  late final Future<GallerySyncCapabilities> _capabilities = loadGallerySyncCapabilities();
  bool _saving = false;

  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';

  Future<void> _save(BackupConfig next, GallerySyncCapabilities capabilities) async {
    if (_saving) {
      return;
    }
    final settings = ref.read(settingsProvider);
    final before = settings.appConfig.backup;
    final session = GallerySyncState.current();
    setState(() => _saving = true);
    try {
      final error = await gallerySyncPermissionError(ref, before, next, zh: _zh);
      if (!mounted) {
        return;
      }
      if (error != null) {
        ImmichToast.show(context: context, msg: error, toastType: ToastType.error);
        return;
      }
      await saveGallerySyncChoices(next, state: session);
      if (!mounted) {
        return;
      }
      if ((before.enabled && !next.enabled) || before.includeNewAlbums != next.includeNewAlbums) {
        ref.read(backupProvider.notifier).stopForegroundBackup(reason: 'backup settings changed');
      }
      if ((before.downloadAlbums && !next.downloadAlbums) || (before.isTwoWaySyncActive && !next.isTwoWaySyncActive)) {
        ref.read(albumGallerySyncProvider).cancel();
      }
      if (!before.enabled && next.enabled ||
          !before.downloadAlbums && next.downloadAlbums ||
          !before.isTwoWaySyncActive && next.isTwoWaySyncActive ||
          next.enabled && before.includeNewAlbums != next.includeNewAlbums ||
          next.enabled && !before.syncAlbums && next.syncAlbums) {
        unawaited(_sync(manual: false));
      }
      if (session != null && capabilities.download && !next.isTwoWaySyncActive) {
        await saveGalleryAccountDefaults(next, session);
      }
    } catch (error, stack) {
      _log.warning('Could not save sync settings', error, stack);
      if (mounted) {
        ImmichToast.show(
          context: context,
          msg: _zh ? '没能保存同步设置，请重试。' : 'Could not save sync settings. Try again.',
          toastType: ToastType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _sync({required bool manual}) async {
    final result = await ref.read(backupSyncProvider.notifier).run(manual: manual);
    if (mounted && manual && result != null && (result.downloaded > 0 || result.changed > 0)) {
      ImmichToast.show(
        context: context,
        msg: _zh
            ? '已下载 ${result.downloaded} 项，更新 ${result.changed} 项'
            : '${result.downloaded} downloaded, ${result.changed} updated',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final backup = ref.watch(appConfigProvider.select((config) => config.backup));
    return FutureBuilder(
      future: _capabilities,
      builder: (context, available) {
        final capabilities = available.data;
        if (capabilities == null) {
          return const Center(
            child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator()),
          );
        }
        final canSync = backup.enabled || backup.downloadAlbums || backup.syncAlbums;
        final progress = ref.watch(backupSyncProgressProvider);
        return Column(
          children: [
            GallerySyncOptions(
              backup: backup,
              capabilities: capabilities,
              onChanged: _saving ? null : (next) => unawaited(_save(next, capabilities)),
              onChooseAlbums: () => unawaited(context.pushRoute(const BackupAlbumSelectionRoute())),
            ),
            SettingListTile(
              title: _zh ? '立即同步' : 'Sync now',
              subtitle:
                  progress.isRunning ||
                      progress.phase == .queued ||
                      progress.hasError ||
                      progress.gallery.total != null ||
                      (progress.gallery.status == .waitingForWifi || progress.gallery.status == .pending)
                  ? progress.summary(context)
                  : null,
              onTap: !canSync || progress.isRunning || _saving ? null : () => _sync(manual: true),
              trailing: progress.isRunning
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.sync),
            ),
          ],
        );
      },
    );
  }
}
