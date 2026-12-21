import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/live/coaching_engine.dart';
import 'package:liftlab/live/set_review.dart';
import 'package:liftlab/live/session_review.dart';

Map<String, Joint> pose(double angle, {double confidence = .95}) {
  final radians = angle * math.pi / 180;
  return {
    'leftshoulder': Joint(.5, .2, confidence),
    'lefthip': Joint(.5, .4, confidence),
    'leftknee': Joint(.5, .6, confidence),
    'leftankle': Joint(
      .5 + .2 * math.sin(radians),
      .6 - .2 * math.cos(radians),
      confidence,
    ),
  };
}

void main() {
  test('同侧完整性优先，换侧清空半程并重新稳定', () {
    final e = CoachingEngine(CaptureGuide.all[1])..startSet();
    final right = pose(
      170,
      confidence: .8,
    ).map((k, v) => MapEntry(k.replaceFirst('left', 'right'), v));
    final clipped = {
      ...pose(160),
      ...right,
      'leftankle': const Joint(.99, .5, .99),
    };
    CoachingResult frame(Map<String, Joint> p, int t) =>
        e.process(p, t, active: true, aspect: 1);
    expect(frame(clipped, 0).reason, 'stabilizing');
    expect(e.side, 'right');
    frame({...pose(170), ...right}, 400);
    frame({...pose(170), ...right}, 800);
    expect(e.side, 'right');
    frame(right, 900);
    frame(right, 1000);
    final lower = pose(90)
        .map((k, v) => MapEntry(k.replaceFirst('left', 'right'), v));
    frame(lower, 1100);
    expect(e.motionStarted, 1100);
    expect(frame(pose(90), 1200).reason, 'side_changed');
    expect(frame(pose(170), 1300).reason, 'stabilizing');
    expect(e.reps, 0);
    expect(e.motionStarted, isNull);
  });
  test('不拼接左右肢体，退化角度不进入准备状态', () {
    final e = CoachingEngine(CaptureGuide.all[1]);
    final broken = pose(140)..remove('leftankle');
    broken['rightankle'] = const Joint(.5, .8, .95);
    expect(
      e.process(broken, 0, active: false, aspect: 1).reason,
      'missing_landmarks',
    );
    expect(
      e
          .process(
            {...pose(140), 'leftknee': const Joint(.5, .4, .95)},
            100,
            active: false,
            aspect: 1,
          )
          .reason,
      'invalid_geometry',
    );
  });

  group('real-time feedback', liveFeedbackTests);
  test('range cue needs two consecutive changes and resets on gaps', () {
    final e = CoachingEngine(CaptureGuide.all[1])..startSet();
    expect(e.compareRange(75), isNull);
    expect(e.compareRange(94), isNull);
    expect(e.compareRange(95), contains('膝'));
    e.reject('frame_gap', 2000, active: true);
    expect(e.compareRange(100), isNull);
    expect(e.compareRange(100), isNull);
  });
  for (final guide in [CaptureGuide.all[0], CaptureGuide.all[2]]) {
    test('${guide.id} counts only a complete tracked cycle', () {
      final engine = CoachingEngine(guide);
      int t = 0;
      Map<String, Joint> sample(double angle) {
        final a = angle * math.pi / 180;
        if (guide.id == 'bench') {
          return {
            'leftshoulder': const Joint(.3, .4, .95),
            'leftelbow': const Joint(.5, .4, .95),
            'leftwrist': Joint(
              .5 - .15 * math.cos(a),
              .4 + .15 * math.sin(a),
              .95,
            ),
            'lefthip': const Joint(.5, .6, .95),
            'leftknee': const Joint(.7, .7, .95),
            'leftankle': const Joint(.85, .75, .95),
          };
        }
        return {
          'leftshoulder': Joint(
            .5 + .15 * math.sin(a),
            .4 + .15 * math.cos(a),
            .95,
          ),
          'lefthip': const Joint(.5, .4, .95),
          'leftknee': const Joint(.5, .6, .95),
          'leftankle': const Joint(.5, .85, .95),
        };
      }

      void frames(double angle, int count) {
        for (int i = 0; i < count; i++) {
          engine.process(sample(angle), t, active: true, aspect: 1);
          t += 100;
        }
      }

      frames(175, 15);
      frames(90, 8);
      frames(175, 4);
      expect(engine.reps, 1);
    });
  }
  test('angle uses correct geometry and rejects zero-length joints', () {
    expect(
      jointAngle(
        const Joint(0, 0, 1),
        const Joint(1, 0, 1),
        const Joint(1, 1, 1),
      ),
      closeTo(90, .001),
    );
    expect(
      jointAngle(
        const Joint(0, 0, 1),
        const Joint(0, 0, 1),
        const Joint(1, 1, 1),
      ),
      isNull,
    );
  });
  test('requires stable visible landmarks before ready', () {
    final engine = CoachingEngine(CaptureGuide.all[1]);
    expect(
      engine.process(pose(175), 0, active: false, aspect: 1).ready,
      isFalse,
    );
    for (int t = 100; t <= 800; t += 100) {
      engine.process(pose(175), t, active: false, aspect: 1);
    }
    expect(
      engine.process(pose(175), 900, active: false, aspect: 1).ready,
      isTrue,
    );
    expect(
      engine
          .process(pose(175, confidence: .2), 1000, active: false, aspect: 1)
          .ready,
      isFalse,
    );
  });
  test('complete top-bottom-top counts once; static or jitter does not', () {
    final engine = CoachingEngine(CaptureGuide.all[1]);
    int t = 0;
    void frames(double angle, int count) {
      for (int i = 0; i < count; i++) {
        engine.process(pose(angle), t, active: true, aspect: 1);
        t += 100;
      }
    }

    frames(175, 15);
    expect(engine.reps, 0);
    frames(90, 8);
    frames(175, 4);
    expect(engine.reps, 1);
    frames(175, 10);
    expect(engine.reps, 1);
    frames(90, 1);
    frames(175, 4);
    expect(engine.reps, 1);
  });
  test('tracking loss cannot complete a movement across missing frames', () {
    final engine = CoachingEngine(CaptureGuide.all[1]);
    for (int t = 0; t < 1600; t += 100) {
      engine.process(pose(175), t, active: true, aspect: 1);
    }
    for (int t = 1600; t < 2200; t += 100) {
      engine.process(pose(90), t, active: true, aspect: 1);
    }
    engine.process({}, 2200, active: true, aspect: 1);
    for (int t = 2300; t < 4000; t += 100) {
      engine.process(pose(175), t, active: true, aspect: 1);
    }
    expect(engine.reps, 0);
  });
  test('the same advice is not repeated with a new rep number', () {
    final gate = CueGate();
    expect(gate.accept('第1次，注意节奏', 0, repetition: true), isTrue);
    gate.speaking = false;
    expect(gate.accept('第2次，注意节奏', 3000, repetition: true), isFalse);
    expect(gate.accept('第3次', 5000, repetition: true), isTrue);
    gate.speaking = false;
    expect(gate.accept('第4次，注意节奏', 12000, repetition: true), isTrue);
  });

  test('speech drops busy cues and enforces cooldown without queueing', () {
    final gate = CueGate();
    expect(gate.accept('调整取景', 0), isTrue);
    expect(gate.accept('调整取景', 9000), isFalse);
    gate.speaking = false;
    expect(gate.accept('调整取景', 9000), isFalse);
    expect(gate.accept('调整取景', 13000), isTrue);
  });
}

void liveFeedbackTests() {
  late CoachingEngine engine;
  late int t;
  CoachingResult frames(
    double angle,
    int count, {
    double? right,
    double confidence = .95,
  }) {
    late CoachingResult result;
    for (int i = 0; i < count; i++) {
      result = engine.process(
        {
          ...pose(angle),
          if (right != null)
            for (final e in pose(right, confidence: confidence).entries)
              e.key.replaceFirst('left', 'right'): e.value,
        },
        t,
        active: true,
        aspect: 1,
        tempoFeedback: true,
      );
      t += 100;
    }
    return result;
  }

  setUp(() {
    t = 0;
    engine = CoachingEngine(CaptureGuide.all[1])..startSet();
    frames(175, 15);
  });
  test(
    'three segments use first sustained low run and conserve elapsed time',
    () {
      frames(140, 2);
      frames(90, 1);
      frames(140, 1);
      frames(90, 5);
      frames(140, 2);
      frames(175, 3);
      final cycle = engine.evidence.single;
      expect(cycle.phases, (400, 500, 400));
      expect(cycle.toJson()['low_exit_ms'], cycle.startedMs! + 900);
      expect(reviewSet(engine), contains('低位 0.50 秒'));
      frames(90, 7);
      frames(175, 3);
      expect(reviewSet(engine), contains('低位 0.60 秒'));
    },
  );
  test('review isolates sets and prioritizes camera interruptions', () {
    for (final angle in [70.0, 95.0, 95.0]) {
      frames(angle, 10);
      frames(175, 3);
    }
    expect(reviewSet(engine), contains('第3次检测到连续低位角度变化'));
    engine.reject('multiple_people', t, active: true);
    expect(reviewSet(engine), contains('清空取景'));
    engine.startSet();
    expect(reviewSet(engine), contains('未检测到完整周期'));
    expect(reviewSet(engine), isNot(contains('清空取景')));
  });
  test('partial cycle contributes no phase summary', () {
    frames(90, 5);
    engine.endSet(t);
    expect(reviewSet(engine), contains('未完成'));
    expect(reviewSet(engine), isNot(contains('中位数')));
  });
  test(
    'session captures median phase times before the evidence buffer rolls over',
    () {
      for (final duration in [2, 6, 4]) {
        frames(90, 10);
        frames(140, duration);
        frames(175, 3);
      }
      engine.endSet(t);
      final snapshot = SetSnapshot.capture(engine, 1, 0);
      expect(snapshot.exclusion, isNull);
      expect(snapshot.returnMs, 600);
      expect(snapshot.cycleMs, 1600);
      for (var i = 0; i < 510; i++) {
        engine.reject(
          i.isEven ? 'frame_gap' : 'side_changed',
          ++t,
          active: true,
        );
      }
      expect(SetSnapshot.capture(engine, 1, 0).exclusion, '证据不完整');
      expect(snapshot.reps, 3);
      expect(snapshot.returnMs, 600);
    },
  );
  test('rejections block comparisons even with three complete cycles', () {
    for (var i = 0; i < 3; i++) {
      frames(90, 10);
      frames(175, 3);
    }
    engine.reject('frame_gap', t, active: true);
    expect(SetSnapshot.capture(engine, 1, 0).exclusion, '有未判断记录');
  });
  test(
    'empty and sparse sets stay visible without establishing a baseline',
    () {
      final empty = SetSnapshot.capture(engine, 1, 0);
      expect(empty.line, contains('0 个周期'));
      expect(empty.returnMs, isNull);
      frames(90, 10);
      frames(175, 3);
      expect(SetSnapshot.capture(engine, 1, 0).exclusion, '不足 3 个周期');
    },
  );

  test('range changes take precedence over a cross-set comparison', () {
    for (final angle in [70.0, 95.0, 95.0]) {
      frames(angle, 10);
      frames(175, 3);
    }
    expect(SetSnapshot.capture(engine, 1, 0).exclusion, '先复核机位与幅度');
  });
  test('false dip cannot inflate a short cycle', () {
    frames(90, 1);
    frames(175, 10);
    frames(90, 3);
    expect(frames(175, 3).reason, 'short_cycle');
    expect(engine.reps, 0);
  });
  test(
    'continuous reps reuse stable return, relative tempo resets per set',
    () {
      for (int i = 0; i < 2; i++) {
        frames(90, 17);
        frames(175, 3);
      }
      frames(90, 10);
      expect(frames(175, 3).cue, contains('节奏'));
      expect(engine.reps, 3);
      expect(engine.evidence.last.tempoChange, isTrue);
      expect(reviewSet(engine), contains('缩短至少 25%'));
      engine.startSet();
      frames(175, 3);
      frames(90, 10);
      expect(frames(175, 3).cue, '第1次');
    },
  );
  test('projection gap needs paired visibility and two consecutive cycles', () {
    for (final confidence in [.95, .72, .95, .95]) {
      frames(90, 9, right: 130, confidence: confidence);
      final result = frames(175, 3, right: 175, confidence: confidence);
      final rep = engine.evidence.last;
      if (confidence < .85) {
        expect(rep.sideGap, isNull);
      } else {
        expect(rep.sideGap, closeTo(40, .01));
      }
      expect(result.cue!.contains('遮挡'), engine.reps == 4);
    }
    expect(engine.evidence.last.toJson()['paired_samples'], 12);
    expect(engine.evidence.last.toJson()['validated'], false);
  });
  test('a single noisy extreme must not set the range baseline', () {
    frames(62, 1);
    frames(95, 7);
    frames(175, 3);
    for (int i = 0; i < 2; i++) {
      frames(96, 8);
      expect(frames(175, 3).cue, isNot(contains('幅度')));
    }
  });
  test('history excludes warmups and assisted reps but retains discomfort', () {
    final now = DateTime.utc(2026, 12, 15);
    final row = {
      'day': '2026-12-14',
      'exercises': [
        {
          'exercise_id': 'squat',
          'sets': [
            {'reps': 5, 'set_type': 'warmup', 'pain': true},
            {'reps': 3, 'assisted': true},
            {'reps': 7, 'rpe': 9},
          ],
        },
      ],
    };
    final h = LiveHistory.latest([row], 'squat', now)!;
    expect(h.sets, 1);
    expect(h.reps, 7);
    expect(h.strenuous, true);
    expect(h.spoken, contains('暂停'));
    expect(LiveHistory.latest([row], 'bench', now), isNull);
    expect(
      LiveHistory.latest([row], 'squat', now.add(const Duration(days: 27))),
      isNull,
    );
    expect(
      LiveHistory.latest([row], 'squat', now.subtract(const Duration(days: 2))),
      isNull,
    );
  });
}
