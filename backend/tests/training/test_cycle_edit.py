from copy import deepcopy

from backend.tests.support import client, module


def target(exercise, sets=3):
    return {'exercise_id': exercise, 'weight_kg': None, 'sets': sets, 'reps': 8, 'rest_seconds': 90}


def saved_plan():
    response = client.post('/api/plans', json={'name': '测试周期', 'days': [{
        'name': '周一', 'exercises': [target('bench'), target('barbell_row', 2)],
        'execution_groups': [['barbell_row', 'bench']],
    }]})
    assert response.status_code == 200, response.text
    return response.json()


def test_edit_one_future_week_preserves_current_groups_and_can_undo():
    plan = saved_plan()
    schedule = deepcopy(plan['cycle_schedule'])
    schedule[1]['days'] = [{'name': '周三', 'exercises': [target('squat')]}]
    edit = {'name': plan['name'], 'base_plan_id': plan['id'], 'edited_cycle_week': 2,
            'days': plan['days'], 'cycle_schedule': schedule}
    multi = deepcopy(edit)
    multi['cycle_schedule'][2]['purpose'] = '越权修改另一周'
    assert client.post('/api/plans', json=multi).status_code == 422
    response = client.post('/api/plans', json=edit)
    assert response.status_code == 200, response.text
    updated = response.json()
    assert updated['cycle_schedule'][1]['days'][0]['name'] == '周三'
    assert updated['cycle_schedule'][2:] == plan['cycle_schedule'][2:]
    assert updated['days'] == plan['days']
    assert module.periodization.advance(updated)['days'][0]['exercises'][0]['exercise_id'] == 'squat'
    assert client.post('/api/plans', json=edit).status_code == 409
    undo = client.post('/api/plans/changes/' + updated['latest_change']['id'] + '/undo')
    assert undo.status_code == 200, undo.text
    active = client.get('/api/plans').json()[0]
    assert active['cycle_schedule'] == plan['cycle_schedule']


def test_deload_cannot_be_increased_and_group_order_is_frozen():
    plan = saved_plan()
    schedule = deepcopy(plan['cycle_schedule'])
    schedule[1]['phase'] = 'deload'
    schedule[1]['days'][0]['exercises'][0]['sets'] = 1
    response = client.post('/api/plans', json={'name': plan['name'], 'base_plan_id': plan['id'],
        'days': plan['days'], 'cycle_schedule': schedule})
    assert response.status_code == 200, response.text
    plan = response.json()
    schedule = deepcopy(plan['cycle_schedule'])
    schedule[1]['days'][0]['exercises'][0]['sets'] = 2
    assert client.post('/api/plans', json={'name': plan['name'], 'base_plan_id': plan['id'],
        'days': plan['days'], 'cycle_schedule': schedule, 'edited_cycle_week': 2}).status_code == 422
    request = {'plan_id': plan['id'], 'plan_day': '周一', 'request_id': 'template-unequal-sets'}
    frozen = client.post('/api/workouts/start', json=request)
    assert frozen.status_code == 200
    day = frozen.json()['plan_snapshot']['days'][0]
    assert day['execution_groups'] == [['barbell_row', 'bench']]
    assert [e['sets'] for e in day['exercises']] == [3, 2]
    assert client.post('/api/workouts/start', json=request).json() == frozen.json()
    assert client.post('/api/plans', json={'name': '无效交替', 'days': [{
        'name': '周一', 'exercises': [target('bench')], 'execution_groups': [['bench', 'squat']],
    }]}).status_code == 422


def test_candidate_catalog_filters_and_depth():
    candidates = module.plan_candidates
    custom = {'id': 'example_row', 'name': '示例划船', 'equipment': '哑铃', 'type': 'weighted',
              'category': '背部', 'difficulty': 'beginner', 'source_kind': 'user', 'weight_basis': '单只哑铃'}
    entries = module.exercise_entries() + [custom]
    facts = {'experience': 'intermediate', 'equipment': '只有哑铃、平凳', 'movement_constraints': '避免哑铃飞鸟。'}
    available = {e['id']: e for e in candidates.candidates(entries, facts, {'dumbbell_curl'})}
    assert 'example_row' in available and 'wg_bulgarian_split_squat' in available
    assert 'ed_0308' not in available and 'dumbbell_curl' not in available and 'bench' not in available
    contract = module.training_program.contract({'days': 3}, available, catalog=available)
    assert 'example_row' in contract['focus_exercise_ids']['pull']
