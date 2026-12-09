import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/config/app_config.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/services/album_original_download.dart';
import 'package:immich_mobile/wm_executor.dart';

void main() {
  setUpAll(() => workerManagerPatch.init(isolatesCount: 1, dynamicSpawning: false));
  tearDownAll(() => workerManagerPatch.dispose());

  test('hashes downloaded originals off the UI isolate', () async {
    final directory = await Directory.systemTemp.createTemp('immich-download-hash-');
    addTearDown(() => directory.delete(recursive: true));
    final bytes = utf8.encode('verified original bytes');
    final file = File('${directory.path}/original.jpg')..writeAsBytesSync(bytes);
    final expected = base64Encode(crypto.sha1.convert(bytes).bytes);

    expect(await hashDownloadedOriginal(file), expected);
  });

  test('new devices use sixteen transfers in each direction', () {
    const config = AppConfig();
    expect(config.backup.uploadConcurrency, 16);
    expect(config.backup.downloadConcurrency, 16);
    final adjusted = config.write(SettingsKey.backupUploadConcurrency, 6);
    expect(adjusted.backup.uploadConcurrency, 6);
    expect(adjusted.backup.downloadConcurrency, 16);
  });

  test('uses a smaller album download pool while the app is visible', () {
    expect(albumDownloadConcurrency(configured: 16, appInForeground: true), 2);
    expect(albumDownloadConcurrency(configured: 4, appInForeground: true), 2);
    expect(albumDownloadConcurrency(configured: 2, appInForeground: true), 2);
    expect(albumDownloadConcurrency(configured: 16, appInForeground: false), 16);
  });

  test('download pool starts sixteen jobs by default and drains the entire queue', () async {
    final started = <int>[];
    final reachedLimit = Completer<void>();
    final release = Completer<void>();
    final all = runAlbumDownloads(
      List.generate(20, (i) => i),
      shouldStop: () => false,
      download: (i) async {
        started.add(i);
        if (started.length == defaultTransferConcurrency) {
          reachedLimit.complete();
        }
        await release.future;
      },
    );
    try {
      await reachedLimit.future.timeout(const Duration(seconds: 2));
      expect(started, hasLength(16));
    } finally {
      release.complete();
    }
    await all;
    expect(started, List.generate(20, (i) => i));
  });
}
