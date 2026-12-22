"""Descriptive comparisons of confirmed working sets, never inferred maxima."""
from datetime import date
from hashlib import sha256
import json


def setup(exercise):
    basis = exercise.get('load_basis', 'catalog')
    return (exercise['exercise_id'], exercise.get('equipment_id', ''), basis,
            exercise.get('weight_basis', '') if basis == 'catalog' else '')


def series_id(exercise):
    return sha256(json.dumps(setup(exercise), ensure_ascii=False).encode()).hexdigest()


def independent(exercise):
    return [s for s in exercise['sets'] if s.get('set_type', 'working') == 'working' and not s.get('assisted')]


def discomfort(exercise):
    return bool(exercise.get('discomfort_area') or exercise.get('has_discomfort')) or any(s.get('pain') for s in exercise['sets'])


def needs_review(workout, exercise):
    # Session-level stops prevent progression without attributing the cause to a movement.
    return workout.get('completion_reason') == 'discomfort' or discomfort(exercise)


def observation(day, exercise, readiness=None, cycle=None):
    sets = independent(exercise)
    return {'day': day, 'cycle': cycle, 'sets': sets, 'pain': discomfort(exercise),
            'poor': readiness == 'poor' or any(s['rpe'] >= 9 for s in sets)}


def best(sets):
    return max(sets, key=lambda s: (s['weight_kg'], s['reps'], -s['rpe']), default=None)


def compare(rows, today):
    """Use the latest top set's rep count. One most recent session per date."""
    latest = rows[0]
    anchor = best(latest['sets'])
    matches = []
    seen = set()
    for row in rows:
        if row['day'] in seen:
            continue
        seen.add(row['day'])
        if anchor:
            top = best(s for s in row['sets'] if s['reps'] == anchor['reps'])
            if top:
                matches.append({'day': row['day'], 'weight_kg': top['weight_kg'], 'rpe': top['rpe']})
    delta = None
    if len(matches) >= 2:
        delta = round(matches[0]['weight_kg'] - matches[1]['weight_kg'], 3)
    recent = [row for row in rows if (today - date.fromisoformat(row['day'])).days < 28]
    if any(r['pain'] for r in recent):
        state, hint = 'discomfort', '近期记录有不适。先核对当前感受，仍有不适请暂停相关动作。'
    elif not recent:
        state, hint = 'old', '最近记录距今已满 28 天。先热身检查状态，再核对负重。'
    elif latest['poor']:
        state, hint = 'recovery', '最近一次用力较高或恢复不足。下次先留出余力，记录休息与恢复。'
    elif delta is None:
        state, hint = 'insufficient', '需要不同日期、相同次数的非辅助工作组，才能对照负重。'
    elif (len(matches) >= 3 and len({m['weight_kg'] for m in matches[:3]}) == 1
          and (date.fromisoformat(matches[0]['day']) - date.fromisoformat(matches[2]['day'])).days >= 14):
        state, hint = 'steady', '至少两周内三次同次数负重持平。先比较余力、休息和动作幅度，再判断是否需要调整。'
    elif delta > 0:
        state, hint = 'up', '同次数负重提高。先复核动作幅度和用力程度，不据此自动加重。'
    elif delta < 0:
        state, hint = 'down', '同次数负重降低。请核对减量安排、器械和恢复状态。'
    else:
        state, hint = 'stable', '同次数负重相同。结合余力和计划目标继续记录。'
    return {'state': state, 'hint': hint, 'reps': anchor['reps'] if anchor else None,
            'matches': matches[:6], 'delta_kg': delta}


def cycles(rows):
    """Within the selected date window; unlinked sessions have no cycle."""
    groups = {}
    for row in rows:
        if row['cycle']:
            groups.setdefault(row['cycle'], []).append(row)
    result = []
    for cycle, sessions in groups.items():
        sets = [s for row in sessions for s in row['sets']]
        top = best(sets)
        result.append({'cycle_id': cycle, 'from': sessions[-1]['day'], 'through': sessions[0]['day'],
                       'days': len({s['day'] for s in sessions}), 'sets': len(sets),
                       'reps': sum(s['reps'] for s in sets), 'discomfort': sum(s['pain'] for s in sessions),
                       'top_weight': top['weight_kg'] if top else None, 'top_reps': top['reps'] if top else None})
    if len(result) >= 2 and result[0]['top_reps']:
        first = result[0]
        prior = best(s for row in groups[result[1]['cycle_id']] for s in row['sets']
                     if s['reps'] == first['top_reps'])
        if prior:
            first['prior_weight'] = prior['weight_kg']
            first['delta_kg'] = round(first['top_weight'] - prior['weight_kg'], 3)
    return result
