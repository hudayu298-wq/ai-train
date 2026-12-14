import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/coach_chat.dart';
import 'package:liftlab/ui_theme.dart';

Widget chat({
  bool reduceMotion = true,
  double textScale = 1,
  List<Map<String, Object>> history = const [],
  Future<dynamic> Function(Map input)? submit,
}) => MaterialApp(
  theme: buildAppTheme(),
  home: MediaQuery(
    data: MediaQueryData(
      disableAnimations: reduceMotion,
      textScaler: TextScaler.linear(textScale),
    ),
    child: Scaffold(
      body: CoachChat(
        onChooseCoach: () {},
        onProfileChanged: () async {},
        request: (path, method, body) async {
          if (path == '/coach/status') return {'configured': true};
          if (path == '/coach/messages') return {'turns': history};
          if (path == '/agent/runs' && submit != null) {
            return submit(body as Map);
          }
          fail('Unexpected request: $method $path');
        },
      ),
    ),
  ),
);

void main() {
  final pet = find.byKey(const ValueKey('draggable-coach-pet'));
  final field = find.byType(TextField);
  final send = find.byTooltip('发送消息');

  testWidgets('empty, draft, editing and pending have distinct send states', (
    tester,
  ) async {
    final response = Completer<Map>();
    final posts = <Map>[];
    await tester.pumpWidget(
      chat(
        submit: (input) {
          posts.add(input);
          return response.future;
        },
      ),
    );
    await tester.pumpAndSettle();
    bool enabled() =>
        tester.widget<IconButton>(find.byType(IconButton)).onPressed != null;
    expect(enabled(), isFalse);
    await tester.enterText(field, '   ');
    await tester.pump();
    expect(enabled(), isFalse);
    await tester.tap(find.text('安排训练'));
    await tester.pumpAndSettle();
    expect(enabled(), isTrue);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(posts, isEmpty);
    await tester.enterText(field, '明天练什么？');
    await tester.pump();
    expect(find.byIcon(Icons.check_circle), findsNothing);
    await tester.tap(send);
    await tester.pump();
    expect(enabled(), isFalse);
    expect(find.text('安排训练'), findsNothing);
    expect(find.text('私教正在回复…'), findsOneWidget);
    await tester.tap(send);
    expect(posts.single['message'], '明天练什么？');
    response.complete({
      'request_id': posts.single['request_id'],
      'user_message': posts.single['message'],
      'reply': '我们先看看计划。',
      'profile_changes': [],
    });
    await tester.pumpAndSettle();
    expect(enabled(), isFalse);
    expect(find.text('我们先看看计划。'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  for (final reduced in [true, false]) {
    testWidgets(
      'interrupted press releases without filling a draft, reduced=$reduced',
      (tester) async {
        await tester.pumpWidget(chat(reduceMotion: reduced));
        await tester.pumpAndSettle();
        final topic = find.text('安排训练');
        final start = tester.getTopLeft(topic);
        final gesture = await tester.startGesture(tester.getCenter(topic));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          tester.getTopLeft(topic).dx,
          reduced ? start.dx : greaterThan(start.dx),
        );
        await gesture.cancel();
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(topic), start);
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      },
    );
  }

  testWidgets(
    'short screen docks the coach clear of history and preserves reading position',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 520));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final response = Completer<Map>();
      await tester.pumpWidget(
        chat(
          textScale: 1.4,
          history: [
            for (var i = 0; i < 8; i++)
              {'user_message': '问题 $i', 'reply': '回复 $i'},
          ],
          submit: (_) => response.future,
        ),
      );
      await tester.pumpAndSettle();
      final messages = find.byType(ListView);
      final scroll = tester.widget<ListView>(messages).controller!;
      expect(scroll.position.extentAfter, 0);
      expect(
        tester.getBottomLeft(messages).dy,
        lessThanOrEqualTo(tester.getTopLeft(pet).dy),
      );
      expect(tester.getSize(pet).height, 50);
      await tester.enterText(field, '新问题');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect(scroll.position.extentAfter, 0);
      await tester.drag(messages, const Offset(0, 240));
      await tester.pumpAndSettle();
      final reading = scroll.offset;
      expect(scroll.position.extentAfter, greaterThan(100));
      response.complete({
        'request_id': 'reply',
        'user_message': '新问题',
        'reply': '这是新回复。',
        'profile_changes': [],
      });
      await tester.pumpAndSettle();
      expect(scroll.offset, reading);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
