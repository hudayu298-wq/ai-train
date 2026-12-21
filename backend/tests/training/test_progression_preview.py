import os
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta

import pytest

from backend.tests.support import client, module, isolate_records, _plan_workout, _progress_plan


@pytest.fixture
def proposal(monkeypatch):
    plan = _progress_plan()
    _plan_workout(plan, 'earlier-session', day=module.nutrition_today() - timedelta(days=7))
    workout = _plan_workout(plan, 'today-session')
    calls = []

    async def fake(messages, **kwargs):
        calls.append(1)
        return {'summary': '两次达标', 'changes': [
            {'exercise_id': 'bench', 'weight_kg': 75, 'reps': 6, 'reason': '增加一次'}]}, 'test-model'

    monkeypatch.setattr(module.ai_planner, 'chat_json', fake)
    path = '/api/workouts/' + workout['id'] + '/progression'
    response = client.post(path + '/preview')
    assert response.status_code == 200, response.text
    event = response.json()
    assert event['status'] == 'pending' and '_snapshot' not in event
    assert event['next_days'][0]['exercises'][0]['reps'] == 6
    assert event['evidence']['prior_dates'] == 1
    listing = client.get('/api/workouts').json()['items'][0]
    assert listing['pending_progression'] and 'plan_progression' not in listing
    with module.connection() as db:
        assert 'pending_progression' not in db.read('workout', workout['id'])
    assert len(client.get('/api/plans').json()) == 1
    return path, event, calls


def test_preview_confirm_retry_and_undo(proposal):
    path, event, calls = proposal
    assert client.post(path + '/preview').json() == client.post(path).json() == event
    body = {'preview_id': event['preview_id'], 'apply': True}
    assert client.post(path + '/decision', json={**body, 'changes': []}).status_code == 422
    result = client.post(path + '/decision', json=body)
    assert result.status_code == 200, result.text
    assert result.json()['status'] == 'applied'
    assert client.post(path + '/decision', json=body).json() == result.json()
    assert client.post(path + '/decision', json={**body, 'apply': False}).status_code == 409
    plans = client.get('/api/plans').json()
    assert len(plans) == 2 and plans[0]['cycle_week'] == event['next_week'] == 2
    assert plans[0]['days'][0]['exercises'][0]['reps'] == 6
    assert 'pending_progression' not in client.get('/api/workouts').json()['items'][0]
    assert len(calls) == 1
    undo = '/api/plans/changes/' + event['id'] + '/undo'
    restored = client.post(undo).json()
    assert restored['undone'] and client.post(undo).json() == restored
    assert client.get('/api/workouts').json()['items'][0]['plan_progression']['undone_by'] == restored['plan_id']
    assert client.get('/api/plans').json()[0]['days'][0]['exercises'][0]['reps'] == 5


def test_decline_is_final_without_plan_change(proposal):
    path, event, calls = proposal
    body = {'preview_id': event['preview_id'], 'apply': False}
    for _ in range(2):
        assert client.post(path + '/decision', json=body).json()['status'] == 'declined'
    assert client.post(path + '/preview').json()['status'] == 'declined'
    assert len(client.get('/api/plans').json()) == len(calls) == 1


def test_old_preview_invalid_after_preferences_change(proposal):
    path, event, _ = proposal
    body = {'preview_id': event['preview_id'], 'apply': True}
    assert client.put('/api/training-settings', json={'enabled': False}).status_code == 200
    assert client.post(path + '/decision', json=body).status_code == 409
    assert client.post(path + '/preview').json()['status'] == 'held'
    assert client.post(path + '/decision', json=body).status_code == 409
    assert len(client.get('/api/plans').json()) == 1


def test_permissions_and_privacy_invalidation(proposal):
    path, event, _ = proposal
    body = {'preview_id': event['preview_id'], 'apply': True}
    with module.connection() as db:
        other = module.auth.new_user(db.conn, name='other account')
        token = module.auth.create_session(db.conn, other, 'test')['access_token']
    headers = {'Authorization': 'Bearer ' + token}
    assert client.post(path + '/decision', headers=headers, json=body).status_code == 404
    with module.connection() as db:
        db.lock_user()
        module.privacy.invalidate(db, reason='training_source_deleted', domains={'training'})
    assert client.post(path + '/decision', json=body).status_code == 404
    assert len(client.get('/api/plans').json()) == 1


def test_new_workout_requires_fresh_preview_and_new_confirmation(proposal):
    path, event, calls = proposal
    old = {'preview_id': event['preview_id'], 'apply': True}
    plan = client.get('/api/plans').json()[0]
    _plan_workout(plan, 'another-day', day=module.nutrition_today()-timedelta(days=14))
    assert client.post(path + '/decision', json=old).status_code == 409
    fresh = client.post(path + '/preview').json()
    assert fresh['preview_id'] != event['preview_id']
    assert client.post(path + '/decision', json=old).status_code == 409
    assert len(calls) == 2
    assert len(client.get('/api/plans').json()) == 1


def test_no_plan_preview_records_explanation_without_model(monkeypatch):
    from backend.tests.support import workout_payload
    async def forbidden(*args, **kwargs):
        raise AssertionError('unlinked training should not need a model')
    monkeypatch.setattr(module.ai_planner, 'chat_json', forbidden)
    workout = client.post('/api/workouts', json=workout_payload()).json()
    path = '/api/workouts/' + workout['id'] + '/progression/preview'
    result = client.post(path).json()
    assert result['status'] == 'held'
    assert client.get('/api/workouts').json()['items'][0]['plan_progression'] == result


@pytest.mark.skipif(not os.environ.get('DATABASE_URL', '').startswith('postgresql'),
                    reason='Requires disposable PostgreSQL row locks')
@pytest.mark.parametrize('choices', [(True, True), (True, False)])
def test_parallel_decisions_have_only_one_effect(proposal, choices):
    path, event, _ = proposal

    def submit(apply):
        return client.post(path + '/decision', json={'preview_id': event['preview_id'], 'apply': apply})

    with ThreadPoolExecutor(max_workers=2) as pool:
        outcomes = list(pool.map(submit, choices))
    assert sorted(r.status_code for r in outcomes) == ([200, 200] if all(choices) else [200, 409])
    winner = next(r.json() for r in outcomes if r.status_code == 200)
    assert len(client.get('/api/plans').json()) == (2 if winner['status'] == 'applied' else 1)
    if all(choices):
        assert outcomes[0].json() == outcomes[1].json()


def test_deload_preview_agrees_with_next_frozen_workout(monkeypatch):
    from copy import deepcopy
    from backend.tests.support import complete_strength_profile, PLAN

    complete_strength_profile()
    _progress_plan()
    schedule = [
        {'week': 1, 'phase': 'foundation', 'purpose': '校准动作与余力', 'days': deepcopy(PLAN['days'])},
        {'week': 2, 'phase': 'deload', 'purpose': '减少工作组、复核恢复', 'days': deepcopy(PLAN['days'])},
    ]
    schedule[1]['days'][0]['exercises'][0].update(sets=2, rest_seconds=180, target_rir=4)
    plan = client.post('/api/plans', json={**PLAN, 'cycle_weeks': 2, 'cycle_schedule': schedule}).json()
    workout = _plan_workout(plan, 'preview-deload-one')

    async def hold(*args, **kwargs):
        return {'summary': '保持负荷', 'changes': []}, 'test-model'

    monkeypatch.setattr(module.ai_planner, 'chat_json', hold)
    path = '/api/workouts/' + workout['id'] + '/progression'
    preview = client.post(path + '/preview').json()
    assert preview['advance'] and not preview['changes']
    assert client.get('/api/plans').json()[0]['cycle_week'] == 1
    event = client.post(path + '/decision', json={'preview_id': preview['preview_id'], 'apply': True}).json()
    execution = client.post('/api/workouts/start', json={
        'request_id': 'frozen-after-preview', 'plan_id': event['to_plan_id'], 'plan_day': '周一'})
    assert execution.status_code == 200, execution.text
    frozen = execution.json()['plan_snapshot']['days'][0]['exercises'][0]
    expected = preview['next_days'][0]['exercises'][0]
    assert (expected['sets'], expected['rest_seconds'], expected['target_rir']) == (2, 180, 4)
    assert all(frozen.get(k) == expected[k] for k in ('sets', 'weight_kg', 'reps', 'target_rir', 'rest_seconds'))


def test_invalid_model_proposal_never_appears_as_pending(monkeypatch):
    plan = _progress_plan()
    workout = _plan_workout(plan, 'preview-bad-model')

    async def bad(*args, **kwargs):
        return {'summary': '不合规建议', 'changes': [
            {'exercise_id': 'bench', 'weight_kg': 200, 'reps': 10, 'reason': '超范围'}]}, 'test-model'

    monkeypatch.setattr(module.ai_planner, 'chat_json', bad)
    response = client.post('/api/workouts/' + workout['id'] + '/progression/preview')
    assert response.status_code == 502
    listing = client.get('/api/workouts').json()['items'][0]
    assert listing['id'] == workout['id'] and 'pending_progression' not in listing
    assert len(client.get('/api/plans').json()) == 1
