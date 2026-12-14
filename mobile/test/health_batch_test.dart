import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/health_data_page.dart';

void main() {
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
