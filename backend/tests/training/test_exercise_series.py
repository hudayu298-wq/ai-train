from datetime import timedelta

from backend.tests.support import client, module, workout_payload, isolate_records


def store(key, days, weight, equipment='', basis='catalog', assisted=False):
    data = workout_payload(key, day=(module.nutrition_today()-timedelta(days=days)).isoformat())
    e = data['exercises'][0]
    e.update(equipment_id=equipment, load_basis=basis)
    e['sets'] = [
        {'set_type': 'warmup', 'weight_kg': 10, 'reps': 12, 'rpe': 5, 'pain': True},
        {'weight_kg': weight, 'reps': 8, 'rpe': 7, 'assisted': assisted},
        {'weight_kg': 100, 'reps': 6, 'rpe': 10, 'assisted': True},
    ]
    response = client.post('/api/workouts', json=data)
    assert response.status_code == 200, response.text


def test_trends_split_equipment_and_load_convention_and_preserve_pain():
    store('old-record', 31, 20)
    store('previous-record', 6, 35)
    store('machine-record', 5, 80, 'B')
    store('other-basis', 4, 20, basis='per_hand')
    store('same-date', 0, 36)
    store('newest-record', 0, 40)
    series = client.get('/api/training-trends?days=28').json()['exercises']
    assert len(series) == 3
    main = series[0]
    assert main['sessions'] == main['discomfort_sessions'] == 3
    assert main['points'][0]['volume'] == 320
    assert main['points'][0]['top_weight'] == 40
    assert main['comparison']['volume'] == 40
    assert main['comparison']['max_rpe'] == 0
    assert 'comparison' not in series[1]


def test_assisted_only_is_not_a_decline_to_zero():
    store('prior-record', 7, 40)
    store('assisted-only', 0, 42, assisted=True)
    group = client.get('/api/training-trends').json()['exercises'][0]
    assert group['points'][0]['top_weight'] is None
    assert group['points'][0]['assisted'] == 2
    assert 'comparison' not in group
