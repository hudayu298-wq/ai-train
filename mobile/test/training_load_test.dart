import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/training_load.dart';

Map<String, dynamic> report({bool pain = false}) => {
  'day': '2026-11-09',
  'checkin_used': pain,
  'advice': pain ? 'review' : 'reference',
  'reasons': [if (pain) '今日反馈不适'],
  'can_reduce': !pain,
  'targets': [
    {'name': '卧推', 'before': 4, 'after': 3, 'reps': 6, 'weight_kg': 60},
    {'name': '划船', 'before': 1, 'after': 1, 'reps': 8},
  ],
  'load': {
    'weeks': [
      {'sessions': 2, 'working_sets': 5, 'high_effort': 1},
    ],
  },
};

void main() {
  testWidgets(
    'a late opt-in response cannot repopulate the dialog after withdrawal',
    (tester) async {
      final pending = Completer<Map>();
      await tester.pumpWidget(
        MaterialApp(
          home: PreparationDialog(
            day: '2026-11-09',
            canTrim: (_) => true,
            fetch: (use) => use ? pending.future : Future.value(report()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('5 → 4 组'), findsOneWidget);
      expect(find.textContaining('预计为 9 组'), findsOneWidget);
      for (int i = 0; i < 2; i++) {
        await tester.tap(find.byType(Switch));
        await tester.pump(const Duration(milliseconds: 400));
      }
      pending.complete(report(pain: true));
      await tester.pumpAndSettle();
      expect(find.textContaining('今日反馈不适'), findsNothing);
      expect(find.text('确认本次减量并开练'), findsOneWidget);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.textContaining('今日反馈不适'), findsOneWidget);
      expect(find.text('确认本次减量并开练'), findsNothing);
    },
  );
  testWidgets('load card switches indicators and distinguishes missing weeks', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LoadOverview(
              load: {
                'change': {'working_sets': 2, 'high_effort': -1, 'reps': 10},
                'weeks': [
                  for (int i = 0; i < 4; i++)
                    {
                      'sessions': i == 3 ? 0 : 1,
                      'from': '2026-10-01',
                      'through': '2026-10-07',
                      'working_sets': i == 3 ? 0 : 4 - i,
                      'high_effort': i,
                      'reps': 20,
                      'training_days': 1,
                      'discomfort_sessions': 0,
                      'poor_sessions': 0,
                      'assisted': 1,
                    },
                ],
              },
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining('工作组 +2'), findsOneWidget);
    await tester.tap(find.text('高用力组'));
    await tester.pumpAndSettle();
    expect(find.textContaining('高用力组 -1'), findsOneWidget);
    expect(find.text('无训练记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
