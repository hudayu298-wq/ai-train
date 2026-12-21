from datetime import timedelta

from backend.tests.support import client, module, workout_payload, isolate_records
from backend.modules.training.performance import cycles, compare, observation
from backend.modules.training.goals import progress_all


def store(key, ago=0, weight=40, reps=6, n=1, pain=False, equipment='A'):
    day = module.nutrition_today()-timedelta(days=ago)
    sets = [{'weight_kg': weight, 'reps': reps, 'rpe': 7, 'pain': pain} for _ in range(n)]
    sets.append({'weight_kg': 100, 'reps': 10, 'rpe': 8, 'assisted': True})
    response = client.post('/api/workouts', json=workout_payload(key, day=day.isoformat(),
        exercises=[{'exercise_id':'bench', 'equipment_id': equipment, 'sets':sets}]))
    assert response.status_code == 200, response.text
    return response.json()


def trends():
    return client.get('/api/training-trends').json()


def test_flat_and_growth_ignore_assistance_and_other_equipment():
    for age in [15, 8, 0]:
        store('flat-session-'+str(age), ago=age)
    store('other-device', ago=6, equipment='B', weight=100)
    result = trends()['exercises'][0]['performance']
    assert result['state'] == 'steady'
    assert len(result['matches']) == 3 and result['reps'] == 6
    store('progressed', weight=45)
    result = trends()['exercises'][0]['performance']
    assert result['state'] == 'up' and result['delta_kg'] == 5
    store('pain-session', pain=True)
    assert trends()['exercises'][0]['performance']['state'] == 'discomfort'


def test_compare_cycles_matches_reps_and_ignores_unlinked():
    today = module.nutrition_today()
    def point(days, key, weight, reps):
        return observation((today-timedelta(days=days)).isoformat(), {'sets':[
            {'weight_kg': weight, 'reps': reps, 'rpe': 7}]}, cycle=key)
    rows = [point(0,'new',50,5),point(1,None,70,4),point(20,'old',60,3),point(22,'old',45,5)]
    summary = cycles(rows)
    assert len(summary) == 2 and summary[0]['delta_kg'] == 5
    assert summary[1]['top_weight'] == 60 and summary[1]['sets'] == 2
    assert compare(rows[:3], today)['state'] == 'insufficient'


def test_goals_are_derived_from_single_session_and_revision_checked():
    store('old-before-goal', ago=1, n=3)
    store('first-match')
    store('second-match')
    group = trends()['exercises'][0]
    body = {'series_id':group['series_id'], 'weight_kg':40, 'sets':2, 'reps':6, 'days':28}
    path = '/api/training-trends/goals'
    response = client.put(path, json=body)
    assert response.status_code == 200, response.text
    goal = response.json()
    assert goal['best_sets'] == 1 and goal['status'] == 'active'
    assert client.put(path, json=body).status_code == 409
    store('ignore-pain', n=2, pain=True)
    store('ignore-equipment', n=2, equipment='B')
    assert trends()['goals'][0]['best_sets'] == 1
    hit = store('actual-match', n=2)
    assert trends()['goals'][0]['status'] == 'met'
    assert client.delete('/api/workouts/'+hit['id']).status_code == 200
    assert trends()['goals'][0]['status'] == 'active'
    assert progress_all([goal], [], module.nutrition_today()+timedelta(days=28))[0]['status']=='expired'
    edit = client.put(path, json={**body, 'sets':3, 'revision':goal['revision']}).json()
    key = {'series_id':group['series_id'], 'revision':goal['revision']}
    assert client.post(path+'/remove', json=key).status_code == 409
    assert client.post(path+'/remove', json={**key,'revision':edit['revision']}).status_code == 200
    assert trends()['goals'] == []


def test_goals_owner_scope_and_validation():
    store('account-one')
    body = {'series_id':trends()['exercises'][0]['series_id'], 'weight_kg':40, 'sets':2,'reps':6,'days':28}
    path = '/api/training-trends/goals'
    assert client.put(path,json={**body,'sets':0}).status_code==422
    assert client.put(path,json=body).status_code==200
    with module.connection() as db:
        other = module.auth.new_user(db.conn,name='other')
        token = module.auth.create_session(db.conn,other,'test')['access_token']
    headers = {'Authorization':'Bearer '+token}
    assert client.get('/api/training-trends',headers=headers).json()['goals']==[]
    assert client.put(path,json=body,headers=headers).status_code==404


def test_safety_and_recency_take_priority_over_higher_weight():
    today = module.nutrition_today()
    def record(age, kg, readiness='normal', rpe=7):
        return observation((today - timedelta(days=age)).isoformat(), {'sets': [
            {'weight_kg': kg, 'reps': 5, 'rpe': rpe},
            {'weight_kg': 120, 'reps': 1, 'rpe': 9, 'set_type': 'warmup'},
        ]}, readiness)
    prior = record(35, 40)
    assert compare([record(28, 45), prior], today)['state'] == 'old'
    assert compare([record(0, 45, 'poor'), prior], today)['state'] == 'recovery'
    assert compare([record(0, 45, rpe=9), prior], today)['state'] == 'recovery'
    current = record(0, 35)
    result = compare([current, record(0, 60), prior], today)
    assert result['state'] == 'down' and result['delta_kg'] == -5
    assert len(result['matches']) == 2
    assert 'delta_kg' not in cycles([{**current, 'cycle':'one'},
                                     {**prior, 'cycle':'two', 'sets':[]}])[0]
