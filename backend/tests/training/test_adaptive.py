from datetime import timedelta

import pytest

from backend.tests.support import client, module, complete_strength_profile, _progress_plan, _plan_workout

PATH = '/api/training/guidance'
ACTION = '/api/plans/cycle/actions'


def read():
    response = client.get(PATH)
    assert response.status_code == 200, response.text
    return response.json()


def confirm(view, **extra):
    return client.post(ACTION, json={'base_plan_id': view['plan_id'], 'request_id': 'adaptive-week-test',
        'action': 'advance_week', 'adaptive': True, 'guidance_revision': view['revision'], **extra})


@pytest.fixture
def active():
    complete_strength_profile()
    plan = _progress_plan()
    _plan_workout(plan, 'adaptive-earlier', day=module.workouts.today() - timedelta(days=7))
    _plan_workout(plan, 'adaptive-current')
    return plan


def test_preview_commit_outcome_and_undo(active):
    view = read()
    change, = view['adaptive']['changes']
    assert change['before']['weight_kg'] == 75 and change['after']['weight_kg'] == 77.5
    assert view['after'][0]['exercises'][0]['weight_kg'] == 75
    assert view['adaptive']['after'][0]['exercises'][0]['weight_kg'] == 77.5
    assert client.get('/api/plans').json()[0]['id'] == active['id']
    assert confirm(view, guidance_revision=None).status_code == 409
    response = confirm(view)
    assert response.status_code == 200, response.text
    assert confirm(view).json() == response.json()
    assert confirm(view, adaptive=False).status_code == 409
    plan = client.get('/api/plans').json()[0]
    assert 'evidence' not in plan['latest_change']['changes'][0]
    assert plan['cycle_week'] == 2 and plan['days'] == plan['cycle_schedule'][1]['days']
    assert plan['days'][0]['exercises'][0]['weight_kg'] == 77.5
    assert read()['outcomes'][0]['days'] == 0
    w = client.post('/api/workouts', json={'request_id': 'adaptive-verify-day', 'day': module.workouts.today().isoformat(),
        'plan_id': plan['id'], 'plan_day': plan['days'][0]['name'], 'completed_plan_day': True,
        'exercises': [{'exercise_id': 'bench', 'sets': [{'weight_kg': 77.5, 'reps': 5, 'rpe': 7}] * 4}]})
    assert w.status_code == 200 and read()['outcomes'][0]['met'] == 1
    assert client.delete('/api/workouts/' + w.json()['id']).status_code == 200
    # Source deletion invalidates the derived comparison and scrubs its evidence.
    assert read()['outcomes'] == []
    with module.connection() as db:
        event = db.read('plan_change', response.json()['id'])
        assert event['privacy_invalidated'] and 'evidence' not in event['changes'][0]
    assert client.post('/api/plans/changes/' + response.json()['id'] + '/undo').status_code == 200
    assert read()['outcomes'] == [] and read()['week'] == 1


def test_no_silent_opt_in(active):
    view = read()
    assert 'adaptive' in view
    assert confirm(view, adaptive=False).status_code == 200
    assert client.get('/api/plans').json()[0]['days'][0]['exercises'][0]['weight_kg'] == 75


def test_preferences_revoke_and_require_new_preview(active):
    view = read()
    settings = '/api/training-settings'
    assert client.put(settings, json={'mode': 'reps'}).status_code == 200
    assert confirm(view).status_code == 409
    assert read()['adaptive']['changes'][0]['after']['reps'] == 6
    for config in ({'enabled': False}, {'min_sessions': 3}, {'rpe_ceiling': 6},
                   {'mode': 'weight', 'max_weight_increase_fraction': .01}):
        assert client.put(settings, json=config).status_code == 200
        assert 'adaptive' not in read()


def test_plateau_prefers_same_weight_and_pain_blocks_confirmation(active):
    _plan_workout(active, 'adaptive-flat-day', day=module.workouts.today() - timedelta(days=14))
    view = read()
    change = view['adaptive']['changes'][0]
    assert change['evidence']['flat'] and change['after'] == {'weight_kg': 75, 'sets': 4, 'reps': 6}
    _plan_workout(active, 'adaptive-discomfort', pain=True)
    assert confirm(view).status_code == 409 and read()['kind'] == 'pause'


@pytest.mark.parametrize('reason', ['edited', 'deload', 'program', 'stale_rm', 'equipment', 'reduced'])
def test_exclusions(active, reason):
    with module.connection() as db:
        plan = db.read('plan', active['id'])
        if reason == 'edited':
            plan['user_edited_weeks'] = [2]
        elif reason == 'deload':
            plan['cycle_schedule'][1]['phase'] = 'deload'
        elif reason == 'program':
            plan['training_program_version'] = 'custom'
        elif reason == 'stale_rm':
            rm = db.records('rm')[0]
            rm['measured_on'] = (module.workouts.today() - timedelta(days=91)).isoformat()
            db.write('rm', rm['id'], rm)
        else:
            row = db.records('workout')[-1]
            if reason == 'equipment':
                row['exercises'][0]['equipment_id'] = 'different'
            else:
                row['session_reduced'] = True
            db.write('workout', row['id'], row)
        db.write('plan', active['id'], plan)
    assert 'adaptive' not in read()


def test_generated_straight_sets_and_changed_rm(active):
    with module.connection() as db:
        plan = db.read('plan', active['id'])
        plan.update(training_program_version=module.training_program.VERSION, split_type='full_body')
        for days in [plan['days'], *(w['days'] for w in plan['cycle_schedule'])]:
            days[0].update(focus='full_body', training_method='straight_sets',
                           primary_exercise_id='bench', session_goal='按目标余力完成主项')
        db.write('plan', active['id'], plan)
    view = read()
    assert view['adaptive']['changes'][0]['after']['weight_kg'] == 77.5
    assert client.post('/api/rm', json={'exercise_id': 'bench', 'weight_kg': 105,
        'reps': 1, 'measured_on': module.workouts.today().isoformat(), 'confirmed_maximum': True}).status_code == 200
    assert confirm(view).status_code == 409
    assert confirm(read()).status_code == 200


def test_fatigue_stop_suggests_deload_and_never_advances(active):
    response = client.post('/api/workouts', json={'request_id': 'adaptive-fatigue-stop',
        'day': module.workouts.today().isoformat(), 'completion_reason': 'fatigue',
        'exercises': [{'exercise_id': 'bench', 'sets': [{'weight_kg': 60, 'reps': 5, 'rpe': 7}]}]})
    assert response.status_code == 200
    view = read()
    assert view['action'] == 'deload_week' and 'adaptive' not in view
    assert view['after'][0]['exercises'][0]['sets'] == 3
    assert confirm(view, action='deload_week').status_code == 409


def test_outcomes_are_scoped_by_date_plan_setup_and_risk():
    from backend.modules.training.adaptive import outcomes
    change = {'exercise_id': 'bench', 'day': 'A', 'name': '卧推',
              'after': {'sets': 1, 'reps': 6, 'weight_kg': 40},
              'evidence': {'equipment_id': 'rack', 'weight_basis': '总重'}}
    event = {'status': 'applied', 'to_plan_id': 'p', 'adaptive_version': 'adaptive-week-1',
             'started_on': '2026-01-03', 'changes': [change]}
    def visit(day, *, rpe=7, pain=False, device='rack', **extra):
        return {'day': f'2026-01-{day:02}', 'plan_id': 'p', 'plan_day': 'A', **extra,
                'exercises': [{'exercise_id': 'bench', 'weight_basis': '总重', 'equipment_id': device,
                               'sets': [{'weight_kg': 40, 'reps': 6, 'rpe': rpe, 'pain': pain}]}]}
    history = [visit(1), visit(4), visit(4), visit(5, rpe=9), visit(6, device='other'),
               visit(7, plan_id='other'), visit(8, session_reduced=True), visit(9), visit(9, pain=True)]
    row, = outcomes([event], history)
    assert (row['days'], row['met'], row['fatigue'], row['pain']) == (3, 1, 1, 1)
    assert not outcomes([{**event, 'undone_by': 'p2'}], history)


def test_fixed_method_retains_primary_rep_count(active):
    with module.connection() as db:
        plan = db.read('plan', active['id'])
        for days in [plan['days'], *(w['days'] for w in plan['cycle_schedule'])]:
            days[0].update(training_method='five_by_five', primary_exercise_id='bench')
        db.write('plan', active['id'], plan)
    assert client.put('/api/training-settings', json={'mode': 'reps'}).status_code == 200
    assert 'adaptive' not in read()


def test_volume_jump_retains_original_schedule(active):
    assert read().get('adaptive')
    _plan_workout(active, 'adaptive-extra-sets', day=module.workouts.today() - timedelta(days=2))
    result = read()
    assert result['action'] == 'advance_week' and 'adaptive' not in result
    assert '从 4 组升至 8 组' in str(result['reasons'])


def test_duplicate_dates_do_not_earn_an_increase():
    complete_strength_profile()
    plan = _progress_plan()
    for key in ('adaptive-am', 'adaptive-pm'):
        _plan_workout(plan, key)
    assert 'adaptive' not in read()
