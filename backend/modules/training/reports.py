"""Read-only reviews of confirmed training. Calendar boundaries use the caller's business day."""
from datetime import date, timedelta
from typing import Literal

from fastapi import Query

from .performance import best, discomfort, independent, setup


def boundary(today, period, back):
    if period == 'week':
        return today - timedelta(days=today.weekday() + 7 * back)
    year, month = divmod(today.year * 12 + today.month - 1 - back, 12)
    return date(year, month + 1, 1)


def session(row, target):
    exercises = row['exercises']
    sets = [s for e in exercises for s in independent(e)]
    working = [s for e in exercises for s in e['sets'] if s.get('set_type', 'working') == 'working']
    return {
        'day': row['day'], 'sets': len(sets), 'reps': sum(s['reps'] for s in sets),
        'assisted': len(working) - len(sets),
        'high_effort': sum(s['rpe'] >= 9 for s in working),
        'pain': any(discomfort(e) for e in exercises) or row.get('completion_reason') == 'discomfort',
        'fatigue': row.get('readiness') == 'poor' or row.get('completion_reason') == 'fatigue',
        'time_limit': row.get('completion_reason') == 'time',
        'planned': (target or {}).get('planned_sets', 0),
        'recorded': (target or {}).get('recorded_planned_sets', 0),
    }


def guidance(t):
    if t['pain']:
        return '先核对不适是否仍在，暂停诱发不适的动作。持续或明显不适请寻求专业评估。'
    if t['fatigue'] or t['high_effort']:
        return '记录显示恢复不足或用力较高。下次开练先自查恢复，必要时减少工作组，留出余力。'
    if t['time_limit']:
        return '有训练受时间限制。下次先预留热身和休息时间，核对主要动作的顺序，不赶组。'
    if t['planned'] > t['recorded']:
        return '有计划组缺少对应记录。先核对漏记、替换动作或计划变动，不集中补组。'
    if not t['sets']:
        return '没有独立工作组记录。请核对热身和辅助标记，暂不据此调整负重。'
    return '下次按原计划核对次数与余力，结合动作质量和恢复情况再决定是否调整。'


def totals(entries):
    return {'sessions': len(entries), 'days': len({e['day'] for e in entries}),
            **{k: sum(e[k] for e in entries) for k in (
                'sets', 'reps', 'assisted', 'high_effort', 'pain', 'fatigue', 'time_limit', 'planned', 'recorded')}}


def movement_comparisons(rows, current, previous):
    """Latest comparable top sets in equal-length portions of both periods."""
    def window(sample):
        return sorted((w for w in rows if sample['from'] <= w['day'] <= sample['through']),
                      key=lambda w: (w['day'], w.get('created_at', '')), reverse=True)

    baseline = {}
    for w in window(previous):
        for e in w['exercises']:
            groups = independent(e)
            for reps in {s['reps'] for s in groups}:
                key = (setup(e), reps)
                if key not in baseline:
                    baseline[key] = (w, e, best(s for s in groups if s['reps'] == reps))
    seen = set()
    result = []
    for w in window(current):
        for e in w['exercises']:
            eid = e['exercise_id']
            if eid in seen:
                continue
            seen.add(eid)
            top = best(independent(e))
            if not top:
                continue
            match = baseline.get((setup(e), top['reps']))
            if not match:
                continue
            old, movement, before = match
            caution = any(discomfort(m) or r.get('completion_reason') == 'discomfort'
                          for r, m in ((w, e), (old, movement)))
            result.append({'name': e.get('name', eid), 'exercise_id': eid, 'reps': top['reps'],
                           'day': w['day'], 'previous_day': old['day'], 'equipment_id': setup(e)[1],
                           'weight_kg': top['weight_kg'], 'previous_kg': before['weight_kg'],
                           'delta_kg': round(top['weight_kg'] - before['weight_kg'], 3),
                           'rpe': top['rpe'], 'previous_rpe': before['rpe'], 'pain': caution})
    return sorted(result, key=lambda item: not item['pain'])[:5]


def report(records, today, period, back):
    start = boundary(today, period, back)
    end = min(today, boundary(today, period, back - 1) - timedelta(days=1))
    previous = boundary(today, period, back + 1)
    span = min((end - start).days + 1, (start - previous).days)
    rows = [w for w in records if w['day'] <= today.isoformat()]
    entries = [session(w, (w.get('summary') or {}).get('target_comparison'))
               for w in rows if previous.isoformat() <= w['day'] <= end.isoformat()]
    current = [e for e in entries if e['day'] >= start.isoformat()]
    stats = totals(current)

    def sample(first):
        last = first + timedelta(days=span - 1)
        return {'from': first.isoformat(), 'through': last.isoformat(),
                **totals([e for e in entries if first.isoformat() <= e['day'] <= last.isoformat()])}

    a, b = sample(start), sample(previous)
    delta = None
    if a['sessions'] and b['sessions']:
        delta = {k: a[k] - b[k] for k in ('days', 'sets', 'reps')}
    dates = {w['day'] for w in rows}
    return {'from': start.isoformat(), 'through': end.isoformat(), 'stats': stats,
            'advice': guidance(stats) if current else '这段时间没有已确认记录。可以核对离线同步或补录情况。',
            'movements': movement_comparisons(rows, a, b),
            'comparison': {'current': a, 'previous': b, 'delta': delta},
            'days': [{'day': d, **totals([e for e in current if e['day'] == d])}
                     for d in sorted({e['day'] for e in current}, reverse=True)],
            'archive': {'first': min(dates, default=None), 'last': max(dates, default=None),
                        'sessions': len(rows), 'days': len(dates), 'months': len({d[:7] for d in dates})}}


def attach(api, connection, workouts):
    @api.get('/report')
    def read_report(period: Literal['week', 'month'] = 'week', back: int = Query(0, ge=0, le=120)):
        with connection() as db:
            return report(workouts.history(db), workouts.today(), period, back)
