import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/config/app_config.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/widgets/settings/backup_settings/album_gallery_setting.dart';
import 'package:immich_ui/immich_ui.dart';

String backupAndSyncTitle(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'zh' ? '备份与同步' : 'Backup and sync';

class BackupSettings extends StatelessWidget {
  const BackupSettings({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final settings = [
      const AlbumGallerySetting(),
      const Divider(),
      SettingGroupTitle(title: context.t.network_requirements, icon: Icons.cell_tower),
      const _UseCellularForVideosButton(),
      const _UseCellularForPhotosButton(),
      const Divider(),
      SettingGroupTitle(
        title: Localizations.localeOf(context).languageCode == 'zh' ? '传输速度' : 'Transfer speed',
        icon: Icons.speed_outlined,
      ),
      const _TransferConcurrencySlider(upload: false),
      const _TransferConcurrencySlider(upload: true),
      if (CurrentPlatform.isAndroid) ...[
        const Divider(),
        SettingGroupTitle(title: context.t.background_options, icon: Icons.charging_station_rounded),
        const _BackupOnlyWhenChargingButton(),
        const _BackupDelaySlider(),
      ],
    ];
    return embedded ? Column(children: settings) : SettingsSubPageScaffold(settings: settings);
  }
}

class _BackupSwitchTile extends ConsumerWidget {
  final SettingsKey<bool> metadataKey;
  final bool Function(AppConfig) selector;
  final String title;
  final String subtitle;
  final void Function(bool)? onChanged;
  final bool refreshUpload;

  const _BackupSwitchTile({
    required this.metadataKey,
    required this.selector,
    required this.title,
    required this.subtitle,
    this.onChanged,
    this.refreshUpload = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(appConfigProvider.select(selector));
    return Padding(
      padding: const EdgeInsets.only(left: 8.0),
      child: SettingListTile(
        title: title,
        subtitle: subtitle,
        trailing: Switch(
          value: value,
          onChanged: (bool newValue) async {
            final settings = ref.read(settingsProvider);
            await settings.write(metadataKey, newValue);
            if (!context.mounted) {
              return;
            }
            onChanged?.call(newValue);
            if (refreshUpload && settings.appConfig.backup.enabled) {
              final user = ref.read(currentUserProvider);
              if (user == null) {
                return;
              }
              final backup = ref.read(backupProvider.notifier);
              final sync = ref.read(backgroundSyncProvider);
              backup.stopForegroundBackup(reason: 'backup network requirements changed');
              if (await sync.syncRemote() && backup.mounted && settings.appConfig.backup.enabled) {
                await backup.startForegroundBackup(user.id);
              }
            }
          },
        ),
      ),
    );
  }
}

class _UseCellularForVideosButton extends StatelessWidget {
  const _UseCellularForVideosButton();

  @override
  Widget build(BuildContext context) {
    return _BackupSwitchTile(
      metadataKey: SettingsKey.backupUseCellularForVideos,
      refreshUpload: true,
      selector: (c) => c.backup.useCellularForVideos,
      title: context.t.videos,
      subtitle: context.t.network_requirement_videos_upload,
    );
  }
}

class _UseCellularForPhotosButton extends StatelessWidget {
  const _UseCellularForPhotosButton();

  @override
  Widget build(BuildContext context) {
    return _BackupSwitchTile(
      metadataKey: SettingsKey.backupUseCellularForPhotos,
      refreshUpload: true,
      selector: (c) => c.backup.useCellularForPhotos,
      title: context.t.photos,
      subtitle: context.t.network_requirement_photos_upload,
    );
  }
}

class _BackupOnlyWhenChargingButton extends ConsumerWidget {
  const _BackupOnlyWhenChargingButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fgService = ref.watch(backgroundWorkerFgServiceProvider);
    return _BackupSwitchTile(
      metadataKey: SettingsKey.backupRequireCharging,
      selector: (c) => c.backup.requireCharging,
      title: context.t.charging,
      subtitle: context.t.charging_requirement_mobile_backup,
      onChanged: (value) {
        unawaited(fgService.configure(requireCharging: value));
      },
    );
  }
}

class _BackupDelaySlider extends ConsumerWidget {
  const _BackupDelaySlider();

  static int backupDelayToSliderValue(int ms) => switch (ms) {
    5 => 0,
    30 => 1,
    120 => 2,
    _ => 3,
  };

  static int backupDelayToSeconds(int v) => switch (v) {
    0 => 5,
    1 => 30,
    2 => 120,
    _ => 600,
  };

  static String formatBackupDelaySliderValue(BuildContext context, int v) => switch (v) {
    0 => context.t.setting_notifications_notify_seconds(count: 5),
    1 => context.t.setting_notifications_notify_seconds(count: 30),
    2 => context.t.setting_notifications_notify_minutes(count: 2),
    _ => context.t.setting_notifications_notify_minutes(count: 10),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final triggerDelay = ref.watch(appConfigProvider.select((c) => c.backup.triggerDelay));
    final currentValue = backupDelayToSliderValue(triggerDelay);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 24.0, top: 8.0),
          child: Text(
            context.t.backup_controller_page_background_delay(
              duration: formatBackupDelaySliderValue(context, currentValue),
            ),
            style: context.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500),
          ),
        ),
        Slider(
          value: currentValue.toDouble(),
          onChanged: (double v) async {
            final seconds = backupDelayToSeconds(v.toInt());
            await ref.read(settingsProvider).write(SettingsKey.backupTriggerDelay, seconds);
          },
          onChangeEnd: (double v) async {
            final seconds = backupDelayToSeconds(v.toInt());
            await ref.read(settingsProvider).write(SettingsKey.backupTriggerDelay, seconds);
          },
          max: 3.0,
          min: 0.0,
          divisions: 3,
          label: formatBackupDelaySliderValue(context, currentValue),
        ),
      ],
    );
  }
}

class _TransferConcurrencySlider extends HookConsumerWidget {
  const _TransferConcurrencySlider({required this.upload});

  final bool upload;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final key = upload ? SettingsKey.backupUploadConcurrency : SettingsKey.backupDownloadConcurrency;
    final value = ref.watch(appConfigProvider.select((config) => config.read(key)));
    final draft = useState<int?>(null);
    final current = draft.value ?? value;
    final title = upload ? (zh ? '上传线程数' : 'Parallel uploads') : (zh ? '下载线程数' : 'Parallel downloads');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$title · $current', style: context.textTheme.bodyLarge),
          Slider(
            min: 1,
            max: maxTransferConcurrency.toDouble(),
            divisions: maxTransferConcurrency - 1,
            value: current.toDouble(),
            label: '$current',
            semanticFormatterCallback: (number) => '$title ${number.round()}',
            onChanged: (number) => draft.value = number.round(),
            onChangeEnd: (number) async {
              await ref.read(settingsProvider).write(key, number.round());
              if (context.mounted) {
                draft.value = null;
              }
            },
          ),
        ],
      ),
    );
  }
}
