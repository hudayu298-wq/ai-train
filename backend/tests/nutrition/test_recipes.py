from backend.tests.support import client


def test_package_label_is_private_and_requires_unit_confirmation():
    data = {'name': '合成测试标签', 'energy': 418.4, 'energy_unit': 'kJ',
            'protein': 5, 'fat': 4, 'carbs': 11, 'confirmed_per_100g': True}
    path = '/api/nutrition/labels'
    assert client.post(path, json={**data, 'confirmed_per_100g': False}).status_code == 422
    assert client.post(path, json={**data, 'fat': 100}).status_code == 422
    food = client.post(path, json=data).json()
    assert abs(food['kcal'] - 100) < .0001
    assert client.post(path, json=data).json() == food
    assert client.get('/api/library/foods/' + food['id']).status_code == 200
    from backend.tests.support import module
    with module.connection() as db:
        assert not db.catalog_read('foods', food['id'])
    assert not client.get('/api/meals').json()


def test_recipe_retry_and_deletion_do_not_record_meals():
    path = '/api/nutrition/recipes'
    key = 'a' * 32
    body = {'request_id': key, 'name': '早餐米粉', 'unit': '碗', 'cooked_grams': 300,
            'items': [{'food_id': 'usda_168914', 'grams': 150, 'portion_source': 'weighed'}]}
    saved = client.post(path, json=body)
    assert saved.json()['cooked_grams'] == 300
    assert saved.status_code == 200, saved.text
    assert client.post(path, json=body).json() == saved.json()
    assert client.post(path, json={**body, 'unit': '杯'}).status_code == 409
    assert [r['id'] for r in client.get(path).json()] == [key]
    assert client.delete(f'{path}/{key}').status_code == 200
    assert client.post(path, json=body).status_code == 409
    assert client.get(path).json() == []
    assert not client.get('/api/meals').json()
