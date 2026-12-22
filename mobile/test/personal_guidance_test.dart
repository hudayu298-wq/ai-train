import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/coach_guidance.dart';

const window = {'from': '2027-01-01', 'through': '2027-01-28', 'sessions': 0};
Map sample(String style) => {
  'kind': 'continue',
  'title': '今天',
  'advice': '按计划',
  'reasons': ['训练依据'],
  'day': '2027-02-25',
  'week': 1,
  'attempt': 1,
  'completed': 1,
  'total': 2,
  'sets': 3,
  'personal': {
    'revision': 'revision-one',
    'style': style,
    'has_today': true,
    'today_vote': 'fast',
    'has_history': true,
    'offer': true,
    'counts': {'adopted': 0, 'skipped': 0, 'fast': 2},
    'evaluation': {
      'current': window,
      'previous': window,
      'advice': '检查记录',
      'matches': [],
    },
  },
};

void main() {
  testWidgets('进阶门槛先确认，取消不写，确认使用当前修订', (tester) async {
    final writes = <Map>[];
    await tester.pumpWidget(
      MaterialApp(
        home: GuidancePage(
          request: (path, method, body) async {
            if (method == 'POST') {
              expect(path, '/training/guidance/personal');
              writes.add(body as Map);
              return {'saved': true};
            }
            return sample('brief');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('查看判断依据'), findsOneWidget);
    Future<void> press(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await press('核对进阶设置');
    await press('取消');
    expect(writes, isEmpty);
    await press('核对进阶设置');
    await press('确认调整');
    expect(writes, [
      {'revision': 'revision-one', 'action': 'tighten'},
    ]);
  });

  testWidgets('详细风格展开对照，草稿不带私人反馈', (tester) async {
    GuidanceResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await openGuidance(context, (
                  path,
                  method,
                  body,
                ) async {
                  expect(method, 'GET');
                  return sample('explain');
                }, canAsk: true);
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('起草给私教的问题'), 260);
    expect(find.textContaining('没有整场训练记录'), findsWidgets);
    await tester.tap(find.text('起草给私教的问题'));
    await tester.pumpAndSettle();
    expect(result!.question, contains('判断依据'));
    expect(result!.question, isNot(contains('进度太快')));
  });
}
