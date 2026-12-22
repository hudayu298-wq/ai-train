"""Owner-only training guidance. Never used as chat context or confirmed history."""
from datetime import date

from fastapi import HTTPException, Response
from pydantic import BaseModel, ConfigDict, Field

from . import adaptive, followups, goals, load, performance, personal, schedule

try:
    from ... import coach, health_data, periodization, progression, workouts
except ImportError:
    import coach
    import health_data
    import periodization
    import progression
    import workouts


def plateau(plan, history, today):
    """Only compare the most recent setup for each current plan movement."""
    relevant = {e['exercise_id'] for d in plan['days'] for e in d['exercises']}
    series = {}
    for workout in history:
        if (today - date.fromisoformat(workout['day'])).days >= 28:
            break
        for exercise in workout['exercises']:
            eid = exercise['exercise_id']
            if eid not in relevant:
                continue
            latest, rows = series.setdefault(eid, (exercise, []))
            if performance.setup(latest) == performance.setup(exercise):
                rows.append(performance.observation(workout['day'], exercise, workout.get('readiness')))
    for latest, rows in series.values():
        comparison = performance.compare(rows, today)
        if comparison['state'] == 'steady':
            matches = comparison['matches']
            return (f"{latest['name']}：{matches[2]['day']} 至 {matches[0]['day']}，"
                    f"三次 {comparison['reps']} 次组均为 {matches[0]['weight_kg']} kg。")
    return None


def advise(plan, state, recent, risk, pending, goal, today, records):
    if risk:
        return ('pause', '先核对不适情况', '仍有不适请暂停诱发不适的动作，不急于加量或补练。持续或明显不适请寻求专业评估。', None)
    if plan['cycle_complete']:
        return ('complete', '本周期已结束', '结合训练档案和阶段目标复核下一周期，生成新计划后再决定是否启用。', None)
    if pending:
        return ('pending', '有训练调整待核对', '训练历史中已有待确认的调整，请先查看它的依据与目标差异。', None)
    if state['deload_suggested']:
        changes = state['deload_preview']
        reviewed = plan.get('cycle_reviewed_on')
        new_effort = any(w['day'] > reviewed and (w.get('readiness') == 'poor' or w.get('completion_reason') == 'fatigue' or any(
            s['rpe'] >= periodization.POLICY['reduction_rpe_floor'] for e in w['exercises'] for s in e['sets']))
            for w in records) if reviewed else True
        if (reviewed != today.isoformat() and new_effort
                and any(c['before_sets'] > c['after_sets'] for c in changes)):
            return ('reduce', '先评估本周减量', '如果需要降低负荷，可保留重量和次数，减少工作组并重新开始本周。先确认恢复和动作控制。', 'deload_week')
        return ('check', '先确认恢复状态', '当前不再建议继续减组。先休息，开练前复核恢复与动作质量。', None)
    if recent['poor_sessions'] or recent['high_effort']:
        return ('check', '开练前核对余力', '近一周有疲劳或高用力记录。先做开练自查，必要时仅减少本次组数。', None)
    if state['ready_to_advance']:
        final = plan['cycle_week'] == plan['cycle_weeks']
        return ('advance', '可复核周期完成情况' if final else '可核对下一周目标',
                '所有训练日均已达标。请核对是否结束本周期。' if final else '所有训练日均已达标。请对照新一周的实际目标和恢复情况。', 'advance_week')
    if state['missed_week']:
        return ('repeat', '本周还有未完成的训练日', '先核对是否漏记。可继续当前轮次，也可保留目标重新开始本周，不集中补练。', 'repeat_week')
    if goal:
        return ('goal', '复核阶段目标', goal['reminder'], None)
    return ('continue', '按当前节奏继续', '按训练日历安排下一次训练，记录实际组次、余力与不适。', None)


def review(db, include_checkin=False, *, personalize=False):
    plan = progression.active_plan(db)
    if not plan:
        return {}
    today = workouts.today()
    day = today.isoformat()
    history = [w for w in workouts.history(db) if w['day'] <= day]
    facts = coach.facts(db)
    state = periodization.status(plan, history, today=today, facts=facts)
    load_data = load.weekly_load(history, today)
    recent = load_data['weeks'][0]
    records = periodization.current_week_records(plan, history)
    ids = {w['id'] for w in records if w['day'] == day}
    pending = any(e.get('status') == 'pending' and e.get('workout_id') in ids
                  for e in db.records('plan_change')) if ids else False
    concerns = [w['day'] for w in history
                if (today - date.fromisoformat(w['day'])).days < periodization.POLICY['recent_discomfort_days']
                and (w.get('completion_reason') == 'discomfort' or any(performance.discomfort(e) for e in w['exercises']))]
    checkin = None
    if include_checkin and health_data.settings(db)['storage_enabled']:
        checkin = db.read('wellness_checkin', day)
    feedback = checkin or {}
    pain = bool(feedback.get('discomfort_area') or feedback.get('discomfort_trend') == 'worse')
    tired = (feedback.get('fatigue') or 0) >= 7 or feedback.get('energy') == 'poor' or feedback.get('sleep_quality') == 'poor'
    targets = goals.progress_all(db.records('training_goal'), history, today)
    target = next((g for g in targets if g['reminder'] and g['status'] == 'active'), None)
    kind, title, advice, action = advise(plan, state, recent, concerns or pain, pending, target, today, records)
    reasons = []
    if concerns:
        reasons.append(f'最近一次记录不适：{max(concerns)}')
    if pain:
        reasons.append('今日恢复反馈中有不适或加重。')
    if tired:
        reasons.append('今日自报疲劳较高，或精力、睡眠感受较差。')
        if kind not in ('pause', 'complete', 'pending'):
            kind, title, advice, action = 'check', '先复核今日恢复', '先休息，开练前重新评估状态，暂不推进周期。', None
    if state['interruption_review_required']:
        reasons.append(f"距上次记录或周期复核已过 {state['days_since_training']} 天。")
    if facts.get('recovery_status') == 'poor':
        reasons.append('训练画像中标记为恢复不足。')
    if recent['poor_sessions'] or recent['high_effort']:
        reasons.append(f"近 7 天恢复不足或因疲劳结束 {recent['poor_sessions']} 次，高用力独立工作组 {recent['high_effort']} 组。")
    if state['deload_suggested'] and not reasons:
        reasons.append('周期评估提示近期训练用力较高或恢复不足。')
    if state['pending_days']:
        reasons.append('未达标：' + '、'.join(state['pending_days']))
    prior_sets = load_data['weeks'][1]['working_sets']
    added_sets = recent['working_sets'] - prior_sets
    volume_jump = prior_sets > 0 and added_sets >= 4 and added_sets * 2 >= prior_sets
    if volume_jump:
        reasons.append(f"连续两个 7 天窗口的独立工作组从 {prior_sets} 组升至 {recent['working_sets']} 组。")
        if kind == 'continue':
            kind, title = 'check', '核对近期训练量变化'
            advice = '先核对漏记、训练日变化或有意增加的组数。记录增加不代表过度训练，先确认恢复再加量。'
    if kind == 'continue':
        evidence = plateau(plan, history, today)
        if evidence:
            kind, title = 'steady', '复核同次数负重持平的动作'
            advice = '先确认器械、动作幅度、休息时间和余力是否一致。负重持平不能单独证明停滞，不据此加重。'
            reasons.append(evidence)
    if kind == 'goal':
        reasons.append(f"{target['name']} 单次最多达标 {target['best_sets']}/{target['sets']} 组，截止 {target['end']}。")
    result = {'day': day, 'plan_id': plan['id'], 'week': plan['cycle_week'], 'attempt': plan['week_attempt'],
              'kind': kind, 'title': title, 'advice': advice, 'reasons': reasons, 'action': action,
              'checkin_used': bool(checkin), 'completed': len(plan['days']) - len(state['pending_days']),
              'total': len(plan['days']), 'sets': recent['working_sets'], 'change': load_data['change']}
    cards = followups.for_plan(db, plan, history, facts, today, targets, kind, state)
    result['followups'] = cards
    if kind == 'continue':
        if not any(w['day'] == day for w in history):
            cards.sort(key=lambda c: c['topic'] != 'today')
        cards.sort(key=lambda c: c['topic'] == 'goal')
        if cards and cards[0]['topic'] != 'goal':
            result.update(kind='followup', title=cards[0]['title'], advice=cards[0]['detail'])
    result['outcomes'] = adaptive.outcomes(db.records('plan_change'), history)
    if action:
        proposed = periodization.project_cycle(plan, action, today)
        result.update(before=progression.preview_targets(plan), after=progression.preview_targets(proposed),
                      next_week=proposed['cycle_week'], closes=proposed['cycle_complete'])
        if action == 'advance_week' and not proposed['cycle_complete'] and not volume_jump:
            changes = adaptive.preview(db, plan, proposed, history, today, facts)
            if changes:
                result['adaptive'] = {'version': adaptive.VERSION, 'changes': changes,
                                      'after': progression.preview_targets(adaptive.apply(proposed, changes))}
    # A new RM or preference can change the basis even when the displayed targets coincide.
    basis = None
    if 'adaptive' in result:
        basis = [db.records('rm'), db.read('progression_settings', 'current'), facts.get('load_increment_kg')]
    result['revision'] = schedule.digest([result, basis, include_checkin, [w['id'] for w in history],
                                          [g['revision'] for g in targets], periodization.POLICY_VERSION])
    result['muted'] = (db.read('guidance_preference', 'today') or {}).get('revision') == result['revision']
    if personalize and not include_checkin:
        result['personal'] = personal.overview(db, result, history, today)
    return result


class Snooze(BaseModel):
    model_config = ConfigDict(extra='forbid')
    revision: str = Field(pattern='^[0-9a-f]{64}$')


def attach(api, connection):
    @api.get('/guidance')
    def guidance(response: Response, include_checkin: bool = False, compact: bool = False):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            if compact:
                # A banner never opts into health feedback or carries a write token.
                result = review(db)
                if not result or result['muted']:
                    return {}
                return {key: result[key] for key in ('kind', 'title', 'day', 'completed', 'total', 'sets')}
            return review(db, include_checkin, personalize=True)

    @api.post('/guidance/personal')
    def personalize(body: personal.Choice):
        with connection() as db:
            db.lock_user()
            return personal.save(db, body, review(db, personalize=True))

    @api.post('/guidance/snooze')
    def snooze(body: Snooze):
        with connection() as db:
            db.lock_user()
            current = review(db)
            if current.get('revision') != body.revision or current.get('kind') == 'pause':
                raise HTTPException(409, '建议已变化或包含不适提醒，请重新核对')
            db.write('guidance_preference', 'today', {'revision': body.revision})
            return {'muted': True}
