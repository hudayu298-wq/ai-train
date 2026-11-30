import pytest

from backend.tests.support import PLAN, client, isolate_records, module


def test_memory_profile_edit_history_forget_and_owner_isolation(monkeypatch):
    message = '我以后每次只能练45分钟'

    async def respond(message, history, profile, context):
        return {'reply': '以后按45分钟安排。', 'profile_updates': [
            {'field': 'session_minutes', 'value': 45, 'evidence': '每次只能练45分钟'}]}, 'test'

    monkeypatch.setattr(module.coach, 'respond', respond)
    assert client.post('/api/coach/messages', json={'request_id': 'memory-profile-1', 'message': message}).status_code == 200
    endpoint = '/api/coach/memories'
    fact, = client.get(endpoint, params={'domain': 'profile'}).json()['items']
    path = endpoint + '/' + fact['id']
    assert client.get(path).json()['sources'][0]['kind'] == 'coach_turn'
    assert client.patch(path, json={'expected_version': 'wrong', 'value': 35}).status_code == 409
    updated = client.patch(path, json={'expected_version': fact['version'], 'value': 35}).json()
    assert updated['value']['value'] == 35
    assert client.get(path).json()['status'] == 'historical'
    d = module.database
    with d.get_engine(module.DB).begin() as conn:
        other = module.auth.new_user(conn, email='memory-other@example.com', password_hash=module.auth.DUMMY_HASH)
        token = module.auth.create_session(conn, other, 'test')['access_token']
    assert client.get(path, headers={'Authorization': 'Bearer ' + token}).status_code == 404
    assert client.delete(path).status_code == 200
    assert client.get(path).status_code == 404
    assert client.get('/api/coach/messages').json()['turns'][0]['user_message'] == message
    with module.connection() as db:
        assert not module.memory.recent_window(db, module.memory.exclusions(db))
    assert client.delete(endpoint + '/' + updated['id']).status_code == 200
    assert 'session_minutes' not in client.get('/api/coach/profile').json()['facts']


def test_memory_nutrition_range_tracks_deleted_source():
    day = module.nutrition_today().isoformat()
    food = client.get('/api/catalog').json()['foods'][0]
    record = client.post('/api/meals', json={'food_id': food['id'], 'grams': 100, 'meal_type': 'breakfast'}).json()
    search = {'query': '近7天吃了多少蛋白质', 'domain': 'nutrition'}
    endpoint = '/api/coach/memories'
    def summary():
        result = client.post(endpoint + '/search', json=search)
        assert result.status_code == 200
        row = result.json()['items'][0]
        assert row['valid_to'] == day
        assert client.get(endpoint + '/' + row['id']).status_code == 200
        return row['value']
    assert summary()['recorded_days'] == 1
    assert client.delete('/api/meals/' + record['id']).status_code == 200
    value = summary()
    assert value['recorded_days'] == 0
    assert value['days_in_range'] == 7
    assert value['average_per_recorded_day'] is None


def test_memory_compacts_without_replaying_and_retrieves_archived_dialogue(monkeypatch):
    import asyncio
    from backend import memory_worker
    monkeypatch.setattr(memory_worker.ai_planner, 'status', lambda: {'configured': False})
    monkeypatch.setattr(memory_worker.database, 'owner', module.database.owner)
    with module.connection() as db:
        for index in range(14):
            db.write('coach_turn', f'coach-turn-example-{index}', {
                'user_message': '原先决定练哑铃卧推' if index == 0 else f'安排第{index}天',
                'reply': '已收到', 'created_at': module.database.now().isoformat(),
                'context_access': module.coach.context_access(db),
            })
        module.memory.queue_dialogue(db)
    assert asyncio.run(memory_worker.process(module.connection))
    endpoint = '/api/coach/memories'
    result = client.get(endpoint, params={'domain': 'dialogue', 'layer': 'short'}).json()
    row, = result['items']
    assert row['id'] == 'dialogue-rolling'
    assert any('哑铃卧推' in entry['quote'] for entry in row['value'])
    recalled = module.coach_context('原先决定练哑铃卧推')['recalled_memory']
    echoed = [entry for entry in recalled if any(ref['id'] == 'coach-turn-example-0' for ref in entry['sources'])]
    assert len(echoed) == 1
    assert client.delete(endpoint + '/' + row['id']).status_code == 200
    assert not client.post(endpoint + '/search', json={'domain': 'dialogue', 'query': '哑铃卧推'}).json()['items']
    with module.connection() as db:
        assert db.read('coach_turn', 'coach-turn-example-0')['user_message'] == '原先决定练哑铃卧推'


def test_memory_plan_versions_and_forgotten_workout_in_coach_context():
    from copy import deepcopy
    endpoint = '/api/coach/memories'
    first = client.post('/api/plans', json=PLAN).json()
    edit = deepcopy(PLAN)
    edit['base_plan_id'] = first['id']
    edit['days'][0]['exercises'][0]['reps'] = 6
    second = client.post('/api/plans', json=edit).json()
    plans = client.get(endpoint, params={'domain': 'plan', 'historical': True}).json()['items']
    assert [(row['sources'][0]['id'], row['status']) for row in plans] == [
        (second['id'], 'current'), (first['id'], 'historical')]
    assert plans[0]['value']['changed_days'] == ['周一']

    workout = client.post('/api/workouts', json={
        'request_id': 'memory-workout-1', 'exercises': [{'exercise_id': 'bench', 'sets': [
            {'weight_kg': 64, 'reps': 8, 'rpe': 7}]}],
    }).json()
    result = client.post(endpoint + '/search', json={'domain': 'training', 'exercise_id': 'bench', 'query': '卧推'}).json()
    remembered = next(row for row in result['items'] if row['type'] == 'session')
    assert client.get(endpoint + '/' + remembered['id']).json()['value']['exercises'][0]['sets'][0]['weight_kg'] == 64
    assert client.delete(endpoint + '/' + remembered['id']).status_code == 200
    assert module.coach_context('上次卧推')['training_memory']['session_count'] == 0
    assert client.get('/api/workouts').json()['items'][0]['id'] == workout['id']


def test_memory_temporary_schedule_stays_out_of_profile(monkeypatch):
    async def respond(message, history, profile, context):
        return {'reply': '明白，今天先控制在30分钟。', 'profile_updates': [
            {'field': 'session_minutes', 'value': 30, 'evidence': '今天只练30分钟'}]}, 'test'

    monkeypatch.setattr(module.coach, 'respond', respond)
    response = client.post('/api/coach/messages', json={
        'request_id': 'memory-temporary-1', 'message': '我今天只练30分钟'})
    assert response.status_code == 200
    assert response.json()['profile_changes'] == []
    assert 'session_minutes' not in response.json()['profile']['facts']


def test_memory_model_compression_rejects_invented_quotes(monkeypatch):
    import asyncio
    from backend import memory_worker

    async def hallucinated_passage(messages, max_tokens):
        return {'passages': [{'turn_id': 'coach-turn-source', 'topic': '训练', 'evidence': '我已经练完深蹲'}]}, 'test'

    monkeypatch.setattr(memory_worker.ai_planner, 'status', lambda: {'configured': True})
    monkeypatch.setattr(memory_worker.ai_planner, 'chat_json', hallucinated_passage)
    rows = [{'id': 'coach-turn-source', 'user_message': '我计划明天练深蹲'}]
    with pytest.raises(ValueError, match='invalid summary evidence'):
        asyncio.run(memory_worker.summarize(rows, 0))
    fallback, = asyncio.run(memory_worker.summarize(rows, 3))
    assert fallback.evidence == rows[0]['user_message']


def test_memory_compression_respects_revoked_chat_provenance(monkeypatch):
    import asyncio
    from backend import memory_worker
    from backend.services import privacy

    handler_calls = []

    async def summarize(rows, attempts):
        handler_calls.extend(row['user_message'] for row in rows)
        return []

    monkeypatch.setattr(memory_worker, 'summarize', summarize)
    with module.connection() as db:
        access = module.coach.context_access(db)
        for index in range(15):
            db.write('coach_turn', f'coach-turn-private-{index}', {
                'user_message': f'私有身体恢复历史 {index}', 'reply': '收到',
                'created_at': module.database.now().isoformat(), 'context_access': access,
            })
        module.memory.queue_dialogue(db)
        privacy.invalidate(db, reason='test_revoke', domains={'health'})
        module.memory.queue_dialogue(db)
    asyncio.run(memory_worker.process(module.connection))
    assert handler_calls == []
    assert not module.coach_context('私有身体恢复历史')['recalled_memory']
