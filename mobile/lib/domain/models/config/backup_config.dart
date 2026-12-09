import 'package:flutter/foundation.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'backup_config.freezed.dart';

const defaultTransferConcurrency = 16;
const maxTransferConcurrency = 32;

@freezed
abstract class BackupConfig with _$BackupConfig {
  const factory BackupConfig({
    @Default(false) bool enabled,
    @Default(false) bool useCellularForVideos,
    @Default(false) bool useCellularForPhotos,
    @Default(false) bool requireCharging,
    @Default(30) int triggerDelay,
    @Default(defaultTransferConcurrency) int uploadConcurrency,
    @Default(defaultTransferConcurrency) int downloadConcurrency,
    @Default(false) bool syncAlbums,
    @Default(false) bool downloadAlbums,
    @Default(false) bool includeNewAlbums,
    @Default(false) bool mirrorAlbums,
  }) = _BackupConfig;
}

extension BackupSyncStatus on BackupConfig {
  bool get isTwoWaySyncActive => mirrorAlbums && enabled && downloadAlbums && syncAlbums;
}
