import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

class SyncProgressNotification {
  static const _channel = MethodChannel('app.immich/sync_progress_notification');
  static Timer? _updateTimer;
  static Map<String, Object?>? _pendingUpdate;
  static DateTime? _lastUpdate;
  static bool _updateScheduled = false;

  static Future<void> show({required String title, required String body, int? progress}) async {
    final arguments = {'title': title, 'body': body, 'progress': ?progress};
    _pendingUpdate = arguments;
    final now = DateTime.now();
    final lastUpdate = _lastUpdate;
    if (_updateScheduled || lastUpdate != null && now.difference(lastUpdate) < const Duration(milliseconds: 700)) {
      if (!_updateScheduled) {
        _updateScheduled = true;
        final delay = lastUpdate == null
            ? Duration.zero
            : const Duration(milliseconds: 700) - now.difference(lastUpdate);
        _updateTimer = Timer(delay, () {
          _updateTimer = null;
          _updateScheduled = false;
          final pending = _pendingUpdate;
          _pendingUpdate = null;
          if (pending != null) {
            _lastUpdate = DateTime.now();
            unawaited(_invoke('update', pending));
          }
        });
      }
      return;
    }

    _lastUpdate = now;
    await _invoke('update', arguments);
  }

  static Future<void> complete({required String title, required String body}) {
    _cancelScheduledUpdate();
    _lastUpdate = null;
    return _invoke('complete', {'title': title, 'body': body});
  }

  static Future<void> cancel() {
    _cancelScheduledUpdate();
    _lastUpdate = null;
    return _invoke('cancel', const {});
  }

  static void _cancelScheduledUpdate() {
    _updateTimer?.cancel();
    _updateTimer = null;
    _pendingUpdate = null;
    _updateScheduled = false;
  }

  static Future<void> _invoke(String method, Map<String, Object?> arguments) async {
    if (!Platform.isAndroid) {
      return;
    }

    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // The notification channel is Android-only and may be absent in Dart tests.
    } on PlatformException {
      // A notification update must not interrupt photo synchronization.
    }
  }
}
