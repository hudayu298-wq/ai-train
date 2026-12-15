import 'dart:async';

import 'package:flutter/services.dart';
import 'package:liftlab/auth/session.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/health_data_page.dart';

void main() {
  testWidgets(
    'background timer stops before reading after permission revocation',
    (tester) async {
      final old = authSession;
      authSession = AuthSession()..user = {'id': 'owner'};
      const channel = MethodChannel('lianban/health_connect');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return false;
      });
      final controller = DeviceSync();
      addTearDown(() {
        controller.dispose();
        authSession = old;
        messenger.setMockMethodCallHandler(channel, null);
      });
      controller.start((_, _, _) async => fail('no network after revocation'), {
        'sleep_hours',
      }, 'revision');
      await tester.pump(const Duration(minutes: 15));
      await tester.pump();
      expect(controller.active, false);
      expect(calls, ['backgroundAllowed']);
    },
  );
  test('device sync accepts only newly observed selected metrics and newest revisions', () {
    final since = DateTime.utc(2026, 12, 14);
    final row = {
      'metric': 'sleep_hours',
      'external_id': 'a',
      'observed_at': '2026-12-14T01:00:00Z',
      'source_updated_at': '2026-12-14T02:00:00Z',
    };
    final newer = {...row, 'source_updated_at': '2026-12-14T03:00:00Z'};
    final input = [
      row,
      newer,
      {...row, 'metric': 'weight_kg', 'external_id': 'b'},
      {...row, 'observed_at': '2026-12-12T01:00:00Z', 'external_id': 'c'},
    ];
    expect(newDeviceRows(input, {'sleep_hours'}, since, {}), [newer]);
    expect(
      newDeviceRows(
        input,
        {'sleep_hours'},
        since,
        {'a': newer['source_updated_at']},
      ),
      isEmpty,
    );
  });
  const stamp = '2026-12-12T08:00:00Z';
  const records = [
    {'external_id': 'a', 'source_updated_at': stamp},
    {'external_id': 'b', 'source_updated_at': stamp},
  ];
  test(
    'timeout reconciles acknowledged rows and retries only missing items',
    () async {
      final posts = <List>[];
      final result = await syncHealthBatch(
        records: records,
        revision: 'one',
        allowed: () async => true,
        request: (path, method, body) async {
          if (method == 'GET') {
            return {
              'revision': 'one',
              'known': {'a': stamp},
            };
          }
          posts.add((body as Map)['records']);
          if (posts.length == 1) throw TimeoutException('lost');
          return {'revision': 'two'};
        },
      );
      expect(result, 'two');
      expect(posts, [
        records,
        [records.last],
      ]);
    },
  );
  test('permission withdrawal after timeout prevents further access', () async {
    int calls = 0;
    await expectLater(
      syncHealthBatch(
        records: records,
        revision: 'one',
        allowed: () async => calls == 0,
        request: (path, method, body) async {
          calls++;
          throw TimeoutException('lost');
        },
      ),
      throwsException,
    );
    expect(calls, 1);
  });
}
