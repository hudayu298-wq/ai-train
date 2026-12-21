import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/workout_history.dart';

void main() {
  testWidgets(
    'combines local search with pending, undo and discomfort filters',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: WorkoutHistory(
                records: [
                  for (int i = 0; i < 3; i++)
                    {
                      'id': 'w$i',
                      'day': '2026-11-0${i + 1}',
                      'plan_day': 'A$i',
                      if (i == 0) 'pending_progression': true,
                      if (i > 0)
                        'plan_progression': {
                          'status': 'applied',
                          if (i == 1) 'undone_by': 'v3',
                        },
                      'exercises': [
                        {
                          'name': i == 2 ? '卧推' : '深蹲',
                          'sets': [
                            {'pain': i == 1},
                          ],
                        },
                      ],
                    },
                ],
                buildRow: (row) => Text(row['id']),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('待确认 1'));
      await tester.pumpAndSettle();
      expect(find.text('w0'), findsOneWidget);
      expect(find.text('w1'), findsNothing);
      await tester.enterText(find.byType(TextField), '深蹲');
      await tester.pumpAndSettle();
      expect(find.text('已调整 0'), findsOneWidget);
      await tester.tap(find.text('已撤销 1'));
      await tester.pumpAndSettle();
      expect(find.text('w1'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'a2');
      await tester.pumpAndSettle();
      await tester.tap(find.text('没有匹配的训练，清除筛选'));
      await tester.pumpAndSettle();
      expect(find.text('w2'), findsOneWidget);
      await tester.tap(find.text('有不适 1'));
      await tester.pumpAndSettle();
      expect(find.text('w1'), findsOneWidget);
      expect(find.text('w2'), findsNothing);
    },
  );
}
