import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/live/bar_tracker.dart';

class _Plane extends Fake implements Plane {
  @override
  final bytesPerRow = 112;
  @override
  final bytes = Uint8List(112 * 100);
}

class _Frame extends Fake implements CameraImage {
  @override
  final height = 100;
  @override
  final width = 100;
  @override
  final planes = [_Plane()];

  void marker(int y) {
    final random = Random(42);
    for (var i = -12; i <= 12; i++) {
      for (var j = -12; j <= 12; j++) {
        planes.first.bytes[(49 - i) * 112 + y + j] = random.nextInt(256);
      }
    }
  }
}

void main() {
  test('rim without a hub requires consistent frames', () {
    final f = _Frame();
    for (var i = 0; i < 100; i++) {
      for (var j = 0; j < 100; j++) {
        if ((49 - i) * (49 - i) + (50 - j) * (50 - j) < 36 * 36) {
          f.planes.first.bytes[i * 112 + j] = 180;
        }
      }
    }
    f.marker(50);
    final t = BarTracker();
    for (final ms in [100, 260]) {
      t.locate(f, 90, ms, const Offset(.5, .5));
    }
    expect(t.rim, true);
    t.update(f, 90, 260);
    expect(t.points, hasLength(1));
  });
  test(
    'auto-location needs repeated evidence and starts a new trace after loss',
    () {
      final frame = _Frame();
      for (int x = -7; x <= 7; x++) {
        for (int y = -7; y <= 7; y++) {
          if (x * x + y * y <= 49) {
            frame.planes.first.bytes[(49 - x) * 112 + 50 + y] = 220;
          }
        }
      }
      final tracker = BarTracker();
      const anchor = Offset(.5, .5);
      tracker.locate(frame, 90, 100, anchor);
      expect(tracker.seed, isNull);
      tracker.locate(frame, 90, 250, anchor);
      expect(tracker.seed, anchor);
      tracker.update(frame, 90, 250);
      tracker.stop();
      tracker.locate(frame, 90, 500, anchor);
      tracker.locate(frame, 90, 650, anchor);
      expect(tracker.automatic, isTrue);
      expect(tracker.points, isEmpty);
      tracker.update(frame, 90, 650);
      expect(tracker.points, [anchor]);
    },
  );

  test('follows a textured marker with row padding and stops after a gap', () {
    final tracker = BarTracker()..reset(const Offset(.5, .5));
    tracker.update(_Frame()..marker(50), 90, 100);
    tracker.update(_Frame()..marker(58), 90, 200);
    expect(tracker.points.last, const Offset(.5, .58));
    tracker.update(_Frame()..marker(62), 90, 700);
    expect(tracker.lost, isTrue);
    expect(tracker.points, hasLength(2));
  });

  test('timestamp reversal or rotation change ends the current track', () {
    for (final sample in [(100, 90), (99, 90), (200, 270)]) {
      final tracker = BarTracker()..reset(const Offset(.5, .5));
      tracker.update(_Frame()..marker(50), 90, 100);
      tracker.update(_Frame()..marker(50), sample.$2, sample.$1);
      expect(tracker.lost, isTrue);
      expect(tracker.points, hasLength(1));
    }
  });

  test('rejects flat patches and ambiguous matches', () {
    final tracker = BarTracker()..reset(const Offset(.5, .5));
    tracker.update(_Frame(), 90, 100);
    expect(tracker.lost, isTrue);
    tracker.reset(const Offset(.5, .5));
    tracker.update(_Frame()..marker(50), 90, 200);
    final repeated = _Frame()
      ..marker(30)
      ..marker(70);
    tracker.update(repeated, 90, 300);
    expect(tracker.lost, isTrue);
    expect(tracker.points, hasLength(1));
  });
}
