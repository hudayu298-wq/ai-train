from datetime import timedelta

import pytest

from backend.tests.support import client, module, isolate_records, complete_strength_profile, _progress_plan, _plan_workout

PATH = '/api/training/guidance'
ACTION = '/api/plans/cycle/actions'


@pytest.fixture
def active():
    complete_strength_profile()
    return _progress_plan()


def read(include=False):
    response = client.get(PATH, params={'include_checkin': include})
    assert response.status_code == 200, response.text
    return response.json()


def confirm(view, **extra):
    return client.post(ACTION, json={'base_plan_id': view['plan_id'], 'request_id': 'guidance-test-confirm',
                                    'action': view['action'], 'guidance_revision': view['revision'], **extra})


def test_owner_scope_snooze_and_new_evidence(active):
    view = read()
    assert view['kind'] == 'continue' and not view['muted']
    with module.connection() as db:
        other = module.auth.new_user(db.conn, name='other')
        token = module.auth.create_session(db.conn, other, 'test')['access_token']
    headers = {'Authorization':'Bearer '+token}
    assert client.get(PATH, headers=headers).json() == {}
    body = {'revision':view['revision']}
    assert client.post(PATH+'/snooze', headers=headers, json=body).status_code == 409
    assert client.post(PATH+'/snooze', json=body).status_code == 200
    assert read()['muted']
    _plan_workout(active, 'guidance-new', pain=True)
    current = read()
    assert current['kind'] == 'pause' and not current['muted'] and not current['action']
    assert client.post(PATH+'/snooze', json={'revision': current['revision']}).status_code == 409
    assert len(client.get('/api/plans').json()) == 1


def test_preview_matches_deload_receipt_idempotency_and_undo(active):
    _plan_workout(active, 'guidance-rpe', rpe=9)
    view = read()
    assert view['action'] == 'deload_week'
    assert view['before'][0]['exercises'][0]['sets'] == 4
    assert view['after'][0]['exercises'][0]['sets'] == 3
    assert confirm(view, action='repeat_week').status_code == 409
    saved = confirm(view)
    assert saved.status_code == 200, saved.text
    assert confirm(view).json() == saved.json()
    plan = client.get('/api/plans').json()[0]
    assert plan['days'][0]['exercises'][0]['sets'] == 3
    assert not read()['action']
    assert client.post('/api/plans/changes/'+saved.json()['id']+'/undo').status_code == 200
    assert client.get('/api/plans').json()[0]['days'][0]['exercises'][0]['sets'] == 4


def test_advancement_stales_after_training_and_optional_checkin(active):
    _plan_workout(active, 'guidance-ready')
    view = read()
    assert view['action'] == 'advance_week' and view['next_week'] == 2
    with module.connection() as db:
        db.write('wellness_checkin', module.workouts.today().isoformat(), {'fatigue': 9,'notes':'secret'})
        db.write('health_settings','settings',{'storage_enabled':False})
    assert not read(True)['checkin_used']
    with module.connection() as db:
        db.write('health_settings','settings',{'storage_enabled':True, 'ai_enabled':False})
    assert read() == view
    cautious = read(True)
    assert cautious['checkin_used'] and not cautious['action'] and 'secret' not in str(cautious)
    assert confirm(view, include_checkin=True).status_code == 409
    _plan_workout(active, 'guidance-late', pain=True)
    assert confirm(view).status_code == 409


def test_overdue_repeat_shows_exact_targets(active):
    with module.connection() as db:
        plan = db.read('plan', active['id'])
        plan['week_started_on'] = (module.workouts.today()-timedelta(days=8)).isoformat()
        db.write('plan', active['id'], plan)
    view = read()
    assert view['action'] == 'repeat_week' and view['before'] == view['after']
    assert confirm(view).status_code == 200
    assert read()['attempt'] == 2


def test_prior_effort_does_not_trigger_another_reduction_tomorrow(active, monkeypatch):
    _plan_workout(active, 'guidance-fatigue', rpe=9)
    view = read()
    assert confirm(view).status_code == 200
    tomorrow = module.workouts.today() + timedelta(days=1)
    monkeypatch.setattr(module.workouts, 'today', lambda: tomorrow)
    assert read()['kind'] == 'check' and read()['action'] is None


def test_plateau_uses_only_same_equipment_and_never_auto_increases(active):
    from backend.tests.support import workout_payload
    for age, device in [(16,'A'), (8,'A'), (3,'B'), (0,'A')]:
        response = client.post('/api/workouts', json=workout_payload(
            'guidance-flat-'+str(age), day=(module.workouts.today()-timedelta(days=age)).isoformat(),
            exercises=[{'exercise_id':'bench', 'equipment_id':device, 'sets':[
                {'weight_kg': 40 if device == 'A' else 80, 'reps':6, 'rpe':7}]}]))
        assert response.status_code == 200
    result = read()
    assert result['kind'] == 'steady' and not result['action']
    assert '三次 6 次组' in str(result['reasons'])


def test_pending_progression_precedes_week_switch(active):
    workout = _plan_workout(active, 'guided-pending-day')
    with module.connection() as db:
        db.write('plan_change','pending-example',{'workout_id':workout['id'], 'status':'pending'})
    current = read()
    assert current['kind'] == 'pending' and not current['action']


def test_goal_review_is_independent_of_plan_completion(active):
    _plan_workout(active, 'guided-goal-day', complete=False)
    key = client.get('/api/training-trends').json()['exercises'][0]['series_id']
    response = client.put('/api/training-trends/goals', json={
        'series_id':key,'weight_kg':80,'reps':5,'sets':3,'days':2})
    assert response.status_code == 200
    view = read()
    assert view['kind'] == 'goal' and not view['action']
    assert '0/3' in str(view['reasons'])


def test_last_week_closes_only_after_confirmation(active):
    with module.connection() as db:
        plan = db.read('plan', active['id'])
        plan.update(cycle_week=plan['cycle_weeks'])
        db.write('plan', active['id'], plan)
    _plan_workout(active, 'guided-last-week')
    view = read()
    assert view['closes'] and view['kind'] == 'advance'
    assert not client.get('/api/plans').json()[0]['cycle_complete']
    assert confirm(view).status_code == 200
    assert read()['kind'] == 'complete'


def test_load_jump_prompts_review_without_adjustment(active):
    today = module.nutrition_today()
    for index, age in enumerate((8, 2, 1)):
        _plan_workout(active, f'load-jump-{index}', complete=False, day=today - timedelta(days=age))
    view = read()
    assert '从 4 组升至 8 组' in str(view['reasons'])
    assert view['kind'] == 'check' and view['action'] is None


def test_compact_guidance_no_private_details_or_duplicate_evaluation(active, monkeypatch):
    from modules.training import guidance
    url = PATH + '?compact=true&include_checkin=true'
    with module.connection() as db:
        db.write('wellness_checkin', module.workouts.today().isoformat(), {'fatigue': 9})
        db.write('health_settings', 'settings', {'storage_enabled': True})
    full = read()
    assert read(True)['checkin_used']
    calls = []
    status = guidance.periodization.status
    def counted(*args, **kwargs):
        calls.append(1)
        return status(*args, **kwargs)
    monkeypatch.setattr(guidance.periodization, 'status', counted)
    monkeypatch.setattr(guidance.personal, 'overview', lambda *a: pytest.fail('unexpected personal calculation'))
    response = client.get(url)
    assert response.headers['cache-control'] == 'no-store'
    assert response.json() == {key: full[key] for key in ('kind', 'title', 'day', 'completed', 'total', 'sets')}
    assert len(calls) == 1
    assert len(response.content) < len(client.get(PATH + '?include_checkin=true').content)
    assert client.post(PATH + '/snooze', json={'revision': full['revision']}).status_code == 200
    assert client.get(url).json() == {}
    _plan_workout(active, 'compact-pain', pain=True)
    assert client.get(url).json()['kind'] == 'pause'
