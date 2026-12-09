import 'package:flutter/material.dart';
import 'package:immich_mobile/presentation/widgets/remote_album/album_folder_download.dart';
import 'package:immich_mobile/widgets/settings/preference_settings/haptic_setting.dart';
import 'package:immich_mobile/widgets/settings/preference_settings/motion_setting.dart';
import 'package:immich_mobile/widgets/settings/preference_settings/share_setting.dart';
import 'package:immich_mobile/widgets/settings/preference_settings/theme_setting.dart';
import 'package:immich_ui/immich_ui.dart';

class PreferenceSetting extends StatelessWidget {
  const PreferenceSetting({super.key});

  @override
  Widget build(BuildContext context) {
    const preferenceSettings = [
      AlbumDownloadLocationSetting(),
      ThemeSetting(),
      MotionSetting(),
      HapticSetting(),
      ShareSetting(),
    ];

    return const SettingsSubPageScaffold(settings: preferenceSettings, showDivider: true);
  }
}
