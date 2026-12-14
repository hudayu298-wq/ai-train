import 'package:flutter_test/flutter_test.dart';
import 'package:liftlab/meal_draft.dart';

void main() {
  test('a retry keeps its identity until every ingredient is recorded', () {
    final draft = MealDraft();
    const day = '2026-12-13';
    const food = MealPart('rice', '米饭', 100, 'weighed');
    draft.add(food, day);
    draft.add(food, day);
    draft.prepare(day, 'lunch');
    final request = draft.pending!;
    draft.prepare(day, 'dinner');
    expect(draft.pending, same(request));
    final prefix = 'mix-${request['request_id']}';
    final meals = [
      {'request_id': '$prefix-0'},
    ];
    expect(draft.savedIn(meals), isFalse);
    meals.add({'request_id': '$prefix-1'});
    expect(draft.savedIn(meals), isTrue);
    draft.clear();
    expect(draft.pending, isNull);
    expect(draft.parts, isEmpty);
    draft.add(food, day);
    expect(() => draft.prepare('2026-12-14', 'lunch'), throwsException);
  });
}
