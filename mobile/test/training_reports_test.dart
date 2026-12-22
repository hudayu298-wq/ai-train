import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/training_tools_page.dart';
import 'package:liftlab/workout_log.dart';

void main() {
  testWidgets('报告支持切换、历史回看、失败重试和每日明细', (tester) async {
    tester.view.physicalSize = const Size(360, 1850);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final paths = <String>[];
    const sample = {
      'from': '2026-01-01',
      'through': '2026-01-02',
      'sessions': 2,
      'sets': 5,
      'reps': 40,
      'days': 1,
      'planned': 5,
      'recorded': 4,
      'assisted': 1,
      'pain': 0,
      'fatigue': 0,
      'high_effort': 1,
    };
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingToolsPage(
          request: (p, m, b) async {
            paths.add(p);
            if (paths.length == 1) {
              return {
                ...sample,
                'weeks': [],
                'muscles': [],
                'cycles': [],
                'note': '已确认',
              };
            }
            if (paths.length == 2) {
              throw Exception('network');
            }
            return {
              ...sample,
              'stats': sample,
              'movements': [
                {
                  'name': '卧推',
                  'day': '2026-01-01',
                  'previous_day': '2025-12-25',
                  'weight_kg': 45,
                  'previous_kg': 40,
                  'delta_kg': 5,
                  'reps': 6,
                  'rpe': 7,
                  'previous_rpe': 8,
                  'equipment_id': '',
                  'pain': true,
                },
              ],
              'advice': '核对计划组',
              'archive': {
                'first': '2025-07-10',
                'last': '2026-01-02',
                'sessions': 10,
                'days': 9,
                'months': 3,
              },
              'comparison': {
                'current': sample,
                'previous': {...sample, 'sessions': 0},
                'delta': null,
              },
              'days': [
                {...sample, 'day': '2026-01-02'},
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.text('周报、月报与训练档案'));
    await tap(find.text('重试'));
    expect(paths.last, '/training-trends/report?period=week&back=0');
    expect(find.textContaining('缺少一侧记录'), findsOneWidget);
    await tap(find.text('同次数动作对照'));
    expect(find.textContaining('卧推 · 6 次 · +5 kg'), findsOneWidget);
    expect(find.textContaining('不据此加重'), findsOneWidget);
    await tap(find.byTooltip('上一期'));
    expect(paths.last, endsWith('week&back=1'));
    expect(find.textContaining('当期回顾'), findsOneWidget);
    await tap(find.text('月报'));
    expect(paths.last, endsWith('month&back=0'));
    await tap(find.text('按日查看'));
    expect(find.textContaining('2026-01-02 · 2 条记录'), findsOneWidget);
    expect(find.textContaining('累计 10 条记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('保存后的规则复盘独立于模型响应', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: WorkoutReview(
            record: {
              'summary': {
                'summary': '已确认',
                'exercises': [],
                'note': '按记录计算',
                'session_review': {
                  'sets': 3,
                  'reps': 15,
                  'assisted': 1,
                  'high_effort': 2,
                  'advice': '核对恢复情况',
                },
              },
            },
          ),
        ),
      ),
    );
    expect(find.text('核对恢复情况'), findsOneWidget);
    expect(find.textContaining('独立工作组 3 组'), findsOneWidget);
  });
}
