import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/health_data_page.dart';

import 'fixtures/module_navigation.dart';

void main() {
  for (final granted in [false, true]) {
    testWidgets('体重单独读取，确认时权限为 $granted', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const channel = MethodChannel('lianban/health_connect');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      final writes = <Map>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'available':
            return true;
          case 'readWeight':
            return [
              {
                'metric': 'weight_kg',
                'external_id': 'w',
                'observed_at': '2026-12-12T09:00:00Z',
                'source_updated_at': '2026-12-12T10:00:00Z',
                'method': 'scale',
                'source_app': 'demo',
                'value': 70.5,
              },
            ];
          case 'canRead':
            expect(call.arguments, ['weight_kg']);
            return granted;
          default:
            fail(call.method);
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          home: HealthDataPage(
            request: (path, method, body) async {
              if (path.endsWith('/settings')) return {'storage_enabled': true};
              if (path.endsWith('/import-state')) {
                return {'revision': 'a', 'known': {}};
              }
              if (method == 'POST') {
                expect(path, '/health-data/import');
                writes.add(body as Map);
                return {'revision': 'b'};
              }
              return {'items': [], 'metrics': {}, 'recent_checkins': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openSection(tester, '添加测量');
      final button = find.text('从 Health Connect 导入体重');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.tap(find.text('核对体重与来源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('70.5 kg · 体重秤'), findsOneWidget);
      expect(writes, isEmpty);
      await tester.tap(find.text('确认保存'));
      await tester.pumpAndSettle();
      expect(calls, ['available', 'readWeight', 'canRead']);
      expect(writes, hasLength(granted ? 1 : 0));
      if (granted) {
        expect(writes.single['records'].single['external_id'], 'w');
      }
    });
  }
}
