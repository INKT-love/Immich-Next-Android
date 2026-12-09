import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:immich_mobile/constants/colors.dart';

part 'theme_config.freezed.dart';

enum MotionLevel { minimal, standard, rich }

@freezed
abstract class ThemeConfig with _$ThemeConfig {
  const factory ThemeConfig({
    @Default(ThemeMode.system) ThemeMode mode,
    @Default(ImmichColorPreset.indigo) ImmichColorPreset primaryColor,
    @Default(false) bool dynamicTheme,
    @Default(true) bool colorfulInterface,
    @Default(MotionLevel.standard) MotionLevel motionLevel,
  }) = _ThemeConfig;
}
