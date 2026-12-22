import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/coach_guidance.dart';
import 'package:liftlab/user_plan_editor.dart';

void main() {
  testWidgets('替代动作只带入编辑区，清空原重量，保留主项关联', (tester) async {
    tester.view.physicalSize = const Size(520, 2100);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    Map? saved;
    final seen = <Map>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: UserPlanEditor(
              exercises: const {'bench': '杠铃卧推', 'dumbbell_bench': '哑铃卧推'},
              currentPlan: const {
                'name': '计划',
                'id': 'p1',
                'days': [
                  {
                    'name': '推',
                    'primary_exercise_id': 'bench',
                    'exercises': [
                      {
                        'exercise_id': 'bench',
                        'weight_kg': 60,
                        'reps': 5,
                        'sets': 3,
                        'rest_seconds': 90,
                      },
                    ],
                  },
                ],
              },
              onSaved: () async {},
              post: (path, body) async {
                if (path == '/training/alternatives') {
                  seen.add(body);
                  return {
                    'name': '杠铃卧推',
                    'pattern': '水平推',
                    'note': '核对口径',
                    'items': [
                      {
                        'name': '哑铃卧推',
                        'id': 'dumbbell_bench',
                        'equipment': '哑铃',
                        'weight_basis': '单只重量',
                        'shared_muscles': ['胸大肌'],
                        'shared_actions': ['肘伸展'],
                        'guide': {
                          'title': '准备要点',
                          'setup': ['核对器械'],
                          'limitations': ['仅供参考'],
                          'citation_id': 'kb:fixture',
                        },
                      },
                    ],
                  };
                }
                saved = body;
                return {
                  'assessment': {'note': '已核对', 'items': []},
                };
              },
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.byIcon(Icons.edit_outlined).last);
    await tap(find.text('查找替代动作'));
    await tap(find.text('只看不同主器械'));
    expect(seen.last['different_equipment'], isTrue);
    await tap(find.text('准备要点'));
    expect(find.text('kb:fixture'), findsOneWidget);
    await tap(find.text('选入编辑区并清空重量'));
    final input = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == '计划重量 / kg',
    );
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    await tap(find.text('更新该动作'));
    expect(saved, isNull);
    await tap(find.text('保存我的计划并评估'));
    final day = saved!['days'][0];
    expect(day['primary_exercise_id'], 'dumbbell_bench');
    expect(day['exercises'][0]['exercise_id'], 'dumbbell_bench');
    expect(day['exercises'][0]['weight_kg'], isNull);
  });

  testWidgets('饮食卡按需加载并显示来源，重试后不保留旧数值', (tester) async {
    var reads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: GuidancePage(
          request: (p, m, b) async {
            if (p == '/training/guidance') return {};
            expect(p, '/training/fuel');
            expect(m, 'GET');
            reads++;
            return {
              'day': '2026-12-21',
              'trained': true,
              'advice': '核对记录',
              'note': '不叠加热量',
              if (reads == 1)
                'macros': {
                  for (final k in ['protein', 'carbs'])
                    k: {'consumed': 65, 'target': 80, 'remaining': 15},
                },
              'principles': [
                {
                  'title': '蛋白质依据',
                  'summary': '评估适用范围',
                  'sources': ['ISSN'],
                  'limitations': '健康成人',
                  'id': 'kb:test',
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(reads, 0);
    await tester.tap(find.text('训练日饮食'));
    await tester.pumpAndSettle();
    expect(find.textContaining('距目标 15 g'), findsNWidgets(2));
    await tester.tap(find.text('蛋白质依据'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ISSN'), findsOneWidget);
    await tester.tap(find.byTooltip('重新核对'));
    await tester.pumpAndSettle();
    expect(find.textContaining('距目标'), findsNothing);
  });
}
