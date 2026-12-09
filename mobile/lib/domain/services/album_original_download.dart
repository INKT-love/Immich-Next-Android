import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/wm_executor.dart';

const albumGalleryChannel = MethodChannel('app.immich/album_folder');

String safeAlbumFileName(String value) {
  final clean = value.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f]'), '_').trim();
  return clean.isEmpty || clean == '.' || clean == '..' ? 'Immich' : clean;
}

/// Keep a bounded number of independent original requests in flight. Android publishes
/// finished photos through its existing serial media-store channel.
Future<void> runAlbumDownloads<T>(
  Iterable<T> items, {
  int concurrency = defaultTransferConcurrency,
  required bool Function() shouldStop,
  required Future<void> Function(T) download,
}) async {
  final queue = items.iterator;

  Future<void> worker() async {
    while (!shouldStop() && queue.moveNext()) {
      await download(queue.current);
    }
  }

  await Future.wait(List.generate(concurrency.clamp(1, maxTransferConcurrency), (_) => worker()));
}

bool isRetryableTransferStatus(int status) => status == 408 || status == 429 || status >= 500;

int albumDownloadConcurrency({required int configured, required bool appInForeground}) =>
    configured.clamp(1, appInForeground ? 2 : maxTransferConcurrency);

class OriginalDownloadHttpException implements Exception {
  const OriginalDownloadHttpException(this.status);

  final int status;

  @override
  String toString() => 'Original download returned HTTP $status';
}

bool isRetryableDownloadError(Object error) => switch (error) {
  OriginalDownloadHttpException(:final status) => isRetryableTransferStatus(status),
  TimeoutException() || SocketException() || http.ClientException() => true,
  _ => false,
};

Future<String> hashDownloadedOriginal(File file) async {
  final path = file.path;
  return workerManagerPatch.executeGentle<String>((_) async {
    final digest = await crypto.sha1.bind(File(path).openRead()).first;
    return base64Encode(digest.bytes);
  });
}

Future<void> downloadVerifiedOriginal({
  required Uri endpoint,
  required String id,
  required String checksum,
  required File target,
  required Completer<void> stop,
  int? expectedSize,
}) async {
  for (var attempt = 0; ; attempt++) {
    try {
      return await _downloadOriginalOnce(endpoint, id, checksum, target, stop, expectedSize);
    } on Exception catch (error) {
      if (!isRetryableDownloadError(error) || stop.isCompleted || attempt >= 3) {
        rethrow;
      }
      await Future.any([stop.future, Future<void>.delayed(Duration(seconds: 1 << attempt))]);
      if (stop.isCompleted) {
        rethrow;
      }
    }
  }
}

Future<void> _downloadOriginalOnce(
  Uri endpoint,
  String id,
  String checksum,
  File target,
  Completer<void> stop,
  int? expectedSize,
) async {
  final attemptStop = Completer<void>();
  unawaited(
    stop.future.then((_) {
      if (!attemptStop.isCompleted) {
        attemptStop.complete();
      }
    }),
  );
  try {
    await _transferOriginal(endpoint, id, checksum, target, attemptStop, expectedSize);
  } finally {
    if (!attemptStop.isCompleted) {
      attemptStop.complete();
    }
  }
}

Future<void> _transferOriginal(
  Uri endpoint,
  String id,
  String checksum,
  File target,
  Completer<void> stop,
  int? expectedSize,
) async {
  final segments = endpoint.pathSegments.where((segment) => segment.isNotEmpty);
  final uri = endpoint.replace(pathSegments: [...segments, 'assets', id, 'original'], query: 'edited=false');
  final request = http.AbortableRequest('GET', uri, abortTrigger: stop.future);
  final response = await NetworkRepository.client.send(request).timeout(const Duration(seconds: 40));
  if (response.statusCode != 200) {
    await response.stream.listen(null).cancel();
    throw OriginalDownloadHttpException(response.statusCode);
  }
  final output = target.openWrite();
  try {
    await output.addStream(response.stream.timeout(const Duration(seconds: 40)));
  } finally {
    await output.close();
  }
  final actualChecksum = await hashDownloadedOriginal(target);
  if (actualChecksum != checksum || (expectedSize != null && await target.length() != expectedSize)) {
    throw const FormatException('Original checksum mismatch');
  }
  if (stop.isCompleted) {
    throw const HttpException('Download stopped');
  }
}
