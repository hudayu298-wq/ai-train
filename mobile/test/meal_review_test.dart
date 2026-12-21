import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/meal_draft.dart';
import 'package:liftlab/meal_review.dart';
import 'package:liftlab/nutrition_guidance_page.dart';

const foods = [
  {
    'id': 'rice',
    'name': '米饭',
    'state': 'cooked',
    'aliases': ['大米'],
    'portion_options': [
      {'label': '一碗', 'grams': 120},
    ],
  },
  {'id': 'fish', 'name': '鱼肉', 'state': 'raw'},
];
const item = {
  'food_id': 'rice',
  'label': '饭',
  'confidence': 'low',
  'uncertainty': '看不清',
  'estimated_grams': 90,
};
const nutrients = {'kcal': 125, 'protein': 3, 'fat': 1, 'carbs': 26};
void main() {
  testWidgets('核对份量、手动匹配、合并预览，返回草稿前不写入日记', (tester) async {
    tester.view.physicalSize = const Size(390, 1900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final requests = <Map>[];
    List<MealPart>? added;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                added = await Navigator.push<List<MealPart>>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => MealReview(
                      day: '2026-12-20',
                      foods: foods,
                      candidates: const [
                        item,
                        {'label': '配菜', 'uncertainty': '需确认', 'food_id': null},
                      ],
                      existing: const [MealPart('rice', '米饭', 50, 'weighed')],
                      request: (path, m, b) async {
                        expect(path, '/nutrition/preview');
                        expect(m, 'POST');
                        final data = b as Map;
                        requests.add(data);
                        return {
                          'day': data['day'],
                          'items': [
                            for (final p in data['items'])
                              {
                                ...p,
                                'name': p['food_id'],
                                'nutrients': nutrients,
                              },
                          ],
                          'uncertain': 2,
                          'totals': nutrients,
                          'projected': nutrients,
                        };
                      },
                    ),
                  ),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.text('打开'));
    final checks = find.byType(CheckboxListTile);
    await tap(checks.first);
    await tap(find.text('一碗 · 120 g'));
    expect(tester.widget<CheckboxListTile>(checks.first).value, isFalse);
    await tap(checks.first);
    await tap(find.text('手动匹配食物'));
    await tester.enterText(find.byType(TextField).last, '鱼');
    await tester.pumpAndSettle();
    await tap(find.text('鱼肉'));
    await tester.enterText(find.byType(TextField).last, '3500');
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(checks.last).onChanged, isNull);
    await tester.enterText(find.byType(TextField).last, '80');
    await tester.pumpAndSettle();
    await tap(checks.last);
    expect(requests, isEmpty);
    await tap(find.text('预览整餐（3 项）'));
    expect(requests.single['items'][0]['portion_source'], 'weighed');
    expect(find.textContaining('尚未写入'), findsOneWidget);
    expect(added, isNull);
    await tap(find.text('将 2 项加入清单'));
    expect(added!.map((p) => p.grams), [120, 80]);
    expect(added!.last.id, 'fish');
    expect(added!.every((p) => p.source == 'estimated'), isTrue);
  });

  testWidgets('设备来源和缺失日期，撤权后更新不再显示体重', (tester) async {
    tester.view.physicalSize = const Size(420, 2300);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    bool enabled = true;
    await tester.pumpWidget(
      MaterialApp(
        home: NutritionGuidancePage(
          openHealth: () async {
            enabled = false;
          },
          request: (p, m, b) async {
            if (p.endsWith('/settings')) {
              return {
                'eligibility': 'eligible',
                'activity_factor': 1.4,
                'protein_g_per_kg': 1.6,
                'fat_g_per_kg': 0.8,
                'calibration_enabled': true,
              };
            }
            if (p.endsWith('/target')) return {'rules': [], 'sources': []};
            if (p.endsWith('/calibration')) {
              return enabled
                  ? {
                      'weight_source': {'device': '家用秤'},
                      'coverage': {
                        'other_source_days': 1,
                        'days': [
                          for (int i = 0; i < 14; i++)
                            {
                              'day': '12-${i + 1}',
                              'samples': i == 0 ? 2 : 0,
                              'weight_kg': i == 0 ? 70 : null,
                              'complete': true,
                              'uncertain': i == 1,
                            },
                        ],
                      },
                    }
                  : {
                      'reasons': ['未授权'],
                    };
            }
            return {'items': []};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('趋势反馈').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('家用秤'), findsOneWidget);
    await tester.tap(find.text('第 1 周 · 同源体重 1 / 7 天'));
    await tester.pumpAndSettle();
    expect(find.textContaining('70 kg（2 次）'), findsOneWidget);
    expect(find.textContaining('缺同源体重'), findsWidgets);
    await tester.tap(find.text('管理授权与导入体重'));
    await tester.pumpAndSettle();
    expect(enabled, isFalse);
    expect(find.textContaining('家用秤'), findsNothing);
    expect(find.textContaining('70 kg'), findsNothing);
  });
}
