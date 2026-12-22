import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/coach_guidance.dart';

void main() {
  testWidgets('按原定目标显示，主动选择后才确认逐动作调整', (tester) async {
    tester.view.physicalSize = const Size(420, 1900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const before = {
      'name': '卧推',
      'sets': 4,
      'reps': 5,
      'weight_kg': 75,
      'rest_seconds': 120,
    };
    final after = {...before, 'weight_kg': 77.5};
    const days = [
      {
        'name': '推',
        'exercises': [before],
      },
    ];
    final writes = <Map>[];
    await tester.pumpWidget(
      MaterialApp(
        home: GuidancePage(
          request: (path, method, body) async {
            if (method == 'POST') {
              writes.add(body as Map);
              return {'summary': '已调整'};
            }
            return {
              'kind': 'advance',
              'title': '核对下周',
              'day': '2026-12-15',
              'week': 1,
              'attempt': 1,
              'completed': 1,
              'total': 1,
              'sets': 4,
              'advice': '照计划执行',
              'reasons': [],
              'action': 'advance_week',
              'next_week': 2,
              'plan_id': 'p1',
              'revision': 'rev1',
              'before': days,
              'after': days,
              'adaptive': {
                'changes': [
                  {
                    'day': '推',
                    'name': '卧推',
                    'before': before,
                    'after': after,
                    'reason': '连续达标',
                    'evidence': {
                      'days': ['2026-12-15', '2026-12-08'],
                      'peak_rpe': 7,
                      'equipment_id': '',
                    },
                  },
                ],
                'after': [
                  {
                    'name': '推',
                    'exercises': [after],
                  },
                ],
              },
              'outcomes': [
                {
                  'name': '卧推',
                  'day': '推',
                  'started': '2026-12-01',
                  'after': before,
                  'days': 2,
                  'met': 1,
                  'fatigue': 0,
                  'pain': 1,
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String text) async {
      await tester.tap(find.text(text).last);
      await tester.pumpAndSettle();
    }

    expect(find.text('进入第 2 周'), findsOneWidget);
    expect(find.textContaining('4 组 × 5 次 · 75 kg'), findsNWidgets(2));
    await tap('历次调整效果');
    expect(find.textContaining('不适 1 天'), findsOneWidget);
    await tap('采用逐动作调整');
    expect(find.textContaining('4 组 × 5 次 · 77.5 kg'), findsOneWidget);
    await tap('采用调整并进入第 2 周');
    await tap('取消');
    expect(writes, isEmpty);
    await tap('采用调整并进入第 2 周');
    await tap('确认应用');
    expect(writes.single['adaptive'], isTrue);
    expect(writes.single['guidance_revision'], 'rev1');
    expect(writes.single.containsKey('after'), isFalse);
  });
}
