import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/api_failure.dart';
import 'package:liftlab/progression_panel.dart';
import 'package:liftlab/exercise_trends.dart';

const pending = <String, dynamic>{
  'workout_id': 'w1',
  'id': 'progress-w1',
  'preview_id': 'p1',
  'status': 'pending',
  'summary': '两次达标',
  'advance': true,
  'next_week': 2,
  'training_day': 'A',
  'evidence': {
    'complete': true,
    'prior_dates': 1,
    'required_dates': 2,
    'max_rpe': 7,
    'ceiling': 8,
  },
  'changes': [
    {
      'name': '卧推',
      'before': {'weight_kg': 75, 'reps': 5},
      'after': {'weight_kg': 75, 'reps': 6, 'sets': 4},
      'reason': '余力充足',
    },
  ],
  'next_days': [
    {
      'name': '减量周',
      'exercises': [
        {
          'name': '卧推',
          'weight_kg': 60,
          'reps': 5,
          'sets': 2,
          'rest_seconds': 120,
        },
      ],
    },
  ],
};

Widget wrap(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

Future<void> press(WidgetTester tester, String text) async {
  final button = find.text(text);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('history loads preview, applies exact ID, then undoes', (
    tester,
  ) async {
    final calls = <String>[];
    var refreshes = 0;
    await tester.pumpWidget(
      wrap(
        ProgressionPanel(
          workoutId: 'w1',
          request: (path, method, body) async {
            calls.add(path);
            if (path.endsWith('/preview')) return pending;
            if (path.endsWith('/undo')) {
              return {'undone': true, 'plan_id': 'v3'};
            }
            expect(body, {'preview_id': 'p1', 'apply': true});
            return {...pending, 'status': 'applied'};
          },
          refresh: () async {
            refreshes++;
          },
        ),
      ),
    );
    expect(calls, isEmpty);
    await press(tester, '查看或重新评估进阶建议');
    expect(calls, ['/workouts/w1/progression/preview']);
    expect(find.textContaining('75 kg × 5次'), findsOneWidget);
    expect(find.textContaining('60 kg × 5 次'), findsOneWidget);
    expect(refreshes, 0);
    await press(tester, '确认应用到计划');
    expect(find.text('下次训练已更新'), findsOneWidget);
    await press(tester, '撤销这次调整');
    expect(calls.last, '/plans/changes/progress-w1/undo');
    expect(refreshes, 2);
    expect(find.text('已撤销本次调整'), findsOneWidget);
    expect(find.text('撤销这次调整'), findsNothing);
  });

  testWidgets(
    'stale proposals cannot be submitted again; decline stays final',
    (tester) async {
      var attempt = 0;
      await tester.pumpWidget(
        wrap(
          ProgressionPanel(
            workoutId: 'w1',
            initial: pending,
            refresh: () async {},
            request: (p, m, b) async {
              if (attempt++ == 0) throw const ApiFailure(409, '计划已更新');
              if (p.endsWith('/preview')) {
                return {...pending, 'preview_id': 'p2'};
              }
              expect(b, {'preview_id': 'p2', 'apply': false});
              return {...pending, 'status': 'declined', 'changes': []};
            },
          ),
        ),
      );
      await press(tester, '确认应用到计划');
      expect(find.textContaining('计划已更新'), findsOneWidget);
      expect(find.text('确认应用到计划'), findsNothing);
      await press(tester, '查看或重新评估进阶建议');
      await press(tester, '保留原计划');
      expect(find.text('已保留原计划'), findsOneWidget);
      expect(find.text('撤销这次调整'), findsNothing);
    },
  );

  testWidgets(
    'interrupted confirmation retries same ID without duplicate preview',
    (tester) async {
      final sent = <Object?>[];
      await tester.pumpWidget(
        wrap(
          ProgressionPanel(
            workoutId: 'w1',
            initial: pending,
            refresh: () async {},
            request: (p, m, b) async {
              sent.add(b);
              if (sent.length == 1) throw Exception('网络中断');
              return {...pending, 'status': 'applied'};
            },
          ),
        ),
      );
      await press(tester, '确认应用到计划');
      expect(find.textContaining('网络中断'), findsOneWidget);
      await press(tester, '确认应用到计划');
      expect(sent.length, 2);
      expect(sent[0], sent[1]);
    },
  );

  testWidgets('narrow trend view switches metric and separates equipment', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      wrap(
        ExerciseTrends(
          groups: [
            for (final id in ['A', 'B'])
              {
                'name': '卧推',
                'equipment_id': id,
                'load_basis': 'total',
                'sessions': 1,
                'discomfort_sessions': 0,
                'points': [
                  {
                    'sets': 2,
                    'day': '2026-10-10',
                    'volume': id == 'A' ? 320 : 300,
                    'top_weight': id == 'A' ? 40 : 30,
                    'top_reps': 8,
                    'max_rpe': 7,
                    'reps': 16,
                    'warmups': 1,
                    'assisted': 0,
                  },
                ],
              },
          ],
        ),
      ),
    );
    expect(find.textContaining('320 kg·次'), findsOneWidget);
    await press(tester, '最高组重量');
    expect(find.textContaining('40 kg'), findsOneWidget);
    await tester.tap(find.byType(DropdownButton<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('卧推 · B · 总重量').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('30 kg'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
