from datetime import date, timedelta

from backend.modules.training.goals import progress_all
from backend.modules.training.performance import series_id
from backend.modules.training.reports import report, guidance
from backend.tests.support import client, module, isolate_records, workout_payload


def row(day):
    return {'day': day, 'exercises': [{'exercise_id': 'bench', 'sets': [
        {'weight_kg': 40, 'reps': 6, 'rpe': 7, 'pain': False},
        {'weight_kg': 60, 'reps': 3, 'rpe': 9, 'assisted': True},
        {'weight_kg': 20, 'reps': 10, 'rpe': 5, 'set_type': 'warmup'},
    ]}]}


def test_month_uses_shared_days_and_keeps_full_totals():
    records = [row(d) for d in ('2024-02-29','2024-03-29','2024-03-29','2024-03-31','2024-04-01')]
    result = report(records, date(2024,3,31), 'month', 0)
    assert result['archive']['sessions'] == 4
    assert result['stats']['sets'] == 3 and result['stats']['days'] == 2
    assert result['stats']['assisted'] == result['stats']['high_effort'] == 3
    assert result['days'][1]['sessions'] == 2
    comparison = result['comparison']
    assert comparison['current']['through'] == '2024-03-29'
    assert comparison['previous']['through'] == '2024-02-29'
    assert comparison['delta'] == {'days': 0, 'sets': 1, 'reps': 6}
    assert report(records, date(2024,4,1), 'month', 1)['through'] == '2024-03-31'


def test_week_crosses_year_and_empty_baseline_is_unknown():
    data = report([row('2024-12-29'),row('2025-01-01')], date(2025,1,1), 'week', 0)
    assert data['from'] == '2024-12-30'
    assert data['comparison']['previous']['through'] == '2024-12-25'
    assert data['comparison']['delta'] is None
    assert '恢复' in data['advice']
    assert '计划组' in guidance({**data['stats'], 'high_effort': 0, 'planned': 3})


def test_reminders_recalculate_and_do_not_push_through_pain():
    today = date(2025, 1, 10)
    rows = [row((today - timedelta(days=n)).isoformat()) for n in range(3)]
    goal = {'series_id': series_id(rows[0]['exercises'][0]), 'start': '2025-01-01',
            'end': '2025-01-20', 'sets': 2, 'weight_kg': 50, 'reps': 6}
    def message(records):
        return progress_all([goal], records, today)[0]['reminder']
    assert '同步' in message([])
    assert '难度' in message(rows)
    assert message(rows[:2]) is None
    goal['end'] = today.isoformat()
    assert '今天到期' in message(rows)
    rows[0]['exercises'][0]['discomfort_area'] = '肩'
    assert '不适' in message(rows)


def test_report_is_owner_scoped_and_rebuilt_after_delete():
    path = '/api/training-trends/report'
    assert client.get(path+'?back=-1').status_code == 422
    assert client.get(path+'?period=year').status_code == 422
    data = row(module.workouts.today().isoformat())
    data['exercises'][0]['discomfort_area'] = '肩'
    result = client.post('/api/workouts', json=workout_payload('training-week-report', **data))
    assert result.status_code == 200, result.text
    summary = result.json()['summary']
    assert summary['has_pain'] and '不适' in summary['session_review']['advice']
    assert summary['session_review']['sets'] == 1
    report_data = client.get(path).json()
    assert report_data['stats']['pain'] == 1 and '肩' not in str(report_data)
    with module.connection() as db:
        other = module.auth.new_user(db.conn,name='other')
        token = module.auth.create_session(db.conn,other,'test')['access_token']
    assert client.get(path, headers={'Authorization':'Bearer '+token}).json()['archive']['days'] == 0
    assert client.delete('/api/workouts/'+result.json()['id']).status_code == 200
    assert client.get(path).json()['days'] == []


def test_session_stop_reason_has_priority_over_normal_sets():
    day = module.workouts.today().isoformat()
    data = row(day)
    data['exercises'][0].update(name='卧推', sets=data['exercises'][0]['sets'][:1])
    summary = module.workouts.summarize({**data, 'completion_reason': 'discomfort'}, [])
    assert summary['has_pain'] and '不适' in summary['session_review']['advice']
    limited = module.workouts.summarize({**data, 'completion_reason': 'time'}, [])
    assert '时间' in limited['session_review']['advice']


def test_period_comparison_uses_only_same_setup_reps_and_past_dates():
    old, latest, future = [row(d) for d in ('2026-01-05', '2026-01-12', '2026-01-13')]
    old['exercises'][0]['sets'][0].update(weight_kg=35, pain=True)
    records = [old, future, latest]
    def compare():
        return report(records, date(2026, 1, 12), 'week', 0)['movements']
    match, = compare()
    assert match['pain'] and match['delta_kg'] == 5 and match['reps'] == 6
    assert match['day'] == latest['day']
    old['exercises'][0]['equipment_id'] = 'different'
    assert compare() == []
    old['exercises'][0]['equipment_id'] = ''
    old['exercises'][0]['sets'][0]['reps'] = 5
    assert compare() == []
