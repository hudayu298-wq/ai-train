import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/coach_chat.dart';
import 'package:liftlab/training_day_chart.dart';
import 'package:liftlab/training_reports.dart';

Widget chat(
  Future<dynamic> Function(String, String, Object?) request, {
  int? token,
}) => MaterialApp(
  home: Scaffold(
    body: CoachChat(
      request: request,
      guidanceToken: token,
      onProfileChanged: () async {},
    ),
  ),
);

void main() {
  testWidgets('已收到回复后只重试资料刷新，不重发消息', (tester) async {
    int sends = 0, refreshes = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CoachChat(
            onProfileChanged: () async {
              if (++refreshes == 1) throw Exception('offline');
            },
            request: (path, method, body) async {
              if (path == '/coach/status') return {'configured': true};
              if (method == 'GET') return {'turns': []};
              sends++;
              return {
                'request_id': (body as Map)['request_id'],
                'user_message': '我28岁',
                'reply': '收到',
                'profile_changes': [
                  {
                    'label': '年龄',
                    'field': 'age',
                    'value': 28,
                    'evidence': '28岁',
                  },
                ],
              };
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '我28岁');
    await tester.pump();
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('仅重试刷新'));
    await tester.pumpAndSettle();
    expect(refreshes, 2);
    expect(sends, 1);
    expect(find.text('收到'), findsOneWidget);
    expect(find.textContaining('仅重试刷新'), findsNothing);
  });

  testWidgets('状态失败仍展示历史，单独重试不丢草稿', (tester) async {
    int history = 0, status = 0;
    await tester.pumpWidget(
      chat((path, _, _) async {
        if (path == '/coach/status') {
          if (++status == 1) throw Exception('offline');
          return {'configured': true};
        }
        history++;
        return {
          'turns': [
            {'user_message': '昨天的训练', 'reply': '已收到'},
          ],
        };
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('已收到'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '未发送');
    await tester.tap(find.textContaining('重新检查'));
    await tester.pumpAndSettle();
    expect(find.text('未发送'), findsOneWidget);
    expect(find.textContaining('重新检查'), findsNothing);
    expect(history, 1);
    expect(status, 2);
  });

  testWidgets('摘要可重试，键盘切换不重复读取', (tester) async {
    int reads = 0;
    await tester.pumpWidget(
      chat((path, _, _) async {
        if (path == '/coach/status') return {'configured': true};
        if (path == '/coach/messages') return {'turns': []};
        expect(path, '/training/guidance?compact=true');
        if (++reads == 1) throw Exception('offline');
        return {
          'title': '按节奏继续',
          'kind': 'continue',
          'completed': 2,
          'total': 3,
        };
      }, token: 1),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('今日建议加载失败'));
    await tester.pumpAndSettle();
    expect(find.text('2/3'), findsOneWidget);
    addTearDown(tester.view.resetViewInsets);
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    await tester.pumpAndSettle();
    expect(find.text('2/3'), findsNothing);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.text('2/3'), findsOneWidget);
    expect(reads, 2);
  });

  testWidgets('浏览历史后可以回到最新', (tester) async {
    await tester.pumpWidget(
      chat(
        (path, _, _) async => path == '/coach/status'
            ? {'configured': true}
            : {
                'turns': List.generate(
                  14,
                  (i) => {'user_message': '问题$i', 'reply': '答复$i'},
                ),
              },
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).first, const Offset(0, 480));
    await tester.pumpAndSettle();
    await tester.tap(find.text('回到最新'));
    await tester.pumpAndSettle();
    expect(find.text('回到最新'), findsNothing);
    expect(find.text('答复13').hitTestable(), findsOneWidget);
  });

  testWidgets('月末、闰日、缺失和零组分别呈现，切换指标保留日期', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: TrainingDayChart(
              data: {
                'from': '2028-02-01',
                'through': '2028-02-29',
                'days': [
                  {
                    'day': '2028-02-29',
                    'sets': 2,
                    'reps': 12,
                    'pain': 1,
                    'high_effort': 1,
                  },
                  {
                    'day': '2028-02-27',
                    'sets': 0,
                    'reps': 0,
                    'pain': 0,
                    'high_effort': 0,
                  },
                ],
              },
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining('有不适记录').first, findsOneWidget);
    await tester.tap(find.text('28'));
    await tester.pumpAndSettle();
    expect(find.text('2028-02-28 · 暂无记录'), findsOneWidget);
    await tester.tap(find.text('27'));
    await tester.tap(find.text('完成次数'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2028-02-27 · 0 组'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('报告恢复后丢弃旧请求', (tester) async {
    final old = Completer<Map>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingReports(
          request: (_, _, _) async {
            if (++calls == 1) return old.future;
            throw Exception('offline');
          },
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    old.complete({'obsolete': true});
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
