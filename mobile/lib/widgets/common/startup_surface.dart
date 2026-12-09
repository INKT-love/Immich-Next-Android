import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:immich_mobile/domain/models/config/theme_config.dart';
import 'package:logging/logging.dart';

/// Paints a theme-matched surface behind the navigator, including its first frame.
class StartupSurface extends StatefulWidget {
  const StartupSurface({
    super.key,
    required this.themeMode,
    required this.lightSurface,
    required this.darkSurface,
    required this.motionLevel,
    required this.child,
  });

  final ThemeMode themeMode;
  final Color lightSurface;
  final Color darkSurface;
  final MotionLevel motionLevel;
  final Widget child;

  @override
  State<StartupSurface> createState() => _StartupSurfaceState();
}

class _StartupSurfaceState extends State<StartupSurface> with SingleTickerProviderStateMixin {
  static const _window = MethodChannel('app.immich/window_appearance');
  static final _logger = Logger('StartupSurface');
  late final _reveal = AnimationController(vsync: this, duration: const Duration(milliseconds: 220), value: 1);
  late final _progress = _reveal.drive(CurveTween(curve: Curves.easeOutCubic));
  bool _firstFrame = true;
  (ThemeMode, Color, Color, Brightness)? _windowAppearance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateWindowAppearance();
    if (_firstFrame) {
      _firstFrame = false;
      if (Platform.isAndroid && widget.motionLevel == MotionLevel.rich && !MediaQuery.disableAnimationsOf(context)) {
        unawaited(_reveal.forward(from: 0));
      }
    } else if (MediaQuery.disableAnimationsOf(context)) {
      _reveal.value = 1;
    }
  }

  @override
  void didUpdateWidget(StartupSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateWindowAppearance();
  }

  void _updateWindowAppearance() {
    if (!Platform.isAndroid) {
      return;
    }
    final appearance = (
      widget.themeMode,
      widget.lightSurface,
      widget.darkSurface,
      MediaQuery.platformBrightnessOf(context),
    );
    if (_windowAppearance != appearance) {
      _windowAppearance = appearance;
      unawaited(_saveWindowAppearance());
    }
  }

  Future<void> _saveWindowAppearance() async {
    try {
      await _window.invokeMethod<void>('setAppearance', {
        'mode': widget.themeMode.name,
        'light': widget.lightSurface.toARGB32(),
        'dark': widget.darkSurface.toARGB32(),
      });
    } on PlatformException catch (error, stack) {
      _logger.fine('Could not update the Android launch backdrop', error, stack);
    } on MissingPluginException {
      // Previews and widget tests may run without the Android activity.
    }
  }

  @override
  void dispose() {
    _reveal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).scaffoldBackgroundColor;
    return ColoredBox(
      color: color,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _progress,
                builder: (context, _) => _progress.value == 1
                    ? const SizedBox.shrink()
                    : ColoredBox(color: color.withValues(alpha: 1 - _progress.value)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
