import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/album_gallery_sync.service.dart';
import 'package:immich_mobile/domain/services/sync_linked_album.service.dart';
import 'package:immich_mobile/domain/services/sync_progress_notification.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/sync_status.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:logging/logging.dart';

enum BackupSyncPhase { idle, checking, reconnecting, downloading, preparing, uploading, organizing, queued, failed }

extension on BackupSyncPhase {
  bool get isRunning => switch (this) {
    .idle || .queued || .failed => false,
    _ => true,
  };
}

final backupSyncProvider = NotifierProvider<BackupSyncNotifier, BackupSyncPhase>(
  BackupSyncNotifier.new,
  dependencies: [backupProvider],
);

class BackupSyncNotifier extends Notifier<BackupSyncPhase> {
  final _log = Logger('BackupSync');
  Timer? _retry;
  var _retryDelay = 5;

  @override
  BackupSyncPhase build() {
    ref.onDispose(() => _retry?.cancel());
    ref.listen(backupProvider, (_, backup) {
      if (state == .uploading) {
        unawaited(_publishUploadProgress(backup));
      }
    });
    return .idle;
  }

  void _setPhase(BackupSyncPhase phase) {
    state = phase;
    unawaited(_publishPhase(phase));
  }

  Future<void> _publishPhase(BackupSyncPhase phase) async {
    final isChinese = PlatformDispatcher.instance.locale.languageCode == 'zh';
    switch (phase) {
      case .checking:
        await SyncProgressNotification.show(
          title: isChinese ? '正在同步' : 'Syncing',
          body: StaticTranslations.instance.backup_background_service_default_notification,
        );
        return;
      case .reconnecting:
        await SyncProgressNotification.show(
          title: isChinese ? '正在重新连接' : 'Reconnecting',
          body: isChinese ? '连接恢复后会继续同步' : 'Sync will continue when the connection returns',
        );
        return;
      case .preparing:
        await SyncProgressNotification.show(
          title: isChinese ? '正在准备同步' : 'Preparing sync',
          body: isChinese ? '正在检查需要同步的照片' : 'Checking which photos need to sync',
        );
        return;
      case .downloading:
        final gallery = ref.read(albumGallerySyncProvider).state;
        final total = gallery.total;
        final saved = gallery.localCount;
        await SyncProgressNotification.show(
          title: isChinese ? '正在同步照片' : 'Syncing photos',
          body: total == null
              ? (isChinese ? '正在检查相册…' : 'Checking albums…')
              : isChinese
              ? '已保存 $saved / $total 项'
              : '$saved of $total saved',
          progress: total == null
              ? null
              : total == 0
              ? 100
              : (saved * 100 ~/ total).clamp(0, 100),
        );
        return;
      case .uploading:
        await _publishUploadProgress(ref.read(backupProvider));
        return;
      case .organizing:
        await SyncProgressNotification.show(
          title: isChinese ? '正在整理相册' : 'Organizing albums',
          body: isChinese ? '正在同步相册分类' : 'Syncing album organization',
        );
        return;
      case .queued:
        await SyncProgressNotification.complete(
          title: isChinese ? '同步将继续' : 'Sync will continue',
          body: isChinese ? '还有文件待同步，将自动重试' : 'More files are waiting and will retry automatically',
        );
        return;
      case .failed:
        await SyncProgressNotification.complete(
          title: isChinese ? '同步未完成' : 'Sync incomplete',
          body: isChinese ? '部分照片未能同步' : 'Some photos could not be synced',
        );
        return;
      case .idle:
        break;
    }
  }

  Future<void> _publishUploadProgress(BackupState backup) async {
    final isChinese = PlatformDispatcher.instance.locale.languageCode == 'zh';
    final total = backup.totalCount;
    final backedUp = backup.backupCount.clamp(0, total);
    await SyncProgressNotification.show(
      title: isChinese ? '正在上传照片' : 'Uploading photos',
      body: isChinese ? '已备份 $backedUp / $total 项' : '$backedUp of $total backed up',
      progress: total == 0 ? 100 : (backedUp * 100 ~/ total).clamp(0, 100),
    );
  }

  void _continueSoon() {
    if (_retry?.isActive ?? false) {
      return;
    }
    _retry = Timer(Duration(seconds: _retryDelay), () => unawaited(run(manual: false)));
    _retryDelay = math.min(_retryDelay * 2, 60);
  }

  Future<AlbumGallerySyncResult?> run({required bool manual, bool scanAll = false}) async {
    final user = Store.tryGet(StoreKey.currentUser) ?? ref.read(currentUserProvider);
    if (state.isRunning || user == null) {
      if (state.isRunning && scanAll) {
        _continueSoon();
      }
      return null;
    }

    final sync = ref.read(backgroundSyncProvider);
    final settings = ref.read(settingsProvider);
    final server = Store.tryGet(StoreKey.serverEndpoint);
    bool isCurrent() =>
        (Store.tryGet(StoreKey.currentUser) ?? ref.read(currentUserProvider))?.id == user.id &&
        Store.tryGet(StoreKey.serverEndpoint) == server;

    bool canContinue() =>
        isCurrent() &&
        (manual || settings.appConfig.backup.enabled || settings.appConfig.backup.downloadAlbums) &&
        (WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed ||
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.inactive);

    Future<bool> connect() async {
      var delay = 1;
      while (canContinue()) {
        _setPhase(.checking);
        if (await sync.syncRemote()) {
          return canContinue();
        }
        if (!canContinue()) {
          return false;
        }
        _setPhase(.reconnecting);
        await Future<void>.delayed(Duration(seconds: delay));
        delay = math.min(delay * 2, 30);
      }
      return false;
    }

    if (!canContinue()) {
      return null;
    }
    _retry?.cancel();
    _setPhase(.checking);
    AlbumGallerySyncResult? download;
    try {
      if (!await connect()) {
        return null;
      }
      if (!canContinue()) {
        return null;
      }
      final backup = settings.appConfig.backup;
      if (backup.enabled) {
        _setPhase(.preparing);
        await sync.syncLocal(full: manual || scanAll);
        if (canContinue() && backup.syncAlbums && backup.downloadAlbums) {
          await sync.hashAssets();
        }
      }
      if (!canContinue()) {
        return null;
      }
      if (CurrentPlatform.isAndroid && settings.appConfig.backup.downloadAlbums) {
        _setPhase(.downloading);
        final gallery = ref.read(albumGallerySyncProvider);
        download = await gallery.run(requestMoveAccess: manual);
        if (!canContinue()) {
          return null;
        }
        if (settings.appConfig.backup.enabled && (download.downloaded > 0 || download.changed > 0)) {
          _setPhase(.preparing);
          await sync.syncLocal();
        }
      }
      if (!canContinue()) {
        return null;
      }
      if (backup.syncAlbums && (backup.enabled || manual)) {
        _setPhase(.organizing);
        await ref.read(syncLinkedAlbumServiceProvider).prepareBackupAlbums(user.id, manual: manual);
      }
      if (!canContinue()) {
        return null;
      }
      var uploadsPending = false;
      if (settings.appConfig.backup.enabled) {
        _setPhase(.preparing);
        await ref.read(backupAlbumProvider.notifier).getAll();
        await sync.hashAssets();
        if (canContinue() && settings.appConfig.backup.enabled) {
          _setPhase(.uploading);
          final uploader = ref.read(backupProvider.notifier);
          await uploader.startForegroundBackup(user.id);
          final uploadState = ref.read(backupProvider);
          uploadsPending = uploader.uploadsDeferred || uploadState.processingCount > 0 || uploadState.errorCount > 0;
          if (canContinue() && settings.appConfig.backup.syncAlbums) {
            await sync.syncRemote();
          }
        }
      }
      if (canContinue() && settings.appConfig.backup.syncAlbums && (settings.appConfig.backup.enabled || manual)) {
        _setPhase(.organizing);
        await sync.syncLinkedAlbum();
      }
      final downloadPending =
          settings.appConfig.backup.downloadAlbums &&
          (download?.status == .pending || download?.status == .waitingForWifi || download?.status == .idle);
      if (canContinue() && (uploadsPending || downloadPending)) {
        _setPhase(.queued);
        _continueSoon();
      } else if (canContinue() && download?.status == .needsPhotoAccess) {
        final isChinese = PlatformDispatcher.instance.locale.languageCode == 'zh';
        await SyncProgressNotification.complete(
          title: isChinese ? '需要照片权限' : 'Photo access needed',
          body: isChinese ? '允许访问照片和视频后才能继续同步' : 'Allow photo access to continue syncing',
        );
        _setPhase(.idle);
      } else if (canContinue() && download?.status == .needsMoveAccess) {
        final isChinese = PlatformDispatcher.instance.locale.languageCode == 'zh';
        await SyncProgressNotification.complete(
          title: isChinese ? '需要媒体管理权限' : 'Media access needed',
          body: isChinese ? '允许管理媒体后才能整理照片' : 'Allow media access to organize photos',
        );
        _setPhase(.idle);
      } else if (canContinue() && download?.status == .failed) {
        final isChinese = PlatformDispatcher.instance.locale.languageCode == 'zh';
        await SyncProgressNotification.complete(
          title: isChinese ? '照片同步未完成' : 'Photo sync incomplete',
          body: isChinese ? '部分照片或视频未能保存' : 'Some photos could not be saved',
        );
        _setPhase(.idle);
      } else {
        _retryDelay = 5;
        final isChinese = PlatformDispatcher.instance.locale.languageCode == 'zh';
        await SyncProgressNotification.complete(
          title: isChinese ? '同步完成' : 'Sync complete',
          body: isChinese ? '本轮照片和视频已同步完成' : 'This round of photo sync is complete',
        );
        _setPhase(.idle);
      }
      return download;
    } catch (error, stack) {
      _log.warning('Could not sync the library', error, stack);
      _setPhase(.failed);
      return null;
    } finally {
      if (state.isRunning) {
        final isChinese = PlatformDispatcher.instance.locale.languageCode == 'zh';
        await SyncProgressNotification.complete(
          title: isChinese ? '同步已暂停' : 'Sync paused',
          body: isChinese ? '下次打开应用后会继续' : 'Sync will continue the next time the app runs',
        );
        _setPhase(.idle);
      }
    }
  }
}

final _albumGalleryProgressProvider = StreamProvider.autoDispose<AlbumGallerySyncResult>((ref) async* {
  final service = ref.watch(albumGallerySyncProvider);
  yield service.state;
  yield* service.updates;
}, dependencies: [albumGallerySyncProvider]);

typedef BackupSyncProgress = ({
  BackupSyncPhase phase,
  AlbumGallerySyncResult gallery,
  bool enabled,
  bool hasError,
  bool isSynced,
  int backedUp,
  int total,
});

final backupSyncProgressProvider = Provider.autoDispose<BackupSyncProgress>(
  (ref) {
    final (upload, download) = ref.watch(
      appConfigProvider.select((config) => (config.backup.enabled, config.backup.downloadAlbums)),
    );
    final runPhase = ref.watch(backupSyncProvider);
    final phase = runPhase == .queued && !upload && !download ? BackupSyncPhase.idle : runPhase;
    final gallery = download && CurrentPlatform.isAndroid
        ? ref.watch(_albumGalleryProgressProvider).value ?? albumGalleryIdle
        : albumGalleryIdle;
    final (uploading, error, backedUp, total) = ref.watch(
      backupProvider.select(
        (backup) => (
          backup.uploadItems.values.any((item) => item.isFailed != true && item.progress < 1),
          backup.error != BackupError.none || backup.errorCount > 0,
          backup.backupCount,
          backup.totalCount,
        ),
      ),
    );
    final jobs = ref.watch(syncStatusProvider);
    final active = switch ((gallery.status, uploading, phase)) {
      (.running, _, _) => BackupSyncPhase.downloading,
      (_, true, _) => BackupSyncPhase.uploading,
      (_, _, final phase) when phase.isRunning => phase,
      _ when upload || download => switch (jobs) {
        _ when jobs.isHashing || jobs.isLocalSyncing => BackupSyncPhase.preparing,
        _ when jobs.isRemoteSyncing => BackupSyncPhase.checking,
        _ => phase,
      },
      _ => phase,
    };
    final hasError =
        error ||
        phase == .failed ||
        gallery.status == .failed ||
        gallery.status == .needsPhotoAccess ||
        gallery.status == .needsMoveAccess;
    return (
      phase: active,
      gallery: gallery,
      enabled: upload || download,
      hasError: hasError,
      isSynced:
          (!upload || (total > 0 && backedUp >= total)) &&
          (!download || (gallery.status == .complete && gallery.total == gallery.localCount)),
      backedUp: backedUp,
      total: total,
    );
  },
  dependencies: [
    appConfigProvider,
    backupProvider,
    backupSyncProvider,
    _albumGalleryProgressProvider,
    syncStatusProvider,
  ],
);

extension BackupSyncProgressState on BackupSyncProgress {
  bool get isRunning => phase.isRunning;
}
