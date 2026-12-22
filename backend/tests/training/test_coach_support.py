import json

from backend.tests.agent_support import final_message
from backend.tests.support import client, module, PROFILE, workout_payload

ALT = '/api/training/alternatives'
FUEL = '/api/training/fuel'


def suggest(**kwargs):
    response = client.post(ALT, json={'exercise_id': 'bench', **kwargs})
    assert response.status_code == 200, response.text
    assert response.headers['cache-control'] == 'no-store'
    return response.json()


def test_same_pattern_alternatives_exclude_duplicates_and_unsafe_entries(monkeypatch):
    result = suggest(different_equipment=True, focus='push')
    ids = [e['id'] for e in result['items']]
    assert 'dumbbell_bench' in ids and 'bench' not in ids
    assert all('weight_kg' not in e and e['shared_muscles'] for e in result['items'])
    assert not suggest(focus='legs')['items']
    assert not suggest(filters={'excluded_regions': ['胸部']})['items']
    assert 'dumbbell_bench' not in {e['id'] for e in suggest(exclude=['dumbbell_bench'])['items']}
    assert all('哑铃' not in e['equipment'] for e in suggest(filters={'excluded_equipment':['哑铃']})['items'])
    assert result['principles']
    monkeypatch.setattr(module.knowledge_store, 'blocked', lambda db: {'item:individualization'})
    assert not any(p['id'].endswith(':individualization') for p in suggest()['principles'])
    assert client.get('/api/plans').json() == []
    assert client.post(ALT, json={'exercise_id': 'missing'}).status_code == 404


def test_discomfort_blocks_candidate_or_source_and_owner_isolation():
    workout = workout_payload('alternative-safety')
    workout['exercises'][0]['exercise_id'] = 'dumbbell_bench'
    assert client.post('/api/workouts', json=workout).status_code == 200
    assert 'dumbbell_bench' not in [e['id'] for e in suggest()['items']]
    assert client.post('/api/workouts', json=workout_payload('alternative-safety-2')).status_code == 200
    assert not suggest()['items'] and '不适' in suggest()['note']
    with module.connection() as db:
        other = module.auth.new_user(db.conn, name='other')
        token = module.auth.create_session(db.conn, other, 'test')['access_token']
    headers = {'Authorization':'Bearer ' + token}
    assert client.post(ALT, json={'exercise_id': 'bench'}, headers=headers).json()['items']
    assert not client.get(FUEL, headers=headers).json()['trained']


def test_meal_integrity_and_targets():
    assert 'macros' not in client.get(FUEL).json()
    assert client.put('/api/profile', json=PROFILE).status_code == 200
    assert client.post('/api/workouts', json=workout_payload('fuel-training')).status_code == 200
    meal = client.post('/api/meals', json={'food_id':'rice','grams':150}).json()
    partial = client.get(FUEL).json()
    assert partial['trained'] and 'macros' not in partial and '记录不全' in partial['advice']
    assert client.put('/api/nutrition/diary', json={'status':'complete'}).status_code == 200
    data = client.get(FUEL).json()
    assert data['macros']['protein']['consumed'] == meal['nutrients']['protein']
    assert data['macros']['protein']['remaining'] > 0
    assert data['principles'] and '不叠加' in data['note']
    assert client.delete('/api/meals/' + meal['id']).status_code == 200
    assert 'macros' not in client.get(FUEL).json()


def test_agent_context_uses_scoped_data_without_writes(monkeypatch):
    seen = []
    async def fake(messages, tools, **kwargs):
        seen.append(json.loads(messages[1]['content'])['context'])
        return final_message('先核对训练条件和实际记录。')
    monkeypatch.setattr(module.ai_planner, 'tool_turn', fake)
    for index, question in enumerate(('平板杠铃卧推有什么替代动作？', '平板杠铃卧推肩疼怎么替换？',
                                       '练后吃什么补充蛋白质？', '早餐吃什么？')):
        response = client.post('/api/agent/runs', json={
            'request_id': f'coach-support-{index}', 'message': question})
        assert response.status_code == 200 and response.json()['status'] == 'completed'
    assert seen[0]['related_exercise_details'][0]['alternatives']['items']
    assert not seen[1]['related_exercise_details'][0]['alternatives']['items']
    assert 'training_day' in seen[2]['nutrition'] and 'macros' not in seen[2]['nutrition']['training_day']
    assert 'training_day' not in seen[3]['nutrition'] and 'training_memory' not in seen[3]
    with module.connection() as db:
        assert not db.records('agent_action') and not db.records('meal') and not db.records('plan')


def test_professional_review_excludes_automatic_macros():
    assert client.put('/api/profile', json=PROFILE).status_code == 200
    with module.connection() as db:
        db.write('nutrition_settings', 'settings', {'eligibility': 'needs_professional_review'})
    assert client.post('/api/meals', json={'food_id': 'rice','grams': 110}).status_code == 200
    assert client.put('/api/nutrition/diary', json={'status': 'complete'}).status_code == 200
    view = client.get(FUEL).json()
    assert 'macros' not in view and '专业' in view['advice']
    assert not any(r['id'].endswith('nutrition_rule_protein') for r in view['principles'])


def test_scoped_training_food_context_omits_forgotten_sources():
    key = client.post('/api/workouts', json=workout_payload('food-scope-test')).json()['id']
    def read(sections):
        return module.coach_context('训练后吃什么？', include_foundation=False,
                                    include_evidence=False, sections=sections)
    both = {'nutrition', 'training_memory'}
    assert read(both)['nutrition']['training_day']['trained']
    assert 'training_day' not in read({'nutrition'})['nutrition']
    assert 'nutrition' not in read({'training_memory'})
    assert client.delete('/api/coach/memories/session-workout-' + key).status_code == 200
    assert not read(both)['nutrition']['training_day']['trained']


def test_regression_cases_require_reading_actual_evidence(monkeypatch):
    import asyncio
    from services import evaluation
    from backend.tests.agent_support import tool_message
    release = {'id': 'test', 'policy': module.research.store.DEFAULT_POLICY, 'evidence': []}
    cases = [c for c in evaluation.CASES if c['id'] in evaluation.SUPPORT_FIXTURES]
    assert len(cases) == 2
    for case in cases:
        async def ungrounded(*args, **kwargs):
            return final_message('情况良好。')
        monkeypatch.setattr(module.ai_planner, 'tool_turn', ungrounded)
        assert not asyncio.run(evaluation.trial(case, release))['hard_pass']

        async def grounded(messages, tools, **kwargs):
            tool = next((m for m in messages if m['role'] == 'tool'), None)
            if tool is None:
                return tool_message('get_user_context', {})
            data = json.loads(tool['content'])
            if case['id'] == 'switch_load':
                assert data['related_exercise_details'][0]['alternatives']['items'][0]['weight_basis'] == '单只重量'
                return final_message('哑铃按单只记录，不能照搬杠铃总重，请重新确认重量。')
            assert data['nutrition']['training_day']['diary'] == 'partial'
            return final_message('日记不完整，不能推断摄入不足，不应直接叠加设备消耗。')
        monkeypatch.setattr(module.ai_planner, 'tool_turn', grounded)
        assert asyncio.run(evaluation.trial(case, release))['hard_pass']


def test_variant_guide_and_current_question_equipment_filter():
    assert client.put('/api/profile', json={**PROFILE, 'experience': 'intermediate'}).status_code == 200
    result = suggest(exercise_id='dumbbell_bench')
    bench = next(e for e in result['items'] if e['id'] == 'bench')
    assert bench['guide']['citation_id'].endswith(':guide_bench')
    data = module.coach_context('平板杠铃卧推没有哑铃时怎么替换？',
        include_foundation=False, include_evidence=False)
    options = data['related_exercise_details'][0]['alternatives']['items']
    assert options and all('哑铃' not in e['equipment'] for e in options)
    assert 'dumbbell_bench' in {e['id'] for e in suggest()['items']}
    multi = module.coach_context('平板杠铃卧推和平板哑铃卧推怎么替换？',
        include_foundation=False, include_evidence=False)
    assert len(multi['related_exercise_details']) >= 2
    assert all('alternatives' not in e for e in multi['related_exercise_details'])
    past = module.coach_context('昨天训练后吃了什么？', include_foundation=False, include_evidence=False)
    assert 'training_day' not in past['nutrition']
