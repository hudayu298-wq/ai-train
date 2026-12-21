import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/coach_chat.dart';
import 'package:liftlab/api_failure.dart';
import 'package:liftlab/coach_guidance.dart';

const sample = {
  'plan_id': 'plan1',
  'revision': 'r1',
  'kind': 'reduce',
  'action': 'deload_week',
  'title': '先评估本周减量',
  'day': '2026-12-23',
  'week': 1,
  'attempt': 1,
  'completed': 0,
  'total': 2,
  'sets': 7,
  'reasons': ['用力较高'],
  'advice': '确认恢复',
  'before': [
    {
      'name': '推',
      'exercises': [
        {
          'name': '卧推',
          'sets': 4,
          'reps': 5,
          'weight_kg': 40,
          'rest_seconds': 90,
        },
      ],
    },
  ],
  'after': [
    {
      'name': '推',
      'exercises': [
        {
          'name': '卧推',
          'sets': 3,
          'reps': 5,
          'weight_kg': 40,
          'rest_seconds': 90,
        },
      ],
    },
  ],
};

void main() {
  testWidgets('主动建议只起草问题，保留原输入，不自动发消息', (tester) async {
    var posts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CoachChat(
            guidanceToken: 1,
            onProfileChanged: () async {},
            request: (p, m, b) async {
              if (m != 'GET') posts++;
              if (p == '/coach/messages') return {'turns': []};
              if (p == '/coach/status') return {'configured': true};
              return sample;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> ask() async {
      await tester.tap(find.textContaining('今日训练 ·'));
      await tester.pumpAndSettle();
      final button = find.text('起草给私教的问题');
      await tester.scrollUntilVisible(
        button,
        250,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.drag(find.byType(ListView).last, const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await ask();
    final field = tester.widget<TextField>(find.byType(TextField)).controller!;
    expect(field.text, contains('减少组数'));
    expect(field.text, isNot(contains('卧推')));
    await tester.enterText(find.byType(TextField), '原有草稿');
    await tester.pumpAndSettle();
    await ask();
    expect(field.text, '原有草稿');
    expect(posts, 0);
  });
  testWidgets('预览后取消、授权收紧、重试幂等与过期刷新', (tester) async {
    tester.view.physicalSize = const Size(390, 1700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final writes = <Map>[];
    await tester.pumpWidget(
      MaterialApp(
        home: GuidancePage(
          request: (p, m, b) async {
            if (m == 'GET') {
              if (p.endsWith('true') || writes.length == 2) {
                return {
                  ...sample,
                  'kind': 'check',
                  'title': '复核状态',
                  'action': null,
                  'checkin_used': true,
                };
              }
              return sample;
            }
            writes.add(b as Map);
            if (writes.length == 1) throw Exception('offline');
            throw const ApiFailure(409, '建议已失效');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    const action = '减少组数，重新开始本周';
    expect(find.textContaining('4 组 × 5 次'), findsOneWidget);
    expect(find.textContaining('3 组 × 5 次'), findsOneWidget);
    await tap(action);
    await tap('取消');
    expect(writes, isEmpty);
    await tap('本次参考今日恢复反馈');
    expect(find.text(action), findsNothing);
    await tap('本次参考今日恢复反馈');
    for (int i = 0; i < 2; i++) {
      await tap(action);
      await tap('确认应用');
    }
    expect(writes.first['guidance_revision'], 'r1');
    expect(writes.first, writes.last);
    expect(find.text('建议已失效'), findsOneWidget);
    expect(find.text(action), findsNothing);
  });
}
