import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/album_gallery_sync.service.dart';

void main() {
  test('coalesces frequent progress updates and emits the latest value', () {
    fakeAsync((async) {
      final events = <int>[];
      final throttle = ProgressEventThrottle<int>(interval: const Duration(milliseconds: 250), emit: events.add);

      throttle.add(1);
      throttle.add(2);
      throttle.add(3);

      expect(events, [1]);
      async.elapse(const Duration(milliseconds: 250));
      expect(events, [1, 3]);

      throttle.dispose();
      async.elapse(const Duration(seconds: 1));
      expect(events, [1, 3]);
    });
  });

  test('terminal states emit immediately and cancel pending progress', () {
    fakeAsync((async) {
      final events = <int>[];
      final throttle = ProgressEventThrottle<int>(interval: const Duration(milliseconds: 250), emit: events.add);

      throttle.add(1);
      throttle.add(2);
      throttle.add(3, immediate: true);

      expect(events, [1, 3]);
      async.elapse(const Duration(seconds: 1));
      expect(events, [1, 3]);
      throttle.dispose();
    });
  });
}
