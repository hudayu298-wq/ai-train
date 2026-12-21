from datetime import timedelta
from copy import deepcopy

from backend.tests.support import client, module, isolate_records, _plan_workout, workout_payload
from backend.modules.training.schedule import build

PATH = '/api/training/calendar'


def plan():
    first = module.workouts.today().isoweekday()
    exercise = {'exercise_id': 'bench', 'weight_kg': None, 'sets': 2, 'reps': 5, 'rest_seconds': 90}
    response = client.post('/api/plans', json={'name': '日历测试', 'days': [
        {'name': '第一练', 'weekday': first, 'exercises': [exercise]},
        {'name': '第二练', 'exercises': [exercise]}]})
    assert response.status_code == 200, response.text
    return response.json()


def calendar():
    response = client.get(PATH)
    assert response.status_code == 200, response.text
    return response.json()


def test_schedule_confirmation_conflict_reset_and_owner():
    assert calendar() == {}
    plan()
    view = calendar()
    assert [r['status'] for r in view['days']] == ['today', 'unscheduled']
    target = view['days'][1]['suggestion']
    body = {'name': '第二练', 'revision': view['revision'], 'day': target}
    assert client.put(PATH, json={**body, 'day': view['today']}).status_code == 409
    assert client.put(PATH, json={**body, 'day': '1999-01-01'}).status_code == 422
    assert client.put(PATH, json={**body, 'day': 0}).status_code == 422
    assert client.put(PATH, json=body).status_code == 200
    assert calendar()['days'][1]['day'] == target
    assert client.put(PATH, json=body).status_code == 409
    assert len(client.get('/api/plans').json()) == 1
    with module.connection() as db:
        other = module.auth.new_user(db.conn, name='other')
        token = module.auth.create_session(db.conn, other, 'test')['access_token']
    headers = {'Authorization':'Bearer '+token}
    assert client.get(PATH, headers=headers).json() == {}
    reset = {**body, 'revision': calendar()['revision'], 'day': None}
    assert client.put(PATH, headers=headers, json=reset).status_code == 409
    assert client.put(PATH, json=reset).json()['days'][1]['day'] is None


def test_confirmed_days_count_once_and_deletion_recomputes():
    active = plan()
    _plan_workout(active, 'calendar-first', complete=False)
    view = calendar()
    assert view['recorded'] == 1 and view['done'] == 0
    assert client.put(PATH, json={'name': '第一练', 'revision': view['revision'], 'day': None}).status_code == 409
    done = _plan_workout(active, 'calendar-again')
    assert calendar()['done'] == calendar()['recorded'] == 1
    assert client.delete('/api/workouts/'+done['id']).status_code == 200
    assert calendar()['done'] == 0


def test_unlinked_training_is_not_completion_and_pain_blocks_suggestion():
    plan()
    before = calendar()
    assert client.post('/api/workouts', json=workout_payload('calendar-pain')).status_code == 200
    view = calendar()
    assert view['review'] and view['done'] == view['recorded'] == 0
    assert all('suggestion' not in d for d in view['days'])
    assert client.put(PATH, json={'name': '第二练', 'revision': before['revision'], 'day': None}).status_code == 409


def test_elapsed_day_is_unverified_and_repeat_ignores_previous_attempt():
    active = plan()
    workout = _plan_workout(active, 'calendar-old')
    again = deepcopy(active)
    again['week_attempt'] = 2
    tomorrow = module.workouts.today() + timedelta(days=1)
    view = build(again, [workout], {}, tomorrow, {})
    assert view['days'][0]['status'] == 'unverified'
    assert view['days'][0]['suggestion'] != view['days'][1]['suggestion']
    assert view['done'] == view['recorded'] == 0


def test_expiring_plan_never_suggests_a_date_after_expiry():
    active = plan()
    today = module.workouts.today()
    active['effective_until'] = today.isoformat()
    active['days'][0]['weekday'] = (today + timedelta(days=1)).isoweekday()
    result = build(active, [], {}, today, {})
    assert result['days'][0]['original'] is None
    assert result['days'][0]['suggestion'] == result['latest'] == today.isoformat()
    assert 'suggestion' not in result['days'][1]
    active['cycle_complete'] = True
    closed = build(active, [], {}, today, {})
    assert not any(d['editable'] or d.get('suggestion') for d in closed['days'])


def test_move_cannot_stack_with_an_unrelated_session():
    active = plan()
    unrelated = workout_payload('calendar-conflict')
    for s in unrelated['exercises'][0]['sets']:
        s.update(pain=False, rpe=7)
    assert client.post('/api/workouts', json=unrelated).status_code == 200
    current = calendar()
    body = {'revision': current['revision'], 'name': active['days'][0]['name'], 'day': current['today']}
    assert client.put(PATH, json=body).status_code == 409
    assert client.put(PATH, json={**body, 'day': (module.workouts.today()+timedelta(days=29)).isoformat()}).status_code == 422
