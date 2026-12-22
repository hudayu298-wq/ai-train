"""Opt-in next-week targets and retrospective, owner-only outcome checks."""
from copy import deepcopy
from datetime import date

from . import performance

try:
    from ... import periodization, progression_settings, training_program
except ImportError:
    import periodization
    import progression_settings
    import training_program


VERSION = 'adaptive-week-1'
FIELDS = ('weight_kg', 'sets', 'reps')
FRACTIONS = {1: 1, 2: .95, 3: .93, 4: .90, 5: .87, 6: .85, 7: .83, 8: .80, 9: .77, 10: .75}


def targets(exercise):
    return {k: exercise[k] for k in FIELDS}


def find_exercise(row, eid):
    matches = [e for e in row['exercises'] if e['exercise_id'] == eid]
    return matches[0] if len(matches) == 1 else None


def evidence(plan, day, exercise, history, today, prefs):
    """A missed/partial or different setup breaks the run, including duplicate dates."""
    eid = exercise['exercise_id']
    visits = []
    seen = set()
    setup = None
    for w in history:
        if w.get('plan_day') != day['name'] or periodization.workout_cycle_id(w) != plan['cycle_id']:
            continue
        age = (today - date.fromisoformat(w['day'])).days
        if not 0 <= age < 28:
            continue
        snapshot = w.get('plan_snapshot') or {}
        original = next((d for d in snapshot.get('days', []) if d['name'] == day['name']), None)
        actual = find_exercise(w, eid)
        prior = find_exercise(original, eid) if original else None
        if (not prior or not actual or targets(prior) != targets(exercise)
                or w.get('session_reduced') or w.get('readiness') == 'poor'
                or w.get('completion_reason') in ('fatigue', 'discomfort')
                or not periodization.completed(w, day) or not periodization.completed(w, original)
                or any(performance.discomfort(e) or any(s['rpe'] > prefs['rpe_ceiling'] for s in e['sets'])
                       for e in w['exercises'])):
            break
        if not visits and (w.get('plan_id') != plan['id'] or age >= 7
                           or w['day'] < plan['week_started_on']):
            break
        if setup is not None and performance.setup(actual) != setup:
            break
        setup = performance.setup(actual)
        if w['day'] not in seen:
            if visits and (date.fromisoformat(visits[-1]['day']) - date.fromisoformat(w['day'])).days >= periodization.POLICY['interruption_review_days']:
                break
            seen.add(w['day'])
            visits.append(performance.observation(w['day'], actual))
        if len(visits) >= max(3, prefs['min_sessions']):
            break
    if len(visits) < prefs['min_sessions']:
        return None
    flat = performance.compare(visits, today)['state'] == 'steady'
    return {'days': [v['day'] for v in visits], 'flat': flat, 'equipment_id': setup[1],
            'weight_basis': setup[3],
            'peak_rpe': max(s['rpe'] for v in visits for s in v['sets'])}


def progress(exercise, rm, facts, prefs, flat):
    weight, reps = exercise['weight_kg'], exercise['reps']
    increment = facts.get('load_increment_kg') or periodization.POLICY['default_load_increment_kg']
    options = ('reps', 'weight') if flat else ('weight', 'reps')
    for kind in options:
        if prefs['mode'] not in ('either', kind):
            continue
        after = targets(exercise)
        if kind == 'weight':
            if increment <= 0 or increment > weight * prefs['max_weight_increase_fraction'] + 1e-8:
                continue
            after['weight_kg'] = round(weight + increment, 6)
        elif prefs['max_rep_change']:
            after['reps'] = reps + 1
        else:
            continue
        limit = rm['reference_1rm_kg'] * FRACTIONS.get(after['reps'], 0)
        if after['weight_kg'] <= min(500, limit):
            return after
    return None


def preview(db, plan, following, history, today, facts):
    prefs = progression_settings.settings(db)
    weeks = {plan['cycle_week'], following['cycle_week']}
    if (plan.get('privacy_invalidated') or not prefs['enabled'] or following['cycle_complete']
            or plan.get('training_program_version') not in (None, training_program.VERSION)
            or weeks.intersection(plan.get('user_edited_weeks', []))
            or any(plan['cycle_schedule'][i - 1]['phase'] == 'deload' for i in weeks)
            or any(w.get('completion_reason') == 'fatigue' and
                   (today - date.fromisoformat(w['day'])).days < 7 for w in history)):
        return []
    latest = {}
    for record in db.records('rm'):
        eid = record['exercise_id']
        if eid not in latest or record['measured_on'] > latest[eid]['measured_on']:
            latest[eid] = record
    changes = []
    for day, next_day in zip(plan['days'], following['days']):
        if (day['name'] != next_day['name'] or day.get('training_method') not in (None, *training_program.METHODS)
                or periodization.day_signature([day]) != periodization.day_signature([next_day])):
            continue
        trial = deepcopy(next_day)
        for e in trial['exercises']:
            eid = e['exercise_id']
            rm = latest.get(eid)
            if (not e['weight_kg'] or not rm or not rm.get('confirmed_maximum') or not rm.get('reference_1rm_kg')
                    or not 0 <= (today - date.fromisoformat(rm['measured_on'])).days <= periodization.POLICY['rm_max_age_days']):
                continue
            sample = evidence(plan, day, e, history, today, prefs)
            if not sample:
                continue
            options = prefs
            method = day.get('training_method')
            if eid == day.get('primary_exercise_id') and (
                    method == 'five_by_five' or method == 'strength_hypertrophy' and e['reps'] >= 6):
                options = {**prefs, 'max_rep_change': 0}
            after = progress(e, rm, facts, options, sample['flat'])
            if not after:
                continue
            before = targets(e)
            e.update(after)
            limits = [n for n in (day.get('duration_minutes'), facts.get('session_minutes')) if n]
            if limits and periodization.estimate_seconds(trial) > min(limits) * 60:
                e.update(before)
                continue
            reason = ('至少两周同次数负重持平。先核对动作幅度和休息，持平本身不能证明平台期。'
                      if sample['flat'] else '连续达标且用力在设置范围内。')
            reason += '保持重量，每组增加一次。' if before['reps'] != after['reps'] else '保持组次，增加一个重量档位。'
            changes.append({'day': day['name'], 'exercise_id': eid, 'name': e.get('name', eid),
                            'before': before, 'after': after, 'reason': reason, 'evidence': sample})
    return changes


def apply(following, changes):
    value = deepcopy(following)
    by_key = {(c['day'], c['exercise_id']): c for c in changes}
    for day in value['days']:
        for e in day['exercises']:
            change = by_key.get((day['name'], e['exercise_id']))
            if change:
                e.update(change['after'])
    return periodization.sync_current_week(value)


def outcomes(events, history):
    """Only count sessions linked to the exact applied version, once per date."""
    result = []
    by_plan = {}
    for row in history:
        if row.get('plan_id'):
            by_plan.setdefault((row['plan_id'], row.get('plan_day')), []).append(row)
    for event in events:
        if event.get('undone_by') or not event.get('adaptive_version') or event.get('status') != 'applied':
            continue
        for change in event['changes']:
            visits = {}
            for w in by_plan.get((event['to_plan_id'], change['day']), []):
                if w['day'] < event['started_on']:
                    continue
                e = find_exercise(w, change['exercise_id'])
                if not e:
                    continue
                pain = performance.discomfort(e) or w.get('completion_reason') == 'discomfort'
                if (performance.setup(e)[1:] != (change['evidence']['equipment_id'], 'catalog',
                                                change['evidence']['weight_basis'])
                        or w.get('session_reduced')):
                    if pain:
                        visits[w['day']] = 'pain'
                    continue
                sets = performance.independent(e)
                target = change['after']
                hit = sum(s['reps'] >= target['reps'] and s['weight_kg'] >= target['weight_kg'] for s in sets)
                if pain:
                    visits[w['day']] = 'pain'
                elif w.get('completion_reason') == 'fatigue' or w.get('readiness') == 'poor' or any(s['rpe'] >= 9 for s in sets):
                    if visits.get(w['day']) != 'pain':
                        visits[w['day']] = 'fatigue'
                elif sets:
                    visits.setdefault(w['day'], 'met' if hit >= target['sets'] else 'partial')
            counts = {key: list(visits.values()).count(key) for key in ('met', 'fatigue', 'pain')}
            result.append({'name': change['name'], 'day': change['day'], 'after': change['after'],
                           'started': event['started_on'], 'days': len(visits), **counts})
            if len(result) >= 12:
                return result
    return result
