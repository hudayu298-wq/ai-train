import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/coach_guidance.dart';

void main() {
  for (final destination in ['week', 'month', 'calendar']) {
    testWidgets('跟进直达 $destination 并在返回后刷新', (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: GuidancePage(
            request: (path, method, body) async {
              calls.add('$method $path');
              if (path != '/training/guidance') throw Exception('offline');
              return {
                'kind': 'followup',
                'title': '本期提醒',
                'advice': '待核对',
                'day': '2027-03-01',
                'week': 1,
                'attempt': 1,
                'reasons': [],
                'completed': 0,
                'total': 1,
                'sets': 2,
                'followups': [
                  {
                    'title': '本期提醒',
                    'detail': '待核对',
                    'destination': destination,
                    'topic': destination,
                  },
                ],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('待核对'), findsOneWidget);
      final label = switch (destination) {
        'week' => '打开上周周报',
        'month' => '打开上月月报',
        _ => '核对日历',
      };
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(
        calls.last,
        destination == 'calendar'
            ? 'GET /training/calendar'
            : 'GET /training-trends/report?period=$destination&back=1',
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(calls.last, 'GET /training/guidance');
      expect(calls.length, 3);
    });
  }
}
