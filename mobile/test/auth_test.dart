import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liftlab/auth/login_page.dart';
import 'package:liftlab/auth/auth_gate.dart';
import 'package:liftlab/auth/session.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> token({String access = 'access', int expires = 900}) => {
  'access_token': access,
  'refresh_token': 'refresh-$access',
  'expires_in': expires,
  'user': {'id': 'one-user', 'email': 'me@example.test'},
};

void main() {
  test('Web uses the serving origin, independent of the app route', () {
    final page = Uri.parse('https://private.example.test:8443/app/#/profile');
    expect(resolveApiBase('', page), 'https://private.example.test:8443');
    expect(resolveApiBase('', null), 'http://127.0.0.1:8000');
    expect(
      resolveApiBase('https://api.example.test/', page),
      'https://api.example.test',
    );
  });

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'rotated refresh preserves catalog, unauthorized sessions cannot open it',
    () async {
      final first = AuthSession();
      await first.accept(token());
      await first.cacheExercises({
        'bench': {'name': '卧推'},
      });
      final rotated = AuthSession(
        client: MockClient(
          (_) async => http.Response(jsonEncode(token(access: 'rotated')), 200),
        ),
      );
      await rotated.restore();
      final offline = AuthSession(
        client: MockClient((_) async => throw http.ClientException('offline')),
      );
      await offline.restore();
      expect(offline.offlineExercises!.keys, ['bench']);
      final failed = AuthSession(
        client: MockClient((_) async => http.Response('{}', 401)),
      );
      await failed.restore();
      expect(failed.offlineExercises, isNull);
      await offline.restore();
      expect(offline.offlineExercises, isNull);
    },
  );

  test('409 pauses automatic upload without changing the workout', () async {
    var calls = 0;
    final s = AuthSession(
      client: MockClient((_) async {
        calls++;
        return http.Response('{"detail":"conflict"}', 409);
      }),
    );
    await s.accept(token());
    final key = s.workoutKey!, g = s.sessionGeneration;
    final queue = [
      {'request_id': 'a'},
      {'request_id': 'b'},
    ];
    await s.storeWorkout(
      key,
      g,
      jsonEncode({'queue': queue, 'notes': 'draft'}),
    );
    await s.syncWorkouts();
    await s.syncWorkouts();
    expect(calls, 1);
    expect(jsonDecode((await s.readWorkout(key, g))!), {
      'queue': queue,
      'notes': 'draft',
      'conflicts': ['a'],
    });
  });

  test('offline restore is restricted to cached catalog and owner', () async {
    final online = AuthSession();
    await online.accept(token());
    await online.cacheExercises({
      'squat': {'name': '深蹲', 'private': 'no'},
    });
    final offline = AuthSession(
      client: MockClient((_) async => throw http.ClientException('offline')),
    );
    await offline.restore();
    expect(offline.user, isNull);
    expect(offline.workoutKey, online.workoutKey);
    expect(offline.offlineExercises!['squat']!['name'], '深蹲');
    expect(offline.offlineExercises!['squat']!.containsKey('private'), false);
    await online.accept(token(access: 'changed'));
    final other = AuthSession(client: offline.client);
    await other.restore();
    expect(other.offlineExercises, isNull);
  });

  test(
    'auto sync preserves active drafts and only drops matching receipts',
    () async {
      var calls = 0;
      final s = AuthSession(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({'id': ++calls == 1 ? 'bad' : 'workout-a'}),
            200,
          ),
        ),
      );
      await s.accept(token());
      final key = s.workoutKey!, g = s.sessionGeneration;
      final raw = jsonEncode({
        'queue': [
          {'request_id': 'a'},
        ],
        'day': 'today',
      });
      await s.storeWorkout(key, g, raw);
      s.editors++;
      await s.syncWorkouts();
      expect(calls, 0);
      s.editors--;
      await s.syncWorkouts();
      expect(await s.readWorkout(key, g), raw);
      await Future.wait([s.syncWorkouts(), s.syncWorkouts()]);
      expect(calls, 2);
      expect(jsonDecode((await s.readWorkout(key, g))!), {
        'day': 'today',
        'queue': [],
      });
    },
  );

  testWidgets('startup plugin failure shows retry and can recover to login', (
    tester,
  ) async {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    var failing = true;
    var cancellations = 0;
    final methods = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      methods.add(call.method);
      if (call.method == 'initialize' && failing) {
        throw PlatformException(code: 'invalid_icon');
      }
      if (call.method == 'cancel') cancellations++;
      return call.method == 'initialize' ? true : null;
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });
    await http.runWithClient(
      () async {
        authSession = AuthSession();
        await tester.pumpWidget(const MaterialApp(home: AuthGate()));
        await tester.pumpAndSettle();
        expect(find.text('启动准备失败，请重试'), findsOneWidget);
        expect(methods, contains('initialize'));
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(tester.takeException(), isNull);
        failing = false;
        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();
        expect(find.text('欢迎回来'), findsOneWidget);
        expect(cancellations, greaterThan(0));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
      () => MockClient(
        (_) async => http.Response(
          jsonEncode({'policy_version': '2026-10-18', 'wechat_enabled': false}),
          200,
        ),
      ),
    );
  });

  test(
    'concurrent requests share one refresh and all carry bearer credentials',
    () async {
      var rotations = 0;
      final session = AuthSession(
        client: MockClient((request) async {
          if (request.url.path.endsWith('/refresh')) {
            rotations++;
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return http.Response(jsonEncode(token(access: 'rotated')), 200);
          }
          expect(request.headers['Authorization'], 'Bearer rotated');
          return http.Response('{}', 200);
        }),
      );
      await session.accept(token(expires: 1));
      await Future.wait(List.generate(5, (_) => session.request('/me')));
      expect(rotations, 1);
      final multipart = http.MultipartRequest(
        'POST',
        Uri.parse('$apiBase/api/media'),
      );
      await session.send(multipart);
      expect(multipart.headers['Authorization'], 'Bearer rotated');
    },
  );

  test(
    'revoked session clears local identity and does not replay mutations',
    () async {
      var calls = 0;
      final session = AuthSession(
        client: MockClient((request) async {
          calls++;
          return http.Response('{"detail":"revoked"}', 401);
        }),
      );
      await session.accept(token());
      await expectLater(
        session.request(
          '/coach/messages',
          method: 'POST',
          body: {'message': 'test'},
        ),
        throwsException,
      );
      expect(session.user, isNull);
      expect(calls, 1);
    },
  );

  testWidgets(
    'retry clears connection errors and switching modes hides passwords',
    (tester) async {
      var attempts = 0;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(const MaterialApp(home: LoginPage()));
          await tester.pumpAndSettle();
          expect(find.textContaining('无法连接服务'), findsOneWidget);
          await tester.tap(find.text('重试连接'));
          await tester.pumpAndSettle();
          expect(find.textContaining('无法连接服务'), findsNothing);
          expect(attempts, 2);
          await tester.tap(find.byTooltip('显示密码'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('创建账号'));
          await tester.pumpAndSettle();
          expect(find.byTooltip('显示密码'), findsOneWidget);
          expect(find.byTooltip('隐藏密码'), findsNothing);
        },
        () => MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.path, '/api/auth/config');
          if (++attempts == 1) return http.Response('', 503);
          return http.Response('{"registration_open":true}', 200);
        }),
      );
    },
  );

  testWidgets('slow configuration permits typing but keeps login disabled', (
    tester,
  ) async {
    final config = Completer<http.Response>();
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: LoginPage()));
      final email = find.byType(TextField).first;
      final login = find.widgetWithText(FilledButton, '登录');
      expect(tester.widget<FilledButton>(login).onPressed, isNull);
      expect(find.text('重试连接'), findsNothing);
      await tester.enterText(email, 'demo@example.test');
      config.complete(http.Response('{"registration_open":true}', 200));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(email).controller!.text,
        'demo@example.test',
      );
      expect(tester.widget<FilledButton>(login).onPressed, isNotNull);
    }, () => MockClient((_) => config.future));
  });

  testWidgets('login requires policy consent and accepts a server session', (
    tester,
  ) async {
    var calls = 0;
    await http.runWithClient(
      () async {
        authSession = AuthSession();
        await tester.pumpWidget(const MaterialApp(home: LoginPage()));
        await tester.pumpAndSettle();
        expect(find.text('微信登录'), findsNothing);
        await tester.enterText(find.byType(TextField).at(0), 'me@example.test');
        await tester.enterText(
          find.byType(TextField).at(1),
          'long password for login',
        );
        await tester.tap(find.widgetWithText(FilledButton, '登录'));
        await tester.pumpAndSettle();
        expect(find.textContaining('请先阅读并同意'), findsOneWidget);
        expect(calls, 0);
        await tester.tap(find.byType(Checkbox));
        await tester.ensureVisible(find.widgetWithText(FilledButton, '登录'));
        await tester.tap(find.widgetWithText(FilledButton, '登录'));
        await tester.pumpAndSettle();
        expect(calls, 1);
        expect(authSession.user?['id'], 'one-user');
        await tester.pumpWidget(const SizedBox());
      },
      () => MockClient((request) async {
        if (request.url.path.endsWith('/config')) {
          return http.Response(
            jsonEncode({
              'policy_version': '2026-10-18',
              'registration_open': true,
              'wechat_enabled': false,
            }),
            200,
          );
        }
        calls++;
        expect(request.url.path, '/api/auth/login');
        return http.Response(jsonEncode(token()), 200);
      }),
    );
  });
}
