import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/config/theme_config.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:immich_ui/immich_ui.dart';

class MotionSetting extends ConsumerStatefulWidget {
  const MotionSetting({super.key});

  @override
  ConsumerState<MotionSetting> createState() => _MotionSettingState();
}

class _MotionSettingState extends ConsumerState<MotionSetting> {
  bool _saving = false;

  Future<void> _save(MotionLevel? level) async {
    if (level == null || _saving) {
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(settingsProvider).write(.themeMotionLevel, level);
    } catch (_) {
      if (mounted) {
        final isChinese = Localizations.localeOf(context).languageCode == 'zh';
        ImmichToast.show(
          context: context,
          msg: isChinese ? '没能保存动效设置，请重试。' : 'Could not save motion settings. Try again.',
          toastType: ToastType.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final level = ref.watch(appConfigProvider.select((config) => config.theme.motionLevel));
    final isChinese = Localizations.localeOf(context).languageCode == 'zh';
    final traditional = Localizations.localeOf(context).scriptCode == 'Hant';
    final choices = switch ((isChinese, traditional)) {
      (true, true) => const [('精簡', '直接切換頁面，減少動畫'), ('標準', '簡短的滑入與照片展開'), ('豐富', '更明顯的滑動與展開效果')],
      (true, false) => const [('精简', '直接切换页面，减少动画'), ('标准', '简短的滑入与照片展开'), ('丰富', '更明显的滑动与展开效果')],
      (false, _) => const [
        ('Minimal', 'Switch pages with less motion'),
        ('Standard', 'Short slides and photo zooms'),
        ('Rich', 'More pronounced slides and photo zooms'),
      ],
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingGroupTitle(title: isChinese ? (traditional ? '動效' : '动效') : 'Motion', icon: Icons.animation_outlined),
        RadioGroup<MotionLevel>(
          groupValue: level,
          onChanged: _save,
          child: Column(
            children: [
              for (final (index, (title, description)) in choices.indexed)
                RadioListTile<MotionLevel>(
                  value: MotionLevel.values[index],
                  enabled: !_saving,
                  controlAffinity: ListTileControlAffinity.trailing,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  title: Text(title),
                  subtitle: Text(description),
                ),
            ],
          ),
        ),
        if (MediaQuery.disableAnimationsOf(context))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Text(
              !isChinese
                  ? 'Your system setting is reducing motion.'
                  : traditional
                  ? '系統已開啟減少動態效果。'
                  : '系统已开启移除动画。',
            ),
          ),
      ],
    );
  }
}
