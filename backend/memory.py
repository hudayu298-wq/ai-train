"""Owner-scoped coach memory derived from the existing business records."""
import hashlib
import json
import re
from threading import BoundedSemaphore
from uuid import uuid4
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal, ROUND_HALF_UP
from typing import Literal

from fastapi import APIRouter, HTTPException, Query, Response
from pydantic import BaseModel, ConfigDict, Field

try:
    from .modules.training import decisions, performance
    from . import database, workouts
    from .services import privacy, training_dialogue
except ImportError:
    from modules.training import decisions, performance
    import database
    import workouts
    from services import privacy, training_dialogue

DOMAIN = Literal['dialogue', 'profile', 'plan', 'nutrition', 'training']
LAYER = Literal['short', 'long']
NUTRIENTS = ('kcal', 'protein', 'fat', 'carbs')
WINDOW_SIZE = 12
WINDOW_BYTES = 7200
ANSWERS_BYTES = 3600
KINDS = {
    'profile': '画像 偏好 习惯 目标 时长 时间 限制 器械 周几 安排',
    'plan': '计划 安排 周期 进阶 撤销 恢复 改动',
    'nutrition': '营养 饮食 蛋白 膳食 吃 餐 碳水 脂肪 热量',
    'training': '训练 表现 复盘 负荷 组 重量 次数 不适 疼 恢复',
}
PLAN_FIELDS = ('name', 'days', 'version', 'cycle_id', 'cycle_week', 'cycle_weeks', 'source')


def today():
    return datetime.now(timezone(timedelta(hours=8))).date()


def business_day(timestamp):
    if not timestamp or len(timestamp) == 10:
        return timestamp
    try:
        moment = datetime.fromisoformat(timestamp)
        return database.aware(moment).astimezone(timezone(timedelta(hours=8))).date().isoformat()
    except ValueError:
        return None


def digest(*parts):
    canonical = json.dumps(parts, sort_keys=True, ensure_ascii=False, default=str)
    return hashlib.sha256(canonical.encode()).hexdigest()[:32]


def source(kind, key):
    return {'kind': kind, 'id': key}


def item(key, layer, domain, kind, title, value, *, start=None, end=None, sources=(), status='current'):
    return {'id': key, 'layer': layer, 'domain': domain, 'type': kind, 'title': title,
            'value': value, 'valid_from': start, 'valid_to': end, 'sources': list(sources),
            'status': status}


def exclusions(db):
    return {row['id']: row for row in db.records('memory_exclusion')}


def revision(db):
    return (db.read('memory_state', 'exclusions') or {}).get('revision')


def hidden_workouts(blocked):
    return {key.split('-', 2)[2] for key in blocked if key.startswith(('session-workout-', 'session-training-'))}


def changes(db, before, after, labels, origin, confirmed=()):
    """Persist profile versions in the same transaction as their authoritative values."""
    now = database.now().isoformat()
    for field in sorted((before.keys() | after.keys()) & labels.keys()):
        old, new = before.get(field), after.get(field)
        if old == new:
            if field in confirmed and origin.startswith('coach-turn-') and new not in (None, ''):
                head = db.read('memory_head', field)
                previous = db.read('memory_fact', head['memory_id']) if head else None
                if previous:
                    ref = source('coach_turn', origin)
                    refs = previous['sources']
                    if ref not in refs:
                        db.write('memory_fact', previous['id'], {**previous, 'sources': refs[:1] + (refs[1:] + [ref])[-11:]})
            continue
        head = db.read('memory_head', field)
        if head:
            previous = db.read('memory_fact', head['memory_id'])
        else:
            previous = fallback_fact(field, labels[field], old) if old not in (None, '') else None
        if previous:
            db.write('memory_fact', previous['id'], {**previous, 'status': 'historical', 'valid_to': now})
        if new is None or new == '':
            db.remove('memory_head', field)
            continue
        key = 'fact-' + digest(field, now, new)
        refs = [source('coach_turn', origin)] if origin.startswith('coach-turn-') else [source(origin, {
            'profile': 'local-profile', 'coach_profile': 'local-coach-profile',
        }[origin])]
        row = item(key, 'long', 'profile', 'fact', labels[field], {'field': field, 'value': new},
                   start=now, sources=refs)
        db.write('memory_fact', key, row)
        db.write('memory_head', field, {'memory_id': key})


def fallback_fact(field, title, value, legacy_profile=None):
    kind = 'profile' if legacy_profile and field in legacy_profile else 'coach_profile'
    return item('fact-' + digest(field, value), 'long', 'profile', 'fact', title,
                {'field': field, 'value': value}, sources=[source(kind, 'local-profile' if kind == 'profile'
                                                                  else 'local-coach-profile')])


def facts(db, profile, labels, historical):
    heads = {row['id'] for row in db.records('memory_head')}
    legacy_profile = db.read('profile', 'local-profile')
    yield from (fallback_fact(field, labels[field], value, legacy_profile) for field, value in profile.items()
                if field in labels and field not in heads and value not in (None, ''))
    for row in db.records('memory_fact'):
        if historical or row['status'] == 'current':
            yield row


def current_access(db):
    try:
        from .coach import context_access
    except ImportError:
        from coach import context_access
    return context_access(db)


def eligible_turn(row, access):
    return not row.get('privacy_invalidated') and row.get('context_access') == access


def chat_turns(db, blocked, *, after=None, before=None, limit=None, access=None):
    hidden = {key: row for key, row in blocked.items() if 'through_seq' in row}
    for row in db.record_page('coach_turn', after=after, before=before, limit=limit, exclude=hidden):
        if access is not None and not eligible_turn(row, access):
            continue
        if any(entry.get('from_seq', 0) <= row['seq'] <= entry['through_seq'] for entry in hidden.values()):
            row['reply'] = ''
        yield row


def recent_window(db, blocked, *, access=None):
    window = []
    used = 0
    for row in chat_turns(db, blocked, limit=WINDOW_SIZE * 4, access=access):
        if len(window) >= WINDOW_SIZE:
            break
        size = len((row['user_message'] + row['reply']).encode())
        if window and used + size > WINDOW_BYTES:
            break
        if size > WINDOW_BYTES:
            row['user_message'] = trim(row['user_message'], WINDOW_BYTES // 2)
            row['reply'] = trim(row['reply'], WINDOW_BYTES // 2)
        used += size
        window.append(row)
    return list(reversed(window))


def trim(text, size):
    data = text.encode()
    return text if len(data) <= size else data[:size - 12].decode(errors='ignore') + '…[节选]'


def domain_range(query, day):
    dates = []
    for match in re.finditer(r'(\d{4})[-年](\d{1,2})[-月](\d{1,2})日?', query):
        try:
            dates.append(date(*map(int, match.groups())))
        except ValueError:
            continue
    if dates:
        return min(dates), max(dates)
    if '上个月' in query or '上月' in query:
        end = day.replace(day=1) - timedelta(days=1)
        return end.replace(day=1), end
    if '本月' in query or '这个月' in query:
        return day.replace(day=1), day
    if '上周' in query:
        end = day - timedelta(days=day.weekday() + 1)
        return end - timedelta(days=6), end
    if '本周' in query or '这周' in query:
        return day - timedelta(days=day.weekday()), day
    if re.search(r'(?<!当)前天', query):
        target = day - timedelta(days=3 if '大前天' in query else 2)
        return target, target
    if '昨天' in query:
        return day - timedelta(days=1), day - timedelta(days=1)
    query = query.replace('十二周', '12周')
    match = re.search(r'(?:近|过去)\s*(\d{1,3}|[一二两三四五六七八九十])\s*(天|周)', query)
    if match and match[1].strip('0'):
        units = int(match[1]) if match[1].isdigit() else '〇一二三四五六七八九十'.index(match[1].replace('两', '二'))
        days = units * (7 if match[2] == '周' else 1)
        return day - timedelta(days=days - 1), day
    if '今天' in query or '今日' in query:
        return day, day
    return None, None


def ranges(day, oldest):
    yield 'short', 'today', day, day
    yield 'long', '7days', day - timedelta(days=6), day
    yield 'long', '28days', day - timedelta(days=27), day
    sunday = day - timedelta(days=day.weekday() + 1)
    for _ in range(12):
        yield 'long', 'week', sunday - timedelta(days=6), sunday
        sunday -= timedelta(days=7)
    if oldest is None:
        return
    end = sunday
    for _ in range(12):
        if end < oldest:
            break
        yield 'long', 'month', end.replace(day=1), end
        end = end.replace(day=1) - timedelta(days=1)


def nutrient_value(rows, first, last):
    recorded = len({row['day'] for row in rows})
    totals = {k: sum((Decimal(str(row['nutrients'][k])) for row in rows), Decimal(0)) for k in NUTRIENTS}
    return {'recorded_days': recorded, 'days_in_range': (last - first).days + 1,
            'totals': {k: float(v.quantize(Decimal('.1'), rounding=ROUND_HALF_UP)) for k, v in totals.items()},
            'average_per_recorded_day': {k: float((v / recorded).quantize(Decimal('.1'), rounding=ROUND_HALF_UP))
                                         for k, v in totals.items()} if recorded else None}


def nutrition(db, day, start, end, include_empty, period='range'):
    rows = db.records('meal')
    oldest = min((date.fromisoformat(row['day']) for row in rows), default=None)
    periods = [('long', period, start, end)] if start else ranges(day, oldest)
    for layer, period, first, last in periods:
        a, b = first.isoformat(), last.isoformat()
        matched = [row for row in rows if a <= row['day'] <= b]
        if not matched and (not include_empty or period not in ('range', '7days', '28days')):
            continue
        # Stable keys for rolling periods allow a user to hide the view across refreshes.
        suffix = period if period in ('today', '7days', '28days') else f'{period}-{a}-{b}'
        yield item(f'nutrition-{suffix}', layer, 'nutrition', 'trend', '营养摄入与记录覆盖率',
                   nutrient_value(matched, first, last), start=a, end=b,
                   sources=(source('meal', row['id']) for row in matched))


# Short movement names select matching records, never a presumed equipment variant.
_MODIFIER = re.compile(r'平板|上斜|下斜|高杠|低杠|坐姿|站姿|单臂|俯身|罗马尼亚|传统|高脚杯|史密斯机?|杠铃|哑铃|器械|绳索|壶铃|自重')


_MOVEMENT = re.compile(
    rf'(?P<modifiers>(?:{_MODIFIER.pattern})*)'
    r'(?P<movement>卧推|深蹲|硬拉|划船|肩推|推举|下拉|引体向上|弯举|推胸|臀推|腿举|面拉|侧平举|腿屈伸|提踵)'
)


def movement_terms(query):
    return list(dict.fromkeys((m['movement'], *_MODIFIER.findall(m['modifiers']))
                              for m in _MOVEMENT.finditer(query)))


def matches_movement(name, terms):
    return any(all(part in name for part in term) for term in terms)


def exercise_values(workout, exercise_id, movements=()):
    return [{
        'exercise_id': exercise['exercise_id'], 'name': exercise['name'],
        'weight_basis': exercise.get('weight_basis', ''), 'load_basis': exercise.get('load_basis', 'catalog'),
        'equipment_id': exercise.get('equipment_id', ''),
        'has_discomfort': bool(exercise.get('discomfort_area')),
        'sets': [{key: value for key, value in group.items() if key in ('weight_kg', 'reps', 'rpe', 'pain', 'set_type', 'assisted')}
                 for group in exercise['sets']],
    } for exercise in workout['exercises']
      if (not exercise_id or exercise['exercise_id'] == exercise_id)
      and (not movements or matches_movement(exercise['name'], movements))]


def training(db, day, start, end, exercise_id, record_id=None, ignored_ids=(), period='range', movements=()):
    all_workouts = [row for row in workouts.history(db) if row['day'] <= day.isoformat() and row['id'] not in ignored_ids]
    if start:
        selected = [row for row in all_workouts if start.isoformat() <= row['day'] <= end.isoformat()]
    else:
        selected = all_workouts
    if record_id:
        selected = [row for row in selected if row['id'] == record_id]
    selected = [(row, exercise_values(row, exercise_id, movements)) for row in selected]
    selected = [(row, exercises) for row, exercises in selected if exercises]
    sample = selected[:20]
    if len(movements) > 1:
        # Preserve one recent session for each movement even if one dominates the last 20.
        indices = set()
        for term in movements[:6]:
            for index, (_, exercises) in enumerate(selected):
                if any(matches_movement(e['name'], [term]) for e in exercises):
                    indices.add(index)
                    break
        for index in range(min(20, len(selected))):
            if len(indices) >= 20:
                break
            indices.add(index)
        sample = [selected[index] for index in sorted(indices)]
    for row, exercises in sample:
        kind = 'training' if row['source'] == 'legacy' else 'workout'
        recent = row == all_workouts[0] and (day - date.fromisoformat(row['day'])).days < 28
        yield item(f"session-{kind}-{row['id']}", 'short' if recent else 'long',
                   'training', 'session', '已确认训练', {'exercises': exercises, 'readiness': row.get('readiness'),
                   'duration_minutes': row.get('duration_minutes')}, start=row['day'], end=row['day'],
                   sources=[source(kind, row['id'])])
    if record_id:
        return
    oldest = min((date.fromisoformat(row['day']) for row, _ in selected), default=None)
    periods = [('long', period, start, end)] if start else ranges(day, oldest)
    for layer, period, first, last in periods:
        a, b = first.isoformat(), last.isoformat()
        matched = [(row, exercises) for row, exercises in selected if a <= row['day'] <= b]
        if not matched:
            continue
        groups = {}
        for row, exercises in matched:
            for exercise in exercises:
                key = (exercise['exercise_id'], exercise['weight_basis'], exercise['load_basis'], exercise['equipment_id'])
                stats = groups.setdefault(key, {'exercise_id': key[0], 'weight_basis': key[1], 'load_basis': key[2],
                                                'equipment_id': key[3], 'name': exercise['name'],
                                                'sessions': 0, 'sets': 0, 'reps': 0, 'pain_sessions': 0,
                                                'max_observed_weight_kg': 0, 'max_rpe': 0, 'last_day': row['day']})
                sets = exercise['sets']
                stats['sessions'] += 1
                stats['sets'] += len(sets)
                stats['reps'] += sum(group['reps'] for group in sets)
                stats['pain_sessions'] += int(any(group['pain'] for group in sets))
                stats['max_observed_weight_kg'] = max(stats['max_observed_weight_kg'], *(group['weight_kg'] for group in sets))
                stats['max_rpe'] = max(stats['max_rpe'], *(group['rpe'] for group in sets))
        suffix = period if period in ('today', '7days', '28days') else f'{period}-{a}-{b}'
        yield item('training-' + suffix + (':' + exercise_id if exercise_id else ''), layer,
                   'training', 'trend', '训练频率与动作统计', {'sessions': len(matched),
                   'training_days': len({row['day'] for row, _ in matched}), 'exercises': list(groups.values())},
                   start=a, end=b, sources=(source('training' if row['source'] == 'legacy' else 'workout', row['id'])
                   for row, _ in matched))


def plans(db, day):
    earlier = None
    rows = [row for row in db.records('plan') if row.get('source') in ('user', 'ai', 'progression')]
    changes = db.records('plan_change')
    versions = {row['id']: row for row in rows}
    active = next((row['id'] for row in rows if not row.get('effective_until')
                   or row['effective_until'] >= day.isoformat()), None)
    timestamps = {row['to_plan_id']: row.get('created_at') for row in changes if row.get('to_plan_id')}
    for row in rows:
        value = {key: row[key] for key in PLAN_FIELDS if key in row}
        # Condense versions to their scheduled days and comparable exercise targets.
        value['days'] = [{key: day[key] for key in ('name', 'weekday', 'start_time', 'duration_minutes') if key in day}
                         | {'exercises': [{k: e[k] for k in ('exercise_id', 'name', 'sets', 'reps', 'weight_kg') if k in e}
                                          for e in day.get('exercises', [])]} for day in value.get('days', [])]
        effective = row.get('effective_at') or timestamps.get(row['id']) or row.get('created_on')
        if row.get('base_plan_id'):
            value['previous_plan_id'] = row['base_plan_id']
            prior = versions.get(row['base_plan_id'])
            if prior:
                old_days = {day['name']: day for day in prior.get('days', [])}
                new_days = {day['name']: day for day in row.get('days', [])}
                value['changed_days'] = sorted(name for name in old_days.keys() | new_days.keys()
                                               if old_days.get(name) != new_days.get(name))
        current = row['id'] == active
        end = earlier if not current else None
        if not current and row.get('effective_until'):
            end = min(end or row['effective_until'], row['effective_until'])
        yield item('plan-' + row['id'], 'short' if current else 'long', 'plan', 'version',
                   value.get('name', '训练计划'), value, start=effective, end=end,
                   sources=[source('plan', row['id'])], status='current' if current else 'historical')
        earlier = effective
    for row in changes:
        if row.get('status') != 'applied':
            continue
        value = {k: v for k, v in row.items() if k in (
            'changes', 'summary', 'workout_id', 'from_plan_id', 'to_plan_id', 'undone_by', 'undone_at')}
        status = 'historical' if row.get('undone_by') else 'current'
        yield item('change-' + row['id'], 'long', 'plan', 'change',
                   '已撤销的计划变更' if row.get('undone_by') else '计划进阶', value,
                   start=row.get('created_at'), end=row.get('undone_at'), sources=[source('plan_change', row['id'])],
                   status=status)


def dialogue(db, blocked, query, start, end):
    access = current_access(db)
    summaries = [row for row in db.records('memory_summary') if row['id'] not in blocked
                 and row.get('context_access') == access and all(ref['id'] not in blocked for ref in row['sources'])]
    summaries.sort(key=lambda row: row.get('source_seq', 0), reverse=True)
    recent = [row for row in summaries if row.get('valid_from') and
              row['valid_from'] >= (today() - timedelta(days=6)).isoformat()][:3]
    if recent:
        yield item('dialogue-rolling', 'short', 'dialogue', 'summary', '近期对话摘要',
                   [{'topic': row['title'], 'quote': row['value'], 'date': row['valid_from']}
                    for row in reversed(recent)], start=recent[-1]['valid_from'], end=recent[0]['valid_from'],
                   sources=(ref for row in recent for ref in row['sources']))
    yield from ({k: v for k, v in row.items() if k != 'context_access'} for row in summaries)
    if not query:
        return
    earliest = (start or today() - timedelta(days=90)).isoformat()
    latest = (end or today()).isoformat()
    for row in chat_turns(db, blocked, limit=2000, access=access):
        day = business_day(row.get('created_at'))
        if day and earliest <= day <= latest and match_score(query, row['user_message']):
            yield item('dialogue-' + row['id'], 'long', 'dialogue', 'quote', '对话原话',
                       trim(row['user_message'], 700), start=day, end=day, sources=[source('coach_turn', row['id'])])


def match_score(query, text):
    clean = lambda s: re.sub(r'[^\w\u3400-\u9fff]', '', s.casefold())
    query, text = clean(query), clean(text)
    if not query or not text:
        return 0
    if query in text:
        return 20
    words = set(re.findall(r'[a-z0-9]+', query))
    pairs = set(re.findall(r'(?=([\u3400-\u9fff]{2}))', query))
    return sum(token in text for token in words | pairs)


def select_items(db, profile, labels, *, query='', domain=None, layer=None, start=None, end=None,
                 exercise_id=None, historical=False, day=None, lookup=False, purpose=None, period='range', allowed_domains=None):
    day = day or today()
    inferred_start, inferred_end = domain_range(query, day)
    start, end = start or inferred_start, end or inferred_end
    historical = historical or any(marker in query for marker in ('历史', '之前的计划', '撤销'))
    if start or end:
        end = end or day
        start = start or end - timedelta(days=min(89, end.toordinal() - 1))
        if start > end:
            return
    blocked = exclusions(db)
    domains = {domain} if domain else set(KINDS) | {'dialogue'}
    if allowed_domains is not None:
        domains &= allowed_domains
    if purpose == 'plan':
        domains &= {'plan', 'training'}
    elif purpose == 'review':
        domains -= {'dialogue'}
    sources = []
    if 'profile' in domains:
        sources.append(facts(db, profile, labels, historical or bool(start) or lookup))
    if 'plan' in domains:
        sources.append(plans(db, day))
    if 'nutrition' in domains:
        sources.append(nutrition(db, day, start, end, include_empty=(lookup or bool(query) and
                                 (domain == 'nutrition' or any(word in query for word in KINDS['nutrition'].split()))),
                                 period=period))
    if 'training' in domains:
        movements = movement_terms(query) if purpose == 'chat' and not exercise_id else ()
        sources.append(training(db, day, start, end, exercise_id, ignored_ids=hidden_workouts(blocked),
                                period=period, movements=movements))
    if 'dialogue' in domains:
        sources.append(dialogue(db, blocked, query, start, end))
    for group in sources:
        for row in group:
            if row['id'] in blocked or layer and row['layer'] != layer:
                continue
            refs = [ref for ref in row['sources'] if ref['id'] not in blocked]
            if len(refs) < len(row['sources']):
                if row['domain'] != 'profile' or row['status'] != 'current':
                    continue
                row = {**row, 'sources': refs or [source('coach_profile', 'local-coach-profile')]}
            if row['domain'] == 'nutrition':
                interval = [row['valid_from'], row['valid_to']]
                if any(entry.get('nutrition_interval') == interval for entry in blocked.values()):
                    continue
            if not (lookup or historical or start) and row['status'] != 'current':
                continue
            valid_from = business_day(row.get('valid_from'))
            valid_to = business_day(row.get('valid_to'))
            if start and valid_from and valid_from > end.isoformat():
                continue
            if start and valid_to and valid_to < start.isoformat():
                continue
            yield row


def ranked(rows, query, *, context=False, exercise_id=None, purpose=None):
    topics = {domain for domain, words in KINDS.items() if any(word in query for word in words.split())}
    if exercise_id:
        topics.add('training')
    def score(row):
        domain = row['domain']
        text = row['title'] + ' ' + json.dumps(row['value'], ensure_ascii=False)
        relevant = match_score(query, text)
        bias = 8 if domain in topics else 0
        if row['type'] == 'session' and (exercise_id or any(word in query for word in ('上次', '哪次', '那次', '哪组'))):
            bias += 12
        if context and row['id'] == 'dialogue-rolling':
            bias += 7
        if row['id'] == 'nutrition-7days':
            bias += 3 if domain in topics else 0
        if row['layer'] == 'short' and row['type'] in ('session', 'version'):
            bias += 3 if domain in topics else 0
        if purpose in ('plan', 'review') and (row['type'] == 'version' and row['status'] == 'current'
                                              or row['id'] == 'training-28days'):
            bias += 10
        return relevant + bias, row.get('valid_from') or '', row['id']
    return [row for row in sorted(rows, key=score, reverse=True)
            if not query or score(row)[0] or context and row['type'] == 'summary' and row['layer'] == 'short']


def distinct_memories(rows):
    """Collapse only equivalent representations of the same dated sources."""
    seen = set()
    for row in rows:
        refs = sorted((ref['kind'], ref['id']) for ref in row['sources'])
        key = digest(row['domain'], row['type'], row['status'], row['value'],
                     row['valid_from'], row['valid_to'], refs or row['id'])
        if key not in seen:
            seen.add(key)
            yield row


def chat_recall(rows, ordered, query):
    # Same authorization/filtering as lexical recall. Never persist embeddings.
    import os
    if not query.strip() or os.getenv('KNOWLEDGE_RETRIEVAL_MODE') == 'bm25':
        return ordered
    candidates = [r for r in rows if r['domain'] in ('training', 'plan') and r['status'] == 'current']
    candidates.sort(key=lambda r: r.get('valid_from') or '', reverse=True)
    if not candidates:
        return ordered
    if len(candidates) > 12:
        # Protect strong lexical matches and longer horizons from a burst of recent sessions.
        pool = {r['id']: r for r in candidates}
        priority = [r for r in ordered if r['id'] in pool][:4]
        for kind in ('version', 'trend', 'session'):
            priority.extend([r for r in candidates if r.get('type') == kind][:2])
        candidates = list({r['id']: r for r in priority + candidates}.values())[:12]
    status, keys, _ = related_memories(query[:320], candidates, {}, min_score=0.60)
    if status != 'local' or not keys:
        return ordered
    by_key = {digest(r): r for r in candidates}
    selected = [by_key[k] for k in keys[:2] if k in by_key]
    # Keep the two strongest exact matches ahead of semantic suggestions.
    return ordered[:2] + [r for r in selected if r not in ordered[:2]] + [
        r for r in ordered[2:] if r not in selected]


def training_reference(rows, exercise_id, day):
    """Compute a read-only reference from up to four visible visits before ranking."""
    sessions = rows[:2]
    if not sessions:
        return None
    visits = []
    bases = []
    for row in sessions:
        exercise = row['value']['exercises'][0]
        if exercise['exercise_id'] != exercise_id:
            return None
        bases.append(tuple(exercise.get(key) for key in ('weight_basis', 'load_basis', 'equipment_id')))
        sets = exercise['sets']
        working = [s for s in sets if s.get('set_type', 'working') == 'working' and not s.get('assisted')]
        visits.append({
            'day': row['valid_from'], 'unassisted_sets': len(working),
            'load_basis': exercise['load_basis'], 'weight_basis': exercise['weight_basis'],
            'reps': sum(s['reps'] for s in working),
            'max_rpe': max((s['rpe'] for s in working), default=None),
            'pain': bool(exercise.get('has_discomfort')) or any(s['pain'] for s in sets), 'readiness': row['value'].get('readiness'),
            'weights_kg': sorted({s['weight_kg'] for s in working}),
        })
    latest = visits[0]
    comparable = (len(visits) == 2 and bases[0] == bases[1] and latest['unassisted_sets'] > 0
                  and latest['unassisted_sets'] == visits[1]['unassisted_sets']
                  and len(latest['weights_kg']) == 1 and latest['weights_kg'] == visits[1]['weights_kg'])
    if any(v['pain'] for v in visits):
        hint = '记录中有不适，先确认目前症状，暂停引发不适的动作，不建议加重。'
    elif (day - date.fromisoformat(latest['day'])).days >= 28:
        hint = '记录距今较久，先确认近期训练与恢复，不直接沿用旧负重。'
    elif latest['readiness'] == 'poor' or (latest['max_rpe'] or 0) >= 9:
        hint = '先确认疲劳和恢复，优先留出余力，不建议加重。'
    elif not comparable:
        hint = '缺少两次同口径、同重量和同组数的独立工作组记录，先核对动作、器械与实际完成情况。'
    elif latest['reps'] < visits[1]['reps']:
        hint = '同负重完成次数减少，先核对休息与恢复，暂不加重。'
    else:
        hint = '优先保持动作质量与余力，结合当前计划核对次数目标，不据此推算新 RM。'
    value = {'exercise_id': exercise_id, 'name': sessions[0]['value']['exercises'][0]['name'],
             'visits': visits,
             'same_protocol': comparable, 'equipment_identified': all(b[2] for b in bases),
             'coaching_hint': hint}
    if comparable:
        value['reps_change'] = latest['reps'] - visits[1]['reps']
    # Use only the already authorized, date-filtered session rows. Keep every
    # supporting source inside the four-source chat citation limit.
    evidence = list(sessions)
    if len(sessions) == 2 and bases[0] == bases[1]:
        for row in rows[2:4]:
            ex = row['value']['exercises'][0]
            if ex['exercise_id'] != exercise_id or tuple(ex.get(k) for k in ('weight_basis','load_basis','equipment_id')) != bases[0]:
                break
            evidence.append(row)
        if len(evidence) >= 3:
            observed = [performance.observation(r['valid_from'], r['value']['exercises'][0],
                                                r['value'].get('readiness')) for r in evidence]
            value['performance'] = performance.compare(observed, day)
            if value['performance']['state'] == 'discomfort':
                value['coaching_hint'] = value['performance']['hint']
    return item('reference-' + exercise_id, 'short', 'training', 'reference',
                '已确认训练对照与建议（非计划变更）', value,
                start=evidence[-1]['valid_from'], end=latest['day'],
                sources=[ref for row in evidence for ref in row['sources']])


def order_context(rows, query, exercise_id, movements, purpose, day):
    ordered = ranked(rows, query, context=True, exercise_id=exercise_id, purpose=purpose)
    if purpose == 'chat' and (movements or any(word in query for word in (
            '训练', '动作', '上次', '计划', '练过', '练了', '重量', '加重', '进阶'))):
        ordered = chat_recall(rows, ordered, query)
    if purpose == 'chat' and (exercise_id or movements):
        sessions = [r for r in rows if r['domain'] == 'training' and r['type'] == 'session']
        if sessions and any(word in query for word in ('上次', '上回', '最近一次', '最后一次', '对比', '比较')):
            priority = []
            for term in movements[:6]:
                match = next((r for r in sessions if any(matches_movement(e['name'], [term])
                              for e in r['value']['exercises'])), None)
                if match and match not in priority:
                    priority.append(match)
            priority = priority or sessions[:1]
            ordered = priority + [r for r in ordered if r not in priority]
        if exercise_id and any(word in query for word in ('下次', '加重', '进步', '退步', '表现', '对比', '比较', '进阶', '怎么练', '停滞', '瓶颈', '持平', '趋势', '周期')):
            reference = training_reference(sessions, exercise_id, day or today())
            if reference:
                ordered = [reference, *ordered]
    return ordered


def training_followup(db, message, catalog):
    if not training_dialogue.continuation(message):
        return None
    previous = training_dialogue.previous_exercise(
        db.record_page('coach_turn', limit=3), catalog, database.now(), current_access(db),
        exclusions(db), movement_terms)
    if not previous:
        return None
    exercise, original = previous
    start, end = domain_range(original, today())
    interval = f'{start} 至 {end}' if start else '近12周'
    return exercise, f"{interval}{exercise['name']}表现，下次训练参考"


def training_decisions(db, day, exercise_id=None, *, owner_review=False):
    blocked = exclusions(db)
    hidden = hidden_workouts(blocked) | blocked.keys()
    goals = db.records('training_goal') if owner_review else None
    return decisions.reports(workouts.history(db), day, hidden, exercise_id, goal_rows=goals)


def context(db, profile, labels, query, related, *, purpose='chat', day=None, allowed_domains=None):
    movements = movement_terms(query) if purpose == 'chat' else ()
    exercise_id = related[0]['id'] if len(related) == 1 and len(movements) <= 1 else None
    rows = select_items(db, profile, labels, query=query, exercise_id=exercise_id, day=day, purpose=purpose, allowed_domains=allowed_domains)
    current_turns = {row['id'] for row in recent_window(db, exclusions(db), access=current_access(db))} if purpose == 'chat' else set()
    result, used = [], 0
    summarized_turns = set()
    rows = list(rows)
    ordered = order_context(rows, query, exercise_id, movements, purpose, day)
    if (purpose == 'chat' and exercise_id and (allowed_domains is None or 'training' in allowed_domains)
            and any(term in query for term in ('表现', '下次', '对比', '进阶', '加重', '趋势', '复盘'))):
        current = day or today()
        start = current - timedelta(days=decisions.WINDOW - 1)
        if domain_range(query, current) == (start, current):
            for report in training_decisions(db, current, exercise_id):
                refs = report.pop('sources')
                ordered.insert(0, item('decision-' + exercise_id, 'long', 'training', 'decision',
                    '近12周同次数首末对照（非计划变更）', report,
                    start=start.isoformat(), end=current.isoformat(), sources=refs))
    for row in distinct_memories(ordered):
        if row['domain'] == 'profile' and row['status'] == 'current':
            continue  # Already supplied in known_profile.
        if row['type'] == 'quote' and row['sources'][0]['id'] in current_turns:
            continue
        turn_ids = {ref['id'] for ref in row['sources'] if ref['kind'] == 'coach_turn'}
        if turn_ids & summarized_turns:
            continue
        value = {**row, 'sources': row['sources'][:4], 'source_count': len(row['sources'])}
        size = len(json.dumps(value, ensure_ascii=False).encode())
        if used + size > ANSWERS_BYTES:
            continue
        result.append(value)
        summarized_turns.update(turn_ids)
        used += size
        if len(result) == 6:
            break
    return result


def lookup_item(db, profile, labels, key, day):
    blocked = exclusions(db)
    if key in blocked:
        return None
    if key.startswith('dialogue-coach-turn-'):
        turn_id = key.removeprefix('dialogue-')
        row = db.read('coach_turn', turn_id)
        if row and turn_id not in blocked and eligible_turn(row, current_access(db)):
            day_text = business_day(row.get('created_at'))
            return item(key, 'long', 'dialogue', 'quote', '对话原话', row['user_message'],
                        start=day_text, end=day_text, sources=[source('coach_turn', turn_id)])
    for kind in ('workout', 'training'):
        if key.startswith(f'session-{kind}-'):
            record_id = key.removeprefix(f'session-{kind}-')
            return next((row for row in training(db, day, None, None, None, record_id)
                         if row['id'] == key and record_id not in blocked), None)
    series_id, _, exercise_id = key.partition(':')
    date_range = re.fullmatch(r'(nutrition|training)-(range|week|month)-(\d{4}-\d\d-\d\d)-(\d{4}-\d\d-\d\d)', series_id)
    filters = {'exercise_id': exercise_id} if exercise_id else {}
    if date_range:
        try:
            domain, period, first, last = date_range.groups()
            filters.update(domain=domain, period=period, start=date.fromisoformat(first), end=date.fromisoformat(last))
        except ValueError:
            return None
    return next((row for row in select_items(db, profile, labels, lookup=True, day=day, **filters)
                 if row['id'] == key), None)


def mark_forgotten(db, row):
    key = row['id']
    exclusion = {}
    if row['domain'] == 'nutrition':
        exclusion['nutrition_interval'] = [row['valid_from'], row['valid_to']]
    db.write('memory_exclusion', key, exclusion)
    if row['type'] == 'fact':
        db.remove('memory_fact', key)
    if row['domain'] in ('profile', 'dialogue'):
        refs = {ref['id'] for ref in row['sources'] if ref['kind'] == 'coach_turn'}
        turns = db.record_page('coach_turn')
        target = row['value'] if row['domain'] == 'profile' else {}
        affected = [turn for turn in turns if turn['id'] in refs or target and any(
            entry.get('field') == target['field'] and entry.get('value') == target['value']
            for entry in turn.get('profile_changes', []))]
        if affected:
            for turn in affected:
                db.write('memory_exclusion', turn['id'], {'from_seq': turn['seq'], 'through_seq': turns[0]['seq']})
            refs = {turn['id'] for turn in affected}
            for summary in db.records('memory_summary'):
                if {ref['id'] for ref in summary['sources']} & refs:
                    db.remove('memory_summary', summary['id'])
            reset_job(db)
    db.write('memory_state', 'exclusions', {'revision': digest(key, database.now())})


def reset_job(db):
    db.write('memory_job', 'dialogue', {'cursor': 0, 'attempts': 0, 'available_at': database.now().isoformat()})


def queue_dialogue(db):
    existing = db.read('memory_job', 'dialogue')
    if existing and existing.get('available_at'):
        return
    cursor = (existing or {}).get('cursor', 0)
    rows = recent_window(db, exclusions(db))
    if rows and db.record_page('coach_turn', after=cursor, before=rows[0]['seq'], limit=1):
        db.write('memory_job', 'dialogue', {'cursor': cursor, 'attempts': 0,
                                         'available_at': database.now().isoformat()})


class MemorySearch(BaseModel):
    model_config = ConfigDict(extra='forbid', str_strip_whitespace=True)
    semantic: bool = False
    query: str = Field(default='', max_length=500)
    domain: DOMAIN | None = None
    layer: LAYER | None = None
    start: date | None = None
    end: date | None = None
    exercise_id: str | None = Field(default=None, max_length=80)
    historical: bool = False
    limit: int = Field(default=20, ge=1, le=50)
    cursor: str | None = Field(default=None, max_length=180)


class MemoryPatch(BaseModel):
    model_config = ConfigDict(extra='forbid')
    expected_version: str = Field(min_length=1, max_length=180)
    value: object
    retract_previous: bool = False


class IndexSetting(BaseModel):
    model_config = ConfigDict(extra='forbid', strict=True)
    enabled: bool


def public_row(row, detailed=False):
    return {**row, 'version': row['id'] if row['type'] == 'fact' else digest(row),
            'source_count': len(row['sources']), 'sources': row['sources'] if detailed else row['sources'][:5]}


def detail_row(db, row):
    result = public_row(row, detailed=True)
    refs = []
    for ref in result['sources']:
        if ref['kind'] != 'coach_turn' or len(refs) >= 12:
            refs.append(ref)
            continue
        turn = db.read('coach_turn', ref['id'])
        if not turn:
            refs.append(ref)
            continue
        if row['type'] == 'fact':
            field = row['value']['field']
            excerpt = next((entry['evidence'] for entry in turn.get('profile_changes', [])
                            if entry['field'] == field), None)
        else:
            excerpt = trim(turn['user_message'], 700)
        refs.append({**ref, 'date': business_day(turn.get('created_at')), 'excerpt': excerpt})
    return {**result, 'sources': refs}


_semantic_slot = BoundedSemaphore(1)


def memory_passage(row):
    """Local retrieval text only. Return the original authorized row, never this projection."""
    value = row['value']
    if row['domain'] == 'training' and row['type'] in ('session', 'trend'):
        exercises = value.get('exercises', [])
        names = '、'.join(e['name'] for e in exercises)
        facts = []
        for exercise in exercises:
            sets = exercise['sets']
            if isinstance(sets, list):
                loads = '、'.join(f"{s['weight_kg']}公斤×{s['reps']}次 RPE{s['rpe']}" for s in sets[:3])
                discomfort = '有不适' if any(s['pain'] for s in sets) else ''
                facts.append(f"{exercise['name']} {len(sets)}组 {loads} {discomfort}")
            else:
                facts.append(f"{exercise['name']} {sets}组 共{exercise['reps']}次 不适{exercise['pain_sessions']}次")
        return f"{names} {row['title']} {row['valid_from']} " + '；'.join(facts)
    if row['domain'] == 'plan' and row['type'] == 'version':
        days = [d['name'] + ' ' + '、'.join(e.get('name') or e['exercise_id'] for e in d['exercises'])
                for d in value['days']]
        return f"{row['title']} {value.get('name', '')} " + '；'.join(days)
    return row['title'] + ' ' + json.dumps(value, ensure_ascii=False)


def related_memories(query, candidates, saved, *, min_score=0.0):
    """Only locally encoded passages may be reused. Never cache a query vector."""
    if not candidates:
        return 'empty', [], {}
    if not _semantic_slot.acquire(blocking=False):
        return 'busy', [], {}
    try:
        if __package__:
            from .services import retrieval_inference as neural
        else:
            from services import retrieval_inference as neural
        if not neural.assets_present('embedding'):
            return 'unavailable', [], {}
        texts = [memory_passage(row)[:320] for row in candidates]
        vector = neural.embed([query], query=True)[0]
        model = digest(neural.model_hash(), 'memory-passage-v2')
        keys = [digest(row) for row in candidates]
        cached = saved.get('vectors', {}) if saved.get('model') == model else {}
        missing = [i for i, key in enumerate(keys) if key not in cached]
        encoded = dict(zip(missing, neural.embed([texts[i] for i in missing]), strict=True))
        vectors = [cached[key] if key in cached else encoded[i] for i, key in enumerate(keys)]
        scores = [sum(a*b for a, b in zip(vector, value, strict=True)) for value in vectors]
        order = sorted(range(len(scores)), key=lambda i: -scores[i])
        index = {key: value for key, value, row in zip(keys, vectors, candidates, strict=True)
                 if row['domain'] in ('plan', 'training') and row['status'] == 'current'}
        return 'local', [keys[i] for i in order if scores[i] > min_score], {'model': model, 'vectors': index}
    except (ImportError, OSError, ValueError, RuntimeError):
        return 'unavailable', [], {}
    finally:
        _semantic_slot.release()


def router(connection, profile_facts, labels, update, forget_profile, day_provider):
    api = APIRouter(prefix='/api/coach/memories')

    def filtered(db, request):
        if request.start and request.end and request.start > request.end:
            raise HTTPException(422, '开始日期不能晚于结束日期')
        arguments = request.model_dump(exclude={'cursor', 'limit', 'semantic'})
        return list(select_items(db, profile_facts(db), labels, **arguments, day=day_provider()))

    def search_repo(db, request, related=None, persist=False):
        available = filtered(db, request)
        rows = ranked(available, request.query, exercise_id=request.exercise_id)
        extra = {}
        if related is not None:
            status, matches, index = related
            shown = {row['id'] for row in rows}
            fresh = {digest(row): row for row in available}
            if persist and status == 'local':
                index['vectors'] = {k: v for k, v in index['vectors'].items() if k in fresh}
                db.write('memory_vectors', 'recent', index)
            related_rows = (fresh[key] for key in matches if key in fresh)
            # Do not surface a second representation as a separate suggestion.
            unique = distinct_memories([*rows, *related_rows])
            extra['semantic'] = {'status': status, 'items': [
                public_row(row) for row in unique if row['id'] not in shown][:3]}
        if request.cursor:
            offset = next((i + 1 for i, row in enumerate(rows) if row['id'] == request.cursor), None)
            if offset is None:
                raise HTTPException(409, '记忆列表有变化，请从第一页重新读取')
            rows = rows[offset:]
        page = rows[:request.limit]
        cursor = page[-1]['id'] if len(rows) > request.limit else None
        if related is not None and status == 'local':
            # Keep page boundaries lexical so the existing cursor remains stable.
            ranks = {key: rank for rank, key in enumerate(matches)}
            def fusion(pair):
                rank, row = pair
                semantic = ranks.get(digest(row))
                return 1 / (10 + rank) + (0 if semantic is None else 1 / (10 + semantic))
            page = [row for _, row in sorted(enumerate(page), key=fusion, reverse=True)]
        return {**extra, 'items': [public_row(row) for row in page],
                'next_cursor': cursor}

    def require(db, key):
        row = lookup_item(db, profile_facts(db), labels, key, day_provider())
        if row is None:
            raise HTTPException(404, '记忆不存在')
        return row

    @api.get('')
    def browse(response: Response, domain: DOMAIN | None = None, layer: LAYER | None = None, start: date | None = None,
               end: date | None = None, historical: bool = False, limit: int = Query(20, ge=1, le=50),
               cursor: str | None = Query(None, max_length=180)):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            return search_repo(db, MemorySearch(domain=domain, layer=layer, start=start, end=end,
                                                historical=historical, limit=limit, cursor=cursor))

    @api.get('/index-settings')
    def index_settings(response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            return {'enabled': bool(db.read('memory_index_settings', 'consent'))}

    @api.put('/index-settings')
    def update_index(body: IndexSetting):
        with connection() as db:
            db.lock_user()
            db.remove('memory_vectors', 'recent')
            if body.enabled:
                db.write('memory_index_settings', 'consent', {'nonce': uuid4().hex})
            else:
                db.remove('memory_index_settings', 'consent')
            return {'enabled': body.enabled}

    @api.post('/search')
    def search(request: MemorySearch, response: Response):
        response.headers['Cache-Control'] = 'no-store'
        if request.semantic and request.query and not request.cursor:
            with connection() as db:
                access = current_access(db)
                available = list(distinct_memories(filtered(db, request)))
                consent = db.read('memory_index_settings', 'consent')
                saved = (db.read('memory_vectors', 'recent') or {}) if consent else {}
                top = ranked(available, request.query, exercise_id=request.exercise_id)[:8]
                candidates = [row for row in top if row['type'] != 'quote']
                hits = {row['id'] for row in candidates}
                groups = {}
                for row in available:
                    if row['id'] not in hits and row['type'] != 'quote':
                        groups.setdefault(row['domain'], []).append(row)
                candidates += [group[i] for i in range(24) for group in groups.values() if i < len(group)][:24-len(candidates)]
            # Release the connection during CPU inference, then re-read permissions
            # and match exact row fingerprints before exposing any result.
            related = related_memories(request.query, candidates, saved)
            with connection() as db:
                db.lock_user()
                if current_access(db) != access or db.read('memory_index_settings', 'consent') != consent:
                    raise HTTPException(409, '记忆或授权已变化，请重新搜索')
                return search_repo(db, request, related, persist=bool(consent))
        with connection() as db:
            return search_repo(db, request)

    @api.get('/{key}')
    def detail(key: str, response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            return detail_row(db, require(db, key))

    @api.patch('/{key}')
    def patch(key: str, request: MemoryPatch):
        with connection() as db:
            db.lock_user()
            row = require(db, key)
            if row['type'] != 'fact':
                raise HTTPException(422, '请在来源页面更正这条记录')
            if row['status'] != 'current' or request.expected_version != public_row(row)['version']:
                raise HTTPException(409, '记忆已更新，请刷新')
            if request.value is None or request.value == '':
                raise HTTPException(422, '清除这条记忆请使用忘记操作')
            field = row['value']['field']
            profile = update(db, field, request.value)
            updated = next(fact for fact in facts(db, profile, labels, False) if fact['value']['field'] == field)
            if request.retract_previous and updated['id'] != row['id']:
                mark_forgotten(db, row)
                privacy.invalidate(db, reason='memory_fact_retracted', domains={'memory'})
            return public_row(updated, detailed=True)

    @api.delete('/{key}')
    def forget(key: str):
        with connection() as db:
            db.lock_user()
            if db.read('memory_exclusion', key) is not None:
                return {'deleted': True}
            row = require(db, key)
            if row['type'] == 'fact' and row['status'] == 'current':
                forget_profile(db, row['value']['field'])
            mark_forgotten(db, row)
            privacy.invalidate(db, reason='memory_forgotten', domains={'memory'})
            return {'deleted': True}

    return api
