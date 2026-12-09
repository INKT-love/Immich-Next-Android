import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/domain/services/album_original_download.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';

typedef GallerySyncCapabilities = ({bool download, bool mirror});

Future<GallerySyncCapabilities> loadGallerySyncCapabilities() async {
  if (!CurrentPlatform.isAndroid) {
    return (download: false, mirror: false);
  }
  try {
    final download = await albumGalleryChannel.invokeMethod<bool>('syncAvailable') ?? false;
    final mirror = download && (await albumGalleryChannel.invokeMethod<bool>('syncMirrorAvailable') ?? false);
    return (download: download, mirror: mirror);
  } on Exception {
    return (download: false, mirror: false);
  }
}

Future<String?> gallerySyncPermissionError(
  WidgetRef ref,
  BackupConfig before,
  BackupConfig next, {
  required bool zh,
}) async {
  final enablingMirror = next.isTwoWaySyncActive && !before.isTwoWaySyncActive;
  final enablingDownload = next.downloadAlbums && !before.downloadAlbums;
  if ((next.enabled && !before.enabled) || enablingDownload || enablingMirror) {
    final photos = await ref.read(galleryPermissionNotifier.notifier).requestGalleryPermission();
    if (!photos.hasAccess || ((enablingDownload || enablingMirror) && photos != DevicePermissionStatus.granted)) {
      return zh ? '请允许访问照片，再开启同步。' : 'Allow photo access to turn on sync.';
    }
  }
  if (enablingMirror && ref.context.mounted) {
    final permissions = ref.read(permissionRepositoryProvider);
    if (!await permissions.hasManageMediaPermission() && !await permissions.requestManageMediaPermission()) {
      return zh ? '请允许管理媒体，再开启双向同步。' : 'Allow media management to turn on two-way sync.';
    }
  }
  return null;
}

class GallerySyncOptions extends StatelessWidget {
  const GallerySyncOptions({
    super.key,
    required this.backup,
    required this.capabilities,
    this.onChanged,
    this.onChooseAlbums,
    this.onboarding = false,
  });

  final BackupConfig backup;
  final GallerySyncCapabilities capabilities;
  final ValueChanged<BackupConfig>? onChanged;
  final VoidCallback? onChooseAlbums;
  final bool onboarding;

  String _mirrorDetails(bool zh) {
    if (backup.mirrorAlbums && !backup.isTwoWaySyncActive) {
      if (!backup.enabled) {
        return zh ? '已暂停 · 自动上传已关闭' : 'Paused · Automatic upload is off';
      }
      if (!backup.downloadAlbums) {
        return zh ? '已暂停 · 自动下载已关闭' : 'Paused · Automatic download is off';
      }
      return zh ? '已暂停 · 相册分类已关闭' : 'Paused · Album organization is off';
    }
    if (!backup.mirrorAlbums) {
      return zh
          ? '同时开启自动上传、自动下载和相册分类。手机删除会先确认。'
          : 'Also turns on upload, download and album organization. Phone deletions require confirmation.';
    }
    return zh
        ? '同步改名和移组。手机删除后，打开 Immich 时确认是否删除云端副本。'
        : 'Sync renames and moves. Review phone deletions when you open Immich.';
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final padding = onboarding ? EdgeInsets.zero : null;
    final change = onChanged;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SwitchListTile.adaptive(
          contentPadding: padding,
          title: Text(zh ? '自动上传' : 'Automatic upload'),
          value: backup.enabled,
          onChanged: change == null ? null : (enabled) => change(backup.copyWith(enabled: enabled)),
        ),
        if (backup.enabled && CurrentPlatform.isAndroid)
          ListTile(
            contentPadding: padding,
            title: Text(zh ? '备份范围' : 'Backup scope'),
            subtitle: Text(
              backup.includeNewAlbums
                  ? (zh ? '包括新相册，跳过已排除项。' : 'Includes new albums and skips exclusions.')
                  : onboarding
                  ? (zh ? '登录后选择要备份的相册。' : 'Choose albums to back up after signing in.')
                  : (zh ? '只上传你选中的相册。' : 'Backs up the albums you select.'),
            ),
            trailing: DropdownButton<bool>(
              value: backup.includeNewAlbums,
              onChanged: change == null ? null : (all) => change(backup.copyWith(includeNewAlbums: all!)),
              items: [
                DropdownMenuItem(value: false, child: Text(zh ? '仅所选相册' : 'Selected albums')),
                DropdownMenuItem(value: true, child: Text(zh ? '所有相册' : 'All albums')),
              ],
            ),
          ),
        if (onChooseAlbums != null)
          ListTile(
            contentPadding: padding,
            title: Text(zh ? '选择或排除相册' : 'Select or exclude albums'),
            trailing: const Icon(Icons.chevron_right),
            onTap: onChooseAlbums,
          ),
        SwitchListTile.adaptive(
          contentPadding: padding,
          title: Text(zh ? '保留相册分类' : 'Keep album organization'),
          subtitle: Text(zh ? '按手机相册整理已上传的照片。' : 'Organize uploaded photos by phone album.'),
          value: backup.syncAlbums,
          onChanged: change == null || backup.isTwoWaySyncActive
              ? null
              : (enabled) => change(backup.copyWith(syncAlbums: enabled)),
        ),
        if (capabilities.download)
          SwitchListTile.adaptive(
            contentPadding: padding,
            title: Text(zh ? '自动下载' : 'Automatic download'),
            subtitle: Text(
              zh ? '通过 Wi-Fi 保存到手机相册，复用同名相册。' : 'Save to the phone gallery over Wi-Fi and reuse matching albums.',
            ),
            value: backup.downloadAlbums,
            onChanged: change == null ? null : (enabled) => change(backup.copyWith(downloadAlbums: enabled)),
          ),
        if (capabilities.mirror)
          SwitchListTile.adaptive(
            contentPadding: padding,
            title: Text(zh ? '双向同步' : 'Two-way sync'),
            subtitle: Text(_mirrorDetails(zh)),
            value: backup.mirrorAlbums,
            onChanged: change == null
                ? null
                : (enabled) => change(
                    enabled
                        ? backup.copyWith(mirrorAlbums: true, enabled: true, downloadAlbums: true, syncAlbums: true)
                        : backup.copyWith(mirrorAlbums: false),
                  ),
          ),
      ],
    );
  }
}
