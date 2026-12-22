"""Read-only exercise alternatives and training-day food context."""
from datetime import date
import re

from fastapi import HTTPException, Response
from pydantic import BaseModel, ConfigDict, Field

from . import performance
from ..nutrition import rules
try:
    from ... import coach, exercise_content, exercise_selection, plan_candidates, training_program, workouts
    from ...services import knowledge_store
except ImportError:
    import coach
    import exercise_content
    import exercise_selection
    import plan_candidates
    import training_program
    import workouts
    from services import knowledge_store


class AlternativeRequest(BaseModel):
    model_config = ConfigDict(extra='forbid')
    exercise_id: str = Field(min_length=1, max_length=80)
    exclude: list[str] = Field(default_factory=list, max_length=20)
    filters: plan_candidates.GenerationFilters = Field(default_factory=plan_candidates.GenerationFilters)
    focus: training_program.Focus | None = None
    different_equipment: bool = False


def principles(db, ids):
    bundle = knowledge_store.active(db)
    withdrawn = knowledge_store.blocked(db)
    result = []
    for node in bundle['items']:
        if node['id'] not in ids or not knowledge_store.eligible(node, withdrawn):
            continue
        ref = knowledge_store.citation(bundle, node)
        result.append({'id': ref['id'], 'title': ref['title'], 'summary': ref['claim'],
                       'sources': [source['title'] for source in ref['sources']],
                       'limitations': ref['limitations']})
    return result


def alternatives(db, body, today, *, hidden=(), symptoms=False):
    source = db.catalog_read('exercises', body.exercise_id)
    if not source or source.get('type') != 'weighted' or not exercise_selection.visible(source):
        raise HTTPException(404, '请先选择可用的负重动作')
    source = exercise_content.enrich(source)
    pattern = source.get('movement_pattern')
    family = training_program.exercise_family(source)
    result = {'name': source['name'], 'items': [], 'pattern': pattern,
              'note': '按动作模式和主要肌群筛选。请核对器械、活动范围和负重口径，重新确认重量。'}
    if (not family or not pattern or '待补充' in pattern or
            source.get('classification', {}).get('status') == 'needs_review'):
        return {**result, 'note': '动作分类尚不明确，暂不推荐替代项。'}
    painful = set()
    familiar = set()
    for w in workouts.history(db):
        age = (today - date.fromisoformat(w['day'])).days
        if w['id'] in hidden or not 0 <= age < 84:
            continue
        for e in w['exercises']:
            if age < 28 and (performance.discomfort(e) or w.get('completion_reason') == 'discomfort'):
                painful.add(e['exercise_id'])
            elif performance.independent(e):
                familiar.add(e['exercise_id'])
    if symptoms or source['id'] in painful:
        return {**result, 'note': '有不适提示，请先暂停诱发不适的动作并确认可训练范围。持续或明显不适请寻求专业评估。'}
    available = []
    excluded = {body.exercise_id, *body.exclude}
    for raw in db.catalog_read('exercises'):
        if raw['id'] in excluded or not exercise_selection.visible(raw) or raw['type'] != 'weighted':
            continue
        entry = exercise_content.enrich(raw)
        if (entry.get('movement_pattern') != pattern or training_program.exercise_family(entry) != family
                or entry.get('classification', {}).get('status') == 'needs_review'
                or not set(entry.get('primary_muscles') or []) & set(source.get('primary_muscles') or [])):
            continue
        if body.different_equipment and entry['equipment'].split('/')[0] == source['equipment'].split('/')[0]:
            continue
        available.append(entry)
    if body.focus:
        allowed = training_program.allowed_exercises(body.focus, {e['id']: e for e in available})
        available = [e for e in available if e['id'] in allowed]
    facts = coach.facts(db)
    profiles = db.records('profile', limit=1)
    if profiles:
        facts = {**profiles[0], **facts}
    choices = plan_candidates.candidates(available, facts, painful, familiar, filters=body.filters)
    difficulty = {'beginner': 0, 'intermediate': 1, 'advanced': 2}
    for e in choices:
        if (e['id'] not in familiar and
                difficulty.get(e.get('difficulty'), 3) > difficulty.get(facts.get('experience'), 0)):
            continue
        muscles = sorted(set(e['primary_muscles']) & set(source['primary_muscles']))
        result['items'].append({**{k: e[k] for k in ('id', 'name', 'equipment', 'weight_basis', 'difficulty')},
                                'shared_muscles': muscles, 'familiar': e['id'] in familiar,
                                'shared_actions': sorted(set(e.get('joint_actions') or []) &
                                                         set(source.get('joint_actions') or []))})
    result['items'].sort(key=lambda e: (not e['familiar'], -len(e['shared_actions']),
                                        -len(e['shared_muscles']), difficulty.get(e['difficulty'], 3), e['id']))
    result['items'] = result['items'][:5]
    if not result['items']:
        result['note'] = '没有符合当前条件的同模式动作，请核对器械与训练部位。'
    return result


_SWAP = re.compile(r'替代|替换|换成|换个动作|平替|代替')
_EQUIPMENT = ('杠铃', '哑铃', '壶铃', '史密斯机', '推胸机', '平凳', '上斜凳')


def equipment_aliases(message):
    # Imported exercises may share a bare equipment alias across hundreds of variants.
    return _EQUIPMENT if _SWAP.search(message) else ()


def for_chat(db, message, related, hidden):
    if len(related) != 1 or not _SWAP.search(message):
        return None
    if not exercise_selection.visible(related[0]) or related[0].get('type') != 'weighted':
        return None
    # Current-message exclusions are temporary. Never write these into the profile.
    unavailable = re.findall(r'(?:没有|不用|不使用|不能用|没有可用的|避开)(' + '|'.join(_EQUIPMENT) + ')', message)
    body = AlternativeRequest(exercise_id=related[0]['id'],
        filters=plan_candidates.GenerationFilters(excluded_equipment=sorted(set(unavailable))),
        different_equipment=bool(re.search(r'被占|占用|换器械', message)))
    return alternatives(db, body, workouts.today(), hidden=hidden, symptoms=bool(re.search(r'痛|疼|不适|受伤', message)))


def link_training_day(data, message, period):
    summary = data.get('nutrition')
    if (not summary or 'training_memory' not in data
            or period not in ((None, None), (workouts.today(), workouts.today()))
            or not re.search(r'训练|练前|练后|健身|运动后|运动前', message)
            or not re.search(r'吃|饮食|蛋白|碳水|营养|餐|热量', message)):
        return
    summary['training_day'] = fuel(summary, data['training_memory'].get('last_training_day') == summary['day'])


def fuel(summary, trained):
    status = summary['diary']['status']
    result = {'day': summary['day'], 'trained': trained, 'diary': status,
              'note': '训练日也按原定全天目标核对，不叠加设备热量。'}
    if summary.get('target_status') == 'needs_review':
        result['advice'] = '当前自动目标需要复核，请先查看营养设置及适用范围，必要时请专业人员评估。'
    elif not summary['target']:
        result['advice'] = '当前没有可用的自动目标，请先核对营养设置和适用范围。'
    elif status != 'complete' or not summary['records']:
        result['advice'] = '请先核对今天的饮食记录。记录不全时无法判断摄入不足。'
    else:
        result['macros'] = {key: {k: summary['comparison'][key][k] for k in ('consumed', 'target', 'remaining')}
                            for key in ('protein', 'carbs')}
        if result['macros']['protein']['remaining']:
            result['advice'] = '已记录蛋白质低于目标，可结合饮食限制核对全天蛋白质来源，无需一次补齐。'
        elif result['macros']['carbs']['remaining']:
            result['advice'] = '已记录蛋白质达到目标，可结合总热量和训练安排核对主食份量。'
        else:
            result['advice'] = '已记录蛋白质和碳水均达到目标，无需按运动消耗额外加餐。'
    if not summary['target']:
        result['note'] = '不按训练消耗额外设定饮食目标。'
        return result
    if trained:
        result['note'] += '今天已有训练记录，可回顾训练后正餐的蛋白质与主食搭配。'
    else:
        result['note'] += '今天暂无训练记录，请核对训练安排，不能据此判断休息日。'
    return result


def attach(api, connection):
    @api.post('/alternatives')
    def suggest(body: AlternativeRequest, response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            result = alternatives(db, body, workouts.today())
            # Keep reviewed knowledge separate from movement labels and user history.
            result['principles'] = principles(db, {'individualization', 'risk_policy', 'progression_policy'})
            if result['items']:
                guides = knowledge_store.exercise_cards(db, {e['id'] for e in result['items']})
                for entry in result['items']:
                    if entry['id'] in guides:
                        entry['guide'] = guides[entry['id']]
            return result

    @api.get('/fuel')
    def training_day(response: Response):
        response.headers['Cache-Control'] = 'no-store'
        with connection() as db:
            day = workouts.today().isoformat()
            profile = db.records('profile', limit=1)
            summary = rules.summary(db, day, profile[0] if profile else None)
            trained = any(w['day'] == day for w in workouts.history(db))
            return {**fuel(summary, trained),
                    'principles': principles(db, {'nutrition_rule_protein', 'diet_quality', 'wearable_policy'}
                                             if summary['target'] else {'diet_quality', 'wearable_policy'})}
