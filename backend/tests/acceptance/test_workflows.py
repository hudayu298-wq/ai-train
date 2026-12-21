"""Regression cases using the assembled API and isolated user sessions."""
from datetime import datetime, timedelta, timezone

from backend.tests.support import (
    PROFILE, client, complete_strength_profile, _progress_plan, _plan_workout,
)
from backend.tests.nutrition.support import authorize


def test_retry_pain_and_delete_recompute_calendar_report_and_guidance():
    complete_strength_profile()
    plan = _progress_plan()
    calendar = '/api/training/calendar'
    report = '/api/training-trends/report'
    guidance = '/api/training/guidance'
    initial = client.get(guidance).json()
    assert initial['kind'] == 'continue'
    event = _plan_workout(plan, 'acceptance-pain', pain=True)
    assert _plan_workout(plan, 'acceptance-pain', pain=True)['id'] == event['id']
    view = client.get(calendar).json()
    assert view['recorded'] == 1 and view['done'] == 0 and view['review']
    stats = client.get(report).json()['stats']
    assert stats['sets'] == 4 and stats['pain'] > 0
    current = client.get(guidance).json()
    assert current['kind'] == 'pause' and not current['action']
    assert client.post(guidance + '/snooze', json={'revision': initial['revision']}).status_code == 409
    assert client.delete('/api/workouts/' + event['id']).status_code == 200
    after = client.get(calendar).json()
    assert after['recorded'] == after['done'] == 0 and not after['review']
    assert not client.get(report).json()['days']
    assert client.get(guidance).json()['kind'] == 'continue'
    assert client.get('/api/plans').json()[0]['id'] == plan['id']


def test_scale_correction_and_consent_stop_stale_import_and_recompute_coverage():
    assert client.put('/api/profile', json=PROFILE).status_code == 200
    authorize(client)
    health = '/api/health-data'
    calibration = '/api/nutrition-guidance/calibration'
    yesterday = datetime.now(timezone(timedelta(hours=8))).replace(hour=8) - timedelta(days=1)
    weight = {'metric': 'weight_kg', 'value': 70, 'unit': 'kg', 'provider': 'health_connect',
              'external_id': 'hc-weight_kg-acceptance', 'device': 'home', 'source_app': 'example.test',
              'method': 'scale', 'conditions': 'hc-recording-2-device-3',
              'observed_at': yesterday.isoformat(), 'source_updated_at': yesterday.isoformat()}
    revision = client.get(health + '/import-state').json()['revision']
    body = {'expected_revision': revision, 'records': [weight]}
    url = health + '/import'
    assert client.post(url, json=body).status_code == 200
    assert client.post(url, json=body).status_code == 200
    day = client.get(calibration).json()['coverage']['days'][-1]
    assert day['samples'] == 1 and day['weight_kg'] == 70
    corrected = {**weight, 'value': 71, 'source_updated_at': datetime.now(timezone.utc).isoformat()}
    result = client.post(url, json={**body, 'records': [corrected]}).json()
    assert result['revision'] != revision
    assert client.post(url, json=body).status_code == 409
    assert client.get(calibration).json()['coverage']['days'][-1]['weight_kg'] == 71
    assert client.put(health + '/settings', json={'storage_enabled': False}).status_code == 200
    assert 'coverage' not in client.get(calibration).json()
    assert client.post(url, json={**body, 'expected_revision': result['revision']}).status_code == 409
    assert client.get(health + '/import-state').status_code == 403
