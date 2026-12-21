import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/training_tools_page.dart';

void main() {
  testWidgets('同次数和跨周期对照、目标校验、保存、并发刷新和移除', (tester) async {
    tester.view.physicalSize = const Size(410, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const group = {
      'series_id': 'a',
      'name': '卧推',
      'equipment_id': 'A',
      'load_basis': 'total',
      'points': [],
      'sessions': 2,
      'discomfort_sessions': 0,
      'performance': {
        'hint': '同次数负重提高',
        'delta_kg': 2,
        'reps': 6,
        'matches': [
          {'day': '2026-03-01', 'weight_kg': 42, 'rpe': 7},
          {'day': '2026-02-21', 'weight_kg': 40, 'rpe': 8},
        ],
      },
      'cycles': [
        {
          'from': '2026-03-01',
          'through': '2026-03-01',
          'sets': 2,
          'days': 1,
          'reps': 12,
          'top_reps': 6,
          'top_weight': 42,
          'prior_weight': 40,
          'delta_kg': 2,
          'discomfort': 0,
        },
      ],
    };
    final writes = <Map>[];
    Map? goal;
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingToolsPage(
          request: (p, m, b) async {
            if (m == 'GET') {
              return {
                'from': '2026-02-01',
                'through': '2026-03-01',
                'weeks': [],
                'cycles': [],
                'muscles': [],
                'note': '已确认',
                'goals': [?goal],
                'exercises': [group],
              };
            }
            writes.add(b as Map);
            if (m == 'PUT' && p == '/training-trends/goals') {
              if (goal != null) {
                goal = {
                  ...goal!,
                  'revision': 'v2',
                  'best_sets': 3,
                  'status': 'met',
                };
                throw Exception('目标已在其他页面更新');
              }
              goal = {
                ...group,
                ...b,
                'revision': 'v1',
                'start': '2026-03-01',
                'end': '2026-03-28',
                'best_sets': 2,
                'excluded': 0,
              };
            } else if (m == 'POST' && p == '/training-trends/goals/remove') {
              goal = null;
            }
            return {};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      await tester.ensureVisible(find.text(label).last);
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await tap('同次数记录与周期对比');
    expect(find.textContaining('上一周期同次数最高 40 kg · 变化 +2 kg'), findsOneWidget);
    expect(find.textContaining('42 kg · RPE 7'), findsOneWidget);
    await tap('设置阶段目标');
    await tap('确认保存目标');
    expect(writes, isEmpty);
    for (final e in ['42.5', '6', '3'].asMap().entries) {
      await tester.enterText(find.byType(TextFormField).at(e.key), e.value);
    }
    await tap('确认保存目标');
    expect(writes.single, {
      'series_id': 'a',
      'revision': null,
      'weight_kg': 42.5,
      'reps': 6,
      'sets': 3,
      'days': 28,
    });
    expect(find.textContaining('单次最多完成 2'), findsOneWidget);
    await tap('重新设定');
    await tap('确认保存目标');
    expect(writes.last['revision'], 'v1');
    expect(find.textContaining('已达成'), findsOneWidget);
    expect(find.textContaining('目标已在其他页面更新'), findsWidgets);
    await tap('移除目标');
    await tap('取消');
    expect(writes.length, 2);
    await tap('移除目标');
    await tap('确认移除');
    expect(writes.last, {'series_id': 'a', 'revision': 'v2'});
    expect(find.text('设置阶段目标'), findsOneWidget);
  });
}
