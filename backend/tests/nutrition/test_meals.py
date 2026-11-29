from datetime import date
from backend.tests.support import module, client, PROFILE


def test_nutrients_and_delete():
    response = client.post('/api/meals', json={'food_id': 'rice', 'grams': 150})
    meal = response.json()
    assert meal['nutrients']['kcal'] == 174
    assert meal['nutrients']['carbs'] == 38.9
    assert client.delete('/api/meals/' + meal['id']).status_code == 200
    assert client.delete('/api/meals/' + meal['id']).status_code == 404
    assert client.post('/api/meals', json={'food_id': 'unknown', 'grams': 150}).status_code == 422
    assert client.post('/api/meals', json={'food_id': 'rice', 'grams': -1}).status_code == 422


def test_today_meal_groups_and_target_comparison():
    client.put('/api/profile', json=PROFILE)
    target = module.nutrition_target(PROFILE)
    client.post('/api/meals', json={'food_id': 'rice', 'grams': 150, 'meal_type': 'breakfast'})
    client.post('/api/meals', json={'food_id': 'egg', 'grams': 100, 'meal_type': 'breakfast'})
    client.post('/api/meals', json={'food_id': 'chicken', 'grams': 100, 'meal_type': 'lunch'})
    summary = client.get('/api/nutrition/today').json()
    assert summary['totals'] == {'kcal': 494.0, 'protein': 47.5, 'fat': 14.7, 'carbs': 40.0}
    assert summary['groups'][0]['totals']['kcal'] == 329
    assert summary['groups'][1]['totals']['kcal'] == 165
    assert summary['target'] == target
    assert summary['comparison']['protein']['remaining'] == 64.5
    assert summary['comparison']['kcal']['excess'] == 0


def test_rollover_excludes_old_food_and_rejects_backdating(monkeypatch):
    monkeypatch.setattr(module, 'nutrition_today', lambda: date(2026, 10, 10))
    previous = client.post('/api/meals', json={'food_id': 'rice', 'grams': 150}).json()
    assert len(client.get('/api/meals').json()) == 1
    monkeypatch.setattr(module, 'nutrition_today', lambda: date(2026, 10, 11))
    assert client.get('/api/meals').json() == []
    summary = client.get('/api/nutrition/today').json()
    assert summary['totals']['kcal'] == 0
    assert summary['day'] == '2026-10-11'
    assert client.delete('/api/meals/' + previous['id']).status_code == 422
    assert client.post('/api/meals', json={'food_id': 'rice', 'grams': 150, 'day': '2026-10-10'}).status_code == 422
    assert client.post('/api/meals', json={'food_id': 'rice', 'grams': 150, 'day': '2026-10-12'}).status_code == 422
    assert len(module.records('meal')) == 1  # History retained; not included in today's totals.


def test_excess_and_delete_recalculates_totals():
    client.put('/api/profile', json=PROFILE)
    meal = client.post('/api/meals', json={'food_id': 'rice', 'grams': 3000, 'meal_type': 'dinner'}).json()
    comparison = client.get('/api/nutrition/today').json()['comparison']['kcal']
    assert comparison['excess'] > 0
    assert comparison['remaining'] == 0
    assert comparison['percent'] > 100
    client.delete('/api/meals/' + meal['id'])
    assert client.get('/api/nutrition/today').json()['totals']['kcal'] == 0


def test_nutrition_targets_update_without_a_training_plan():
    assert client.get('/api/nutrition/today').json()['target_status'] == 'missing'
    client.put('/api/profile', json=PROFILE)
    assert client.get('/api/nutrition/today').json()['target']['protein'] == 112
    client.put('/api/profile', json={**PROFILE, 'weight_kg': 75})
    summary = client.get('/api/nutrition/today').json()
    assert summary['target_status'] == 'ready'
    assert summary['target']['protein'] == 120
    assert client.get('/api/plans').json() == []


def test_legacy_meals_are_not_silently_assigned_to_breakfast():
    module.save('meal', {'day': module.nutrition_today().isoformat(), 'name': '旧记录',
        'nutrients': {'kcal': 100, 'protein': 10, 'fat': 2, 'carbs': 10}})
    summary = client.get('/api/nutrition/today').json()
    assert summary['groups'][-1]['meal_type'] == 'unassigned'
    assert summary['totals']['kcal'] == 100
