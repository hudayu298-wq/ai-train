"""Calendar overlays for one active cycle week. Plans and workout snapshots stay immutable."""
from datetime import date, timedelta
from hashlib import sha256
import json
from uuid import uuid4

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, field_validator

from .performance import discomfort

try:
    from ... import coach, periodization, progression, workouts
except ImportError:
    import coach
    import periodization
    import progression
    import workouts


class Change(BaseModel):
    model_config = ConfigDict(extra='forbid')
    revision: str = Field(pattern='^[0-9a-f]{64}$')
    name: str = Field(min_length=1, max_length=40)
    # Explicit null restores the plan date. Omission must never reset a date.
    day: date | None

    @field_validator('day', mode='before')
    @classmethod
    def parse_date(cls, value):
        if value is not None and (not isinstance(value, str) or len(value) != 10 or value[4] != '-'):
            raise ValueError('请使用 YYYY-MM-DD 日期')
        return value


def digest(value):
    return sha256(json.dumps(value, ensure_ascii=False, sort_keys=True).encode()).hexdigest()


def scope(plan):
    return digest([plan[k] for k in ('cycle_id', 'cycle_week', 'week_attempt', 'week_started_on')])


def original(day, start):
    weekday = day.get('weekday')
    if weekday is None:
        return None
    return (start + timedelta(days=(weekday - start.isoweekday()) % 7)).isoformat()


def build(plan, history, facts, today, saved, *, state=None):
    current = today.isoformat()
    start = date.fromisoformat(plan['week_started_on'])
    last = (today + timedelta(days=28)).isoformat()
    last = min(last, plan.get('effective_until') or last)
    if state is None:
        state = periodization.status(plan, history, today=today, facts=facts)
    related = periodization.current_week_records(plan, history)
    booked = {w['day'] for w in history if w['day'] >= (today - timedelta(days=1)).isoformat()}
    review = state['deload_suggested'] or any(
        (w.get('completion_reason') == 'discomfort' or any(discomfort(e) for e in w['exercises']))
        for w in history if 0 <= (today - date.fromisoformat(w['day'])).days < periodization.POLICY['recent_discomfort_days'])
    rows = []
    for day in plan['days']:
        name = day['name']
        baseline = original(day, start)
        if baseline and plan.get('effective_until') and baseline > plan['effective_until']:
            baseline = None
        due = saved.get('dates', {}).get(name, baseline)
        if due and plan.get('effective_until') and due > plan['effective_until']:
            due = baseline
        records = sorted({w['day'] for w in related if w.get('plan_day') == name})
        if name in state['completed_days']:
            status = 'done'
        elif records:
            status = 'recorded'
        elif not due:
            status = 'unscheduled'
        elif due < current:
            status = 'unverified'
        elif due == current:
            status = 'today'
        else:
            status = 'upcoming'
        rows.append({'name': name, 'original': baseline, 'day': due, 'status': status,
                     'time': day.get('start_time'), 'records': records,
                     'editable': not records and not plan['cycle_complete']})
    taken = {r['day'] for r in rows if r['day'] and not r['records']}
    earliest = max(start, today)
    candidates = [earliest + timedelta(days=n) for n in range(29)]
    for r in rows:
        if r['editable'] and r['status'] in ('unverified', 'unscheduled') and not review:
            # Suggest spaced dates, never assign them without confirmation.
            for option in candidates:
                if option.isoformat() > last:
                    break
                nearby = {(option + timedelta(days=i)).isoformat() for i in (-1, 0, 1)}
                if nearby.isdisjoint(booked) and nearby.isdisjoint(taken):
                    r['suggestion'] = option.isoformat()
                    taken.add(option.isoformat())
                    break
    done = sum(r['status'] == 'done' for r in rows)
    recorded = sum(bool(r['records']) for r in rows)
    result = {'plan_id': plan['id'], 'plan': plan['name'], 'week': plan['cycle_week'],
              'attempt': plan['week_attempt'], 'start': start.isoformat(), 'today': current,
              'earliest': earliest.isoformat(), 'latest': last, 'closed': plan['cycle_complete'],
              'review': review, 'days': rows, 'done': done, 'recorded': recorded,
              'total': len(rows), 'occupied': sorted(d for d in booked if current <= d <= last)}
    result['revision'] = digest([result, saved.get('version')])
    return result


def attach(api, connection):
    def read(db):
        plan = progression.active_plan(db)
        if not plan:
            return None, {}, {}
        key = scope(plan)
        saved = db.read('training_schedule', key) or {}
        today = workouts.today()
        history = [w for w in workouts.history(db) if w['day'] <= today.isoformat()]
        return key, saved, build(plan, history, coach.state(db)['facts'], today, saved)

    @api.get('/calendar')
    def calendar():
        with connection() as db:
            return read(db)[2]

    @api.put('/calendar')
    def move(body: Change):
        with connection() as db:
            db.lock_user()
            key, saved, view = read(db)
            if not view or view['revision'] != body.revision:
                raise HTTPException(409, '计划、日期或训练记录已变化，请刷新核对')
            row = next((r for r in view['days'] if r['name'] == body.name), None)
            if not row or not row['editable']:
                raise HTTPException(409, '该训练日已记录或周期已结束，不能调期')
            dates = dict(saved.get('dates', {}))
            target = body.day.isoformat() if body.day else row['original']
            if target and any(r['day'] == target and r is not row and not r['records'] for r in view['days']):
                raise HTTPException(409, '这一天已有训练安排，请另选日期')
            if body.day is not None:
                if not view['earliest'] <= target <= view['latest']:
                    raise HTTPException(422, '请选择计划有效期内、从今天起 28 天内的日期')
                if target in view['occupied']:
                    raise HTTPException(409, '这一天已有训练安排或记录，请另选日期')
                dates[body.name] = target
            else:
                dates.pop(body.name, None)
            db.write('training_schedule', key, {'dates': dates, 'version': uuid4().hex})
            return read(db)[2]
