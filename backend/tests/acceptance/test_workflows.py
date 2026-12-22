"""Regression cases using the assembled API and isolated user sessions."""
from datetime import datetime, timedelta, timezone

import pytest

from backend.tests.support import (
    PROFILE, client, module, complete_strength_profile, _progress_plan, _plan_workout,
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


@pytest.mark.parametrize('signal', ['area', 'stopped'])
def test_non_set_discomfort_blocks_direct_advance_and_goal_credit(signal):
    complete_strength_profile()
    plan = _progress_plan()
    link = {'plan_id': plan['id'], 'plan_day': plan['days'][0]['name']}
    exercise = {'exercise_id': 'bench', 'sets': [
        {'weight_kg': 75, 'reps': 5, 'rpe': 7, 'pain': False} for _ in range(4)]}
    if signal == 'area':
        exercise['discomfort_area'] = '肩部'
    response = client.post('/api/workouts', json={
        **link, 'request_id': 'review-without-set-pain', 'day': module.workouts.today().isoformat(),
        'completed_plan_day': signal == 'area', 'exercises': [exercise],
        'completion_reason': 'as_planned' if signal == 'area' else 'discomfort'})
    assert response.status_code == 200, response.text
    row = response.json()
    assert not any(s['pain'] for s in row['exercises'][0]['sets'])
    assert client.get('/api/training/calendar').json()['done'] == 0
    trends = client.get('/api/training-trends').json()
    assert trends['load']['weeks'][0]['discomfort_sessions'] == 1
    movement = trends['exercises'][0]
    assert movement['discomfort_sessions'] == 1
    goal = client.put('/api/training-trends/goals', json={
        'series_id': movement['series_id'], 'weight_kg': 75, 'reps': 5, 'sets': 4, 'days': 28}).json()
    assert goal['excluded'] == 1 and goal['best_sets'] == 0
    assert client.post('/api/workouts/prepare', json=link).json()['advice'] == 'review'
    # A separate successful session must not clear an outstanding review.
    _plan_workout(plan, 'clean-alongside-review')
    assert client.get('/api/training/guidance?compact=true').json()['kind'] == 'pause'
    assert not client.get('/api/plans').json()[0]['cycle_status']['ready_to_advance']
    direct = {'base_plan_id': plan['id'], 'action': 'advance_week', 'request_id': 'direct-review-check'}
    assert client.post('/api/plans/cycle/actions', json=direct).status_code == 422
    assert client.delete('/api/workouts/' + row['id']).status_code == 200
    assert client.get('/api/plans').json()[0]['cycle_status']['ready_to_advance']
    assert client.get('/api/training-trends').json()['goals'][0]['excluded'] == 0


def test_feedback_tightening_invalidates_existing_next_week_preview(monkeypatch):
    complete_strength_profile()
    plan = _progress_plan()
    today = module.workouts.today()
    _plan_workout(plan, 'earlier-feedback-session', day=today - timedelta(days=7))
    _plan_workout(plan, 'current-feedback-session')
    path = '/api/training/guidance'

    def choose(view, action):
        response = client.post(path + '/personal', json={'revision': view['personal']['revision'], 'action': action})
        assert response.status_code == 200, response.text

    choose(client.get(path).json(), 'fast')
    monkeypatch.setattr(module.workouts, 'today', lambda: today + timedelta(days=1))
    choose(client.get(path).json(), 'fast')
    old = client.get(path).json()
    assert old['personal']['offer'] and old['adaptive']['changes']
    choose(old, 'tighten')
    new = client.get(path).json()
    assert 'adaptive' not in new and new['action'] == 'advance_week'
    result = client.post('/api/plans/cycle/actions', json={
        'base_plan_id': plan['id'], 'request_id': 'stale-after-feedback',
        'action': 'advance_week', 'adaptive': True, 'guidance_revision': old['revision']})
    assert result.status_code == 409
    assert client.get('/api/plans').json()[0]['id'] == plan['id']
    assert client.get('/api/training-settings').json()['min_sessions'] == 3
