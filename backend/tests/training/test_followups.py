from datetime import date, timedelta

from backend.modules.training.followups import build
from backend.tests.support import client, module, isolate_records, _progress_plan, _plan_workout, complete_strength_profile

PATH = '/api/training/guidance'
TODAY = date(2027, 3, 1)
EMPTY = {'closed': False, 'days': []}


def row(age, **kw):
    return {'day': (TODAY - timedelta(days=age)).isoformat(), 'exercises': [
        {'sets': [{'reps': 5, 'rpe': 7}, {'reps': 5, 'rpe': 7, 'assisted': True}]}], **kw}


def test_previous_week_month_and_recovery():
    cards = build(EMPTY, [row(1), row(1, completion_reason='fatigue'), row(9), row(-1)], [], TODAY, 'continue')
    assert [c['topic'] for c in cards] == ['after', 'month', 'week']
    assert '次日' in cards[0]['title'] and '恢复不足' in cards[0]['detail']
    assert '2 天、3 个独立工作组' in cards[1]['detail']
    assert '1 天、2 个独立工作组' in cards[2]['detail']
    assert not build(EMPTY, [row(5)], [], TODAY + timedelta(days=3), 'continue')


def test_gap_requires_four_distinct_days_and_ignores_legacy():
    rows = [row(i) for i in [7, 9, 11, 11]]
    assert 'gap' not in [c['topic'] for c in build(EMPTY, rows, [], TODAY, 'continue')]
    cards = build(EMPTY, rows + [row(13), row(0, source='legacy')], [], TODAY, 'continue')
    assert cards[0]['topic'] == 'gap' and '间隔 2 天' in cards[0]['detail']
    assert not build(EMPTY, rows, [], TODAY, 'pause')


def test_schedule_moves_invalidate_prompt_and_respect_pause():
    today = module.workouts.today()
    plan = client.post('/api/plans', json={'name': '日历', 'days': [
        {'name': '训练一', 'weekday': today.isoweekday(), 'exercises': [
            {'exercise_id': 'bench', 'weight_kg': None, 'sets': 2, 'reps': 5, 'rest_seconds': 90}]}]}).json()
    view = client.get(PATH).json()
    assert view['kind'] == 'followup' and view['followups'][0]['topic'] == 'today'
    cal = '/api/training/calendar'
    moved = client.put(cal, json={'revision': client.get(cal).json()['revision'], 'name': '训练一',
                                  'day': (today + timedelta(days=2)).isoformat()})
    assert moved.status_code == 200
    assert not client.get(PATH).json()['followups']
    assert client.post(PATH + '/snooze', json={'revision': view['revision']}).status_code == 409
    _plan_workout(plan, 'followup-after-pain', pain=True)
    current = client.get(PATH).json()
    assert current['kind'] == 'pause'
    assert [c['topic'] for c in current['followups']] == ['after']


def test_followup_tracks_confirmed_goal_only():
    complete_strength_profile()
    plan = _progress_plan()
    _plan_workout(plan, 'followup-day-goal', complete=False)
    key = client.get('/api/training-trends').json()['exercises'][0]['series_id']
    goal = client.put('/api/training-trends/goals', json={
        'series_id': key, 'weight_kg': 75, 'reps': 5, 'sets': 4, 'days': 90}).json()
    cards = client.get(PATH).json()['followups']
    assert any(c['topic'] == 'met' and '4/4' in c['detail'] for c in cards)
    assert client.post('/api/training-trends/goals/remove', json={
        'series_id': key, 'revision': goal['revision']}).status_code == 200
    assert not any(c['destination'] == 'trends' for c in client.get(PATH).json()['followups'])


def test_goal_checkpoint_and_expiry_window():
    target = {'name': '卧推', 'start': (TODAY - timedelta(days=28)).isoformat(),
              'end': (TODAY + timedelta(days=60)).isoformat(), 'status': 'active',
              'weight_kg': 80, 'sets': 4, 'reps': 6, 'best_sets': 2, 'attempts': 5,
              'series_id': 'test', 'reminder': None}
    card = build(EMPTY, [], [target], TODAY, 'continue')[0]
    assert card['topic'] == 'checkpoint' and '第 4 周' in card['title']
    assert '剩余 60 天' in card['detail'] and '2/4' in card['detail']
    assert build(EMPTY, [], [target], TODAY + timedelta(days=1), 'continue')[0]['topic'] == 'goal'
    target.update(status='expired', reminder='期限已结束。')
    assert build(EMPTY, [], [target], TODAY + timedelta(days=61), 'continue')[0]['topic'] == 'expired'
    assert not build(EMPTY, [], [target], TODAY + timedelta(days=68), 'continue')
