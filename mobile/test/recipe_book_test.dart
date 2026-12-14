import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/recipe_book.dart';

void main() {
  testWidgets(
    'cooked weight scales all ingredients and rejects more than the batch',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          home: RecipeBook(
            request: (p, m, b) async => [
              {
                'name': '混合饭',
                'unit': '份',
                'cooked_grams': 500,
                'items': [
                  {'food_id': 'rice', 'grams': 200},
                  {'food_id': 'oil', 'grams': 10},
                ],
              },
            ],
            parts: const [],
            foods: const {'rice': '米', 'oil': '油'},
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextFormField).last, '125');
      await t.pump();
      expect(find.text('米 50.0g · 油 2.5g'), findsOneWidget);
      await t.enterText(find.byType(TextFormField).last, '501');
      await t.pump();
      expect(
        t
            .widget<TextButton>(find.widgetWithText(TextButton, '按估算份量加入草稿'))
            .onPressed,
        isNull,
      );
    },
  );
}
