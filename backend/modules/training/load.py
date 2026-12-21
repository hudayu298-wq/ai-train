"""Owner-local training observations and temporary session targets."""
from copy import deepcopy
from datetime import date, timedelta
from hashlib import sha256
import json

from fastapi import HTTPException

try:
    from ... import health_data
except ImportError:
    import health_data


def weekly_load(items, today, exercise_ids=None):
    """Four adjacent seven-day windows, newest first. Missing days remain unknown."""
    weeks = []
    for i in range(4):
        end = today - timedelta(days=i * 7)
        weeks.append({'from': (end - timedelta(days=6)).isoformat(), 'through': end.isoformat(),
                      'sessions': 0, 'training_days': set(), 'working_sets': 0, 'assisted': 0,
                      'reps': 0, 'high_effort': 0, 'discomfort_sessions': 0, 'poor_sessions': 0})
    for record in items:
        age = (today - date.fromisoformat(record['day'])).days
        if not 0 <= age < 28 or record.get('source') == 'legacy':
            continue
        selected = [e for e in record['exercises'] if exercise_ids is None or e['exercise_id'] in exercise_ids]
        if not selected:
            continue
        bucket = weeks[age // 7]
        bucket['sessions'] += 1
        bucket['training_days'].add(record['day'])
        bucket['poor_sessions'] += record.get('readiness') == 'poor' or record.get('completion_reason') == 'fatigue'
        bucket['discomfort_sessions'] += any(e.get('discomfort_area') or
            any(s.get('pain') for s in e['sets']) for e in selected)
        for exercise in selected:
            for entry in exercise['sets']:
                if entry.get('set_type', 'working') != 'working':
                    continue
                if entry.get('assisted'):
                    bucket['assisted'] += 1
                    continue
                bucket['working_sets'] += 1
                bucket['reps'] += entry['reps']
                bucket['high_effort'] += entry['rpe'] >= 9
    for bucket in weeks:
        bucket['training_days'] = len(bucket['training_days'])
    latest, prior = weeks[:2]
    comparison = None
    if latest['working_sets'] and prior['working_sets']:
        comparison = {k: latest[k] - prior[k] for k in ('working_sets', 'reps', 'high_effort')}
    return {'weeks': weeks, 'change': comparison}


def current_day(db, plan_id, day_name, today):
    current = next((p for p in db.records('plan') if p.get('source') in ('ai', 'user', 'progression')
                    and (not p.get('effective_until') or p['effective_until'] >= today.isoformat())), None)
    if not current or current['id'] != plan_id or current.get('cycle_complete'):
        raise HTTPException(409, '当前计划已变化或周期已结束，请刷新后重新选择')
    day = next((d for d in current['days'] if d['name'] == day_name), None)
    if not day:
        raise HTTPException(409, '训练日已变化，请重新选择')
    return day


def lighter_day(day):
    adjusted = deepcopy(day)
    for exercise in adjusted['exercises']:
        exercise['sets'] = max(1, exercise['sets'] - 1)
    return adjusted


def prepare(db, today, plan_id, day_name, readiness, use_checkin):
    day = current_day(db, plan_id, day_name, today)
    exercises = day['exercises']
    items = db.records('workout')
    selected = {e['exercise_id']: e['name'] for e in exercises}
    load = weekly_load(items, today, selected)
    recent = load['weeks'][0]
    checkin = None
    if use_checkin and health_data.settings(db)['storage_enabled']:
        checkin = db.read('wellness_checkin', today.isoformat())
    reasons = []
    last_discomfort = {}
    last_session = None
    for item in items:
        age = (today - date.fromisoformat(item['day'])).days
        if age < 0:
            continue
        for e in item['exercises']:
            eid = e['exercise_id']
            if eid not in selected:
                continue
            if last_session is None or age < last_session:
                last_session = age
            if age < 28 and (e.get('discomfort_area') or any(s.get('pain') for s in e['sets'])):
                last_discomfort[eid] = min(last_discomfort.get(eid, age), age)
    if last_session is not None and last_session >= 14:
        reasons.append(f'距上次记录本训练日相关动作已有 {last_session} 天。先热身复核负重，不必追赶上次表现。')
    for eid, age in last_discomfort.items():
        when = f'{age} 天前' if age else '今天'
        reasons.append(f'{selected[eid]}在{when}有不适记录，请核对当前感受。')
    if readiness == 'poor':
        reasons.append('本次自评疲劳或恢复不足')
    if recent['poor_sessions']:
        reasons.append('近 7 天有恢复不足或因疲劳结束的训练')
    if recent['high_effort']:
        reasons.append(f"近 7 天有 {recent['high_effort']} 个工作组的 RPE 达到 9 或以上")
    if checkin:
        if (checkin.get('fatigue') or 0) >= 7:
            reasons.append('今日自报疲劳达到 7/10 或以上')
        if checkin.get('energy') == 'poor' or checkin.get('sleep_quality') == 'poor':
            reasons.append('今日自报精力或睡眠感受较差')
    discomfort = bool(recent['discomfort_sessions'] or (checkin or {}).get('discomfort_trend') == 'worse'
                       or (checkin or {}).get('discomfort_area'))
    if discomfort:
        reasons.insert(0, '近 7 天同动作有不适记录或今日自报不适。仍有不适请暂停相关动作。')
    adjusted = lighter_day(day)
    rows = []
    for old, new in zip(exercises, adjusted['exercises']):
        rows.append({'name': old['name'], 'exercise_id': old['exercise_id'], 'before': old['sets'],
                     'after': new['sets'], 'weight_kg': old.get('weight_kg'), 'reps': old['reps']})
    result = {'day': today.isoformat(), 'load': load, 'targets': rows, 'reasons': reasons,
              'checkin_used': bool(checkin), 'can_reduce': not discomfort and adjusted != day,
              'advice': 'review' if discomfort else 'reduce' if reasons and adjusted != day else 'check' if reasons else 'reference'}
    # No health inputs, assessment or revision are persisted with an execution.
    binding = [plan_id, day, readiness, use_checkin, result]
    result['revision'] = sha256(json.dumps(binding, sort_keys=True, ensure_ascii=False).encode()).hexdigest()
    return result
