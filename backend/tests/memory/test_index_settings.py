from backend.tests.support import client, module


def test_duplicate_sources_do_not_collapse_different_training_days():
    import memory
    row = memory.item('a', 'short', 'training', 'summary', '训练', {'count': 2},
                      start='2026-12-12', sources=[memory.source('workout', 'original')])
    rows = [row, {**row, 'id': 'b'}, {**row, 'id': 'c', 'valid_from': '2026-12-13'},
            {**row, 'id': 'd', 'sources': [memory.source('workout', 'other')]}]
    assert [r['id'] for r in memory.distinct_memories(rows)] == ['a', 'c', 'd']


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
