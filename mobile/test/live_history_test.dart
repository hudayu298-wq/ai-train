import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/live/coaching_engine.dart';
import 'package:liftlab/live/session_review.dart';

final today = DateTime.utc(2026, 12, 15);
Map row(
  int day,
  List<int> seconds, {
  bool grouped = false,
  bool hard = false,
  String equipment = 'A',
  bool pain = false,
}) => {
  'day': '2026-12-${day.toString().padLeft(2, '0')}',
  'execution_groups': [
    if (grouped) ['bench', 'squat'],
  ],
  'exercises': [
    {
      'exercise_id': 'bench',
      'equipment_id': equipment,
      'sets': [
        for (final rest in seconds)
          {'reps': 5, 'rest_seconds': rest, 'rpe': hard ? 9 : 7, 'pain': pain},
      ],
    },
  ],
};
LiveHistory history(List<Map> records) =>
    LiveHistory.latest(records, 'bench', today)!;

void main() {
  test('last three sessions only, excludes trailing and alternating rests', () {
    final h = history([
      row(15, [60, 120, 999]),
      row(14, [20, 20, 20], grouped: true, hard: true),
      row(13, [80, 100, 777], hard: true),
      row(12, [1, 1, 1]),
    ]);
    expect(h.restSeconds, 90);
    expect(h.restSamples, 4);
    expect(h.sessions, 3);
    expect(h.hardSessions, 2);
    expect(h.reps, 15);
    final session = SessionReview([]);
    expect(session.restAdvice(h), contains('90 秒'));
    expect(session.restAdvice(h), contains('多留'));
    expect(session.nextAdvice(h), contains('恢复状态'));
    expect(session.withGuidance(h), contains(h.day));
    expect(session.withGuidance(null), isNot(contains(h.day)));
    expect(session.restAdvice(null), isNot(contains('90 秒')));
  });
  test('no rest baseline across assistance, warmup, equipment or pain', () {
    final record = row(15, [60, 90, 100, 110, 120, 130]);
    final sets = record['exercises'][0]['sets'];
    sets[1]['assisted'] = true;
    sets[3]['set_type'] = 'warmup';
    final h = history([
      record,
      row(14, [60, 90, 90], equipment: 'B'),
      row(13, [80, 90, 100], pain: true),
    ]);
    expect(h.restSamples, 1);
    expect(h.restSeconds, isNull);
  });
  test('prior discomfort overrides numeric suggestions and effort', () {
    final h = history([
      row(15, [80, 90, 100], pain: true, hard: true),
      row(14, [120, 120, 120]),
    ]);
    final session = SessionReview([]);
    expect(session.restAdvice(h), contains('暂停'));
    expect(session.restAdvice(h), isNot(contains('秒')));
    expect(session.nextAdvice(h), contains('暂停'));
  });
  test('rest reference is conditional and never becomes a rep target', () {
    final reference = history([
      row(15, [100, 140, 900]),
    ]);
    final session = SessionReview([
      const SetSnapshot(
        number: 1,
        reps: 4,
        camera: 1,
        side: 'left',
        cycleMs: 1800,
        returnMs: 800,
      ),
    ]);
    expect(session.nextAdvice(reference), contains('120 秒'));
    expect(session.nextAdvice(null), isNot(contains('120 秒')));
    expect(session.nextAdvice(reference), isNot(contains('15 次')));
  });
}
