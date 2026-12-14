import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/online_coaching_page.dart';
import 'package:liftlab/online_coaching_chat.dart';
import 'package:liftlab/ui_theme.dart';

void main() {
  testWidgets('a matching server receipt resolves an uncertain send', (
    t,
  ) async {
    Map? sent;
    await t.pumpWidget(
      MaterialApp(
        home: OnlineCoachingChat(
          peer: '教练',
          path: '/messages',
          sourcesBuilder: (_) => const SizedBox(),
          request: (path, method, body) async {
            if (path.endsWith('/seen')) return {};
            if (method == 'POST') {
              sent = body as Map;
              throw Exception('lost');
            }
            return {
              'revision': 'one',
              'messages': [
                if (sent != null) {...sent!, 'mine': true, 'id': 'receipt'},
              ],
            };
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '进度确认');
    await t.pump();
    await t.tap(find.text('发送'));
    await t.pumpAndSettle();
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(find.text('进度确认'), findsOneWidget);
    expect(find.text('重试发送'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'active service chat sends, receives, and hides messages after revocation',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      Map? sent;
      final seen = <String>[];
      bool replyArrived = false;
      bool revoked = false;
      Future<dynamic> request(String path, String method, Object? body) async {
        if (path.endsWith('/application')) return {};
        if (path.endsWith('/orders')) {
          return [
            {
              'id': 'service',
              'coach_id': 'coach',
              'coach_name': '陈教练',
              'status': 'active',
              'scopes': ['plans'],
            },
          ];
        }
        if (!path.contains('/messages')) return [];
        if (revoked) throw Exception('服务或教练授权已结束');
        if (path.endsWith('/messages/seen')) {
          expect(method, 'POST');
          expect((body as Map)['revision'], 'current');
          seen.add(body['message_id'] as String);
          return {};
        }
        if (method == 'POST') {
          sent = body as Map;
          return {};
        }
        return {
          'revision': 'current',
          'messages': [
            if (sent != null && !path.contains('?'))
              {'id': 'mine', 'mine': true, 'text': sent!['text']},
            if (replyArrived && path.contains('after=mine'))
              {'id': 'reply', 'mine': false, 'text': '先记录最后一组的余力。'},
          ],
        };
      }

      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: OnlineCoachingPage(request: request),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('服务与建议'));
      await t.pumpAndSettle();
      await t.tap(find.text('发消息'));
      await t.pumpAndSettle();
      expect(find.text('还没有消息。可以先聊聊这次训练。'), findsOneWidget);
      await t.enterText(find.byType(TextField), '下次训练需要减重吗？');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, '发送'));
      await t.pumpAndSettle();
      expect(sent?['text'], '下次训练需要减重吗？');
      expect(sent?['revision'], 'current');
      expect(sent?['request_id'], matches(r'^[0-9a-f]{32}$'));
      expect(find.text('下次训练需要减重吗？'), findsOneWidget);
      replyArrived = true;
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(find.text('先记录最后一组的余力。'), findsOneWidget);
      expect(seen.last, 'reply');
      revoked = true;
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(find.textContaining('服务或教练授权已结束'), findsOneWidget);
      expect(find.text('先记录最后一组的余力。'), findsNothing);
      expect(find.widgetWithText(FilledButton, '发送'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('hire requires explicit scope and sends selected authorization', (
    t,
  ) async {
    final calls = <Object?>[];
    Future<dynamic> request(String path, String method, Object? body) async {
      if (method == 'POST') {
        calls.add(body);
        return {};
      }
      if (path.endsWith('/coaches')) {
        return [
          {
            'id': 'coach-1',
            'name': '陈教练',
            'bio': '力量训练',
            'qualifications': '人工核对后展示',
          },
        ];
      }
      if (path.endsWith('/application')) return {};
      return [];
    }

    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: OnlineCoachingPage(request: request),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('聘请'));
    await t.pumpAndSettle();
    final confirm = find.widgetWithText(FilledButton, '授权并发起邀请');
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await t.tap(find.text('训练计划'));
    await t.pumpAndSettle();
    await t.tap(confirm);
    await t.pumpAndSettle();
    expect(calls, [
      {
        'coach_id': 'coach-1',
        'scopes': ['plans'],
      },
    ]);
    expect(t.takeException(), isNull);
  });
  for (final width in [390.0, 768.0, 1440.0]) {
    testWidgets('empty state and application fit $width', (t) async {
      t.view.physicalSize = Size(width, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      Future<dynamic> request(String p, String m, Object? b) async =>
          p.endsWith('/application') ? {} : [];
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: OnlineCoachingPage(request: request, admin: true),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('暂无可接单教练'), findsOneWidget);
      await t.tap(find.text('教练入驻'));
      await t.pumpAndSettle();
      expect(find.text('提交人工审核'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
