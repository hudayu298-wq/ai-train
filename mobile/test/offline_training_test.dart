import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liftlab/auth/session.dart';
import 'package:liftlab/offline_training.dart';
import 'package:liftlab/workout_log.dart';

const catalog = {
  'bench': {'name': '卧推', 'weight_basis': '总重', 'movement_pattern': '水平推'},
};
Map<String, dynamic> token(String id) => {
  'user': {'id': id},
  'access_token': id,
  'refresh_token': 'refresh-$id',
  'expires_in': 600,
};
Map<String, dynamic> snapshot([int age = 0]) => trainingSnapshot(
  {
    'id': 'private',
    'days': [
      for (final name in ['周一', '周三'])
        {
          'name': name,
          'exercises': [
            {
              'exercise_id': 'bench',
              'sets': 2,
              'reps': 5,
              'weight_kg': 70,
              'notes': 'private',
            },
          ],
        },
    ],
  },
  [
    for (var i = 0; i < 12; i++)
      {
        'day': '2026-12-${15 - i}',
        'notes': 'private',
        'ai_review': 'private',
        'exercises': [
          {
            'exercise_id': 'bench',
            'sets': [
              {'weight_kg': 45, 'reps': 8, 'rpe': 7, 'pain': true},
            ],
          },
        ],
      },
  ],
  DateTime.now().subtract(Duration(days: age)),
);

Future<AuthSession> offline() async {
  final s = AuthSession(
    client: MockClient((_) async => throw http.ClientException('offline')),
  );
  await s.restore();
  return s;
}

void main() {
  late AuthSession online;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    online = AuthSession();
    await online.accept(token('one'));
    await online.cacheExercises(catalog, snapshot: snapshot(), revision: 'r1');
  });
  test(
    'limited history follows refresh rotation and privacy revision',
    () async {
      final rotated = AuthSession(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({...token('one'), 'refresh_token': 'rotated'}),
            200,
          ),
        ),
      );
      await rotated.restore();
      await rotated.cacheExercises(catalog);
      await rotated.clearTraining(unlessRevision: 'r1');
      final data = (await offline()).offlineTraining!;
      expect(data['days'], hasLength(2));
      expect(data['history'], hasLength(10));
      expect(jsonEncode(data), isNot(contains('private')));
      await rotated.clearTraining(unlessRevision: 'r2');
      final cleared = await offline();
      expect(cleared.offlineTraining, isNull);
      expect(cleared.offlineExercises, contains('bench'));
    },
  );
  test('a concurrent catalog update cannot undo a privacy purge', () async {
    await Future.wait([
      online.cacheExercises(catalog),
      online.clearTraining(unlessRevision: 'changed'),
      online.cacheExercises(catalog),
    ]);
    final restored = await offline();
    expect(restored.offlineExercises, contains('bench'));
    expect(restored.offlineTraining, isNull);
  });
  test('empty account has no invented history or plan', () {
    final empty = trainingSnapshot(null, [], DateTime.now());
    expect(empty['history'], isEmpty);
    expect(empty['days'], isEmpty);
  });
  test('snapshot cannot cross accounts or outlive seven days', () async {
    await online.accept(token('two'));
    expect((await offline()).offlineTraining, isNull);
    await online.cacheExercises(catalog);
    expect((await offline()).offlineTraining, isNull);
    await online.cacheExercises(catalog, snapshot: snapshot(8));
    expect((await offline()).offlineTraining, isNull);
  });
  test(
    'manual removal preserves the queue and logout removes catalog',
    () async {
      final key = online.workoutKey!, g = online.sessionGeneration;
      await online.storeWorkout(key, g, '{"queue":[]}');
      await online.clearTraining();
      expect(await online.readWorkout(key, g), '{"queue":[]}');
      expect((await offline()).offlineTraining, isNull);
      await online.clear();
      expect((await offline()).offlineExercises, isNull);
    },
  );
  testWidgets('offline day gives empty sets and no plan completion', (
    tester,
  ) async {
    authSession = await offline();
    tester.view.physicalSize = const Size(700, 1900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      authSession = AuthSession();
    });
    Widget page() => MaterialApp(
      home: WorkoutLogPage(
        exercises: catalog,
        coachId: '',
        onSaved: () async {},
        request: (_, _, _) async => fail('offline network call'),
      ),
    );
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    Future<void> tap(String title) async {
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
    }

    await tap('离线计划与历史');
    await tap('2026-12-15 · 卧推');
    expect(find.textContaining('45 kg × 8 次 · RPE 7 · 不适'), findsOneWidget);
    await tap('周三');
    await tap('按此训练日开练');
    final draft = jsonDecode(
      (await authSession.readWorkout(
        authSession.workoutKey!,
        authSession.sessionGeneration,
      ))!,
    );
    expect(draft['plan_id'], isNull);
    expect(draft['completed_plan_day'], false);
    expect(draft['exercises'].single['sets'], hasLength(2));
    for (final set in draft['exercises'].single['sets']) {
      expect(set['weight_kg'], '');
      expect(set['reps'], '');
    }
    expect(draft['pending'], isNull);
    await tester.pumpWidget(const SizedBox());
    authSession = await offline();
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(find.textContaining('离线参考 · 周三'), findsOneWidget);
    await tap('开始逐组训练与休息计时');
    expect(find.textContaining('计划目标：70 kg × 5次'), findsOneWidget);
  });
}
