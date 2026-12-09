import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/providers/backup/backup_sync.provider.dart';

extension BackupSyncProgressLabels on BackupSyncProgress {
  String label(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    switch (phase) {
      case .checking:
        return zh ? '正在检查云端照片…' : 'Checking photos in Immich…';
      case .preparing:
        return zh ? '正在准备上传…' : 'Preparing uploads…';
      case .uploading:
        return zh ? '正在上传…' : 'Uploading…';
      case .organizing:
        return zh ? '正在整理相册…' : 'Organizing albums…';
      case .reconnecting:
        return gallery.status == .waitingForWifi
            ? (zh ? '等待 Wi-Fi，恢复后继续' : 'Waiting for Wi-Fi to resume')
            : (zh ? '连接中断，正在重试…' : 'Connection interrupted. Retrying…');
      case .downloading:
        return zh ? '正在同步到手机…' : 'Syncing to phone…';
      case .failed:
        return zh ? '同步未完成，请重试。' : 'Sync did not finish. Try again.';
      case .queued:
        return gallery.status == .waitingForWifi
            ? (zh ? '等待 Wi-Fi，恢复后继续' : 'Waiting for Wi-Fi to resume')
            : (zh ? '还有文件待同步，将自动重试' : 'Files are queued for the next sync');
      case .idle:
        return switch (gallery.status) {
          .pending => zh ? '还有照片待同步，将继续处理' : 'More photos are queued for sync',
          .waitingForWifi => zh ? '等待 Wi-Fi' : 'Waiting for Wi-Fi',
          .needsPhotoAccess => zh ? '请允许访问所有照片和视频' : 'Allow access to all photos',
          .needsMoveAccess => zh ? '请检查媒体管理权限' : 'Check media management access',
          .failed => zh ? '有照片未同步' : 'Some photos did not sync',
          _ when hasError => zh ? '有文件待重试' : 'Some files are waiting to retry',
          .complete when isSynced && (gallery.total ?? 0) > 0 =>
            zh ? '照片和视频已保存到手机' : 'Photos and videos saved to phone',
          _ when !enabled => zh ? '自动上传和下载已关闭' : 'Automatic upload and download are off',
          _ => zh ? '当前没有同步任务' : 'No sync in progress',
        };
    }
  }

  String? details(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    if (gallery.total case final count? when phase == .downloading || phase == .reconnecting || !isRunning) {
      return zh ? '本地已有 ${gallery.localCount} / $count 项' : '${gallery.localCount} / $count on this phone';
    }
    if (phase == .uploading && total > 0) {
      return zh ? '已备份 $backedUp / $total 项' : '$backedUp of $total backed up';
    }
    return null;
  }

  String summary(BuildContext context) {
    final detail = details(context);
    return detail == null ? label(context) : '${label(context)} · $detail';
  }

  double? get fraction => switch (phase) {
    .downloading => switch (gallery.total) {
      0 => 1.0,
      final count? => gallery.localCount / count,
      null => null,
    },
    .uploading when total > 0 => (backedUp / total).clamp(0.0, 1.0),
    _ => null,
  };
}

class BackupSyncProgressCard extends ConsumerWidget {
  const BackupSyncProgressCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(backupSyncProgressProvider);
    final theme = Theme.of(context);
    final detail = progress.details(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(progress.label(context), style: theme.textTheme.titleMedium),
            if (detail != null) ...[const SizedBox(height: 4), Text(detail, style: theme.textTheme.bodyMedium)],
            if (progress.isRunning) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: progress.fraction),
            ] else if (progress.hasError) ...[
              const SizedBox(height: 4),
              Icon(Icons.warning_amber_rounded, color: theme.colorScheme.error, size: 20),
            ],
          ],
        ),
      ),
    );
  }
}
