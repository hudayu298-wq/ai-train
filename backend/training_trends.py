"""Descriptive weekly/cycle/muscle summaries; no inferred strength or diagnosis."""
from datetime import date, timedelta
from fastapi import APIRouter, Query
try:
    from .modules.training import performance, goals, reports
    from .modules.training.load import weekly_load
    from . import workouts, library
except ImportError:
    from modules.training import performance, goals, reports
    from modules.training.load import weekly_load
    import workouts, library

def exercise_series(items, start, end):
    """One point per session and load convention. Never infer a maximum."""
    groups = {}
    for workout in items:
        if not start <= date.fromisoformat(workout['day']) <= end:
            continue
        for exercise in workout['exercises']:
            eid = exercise['exercise_id']
            key = performance.setup(exercise)
            series = groups.setdefault(key, {
                'exercise_id': eid, 'name': exercise.get('name') or eid, 'equipment_id': key[1],
                'load_basis': key[2], 'weight_basis': key[3], 'points': [], '_observations': [],
                'series_id': performance.series_id(exercise),
            })
            cycle = (workout.get('plan_snapshot') or {}).get('cycle_id') or workout.get('plan_id')
            sample = performance.observation(workout['day'], exercise, workout.get('readiness'), cycle)
            sample['pain'] = performance.needs_review(workout, exercise)
            series['_observations'].append(sample)
            sets = exercise['sets']
            working = [s for s in sets if s.get('set_type', 'working') == 'working']
            actual = [s for s in working if not s.get('assisted')]
            best = max(actual, key=lambda s: (s['weight_kg'], s['reps']), default=None)
            series['points'].append({
                'day': workout['day'], 'sets': len(actual), 'reps': sum(s['reps'] for s in actual),
                'warmups': len(sets) - len(working), 'assisted': len(working) - len(actual),
                'volume': round(sum(s['weight_kg'] * s['reps'] for s in actual), 2),
                'top_weight': best['weight_kg'] if best else None,
                'top_reps': best['reps'] if best else None,
                'max_rpe': max((s['rpe'] for s in actual), default=None),
                'discomfort': sample['pain'],
            })
    for group in groups.values():
        observed = sorted(group.pop('_observations'), key=lambda r: r['day'], reverse=True)
        group['performance'] = performance.compare(observed, end)
        group['cycles'] = performance.cycles(observed)
        points = group['points']
        points.sort(key=lambda p: p['day'], reverse=True)
        group['sessions'] = len(points)
        group['discomfort_sessions'] = sum(p['discomfort'] for p in points)
        valid = [p for p in points if p['sets']]
        if len(valid) >= 2 and points[0]['sets']:
            latest = valid[0]
            prior = next((p for p in valid if p['day'] < latest['day']), None)
            if prior:
                group['comparison'] = {
                    'from': prior['day'], 'through': latest['day'],
                    **{k: round(latest[k] - prior[k], 2) for k in ('volume', 'reps', 'sets', 'max_rpe')},
                }
        group['points'] = points[:12]
    return sorted(groups.values(), key=lambda g: g['points'][0]['day'], reverse=True)


def calculate(items, catalog, days):
    end=workouts.today(); start=end-timedelta(days=days-1)
    weeks={}; cycles={}; muscles={}
    for workout in items:
        day=date.fromisoformat(workout['day'])
        if not start<=day<=end:continue
        week=(day-timedelta(days=day.weekday())).isoformat()
        cycle=(workout.get('plan_snapshot') or {}).get('cycle_id') or workout.get('plan_id') or 'unlinked'
        for group,key in ((weeks,week),(cycles,cycle)):
            bucket=group.setdefault(key,{'key':key,'sessions':0,'working_sets':0})
            bucket['sessions']+=1
        for exercise in workout['exercises']:
            count=sum(s.get('set_type','working')=='working' for s in exercise['sets'])
            weeks[week]['working_sets']+=count;cycles[cycle]['working_sets']+=count
            for muscle in set(catalog.get(exercise['exercise_id'],{}).get('primary_muscles') or ['未标注肌群']):
                muscles[muscle]=muscles.get(muscle,0)+count
    # Include empty weeks so missing records cannot look like continuous activity.
    cursor=start-timedelta(days=start.weekday())
    while cursor<=end:
        weeks.setdefault(cursor.isoformat(),{'key':cursor.isoformat(),'sessions':0,'working_sets':0})
        cursor+=timedelta(days=7)
    return {'load': weekly_load(items, end), 'exercises': exercise_series(items, start, end), 'from':start.isoformat(),'through':end.isoformat(),
        'weeks':[weeks[k] for k in sorted(weeks)],'cycles':list(cycles.values()),
        'muscles':[{'name':k,'working_sets':v} for k,v in sorted(muscles.items())],
        'note':'按确认记录统计；0表示没有记录，不证明未训练。肌群由动作标签归属，同一组可属于多个肌群，不能相加当总组数；标签不代表肌肉激活或专业审核。'}

def router(connection):
    api=APIRouter(prefix='/api/training-trends')
    reports.attach(api, connection, workouts)
    goals.attach(api, connection, workouts)
    @api.get('')
    def get(days:int=Query(default=84,ge=7,le=365)):
        with connection() as db:
            items = workouts.history(db)
            targets = goals.progress_all(db.records('training_goal'), items, workouts.today())
        return {'goals': targets, **calculate(items,{e['id']:e for e in library.all_entries(connection,'exercises')},days)}
    return api
