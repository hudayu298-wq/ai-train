"""Explicit, owner-scoped training goals. Progress is always derived on read."""
from datetime import date, timedelta
from uuid import uuid4

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field

from .performance import independent, needs_review, series_id


class GoalKey(BaseModel):
    model_config = ConfigDict(extra='forbid', allow_inf_nan=False, strict=True)
    series_id: str = Field(pattern=r'^[0-9a-f]{64}$')
    revision: str | None = Field(default=None, min_length=1, max_length=64)


class Goal(GoalKey):
    weight_kg: float = Field(gt=0, le=500)
    reps: int = Field(ge=1, le=100)
    sets: int = Field(ge=1, le=20)
    days: int = Field(ge=1, le=365)


def reminder(goal, today):
    remaining = (date.fromisoformat(goal['end']) - today).days
    if goal['excluded']:
        return '有不适记录，先核对恢复情况，不为赶目标增加负重或组数。'
    if goal['status'] == 'met':
        return '已达标。先复核动作质量和余力，再决定是否重设目标。'
    if goal['status'] == 'expired':
        return '期限已结束。可结合实际完成情况重新设定，不需要补做。'
    if remaining <= 3:
        when = '今天到期' if remaining == 0 else f'还有 {remaining} 天到期'
        return f'{when}。先复核目标是否合适，不集中补组。'
    if not goal['attempts'] and (today - date.fromisoformat(goal['start'])).days >= 7:
        return '尚无匹配的独立工作组。请核对动作、器械、重量口径和同步情况。'
    if goal['attempts'] >= 3 and not goal['best_sets']:
        return '已有三次以上匹配记录，尚无组同时满足重量和次数。建议复核目标难度。'
    return None


def progress_all(goals, records, today):
    """Scan confirmed workouts once, independently of the chart date filter."""
    targets = {g['series_id']: dict(g, best_sets=0, best_day=None, excluded=0, attempts=0) for g in goals}
    if not targets:
        return []
    earliest = min(g['start'] for g in targets.values())
    current = today.isoformat()
    for session in records:
        day = session['day']
        if not earliest <= day <= current:
            continue
        for exercise in session['exercises']:
            goal = targets.get(series_id(exercise))
            if not goal or not goal['start'] <= day <= goal['end']:
                continue
            if needs_review(session, exercise):
                goal['excluded'] += 1
                continue
            sets = independent(exercise)
            if not sets:
                continue
            goal['attempts'] += 1
            count = sum(s['weight_kg'] >= goal['weight_kg'] and s['reps'] >= goal['reps']
                        for s in sets)
            if count > goal['best_sets']:
                goal.update(best_sets=count, best_day=day)
    for goal in targets.values():
        goal['status'] = ('met' if goal['best_sets'] >= goal['sets'] else
                          'expired' if current > goal['end'] else 'active')
        goal['reminder'] = reminder(goal, today)
    return list(targets.values())


def check(db, body):
    db.lock_user()
    previous = db.read('training_goal', body.series_id)
    if (previous or {}).get('revision') != body.revision:
        raise HTTPException(409, '目标已在其他页面更新，请刷新后核对')
    return previous


def attach(api, connection, workouts):
    @api.put('/goals')
    def set_goal(body: Goal):
        with connection() as db:
            check(db, body)
            today = workouts.today()
            records = workouts.history(db)
            exercise = next((e for w in records for e in w['exercises'] if series_id(e) == body.series_id), None)
            if not exercise:
                raise HTTPException(404, '找不到本账户的对应动作与器械记录')
            value = {**body.model_dump(), 'revision': uuid4().hex,
                     'start': today.isoformat(), 'end': (today + timedelta(days=body.days - 1)).isoformat(),
                     'name': exercise['name'], 'equipment_id': exercise.get('equipment_id', ''),
                     'load_basis': exercise.get('load_basis', 'catalog'),
                     'weight_basis': exercise.get('weight_basis', '')}
            db.write('training_goal', body.series_id, value)
            return progress_all([value], records, today)[0]

    @api.post('/goals/remove')
    def remove_goal(body: GoalKey):
        with connection() as db:
            if not check(db, body):
                raise HTTPException(404, '目标不存在')
            db.remove('training_goal', body.series_id)
            return {'removed': True}
