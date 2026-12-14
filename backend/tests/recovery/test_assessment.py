from datetime import datetime, time, timedelta

from backend.tests.support import client, module, workout_payload


def measurement(day, metric, value, *, device='watch-a', key=None, minute=0):
    end = datetime.combine(day, time(0, minute), module.health_data.TZ)
    item = {
        'metric': metric, 'value': value, 'unit': module.health_data.METRICS[metric][0],
        'observed_at': end.isoformat(), 'provider': 'health_connect',
        'external_id': key or f'{device}-{metric}-{day}', 'device': device,
        'source_app': 'example.health', 'method': 'wearable',
    }
    if metric == 'sleep_hours':
        item['observed_at'] = (end - timedelta(hours=value)).isoformat()
        item['end_at'] = end.isoformat()
    return item


def authorize():
    return client.put('/api/health-data/settings', json={
        'storage_enabled': True, 'ai_context_enabled': False,
    })


def test_report_separates_sources_missing_days_and_main_sleep():
    assert authorize().status_code == 200
    today = module.health_data.today()
    sleep = [measurement(today - timedelta(days=day), 'sleep_hours', 8) for day in range(1, 8)]
    sleep += [measurement(today, 'sleep_hours', 6)]
    sleep += [measurement(today, 'sleep_hours', 1, key='second-sleep')]
    other_source = [measurement(today - timedelta(days=day), 'sleep_hours', 4, device='watch-b')
                    for day in range(1, 8)]
    heart = [measurement(today - timedelta(days=1), 'resting_hr_bpm', 62)]
    assert client.post('/api/health-data/import', json={'records': sleep + other_source + heart}).status_code == 200
    assert client.put('/api/health-data/checkin', json={'fatigue': 0, 'notes': 'private note'}).status_code == 200
    response = client.get('/api/health-data/assessment?days=28')
    assert response.status_code == 200, response.text
    result = response.json()
    signals = {item['metric']: item for item in result['signals']}
    signal = signals['sleep_hours']
    assert signal['source']['device'] == 'watch-a'
    assert signal['today'] == 6 and signal['baseline']['value'] == 8
    assert signal['difference'] == -2 and signal['days'] == 8
    assert signal['points'][0]['value'] is None
    assert signals['resting_hr_bpm']['today'] is None
    assert signals['resting_hr_bpm']['latest']['value'] == 62
    assert result['checkin']['fatigue'] == 0 and 'notes' not in result['checkin']
    assert result['fatigue']['points'][-1]['value'] == 0
    assert client.get('/api/health-data/assessment?days=8').status_code == 422

    replacement = measurement(today, 'sleep_hours', 5, device='new-watch', minute=1)
    assert client.post('/api/health-data/measurements', json=replacement).status_code == 200
    switched = client.get('/api/health-data/assessment?days=7').json()['signals'][0]
    assert switched['today'] == 5 and switched['source']['device'] == 'new-watch'
    assert switched['baseline']['days'] == 0 and switched['difference'] is None


def test_long_report_refreshes_after_delete_and_hides_after_revocation():
    assert authorize().status_code == 200
    today = module.health_data.today()
    old = measurement(today - timedelta(days=81), 'weight_kg', 73)
    new = measurement(today, 'weight_kg', 70)
    response = client.post('/api/health-data/import', json={'records': [old, new]})
    assert response.status_code == 200, response.text
    path = '/api/health-data/assessment?days=90'
    signal = client.get(path).json()['signals'][0]
    assert len(signal['points']) == 13 and signal['days'] == 2
    assert signal['points'][1]['value'] == 73 and signal['points'][-1]['value'] == 70
    key = response.json()['items'][1]['id']
    assert client.delete(f'/api/health-data/measurements/{key}').status_code == 200
    assert client.get(path).json()['signals'][0]['today'] is None
    with module.database.get_engine(module.DB).begin() as conn:
        other = module.auth.new_user(conn)
        token = module.auth.create_session(conn, other, 'other-device')['access_token']
    headers = {'Authorization': 'Bearer ' + token}
    assert client.put('/api/health-data/settings', headers=headers, json={
        'storage_enabled': True, 'ai_context_enabled': False}).status_code == 200
    assert client.get(path, headers=headers).json()['signals'] == []
    assert client.put('/api/health-data/settings', json={
        'storage_enabled': False, 'ai_context_enabled': False}).status_code == 200
    hidden = client.get(path).json()
    assert hidden['storage_enabled'] is False and hidden['signals'] == [] and hidden['fatigue'] is None


def test_recovery_training_context_only_counts_confirmed_working_sets():
    assert authorize().status_code == 200
    workout = workout_payload()
    workout['exercises'][0]['sets'][0]['set_type'] = 'warmup'
    assert client.post('/api/workouts', json=workout).status_code == 200
    training = client.get('/api/health-data/assessment?days=7').json()['training']
    assert training == {'sessions': 1, 'training_days': 1, 'working_sets': 1, 'sessions_reporting_discomfort': 1}
