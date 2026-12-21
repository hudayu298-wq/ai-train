from datetime import date, timedelta
import json

import pytest

from backend.tests.support import client, isolate_records, module, workout_payload

memory = module.memory


def add_session(key, ago, reps, *, equipment='', pain=False, rpe=7, weight=40):
    payload = workout_payload(key, day=(module.nutrition_today() - timedelta(days=ago)).isoformat(),
        exercises=[{'exercise_id': 'bench', 'equipment_id': equipment, 'sets': [
            {'weight_kg': 10, 'reps': 12, 'rpe': 4, 'set_type': 'warmup', 'pain': pain},
            {'weight_kg': weight, 'reps': reps, 'rpe': rpe},
            {'weight_kg': weight, 'reps': 3, 'rpe': 8, 'assisted': True}]}])
    response = client.post('/api/workouts', json=payload)
    assert response.status_code == 200, response.text
    return response.json()['id']


def recall(query='平板杠铃卧推下次能加重吗', sections=None):
    return module.coach_context(query, sections=sections, include_foundation=False,
                                include_evidence=False)['recalled_memory']


def test_same_setup_comparison_does_not_write_or_include_assisted_reps():
    old = add_session('reference-older', 8, 6)
    new = add_session('reference-newer', 2, 8)
    before = client.get('/api/workouts').json()['items']
    rows = recall()
    assert rows[0]['type'] == 'reference'
    assert [s['id'] for s in rows[0]['sources']] == [new, old]
    value = rows[0]['value']
    assert value['same_protocol'] and value['reps_change'] == 2
    assert [v['reps'] for v in value['visits']] == [8, 6]
    assert len(rows) <= 6 and sum(len(json.dumps(r,ensure_ascii=False).encode()) for r in rows) <= memory.ANSWERS_BYTES
    assert client.get('/api/workouts').json()['items'] == before
    assert recall('上次平板杠铃卧推')[0]['sources'][0]['id'] == new
    assert len(recall('近1周平板杠铃卧推表现')[0]['value']['visits']) == 1
    assert recall('前天平板杠铃卧推表现')[0]['sources'][0]['id'] == new
    assert not recall(sections={'recalled_memory', 'nutrition'})


@pytest.mark.parametrize('options,hint', [
    ({'pain': True}, '不适'), ({'equipment': 'other'}, '口径'),
    ({'weight': 45}, '口径'), ({'rpe': 9}, '疲劳'), ({}, '次数减少'),
])
def test_conservative_hints(options, hint):
    add_session('reference-first', 4, 8)
    add_session('reference-second', 1, 6, **options)
    value = recall()[0]['value']
    assert hint in value['coaching_hint']
    if 'equipment' in options or 'weight' in options:
        assert 'reps_change' not in value


def test_forgotten_and_old_sources():
    old = add_session('reference-long-ago', 45, 6)
    new = add_session('reference-yesterday', 1, 7, pain=True)
    assert client.delete('/api/coach/memories/session-workout-' + new).status_code == 200
    rows = recall()
    assert new not in json.dumps(rows)
    assert rows[0]['sources'] == [memory.source('workout', old)]
    assert '距今较久' in rows[0]['value']['coaching_hint']
    assert not any(r['domain']=='training' for r in recall('近2周平板杠铃卧推表现'))


def test_dated_weeks():
    day = date(2026, 1, 3)
    assert memory.domain_range('过去2周', day) == (date(2025, 12, 21), day)
    assert memory.domain_range('最近两周', day) == (date(2025, 12, 21), day)
    assert memory.domain_range('过去0周', day) == (None, None)


def test_agent_receives_scoped_reference_without_creating_actions(monkeypatch):
    from backend.tests.agent_support import final_message
    seen = []

    async def fake(messages, tools, **kwargs):
        seen.append(messages)
        return final_message('先确认近期状态与器械。')

    monkeypatch.setattr(module.ai_planner, 'tool_turn', fake)
    add_session('reference-agent-old', 5, 7)
    add_session('reference-agent-new', 2, 5)
    response = client.post('/api/agent/runs', json={
        'message': '最近两周平板杠铃卧推下次能加重吗', 'request_id': 'reference-agent-test'})
    assert response.status_code == 200
    assert response.json()['status'] == 'completed'
    assert 'coaching_hint' in seen[0][0]['content']
    context = json.loads(seen[0][1]['content'])['context']
    assert context['recalled_memory'][0]['value']['reps_change'] == -2
    assert 'nutrition' not in context
    with module.connection() as db:
        assert not db.records('agent_action')
        assert not db.records('plan')
        assert len(db.records('workout')) == 2


def test_multi_exercise_comparison_never_joins_variants():
    add_session('reference-compare', 2, 6)
    rows = recall('平板杠铃卧推和上斜杠铃卧推怎么练')
    assert not any(row['type'] == 'reference' for row in rows)


def test_shorthand_limits_sessions_before_recency_cutoff_and_keeps_variants(monkeypatch):
    def session(i, *movements):
        return {'id': str(i), 'day': module.nutrition_today().isoformat(), 'source': 'manual',
                'exercises': [{'name': name, 'exercise_id': key, 'sets': [
                    {'weight_kg': 30, 'reps': 6, 'rpe': 8, 'pain': False}]} for key, name in movements]}

    bench = ('bench', '平板杠铃卧推')
    squat = ('squat', '高杠杠铃深蹲')
    other = ('low', '低杠杠铃深蹲')
    rows = [session(i, bench) for i in range(21)] + [session(21, bench, squat), session(22, other)]
    monkeypatch.setattr(memory.workouts, 'history', lambda db: rows)
    with module.connection() as db:
        def focus(query, related=()):
            return memory.context(db, {}, {}, query, related, allowed_domains={'training'})

        found = focus('上次深蹲记录里感觉吃力吗')
        assert found[0]['sources'][0]['id'] == '21'
        assert {e['exercise_id'] for row in found for e in row['value']['exercises']} == {'squat', 'low'}
        assert not focus('上次哑铃卧推')
        assert not any(row['type'] == 'reference' for row in focus('深蹲下次能加重吗'))
        assert {e['exercise_id'] for row in focus('低杠深蹲记录') for e in row['value']['exercises']} == {'low'}
        mixed = focus('平板杠铃卧推和深蹲对比', [{'id': 'bench'}])
        assert not any(row['type'] == 'reference' for row in mixed)
        assert [row['sources'][0]['id'] for row in mixed[:2]] == ['0', '21']


def test_performance_reference_obeys_forgetting_and_window():
    oldest = add_session('long-compare-one', 16, 6)
    add_session('long-compare-two', 8, 6)
    add_session('long-compare-three', 0, 6)
    row = recall('平板杠铃卧推是不是停滞了')[0]
    assert row['value']['performance']['state'] == 'steady'
    assert len(row['sources']) == 3
    assert 'performance' not in recall('近2周平板杠铃卧推表现')[0]['value']
    assert client.delete('/api/coach/memories/session-workout-' + oldest).status_code == 200
    assert 'performance' not in recall('平板杠铃卧推表现')[0]['value']


def test_older_discomfort_overrides_recent_flat_hint_and_caps_sources():
    add_session('long-compare-outside', 21, 6)
    add_session('long-compare-pain', 16, 6, pain=True)
    for age in (12, 6, 0):
        add_session('recent-compare-' + str(age), age, 6)
    row = recall('平板杠铃卧推趋势')[0]
    assert len(row['sources']) == 4
    assert row['value']['performance']['state'] == 'discomfort'
    assert '不适' in row['value']['coaching_hint']
    assert len(json.dumps(row, ensure_ascii=False).encode()) <= memory.ANSWERS_BYTES
