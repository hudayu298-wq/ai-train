"""Catalog seed replay must preserve administrator changes on SQLite."""
from sqlalchemy import create_engine, select

from backend.database import Store, catalog


def test_catalog_seed_replay_preserves_edits_and_order_across_batches():
    rows = [{'name': f'动作{i}', 'category': '训练', 'id': str(i)} for i in range(203)]
    with create_engine('sqlite://').begin() as conn:
        catalog.create(conn)
        store = Store(conn)
        store.catalog_seed('exercises', rows[:200])
        store.catalog_update('exercises', '99', active=False)
        store.catalog_update('exercises', '100', name='已修改', payload={**rows[100], 'name': '已修改'})
        store.catalog_seed('exercises', rows)
        saved = conn.execute(select(catalog).order_by(catalog.c.sort_order)).mappings().all()
        assert [r['id'] for r in saved] == [r['id'] for r in rows]
        assert not saved[99]['active']
        assert saved[100]['name'] == saved[100]['payload']['name'] == '已修改'
        assert saved[-1]['payload'] == rows[-1]
