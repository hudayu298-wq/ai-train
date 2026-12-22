"""Private, read-only follow-ups for the active plan. No model or notification writes."""
from datetime import date, timedelta
from statistics import median_low

from . import reports, schedule


def recent_gap(rows, today):
    days = sorted({date.fromisoformat(w['day']) for w in rows
                   if (today - date.fromisoformat(w['day'])).days < 84})
    if len(days) < 4:
        return None
    usual = median_low([(b - a).days for a, b in zip(days, days[1:])])
    gap = (today - days[-1]).days
    if gap >= max(7, usual * 2):
        return f'近 12 周记录的训练日通常间隔 {usual} 天，距最近记录已有 {gap} 天。请核对休息安排、漏记或同步情况，不集中补练。'


def build(calendar, history, targets, today, kind):
    cards = []

    def add(topic, title, detail, destination):
        cards.append(dict(topic=topic, title=title, detail=detail, destination=destination))

    rows = [w for w in history if w.get('source') != 'legacy' and w['day'] <= today.isoformat()]
    latest = max((w['day'] for w in rows), default=None)
    if latest and latest >= (today - timedelta(days=1)).isoformat():
        totals = reports.totals([reports.session(w, (w.get('summary') or {}).get('target_comparison'))
                                 for w in rows if w['day'] == latest])
        advice = reports.guidance(totals)
        if kind == 'pause':
            advice = '请先核对不适是否缓解，暂停诱发不适的动作。'
        elif kind in ('reduce', 'check'):
            advice = '先复核疲劳和恢复情况，暂不追加训练量。'
        add('after', '练后回访' if latest == today.isoformat() else '次日恢复回访',
            f"{latest} 共记录 {totals['sessions']} 次训练、{totals['sets']} 个独立工作组。{advice}", 'history')
    if kind == 'pause':
        return cards

    gap = recent_gap(rows, today)
    if gap:
        add('gap', '核对训练记录间隔', gap, 'history')
    if not calendar['closed']:
        for status, title in [('today', '今天有训练安排'), ('unverified', '核对已过期的安排')]:
            dates = [f"{r['day']} {r.get('time') or ''} {r['name']}" for r in calendar['days']
                     if r['status'] == status]
            if dates:
                note = ('先核对恢复与已记录的训练，避免重复安排。' if status == 'today'
                        else '尚未匹配到该计划日的记录，请核对同步或调期，不集中补练。')
                add(status, title, '、'.join(dates) + '。' + note, 'calendar')

    for period, due, label in [('month', today.day <= 3, '上月'), ('week', today.weekday() < 2, '上周')]:
        if due:
            start = reports.boundary(today, period, 1)
            end = reports.boundary(today, period, 0) - timedelta(days=1)
            sessions = [reports.session(w, None) for w in history if start.isoformat() <= w['day'] <= end.isoformat()]
            if sessions:
                t = reports.totals(sessions)
                add(period, label + '训练复盘',
                    f"{start} 至 {end} 记录 {t['days']} 天、{t['sets']} 个独立工作组，"
                    f"其中有不适记录的训练 {t['pain']} 次，恢复不足或疲劳 {t['fatigue']} 次。", period)

    for g in sorted(targets, key=lambda g: (g['end'], g['series_id'])):
        end = date.fromisoformat(g['end'])
        if g['status'] == 'expired' and (today - end).days > 7:
            continue
        if g['status'] == 'met' and (not g['best_day'] or (today - date.fromisoformat(g['best_day'])).days > 6):
            continue
        label = {'active': '进行中', 'met': '已达标', 'expired': '已到期'}[g['status']]
        detail = (f"{g['start']} 至 {end} · {g['weight_kg']} kg × {g['reps']} 次，"
                  f"单次最多达标 {g['best_sets']}/{g['sets']} 组。")
        setup = ' · '.join(str(g[key]) for key in ('equipment_id', 'weight_basis') if g.get(key))
        if setup:
            detail = setup + ' · ' + detail
        elapsed = (today - date.fromisoformat(g['start'])).days
        topic = g['status']
        if topic == 'active':
            topic = 'goal'
            if elapsed > 0 and elapsed % 28 == 0:
                topic = 'checkpoint'
                label = f'第 {elapsed // 7} 周复核'
            detail += f"剩余 {(end - today).days} 天，已记录 {g['attempts']} 次有效尝试。"
        add(topic, f"{g['name']} · {label}", detail + (g['reminder'] or '按原节奏记录，无需赶进度。'), 'trends')
    return cards


def for_plan(db, plan, history, facts, today, targets, kind, state):
    saved = db.read('training_schedule', schedule.scope(plan)) or {}
    calendar = schedule.build(plan, history, facts, today, saved, state=state)
    return build(calendar, history, targets, today, kind)
