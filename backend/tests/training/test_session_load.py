from datetime import timedelta

import pytest

from backend.tests.support import client, module, isolate_records, PLAN, workout_payload
from backend.modules.training.load import weekly_load


def plan_body():
    plan = client.post('/api/plans', json=PLAN).json()
    return {'plan_id': plan['id'], 'plan_day': '周一', 'readiness': 'poor'}


def preview(body):
    result = client.post('/api/workouts/prepare', json=body)
    assert result.status_code == 200, result.text
    return result.json()


def test_windows_use_working_sets_and_handle_unknown_days():
    today = module.nutrition_today()
    items = []
    for age in (0, 0, 6, 7, 13, 14, 21, 28, -1):
        item = workout_payload(day=(today-timedelta(days=age)).isoformat())
        item['exercises'][0]['sets'].extend([
            {'set_type': 'warmup', 'reps': 20}, {'assisted': True, 'reps': 4}])
        items.append(item)
    items.append(workout_payload(source='legacy'))
    result = weekly_load(items, today)
    assert [w['sessions'] for w in result['weeks']] == [3, 2, 1, 1]
    first = result['weeks'][0]
    assert (first['training_days'], first['assisted'], first['high_effort']) == (2, 3, 3)
    assert result['change'] == {'working_sets': 2, 'high_effort': 1, 'reps': 14}
    assert weekly_load(items[:2], today)['change'] is None
    assert not weekly_load(items, today, {'squat'})['weeks'][0]['sessions']


def test_reduced_day_is_idempotent_and_not_a_cycle_completion(monkeypatch):
    body = plan_body()
    report = preview(body)
    assert report['advice'] == 'reduce' and report['targets'][0]['after'] == 3
    payload = {**body, 'request_id': 'short-session-1', 'reduction_revision': report['revision']}
    execution = client.post('/api/workouts/start', json=payload).json()
    assert execution['session_reduced']
    assert execution['plan_snapshot']['days'][0]['exercises'][0]['sets'] == 3
    assert client.post('/api/workouts/start', json=payload).json() == execution
    assert client.post('/api/workouts/start', json={**payload, 'reduction_revision': None}).status_code == 409
    record = workout_payload(**body, execution_id=execution['id'])
    assert client.post('/api/workouts', json={**record, 'completed_plan_day': True}).status_code == 422
    saved = client.post('/api/workouts', json=record).json()
    assert saved['session_reduced'] and saved['summary']['target_comparison']['planned_sets'] == 3

    async def forbidden(*args, **kwargs):
        raise AssertionError('session reduction must not trigger model progression')

    monkeypatch.setattr(module.ai_planner, 'chat_json', forbidden)
    result = client.post('/api/workouts/'+saved['id']+'/progression/preview').json()
    assert result['status'] == 'held' and '临时减量' in result['summary']
    plans = client.get('/api/plans').json()
    assert len(plans) == 1 and plans[0]['days'][0]['exercises'][0]['sets'] == 4


def test_health_opt_in_minimization_and_revocation():
    body = {**plan_body(), 'readiness': 'normal'}
    assert client.put('/api/health-data/settings', json={'storage_enabled': True}).status_code == 200
    assert client.put('/api/health-data/checkin', json={'fatigue': 8, 'notes': 'PRIVATE'}).status_code == 200
    assert preview(body)['advice'] == 'reference'
    body['use_checkin'] = True
    report = preview(body)
    assert report['checkin_used'] and report['advice'] == 'reduce' and 'PRIVATE' not in str(report)
    start = {**body, 'request_id': 'health-reduce-1', 'reduction_revision': report['revision']}
    response = client.post('/api/workouts/start', json=start)
    assert response.status_code == 200
    with module.connection() as db:
        execution = db.read('workout_execution', response.json()['id'])
        assert not {'use_checkin', 'readiness', 'reasons', 'reduction_revision'}.intersection(execution)
    assert client.put('/api/health-data/settings', json={'storage_enabled': False}).status_code == 200
    assert not preview(body)['checkin_used']
    assert client.post('/api/workouts/start', json={**start, 'request_id':'health-reduce-2'}).status_code == 409


@pytest.mark.parametrize('pain', [True, False])
def test_new_history_requires_review_and_pain_blocks_reduction(pain):
    body = plan_body()
    report = preview(body)
    record = workout_payload()
    record['exercises'][0]['sets'][1]['pain'] = pain
    assert client.post('/api/workouts', json=record).status_code == 200
    assert client.post('/api/workouts/start', json={
        **body, 'request_id': 'stale-target-1', 'reduction_revision': report['revision']}).status_code == 409
    current = preview(body)
    assert current['can_reduce'] != pain
    assert current['load']['weeks'][0]['high_effort'] == 1
    assert client.get('/api/training-trends').json()['load'] == current['load']


def test_other_account_cannot_preview():
    body = plan_body()
    with module.connection() as db:
        other = module.auth.new_user(db.conn, name='other')
        token = module.auth.create_session(db.conn, other, 'test')['access_token']
    assert client.post('/api/workouts/prepare', json=body,
                       headers={'Authorization':'Bearer '+token}).status_code == 409


def test_older_pain_is_dated_and_distinct_from_current_symptoms():
    body = {**plan_body(), 'readiness': 'normal'}
    old = (module.nutrition_today() - timedelta(days=16)).isoformat()
    assert client.post('/api/workouts', json=workout_payload(day=old)).status_code == 200
    report = preview(body)
    assert report['can_reduce'] and report['advice'] == 'reduce'
    assert any('16 天前' in r and '不适记录' in r for r in report['reasons'])
    assert any('热身复核' in r for r in report['reasons'])
    assert report['load']['weeks'][0]['sessions'] == 0
