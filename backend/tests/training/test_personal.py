from datetime import timedelta

import pytest

from backend.tests.support import client, module, complete_strength_profile, _progress_plan, _plan_workout
from backend.modules.training.personal import evaluate

PATH = '/api/training/guidance'
SETTINGS = '/api/training-settings'


@pytest.fixture
def active():
    complete_strength_profile()
    return _progress_plan()


def read():
    r = client.get(PATH)
    assert r.status_code == 200 and r.headers['cache-control'] == 'no-store'
    return r.json()['personal']


def choose(action, view=None, **kwargs):
    return client.post(PATH + '/personal', json={'action': action, 'revision': (view or read())['revision']}, **kwargs)


def test_daily_replacement_clear_and_owner(active):
    first = read()
    assert choose('adopted', first).status_code == 200
    assert choose('fast', first).status_code == 409
    assert choose('fast').status_code == 200
    view = read()
    assert view['counts'] == {'fast': 1, 'skipped': 0, 'adopted': 0} and not view['offer']
    assert choose('tighten', view).status_code == 409
    with module.connection() as db:
        other = module.auth.new_user(db.conn, name='other')
        token = module.auth.create_session(db.conn, other, 'test')['access_token']
        assert not db.records('workout')
    assert choose('undo', view, headers={'Authorization': 'Bearer ' + token}).status_code == 409
    assert choose('undo', view).status_code == 200
    assert not read()['has_history']
    assert choose('skipped').status_code == 200
    assert choose('clear').status_code == 200
    assert not read()['has_history']


def test_confirm_only_tightens_and_rechecks_settings(active, monkeypatch):
    today = module.workouts.today()
    assert choose('fast').status_code == 200
    monkeypatch.setattr(module.workouts, 'today', lambda: today + timedelta(days=1))
    assert choose('fast').status_code == 200
    previous = read()
    assert previous['offer']
    prefs = client.get(SETTINGS).json()
    assert prefs['min_sessions'] == 2
    changed = {**prefs, 'mode': 'reps', 'rpe_ceiling': 7}
    assert client.put(SETTINGS, json=changed).status_code == 200
    assert choose('tighten', previous).status_code == 409
    assert choose('tighten').status_code == 200
    assert client.get(SETTINGS).json() == {**changed, 'min_sessions': 3}
    assert not read()['offer']
    assert len(client.get('/api/plans').json()) == 1
    monkeypatch.setattr(module.workouts, 'today', lambda: today + timedelta(days=28))
    assert read()['counts']['fast'] == 1


def test_style_and_revised_advice(active):
    assert choose('brief').status_code == 200
    assert read()['style'] == 'brief'
    assert 'personal' not in client.get(PATH + '?include_checkin=true').json()
    assert choose('adopted').status_code == 200
    old = read()
    assert old['today_vote'] == 'adopted'
    _plan_workout(active, 'personal-revised', pain=True)
    assert choose('explain', old).status_code == 409
    current = read()
    assert current['has_today'] and not current['today_vote']
    assert current['evaluation']['current']['pain'] == 1
    assert '暂停' in current['evaluation']['advice']
    assert client.get(PATH).json()['kind'] == 'pause'


def test_comparison_windows_and_setup():
    today = module.workouts.today()
    def row(age, weight, device='A', **extra):
        return {'day': (today - timedelta(days=age)).isoformat(), 'exercises': [
            {'exercise_id': 'bench', 'equipment_id': device, 'sets': [
                {'weight_kg': weight, 'rpe': 7, 'reps': 5}]}], **extra}
    rows = [row(0, 45), row(27, 42), row(28, 40), row(55, 38), row(56, 35),
            row(-1, 70), row(0, 90, source='legacy')]
    view = evaluate(rows, today)
    assert view['current']['days'] == view['previous']['days'] == 2
    assert view['matches'][0]['delta_kg'] == 5
    assert not evaluate([row(1, 55), row(29, 50, 'B')], today)['matches']
    assert '时长' in evaluate([row(a, 40, completion_reason='time') for a in (1, 2)], today)['advice']
