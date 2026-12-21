from backend.tests.support import client, module


def test_duplicate_sources_do_not_collapse_different_training_days():
    import memory
    row = memory.item('a', 'short', 'training', 'summary', '训练', {'count': 2},
                      start='2026-12-12', sources=[memory.source('workout', 'original')])
    rows = [row, {**row, 'id': 'b'}, {**row, 'id': 'c', 'valid_from': '2026-12-13'},
            {**row, 'id': 'd', 'sources': [memory.source('workout', 'other')]}]
    assert [r['id'] for r in memory.distinct_memories(rows)] == ['a', 'c', 'd']


def test_semantic_chat_respects_sources_and_fallback(monkeypatch):
    import memory
    monkeypatch.delenv('KNOWLEDGE_RETRIEVAL_MODE', raising=False)
    rows = [dict(id=str(i), domain='training', status='current') for i in range(4)]
    def encoded(query, candidates, saved, *, min_score):
        assert min_score == 0.60
        assert candidates == rows and not saved
        return 'local', [memory.digest(rows[-1])], {}
    monkeypatch.setattr(memory, 'related_memories', encoded)
    result = memory.chat_recall(rows + [dict(domain='health')], rows[:3], '训练')
    assert result == rows[:2] + [rows[-1], rows[2]]
    monkeypatch.setenv('KNOWLEDGE_RETRIEVAL_MODE', 'bm25')
    assert memory.chat_recall(rows, rows[:3], '训练') == rows[:3]


def test_disable_memory_index_purges_cached_vectors():
    path = '/api/coach/memories/index-settings'
    assert client.get(path).json() == {'enabled': False}
    assert client.put(path, json={'enabled': True}).json() == {'enabled': True}
    with module.connection() as db:
        db.write('memory_vectors', 'recent', {'vectors': {'sample': [1.0]}})
    assert client.put(path, json={'enabled': False}).json() == {'enabled': False}
    with module.connection() as db:
        assert not db.read('memory_vectors', 'recent')
        assert not db.read('memory_index_settings', 'consent')


def test_recent_sessions_do_not_evict_plan_trend_or_lexical_hits(monkeypatch):
    import memory
    monkeypatch.setenv('KNOWLEDGE_RETRIEVAL_MODE', 'hybrid')
    rows = [dict(id=str(i), domain='training', type='session', status='current') for i in range(20)]
    plan = dict(id='plan', domain='plan', type='version', status='current')
    trend = dict(id='trend', domain='training', type='trend', status='current')
    def check(query, candidates, saved, *, min_score):
        assert len(candidates) == 12
        assert all(row in candidates for row in (plan, trend, rows[-1], rows[0]))
        return 'busy', [], {}
    monkeypatch.setattr(memory, 'related_memories', check)
    assert memory.chat_recall(rows + [plan, trend], [rows[-1]], '上次训练') == [rows[-1]]


def test_passage_refresh_rejects_old_json_vectors(monkeypatch):
    import memory
    from services import retrieval_inference as neural
    row = memory.item('bench', 'long', 'training', 'session', '训练',
        {'exercises': [{'name': '卧推', 'sets': [{'weight_kg': 40, 'reps': 8, 'rpe': 7, 'pain': False}],
                        'equipment_id': 'PRIVATE_ID'}]}, start='2026-11-10')
    seen = []
    def encode(texts, **kwargs):
        seen.extend(texts)
        return [[1.0, 0.0] for _ in texts]
    monkeypatch.setattr(neural, 'embed', encode)
    monkeypatch.setattr(neural, 'assets_present', lambda component: True)
    previous = {'model': neural.model_hash(), 'vectors': {memory.digest(row): [0.0, 1.0]}}
    status, keys, index = memory.related_memories('上次卧推', [row], previous, min_score=.60)
    assert status == 'local' and keys == [memory.digest(row)]
    assert '40公斤×8次' in seen[1] and 'PRIVATE_ID' not in seen[1]
    assert index['model'] != previous['model']
    seen.clear()
    memory.related_memories('重试', [row], index)
    assert seen == ['重试']
