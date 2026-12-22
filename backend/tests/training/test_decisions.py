from datetime import timedelta

import pytest

from backend.modules.training import decisions
from backend.tests.support import client, module, workout_payload

PATH = '/api/training/decisions'
QUERY = '近12周平板杠铃卧推表现如何，下次训练怎么练？'


def record(age, weight, **options):
    day = (module.nutrition_today() - timedelta(days=age)).isoformat()
    exercise = {'exercise_id': 'bench', 'sets': [
        {'weight_kg': weight, 'reps': 6, 'rpe': 7},
        {'weight_kg': 90, 'reps': 6, 'rpe': 7, 'assisted': True}], **options}
    response = client.post('/api/workouts', json=workout_payload(
        f'decision-test-{age}', day=day, exercises=[exercise]))
    assert response.status_code == 200, response.text
    return response.json()['id']


def recall(query=QUERY, sections=None):
    return module.coach_context(query, sections=sections, include_foundation=False,
                                include_evidence=False)['recalled_memory']


def test_visible_endpoints_and_forgetting(monkeypatch):
    assert client.get(PATH).json() == {'items': []}
    record(84, 15)
    first = record(83, 40)
    record(65, 35, equipment_id='other')
    record(50, 30, load_basis='per_hand')
    latest = record(1, 45)
    report = client.get(PATH).json()['items'][0]
    assert report['delta_kg'] == 5 and report['span_days'] == 82
    assert report['state'] == 'progress'
    assert [s['id'] for s in report['sources']] == [latest, first]
    assert report['guide']['citation_id'].endswith(':guide_bench')
    assert report['guide']['setup']
    row = recall()[0]
    assert row['type'] == 'decision' and row['value']['delta_kg'] == 5
    assert row['sources'] == report['sources']
    assert not recall(sections={'nutrition', 'recalled_memory'})
    assert not any(r['type'] == 'decision' for r in recall('近2周平板杠铃卧推表现'))
    monkeypatch.setattr(module.knowledge_store, 'blocked', lambda db: {'item:guide_bench'})
    assert 'guide' not in client.get(PATH).json()['items'][0]
    assert client.delete('/api/coach/memories/session-workout-' + first).status_code == 200
    assert client.get(PATH).json()['items'][0]['delta_kg'] is None
    assert recall()[0]['value']['state'] == 'collect'
    with module.connection() as db:
        assert not db.records('agent_action') and not db.records('plan')
        assert len(db.records('workout')) == 5


@pytest.mark.parametrize('age,weight,rpe,assisted,state', [
    (1, 45, 9, False, 'recover'), (28, 45, 8, False, 'old'),
    (1, 45, 8, True, 'missing'), (1, 35, 8, False, 'review'),
    (1, 40, 6, False, 'easier'), (1, 40, 8, False, 'hold'),
])
def test_decisions(age, weight, rpe, assisted, state):
    today = module.nutrition_today()
    def visit(days, kg, effort, help_needed):
        return {'id': str(days), 'day': (today - timedelta(days=days)).isoformat(),
                'exercises': [{'exercise_id': 'bench', 'name': '卧推', 'sets': [
                    {'weight_kg': kg, 'rpe': effort, 'reps': 6, 'assisted': help_needed}]}]}
    history = [visit(age, weight, rpe, assisted), visit(60, 40, 8, False)]
    assert decisions.reports(history, today, set())[0]['state'] == state


def test_pain_overrides_across_equipment_and_beyond_recent_visits():
    record(55, 40)
    pain = record(22, 30, equipment_id='other', sets=[
        {'weight_kg': 20, 'reps': 4, 'rpe': 6, 'pain': True, 'set_type': 'warmup'}])
    for age in (18, 12, 7, 4, 1):
        record(age, 45)
    report = client.get(PATH).json()['items'][0]
    assert report['state'] == 'pause' and report['delta_kg'] == 5
    assert pain in [s['id'] for s in report['sources']]
    assert recall()[0]['value']['state'] == 'pause'


def test_owner_and_agent_draft(monkeypatch):
    import json
    from backend.tests.agent_support import final_message

    record(45, 40)
    record(1, 45)
    with module.connection() as db:
        other = module.auth.new_user(db.conn, name='other')
        token = module.auth.create_session(db.conn, other, 'test')['access_token']
    assert client.get(PATH, headers={'Authorization': 'Bearer ' + token}).json() == {'items': []}
    seen = []

    async def fake(messages, tools, **kwargs):
        seen.append(json.loads(messages[1]['content'])['context'])
        return final_message('请先确认器械一致和近期恢复情况。')

    monkeypatch.setattr(module.ai_planner, 'tool_turn', fake)
    response = client.post('/api/agent/runs', json={
        'message': QUERY + '请结合记录说明依据和需要确认的地方。', 'request_id': 'decisions-agent-test'})
    assert response.status_code == 200 and response.json()['status'] == 'completed'
    memory = seen[0]['recalled_memory'][0]
    assert memory['type'] == 'decision' and memory['value']['delta_kg'] == 5
    assert 'nutrition' not in seen[0]
    assert seen[0]['health_context']['enabled'] is False
    assert set(seen[0]['health_context']) == {'enabled', 'note'}
    assert seen[0]['mobility_context'] == {'enabled': False}
    with module.connection() as db:
        assert not db.records('agent_action') and not db.records('plan')


def test_card_respects_source_withdrawal_and_optional_setup(monkeypatch):
    kb = module.knowledge_store
    with module.connection() as db:
        bundle = kb.active(db)
        node = next(item for item in bundle['items'] if item['id'] == 'guide_bench')
        node['facts'].pop('setup', None)
        monkeypatch.setattr(kb, 'active', lambda db: bundle)
        assert kb.exercise_cards(db, {'bench'})['bench']['setup'] == []
        assert kb.exercise_cards(db, {'different-variant'}) == {}
        source = node['references'][0]['source_id']
        monkeypatch.setattr(kb, 'blocked', lambda db: {'source:' + source})
        assert kb.exercise_cards(db, {'bench'}) == {}


def test_multi_turn_training_and_topic_change(monkeypatch):
    import json
    from backend.tests.agent_support import final_message

    record(40, 40)
    record(2, 45)
    seen = []

    async def fake(messages, tools, **kwargs):
        seen.append(json.loads(messages[1]['content'])['context'])
        return final_message('请先确认恢复和器械。')

    monkeypatch.setattr(module.ai_planner, 'tool_turn', fake)
    for i, text in enumerate([QUERY, '那下周怎么练？', '要不要加重？', '晚饭吃什么？']):
        response = client.post('/api/agent/runs', json={
            'message': text, 'request_id': f'training-followup-{i}'})
        assert response.status_code == 200 and response.json()['status'] == 'completed'
    for context in seen[1:3]:
        assert context['routing']['domains'] == ['training']
        assert context['recalled_memory'][0]['value']['delta_kg'] == 5
        detail = context['related_exercise_details'][0]
        assert detail['id'] == 'bench' and detail['topic_source'] and 'guide' not in detail
    assert 'training_memory' not in seen[-1]
    assert not module.coach_context('那下周怎么练？', include_foundation=False,
                                    include_evidence=False)['related_exercise_details']
    with module.connection() as db:
        assert not db.records('plan') and not db.records('agent_action')


def test_no_inheritance_across_expiry_privacy_ambiguity_or_forgotten_turn():
    from backend.services.training_dialogue import previous_exercise
    from datetime import datetime, timezone
    now = datetime.now(timezone.utc)
    catalog = [{'id': 'bench', 'name': '平板杠铃卧推'}, {'id': 'squat', 'name': '高杠杠铃深蹲'}]
    valid = {'id': 'a', 'seq': 1, 'created_at': now.isoformat(), 'user_message': QUERY,
             'context_access': {}, 'reply': '高杠杠铃深蹲'}
    def resolve(row, blocked=None):
        return previous_exercise([row, valid], catalog, now, {}, blocked or {}, module.memory.movement_terms)
    assert resolve(valid)[0]['id'] == 'bench'
    assert resolve({**valid, 'user_message': '最近卧推没进步'})[0] == {'name': '卧推'}
    for changes in ({'user_message': QUERY + '和高杠杠铃深蹲'}, {'context_access': {'old': True}},
                    {'privacy_invalidated': True}, {'user_message': '今天吃了什么'},
                    {'created_at': (now - timedelta(minutes=31)).isoformat()}):
        assert resolve({**valid, **changes}) is None
    assert resolve(valid, {'a': {}}) is None
    assert resolve(valid, {'window': {'through_seq': 1}}) is None


def test_habits_are_derived_and_goals_stay_out_of_agent_memory():
    for age in (32, 25, 18, 11):
        record(age, 40)
    record(1, 50, equipment_id='other')
    assert client.get(PATH).json()['items'][0]['review']['days'] == 1
    record(0, 45)
    key = client.get('/api/training-trends').json()['exercises'][0]['series_id']
    assert client.put('/api/training-trends/goals', json={
        'series_id': key, 'weight_kg': 45, 'sets': 1, 'reps': 6, 'days': 7}).status_code == 200
    report = client.get(PATH).json()['items'][0]
    review = report['review']
    assert review['days'] == review['sets'] == 5 and review['usual_gap'] == 7
    assert review['goal']['status'] == 'met' and '已达标' in review['next_step']
    assert 'review' not in recall()[0]['value']


def test_gap_review_and_session_stop_precedence():
    today = module.nutrition_today()
    history = [{'id': str(age), 'day': (today - timedelta(days=age)).isoformat(),
                'exercises': [{'exercise_id': 'bench', 'name': '卧推',
                    'sets': [{'weight_kg': 45, 'reps': 6, 'rpe': 7}]}]} for age in (16, 23, 30, 37)]
    def decision():
        return decisions.reports(history, today, set(), goal_rows=[])[0]
    assert '记录间隔' in decision()['review']['next_step']
    history[0]['completion_reason'] = 'fatigue'
    assert decision()['state'] == 'recover'
    history[1]['completion_reason'] = 'discomfort'
    assert decision()['state'] == 'pause' and '暂缓' in decision()['review']['next_step']


def test_guide_tool_scopes_pinned_citations_and_respects_withdrawal(monkeypatch):
    import json
    from backend.tests.agent_support import final_message, tool_message

    kb = module.knowledge_store
    scope = {'related_exercise_details': [{'id': 'bench', 'name': '平板杠铃卧推'}]}
    assert kb.requested_guide(scope, '深蹲动作要点') is None
    assert kb.requested_guide(scope, '平板杠铃卧推 动作要点') == 'bench'
    assert kb.requested_guide({'related_exercise_details': scope['related_exercise_details'] * 2},
                              '动作要点') is None

    async def fake(messages, tools, **kwargs):
        previous = next((m for m in reversed(messages) if m['role'] == 'tool'), None)
        if not previous:
            return tool_message('search_knowledge', {'query': '动作知识卡'})
        result = json.loads(previous['content'])
        if not result['citations']:
            return final_message('该动作暂无可用知识卡。')
        return final_message('先设置保护杠。', [result['citations'][0]['id']])

    monkeypatch.setattr(module.ai_planner, 'tool_turn', fake)
    def ask(key):
        return client.post('/api/agent/runs', json={
            'message': '平板杠铃卧推动作要点', 'request_id': key}).json()
    assert ask('guide-test-available')['citations'][0]['item_id'] == 'guide_bench'
    monkeypatch.setattr(kb, 'blocked', lambda db: {'item:guide_bench'})
    result = ask('guide-test-blocked')
    assert result['status'] == 'completed' and not result['citations']


def test_followup_respects_explicit_range_and_shorthand():
    old = record(40, 40)
    new = record(1, 45)
    with module.connection() as db:
        db.write('coach_turn', 'coach-turn-test-window', {
            'user_message': '近两周平板杠铃卧推表现如何？', 'reply': '核对记录。',
            'created_at': module.database.now().isoformat(), 'context_access': module.coach.context_access(db)})
    rows = recall('那下周怎么练？')
    assert rows[0]['type'] == 'reference'
    assert new in str(rows) and old not in str(rows)
    with module.connection() as db:
        db.write('coach_turn', 'coach-turn-test-short', {
            'user_message': '最近卧推没进步', 'reply': '核对记录。',
            'created_at': module.database.now().isoformat(), 'context_access': module.coach.context_access(db)})
        exercise, query = module.memory.training_followup(db, '怎么练？', [{'name': '平板杠铃卧推', 'id': 'bench'}])
        assert exercise == {'name': '卧推'} and query.startswith('近12周卧推')
