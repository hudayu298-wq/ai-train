"""Owner-only coaching feedback. No inferred profile facts or model access."""
from datetime import timedelta
from typing import Literal

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field

from . import reports, schedule
try:
    from ... import progression_settings
except ImportError:
    import progression_settings


class Choice(BaseModel):
    model_config = ConfigDict(extra='forbid')
    revision: str = Field(pattern='^[0-9a-f]{64}$')
    action: Literal['adopted', 'skipped', 'fast', 'undo', 'clear', 'brief', 'standard', 'explain', 'tighten']


def evaluate(history, today):
    rows = [w for w in history if w.get('source') != 'legacy']

    def window(end):
        start = (end - timedelta(days=27)).isoformat()
        through = end.isoformat()
        sessions = [reports.session(w, None) for w in rows if start <= w['day'] <= through]
        totals = reports.totals(sessions)
        return {'from': start, 'through': through,
                **{k: totals[k] for k in ('days', 'sets', 'sessions', 'fatigue', 'pain', 'time_limit')}}

    current = window(today)
    previous = window(today - timedelta(days=28))
    matches = reports.movement_comparisons(rows, current, previous)
    if current['pain']:
        advice = '先复核不适记录和当前状态。仍有不适时暂停相关动作，持续或明显不适请寻求专业评估。'
    elif current['fatigue'] >= 2:
        advice = '多次记录疲劳或恢复不足，下一周期先核对恢复与训练间隔，暂不追加训练量。'
    elif current['time_limit'] >= 2:
        advice = '多次因时间结束训练，建议下一周期先核对可用时长和主项顺序，保留热身与休息。'
    elif not current['sessions'] or not previous['sessions']:
        advice = '两个阶段的记录尚不齐全，先核对同步情况，不据此调整训练量。'
    elif not matches:
        advice = '没有同器械口径、同次数的可比组。下阶段请保持器械标识和记录口径一致。'
    else:
        advice = '下阶段结合相同次数下的重量、余力及动作质量复核目标，单次变化不能证明训练效果。'
    return dict(current=current, previous=previous, matches=matches, advice=advice)


def overview(db, guidance, history, today):
    prefs = progression_settings.settings(db)
    style = (db.read('guidance_preference', 'style') or {}).get('mode', 'standard')
    votes = db.records('guidance_vote')
    first = (today - timedelta(days=27)).isoformat()
    recent = [v for v in votes if first <= v['id'] <= today.isoformat()]
    counts = {k: sum(v['vote'] == k for v in recent) for k in ('adopted', 'skipped', 'fast')}
    latest = next((v for v in recent if v['id'] == today.isoformat()), {})
    proposal = counts['fast'] >= 2 and prefs['enabled'] and prefs['min_sessions'] == 2
    evaluation = evaluate(history, today)
    return {'style': style, 'counts': counts, 'has_history': bool(votes),
            'today_vote': latest.get('vote') if latest.get('source') == guidance['revision'] else None,
            'has_today': bool(latest), 'offer': proposal, 'evaluation': evaluation,
            'revision': schedule.digest([guidance['revision'], prefs, style, votes, evaluation])}


def save(db, body, guidance):
    view = guidance.get('personal')
    if not view or view['revision'] != body.revision:
        raise HTTPException(409, '建议、偏好或反馈已更新，请刷新后核对')
    action = body.action
    if action in ('brief', 'standard', 'explain'):
        db.write('guidance_preference', 'style', {'mode': action})
    elif action == 'tighten':
        if not view['offer']:
            raise HTTPException(409, '当前没有可确认的进阶设置建议')
        prefs = progression_settings.settings(db)
        db.write('progression_settings', 'current', {**prefs, 'min_sessions': 3})
    elif action == 'clear':
        for row in db.records('guidance_vote'):
            db.remove('guidance_vote', row['id'])
    elif action == 'undo':
        db.remove('guidance_vote', guidance['day'])
    else:
        db.write('guidance_vote', guidance['day'], {'vote': action, 'source': guidance['revision']})
    return {'saved': True}
