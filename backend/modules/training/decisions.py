"""Read-only twelve-week comparisons from visible, confirmed history."""
from datetime import date, timedelta

from . import goals, performance

WINDOW = 84


def summarize(rows, today):
    """Newest first. Keep the latest visit, one safety signal and both endpoints."""
    current, exercise = rows[0]
    anchor = performance.best(performance.independent(exercise))
    setup = performance.setup(exercise)
    pain = None
    matches = []
    seen = set()
    for workout, movement in rows:
        day = workout['day']
        if (pain is None and (today - date.fromisoformat(day)).days < 28
                and (performance.discomfort(movement) or workout.get('completion_reason') == 'discomfort')):
            pain = workout
        if not anchor or day in seen or performance.setup(movement) != setup:
            continue
        top = performance.best(s for s in performance.independent(movement) if s['reps'] == anchor['reps'])
        if top:
            seen.add(day)
            matches.append((workout, top))

    sources = []

    def cite(workout):
        ref = {'kind': 'training' if workout.get('source') == 'legacy' else 'workout', 'id': workout['id']}
        if ref not in sources:
            sources.append(ref)

    cite(current)
    if pain:
        cite(pain)
    endpoints = []
    for workout, top in (matches if len(matches) < 2 else [matches[0], matches[-1]]):
        cite(workout)
        endpoints.append({'day': workout['day'], 'weight_kg': top['weight_kg'],
                          'reps': top['reps'], 'rpe': top['rpe']})
    delta = None
    span = 0
    if len(endpoints) == 2:
        latest, baseline = endpoints
        span = (date.fromisoformat(latest['day']) - date.fromisoformat(baseline['day'])).days
        delta = round(latest['weight_kg'] - baseline['weight_kg'], 3)
    if pain:
        state, hint = 'pause', '近四周有不适记录。先确认症状，暂停诱发不适的动作，不加重。'
    elif (today - date.fromisoformat(current['day'])).days >= 28:
        state, hint = 'old', '最近记录已满四周。先热身评估状态，不直接沿用旧负重。'
    elif current.get('readiness') == 'poor' or current.get('completion_reason') == 'fatigue' or any(s['rpe'] >= 9 for s in performance.independent(exercise)):
        state, hint = 'recover', '最近恢复不足或用力较高。先留出余力，复核睡眠和组间休息，暂不加重。'
    elif not anchor:
        state, hint = 'missing', '最近一次没有独立工作组。请记录实际负重、次数和用力程度。'
    elif span < 28:
        state, hint = 'collect', '同口径、同次数的记录跨度不足四周。继续记录，暂不判断长期变化。'
    elif delta < 0:
        state, hint = 'review', '同次数负重低于早期记录。先核对减量安排、动作幅度与恢复，暂不加重。'
    elif delta == 0 and endpoints[0]['rpe'] < endpoints[1]['rpe']:
        state, hint = 'easier', '同负重同次数下主观用力下降。先复核动作幅度和休息是否一致，再核对计划目标。'
    elif delta == 0:
        state, hint = 'hold', '两端负重相同，不能据此判断平台期。保持动作质量，记录余力和休息。'
    else:
        state, hint = 'progress', '同次数负重高于早期记录。先复核动作质量、余力与计划目标，不自动加重。'
    return {'exercise_id': exercise['exercise_id'], 'name': exercise['name'],
            'weight_basis': setup[3], 'load_basis': setup[2], 'equipment_id': setup[1],
            'latest_day': current['day'], 'pain_day': pain['day'] if pain else None,
            'endpoints': endpoints, 'span_days': span, 'delta_kg': delta,
            'state': state, 'coaching_hint': hint, 'sources': sources}


def personal_review(rows, today, report, targets):
    """Owner view only. A recorded pattern is not a declared preference or a new target."""
    exercise = rows[0][1]
    setup = performance.setup(exercise)
    by_day = {}
    for workout, movement in rows:
        sets = performance.independent(movement)
        if performance.setup(movement) == setup and sets:
            day = date.fromisoformat(workout['day'])
            by_day[day] = by_day.get(day, 0) + len(sets)
    dates = sorted(by_day)
    gaps = sorted((b - a).days for a, b in zip(dates, dates[1:]))
    typical = gaps[(len(gaps) - 1) // 2] if len(gaps) >= 3 else None
    elapsed = (today - dates[-1]).days if dates else None
    review = {'days': len(dates), 'sets': sum(by_day.values()), 'usual_gap': typical,
              'days_since': elapsed, 'weeks': len({d.isocalendar()[:2] for d in dates})}
    target = targets.get(performance.series_id(exercise))
    if target:
        review['goal'] = {k: target[k] for k in ('weight_kg', 'reps', 'sets', 'best_sets', 'end', 'status')}
    if report['state'] in ('pause', 'old', 'recover', 'missing'):
        step = '先处理上方提醒，暂缓推进目标。'
    elif typical and elapsed >= max(7, 2 * typical):
        step = '记录间隔超过平时。先核对漏记或休息安排，恢复训练时不集中补组。'
    elif target and target['reminder']:
        step = target['reminder']
    elif target:
        step = '下次按原计划逐组记录次数与余力，再核对阶段目标，不追赶缺少的组数。'
    elif report['state'] in ('review', 'hold'):
        step = '下一次固定器械与休息时间，记录动作幅度、次数和用力程度，再复核变化。'
    else:
        step = '先对照计划的组次目标，训练后记录每组余力和是否不适。'
    return {**review, 'next_step': step}


def reports(history, today, hidden, exercise_id=None, *, goal_rows=None):
    start = (today - timedelta(days=WINDOW - 1)).isoformat()
    groups = {}
    for workout in history:
        if workout['id'] in hidden or not start <= workout['day'] <= today.isoformat():
            continue
        for exercise in workout['exercises']:
            eid = exercise['exercise_id']
            if exercise_id is None or exercise_id == eid:
                groups.setdefault(eid, []).append((workout, exercise))
    targets = {}
    if goal_rows:
        visible = [w for w in history if w['id'] not in hidden]
        targets = {g['series_id']: g for g in goals.progress_all(goal_rows, visible, today)}
    results = []
    for rows in groups.values():
        report = summarize(rows, today)
        if goal_rows is not None:
            report['review'] = personal_review(rows, today, report, targets)
        results.append(report)
    return results
