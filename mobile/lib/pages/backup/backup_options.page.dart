import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:immich_mobile/pages/common/settings.page.dart';

@RoutePage()
class BackupOptionsPage extends StatelessWidget {
  const BackupOptionsPage({super.key});

  @override
  Widget build(BuildContext context) => const SettingsSubPage(SettingSection.backup);
}
