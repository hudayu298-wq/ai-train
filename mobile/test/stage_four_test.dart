import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/knowledge_page.dart';
import 'package:liftlab/review_feedback.dart';
import 'package:liftlab/live/coaching_engine.dart';
import 'package:liftlab/live/motion_evidence_panel.dart';

void main() {
  testWidgets('优先显示最常见的拒判原因，合并连续相同事件', (tester) async {
    final engine = CoachingEngine(CaptureGuide.all.first)..startSet();
    for (final reason in ['frame_gap', 'frame_gap', 'no_person', 'frame_gap']) {
      engine.reject(reason, engine.evidence.length * 100, active: true);
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [MotionEvidencePanel(evidence: engine.evidence)],
          ),
        ),
      ),
    );
    await tester.tap(find.text('下次拍摄前优先检查'));
    await tester.pumpAndSettle();
    expect(find.text('2 次'), findsOneWidget);
    expect(find.text('1 次'), findsOneWidget);
  });

  testWidgets('学员确认后更新指定版本的建议，失效建议不显示正文或选择', (tester) async {
    final sent = <String>[];
    Future<void> show(bool valid) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReviewFeedback(
            review: {
              'valid': valid,
              'text': '原始建议',
              'feedback': {'version': 2, 'choice': 'consider'},
            },
            respond: (choice, version) async {
              sent.add('$choice/$version');
            },
          ),
        ),
      ),
    );
    await show(true);
    await tester.tap(find.text('需要讲解'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    await tester.tap(find.text('需要讲解'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认反馈'));
    await tester.pumpAndSettle();
    expect(sent, ['question/2']);
    await show(false);
    expect(find.text('原始建议'), findsNothing);
    expect(find.text('建议已失效'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
  });
  for (final changed in [false, true]) {
    testWidgets('动作筛选与知识对照，版本变化 $changed', (tester) async {
      tester.view.physicalSize = const Size(720, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final items = [
        for (final id in ['a', 'b'])
          {
            'id': id,
            'title': '动作$id',
            'kind': 'exercise_guide',
            'summary': '说明$id',
            'population': ['一般成人'],
            'limitations': ['限制$id'],
            'evidence_status': 'source_checked',
          },
      ];
      final paths = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: KnowledgePage(
            exerciseId: 'bench',
            exerciseName: '卧推',
            request: (path, m, b) async {
              paths.add(path);
              if (path == '/knowledge') return {'version': 'one'};
              if (path.startsWith('/knowledge/search')) {
                return {'items': items, 'fingerprint': 'original'};
              }
              return {
                'version': 'one',
                'fingerprint': changed && path.endsWith('/b')
                    ? 'changed'
                    : 'original',
                'items': [
                  items.firstWhere((e) => path.endsWith("/${e['id']}")),
                ],
                'citations': [
                  {
                    'sources': [
                      {
                        'title': '原始来源',
                        'locator': '章节',
                        'url': 'https://example.com',
                      },
                    ],
                  },
                ],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(paths.last, contains('exercise_id=bench'));
      expect(find.text('仅看卧推'), findsOneWidget);
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byTooltip('加入对照').first);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('对照知识（2/3）'));
      await tester.pumpAndSettle();
      expect(
        paths.where((p) => p.startsWith('/knowledge/items/')),
        hasLength(2),
      );
      if (changed) {
        expect(find.textContaining('请返回刷新'), findsOneWidget);
        expect(find.text('限制a'), findsNothing);
      } else {
        expect(find.text('限制a'), findsOneWidget);
        await tester.tap(find.text('来源 · 动作a'));
        await tester.pumpAndSettle();
        expect(find.text('原始来源'), findsOneWidget);
      }
    });
  }
}
