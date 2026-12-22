"""Exercise the local release bundle through a temporary ASGI listener, without real accounts."""
from hashlib import sha256
from pathlib import Path
import os
import socket
import sys
import tempfile
from threading import Thread
from time import monotonic, sleep

ROOT = Path(__file__).resolve().parent.parent


def check_surface(client, web):
    health = client.get('/api/health')
    if health.status_code != 200 or health.json().get('status') != 'ok':
        raise RuntimeError('Health check failed')
    root = client.get('/')
    if root.status_code not in (302, 307) or root.headers.get('location') != '/app/':
        raise RuntimeError('Root must redirect to the Flutter web app')
    for path in ('/app/', '/app/flutter_bootstrap.js', '/app/main.dart.js'):
        response = client.get(path)
        expected = (web / (path[5:] or 'index.html')).read_bytes()
        if response.status_code != 200 or not expected or response.content != expected:
            raise RuntimeError('Missing or stale web asset: ' + path)
        if path == '/app/':
            if b'<base href="/app/">' not in expected or b'flutter_bootstrap.js' not in expected:
                raise RuntimeError('Invalid Flutter base path or bootstrap reference')
        elif 'javascript' not in response.headers.get('content-type', ''):
            raise RuntimeError('Incorrect script content type: ' + path)
        print(path, len(expected), sha256(expected).hexdigest())
    for path in ('/api/profile', '/api/training/calendar', '/api/training/guidance',
                 '/api/training/guidance?compact=true', '/api/training/decisions', '/api/training/fuel',
                 '/api/training-trends/report', '/api/nutrition-guidance/calibration', '/api/online-coaching/orders'):
        if client.get(path).status_code != 401:
            raise RuntimeError('Unexpected unauthenticated response: ' + path)


def verify_training_snapshot(detail, banner, calendar, report, fuel, decisions, *, recorded):
    """One confirmed set in a disposable account, then the same views after deletion."""
    expected = int(recorded)
    fields = ('kind', 'title', 'day', 'completed', 'total', 'sets')
    if banner != {key: detail[key] for key in fields}:
        raise RuntimeError('Training banner differs from detail or exposes extra fields')
    if not (banner['day'] == calendar['today'] == fuel['day'] == report['through']
            and banner['total'] == calendar['total'] == 1
            and banner['completed'] == calendar['done'] == calendar['recorded'] == expected
            and banner['sets'] == report['stats']['sets'] == report['stats']['sessions'] == expected
            and detail['personal']['evaluation']['current']['sets'] == expected
            and fuel['trained'] is recorded and 'macros' not in fuel):
        raise RuntimeError('Training records disagree across calendar, coaching, report or nutrition')
    daily = [(r['day'], r['sets'], r['reps']) for r in report['days']]
    movements = [r['exercise_id'] for r in decisions['items']]
    if daily != ([(banner['day'], 1, 5)] if recorded else []) or movements != (['bench'] if recorded else []):
        raise RuntimeError('Daily report or exercise review does not match confirmed workout')
    if any(c['topic'] == 'after' for c in detail['followups']) != recorded:
        raise RuntimeError('Post-workout follow-up out of sync')


def check_session(client, folder):
    """Synthetic account. Refuse to seed any existing or remote database."""
    from datetime import datetime, timedelta, timezone
    from secrets import token_urlsafe
    from backend import auth, database, runtime

    if (os.environ.get('APP_ENV') != 'test' or os.environ.get('DATABASE_URL') != ''
            or runtime.DB.resolve().parent != Path(folder).resolve()
            or client.base_url.host != '127.0.0.1'):
        raise RuntimeError('Expected a disposable local API')
    email, password = 'release-check@example.test', token_urlsafe(24)
    with database.get_engine(runtime.DB).begin() as conn:
        auth.new_user(conn, email, auth.passwords.hash(password), '合成测试')

    def call(path, body=None, method=None):
        response = client.request(method or ('GET' if body is None else 'POST'),
                                  '/api/' + path, json=body)
        if response.status_code != 200:
            raise RuntimeError(f'{path} returned HTTP {response.status_code}')
        return response.json()

    def verify(condition, step):
        if not condition:
            raise RuntimeError('Unexpected result: ' + step)

    login = call('auth/login', {'email': email, 'password': password})
    tokens = call('auth/refresh', {'refresh_token': login['refresh_token']})
    client.headers['Authorization'] = 'Bearer ' + tokens['access_token']
    verify(call('me')['id'] == login['user']['id'], 'identity')
    call('profile', {'age': 28, 'height_cm': 175, 'weight_kg': 70,
                     'sex': 'male', 'goal': 'muscle_gain', 'days': 3}, 'PUT')
    day = datetime.now(timezone(timedelta(hours=8))).date().isoformat()
    plan = call('plans', {'name': '验收计划', 'days': [{'name': '第一练', 'exercises': [
        {'exercise_id': 'bench', 'weight_kg': 40, 'sets': 1, 'reps': 5, 'rest_seconds': 90}]}]})
    workout = {'day': day, 'plan_id': plan['id'], 'plan_day': '第一练', 'completed_plan_day': True,
               'request_id': 'release-check-workout', 'exercises': [{'exercise_id': 'bench',
               'sets': [{'weight_kg': 40, 'reps': 5, 'rpe': 7, 'pain': False}]}]}
    record = call('workouts', workout)
    verify(call('workouts', workout)['id'] == record['id'], 'duplicate workout')
    def snapshot(recorded):
        detail = call('training/guidance')
        verify(detail['plan_id'] == plan['id'], 'active plan')
        for period in ('week', 'month'):
            verify_training_snapshot(detail, call('training/guidance?compact=true'),
                call('training/calendar'), call('training-trends/report?period=' + period),
                call('training/fuel'), call('training/decisions'), recorded=recorded)
        return detail

    before = snapshot(True)
    vote = {'action': 'adopted', 'revision': before['personal']['revision']}
    call('training/guidance/personal', vote)
    verify(client.post('/api/training/guidance/personal', json=vote).status_code == 409, 'stale feedback')
    voted = call('training/guidance')
    verify(voted['personal']['today_vote'] == 'adopted' and voted['revision'] == before['revision'],
           'feedback must not change training evidence')
    options = call('training/alternatives', {'exercise_id': 'bench', 'different_equipment': True})
    verify(options['items'] and all('weight_kg' not in e for e in options['items']), 'alternative weights')
    verify(call('training/guidance')['revision'] == before['revision'], 'read-only alternatives')
    call('workouts/' + record['id'], method='DELETE')
    after = snapshot(False)
    verify(after['personal']['today_vote'] is None and after['revision'] != before['revision'], 'stale suggestion')
    verify(client.post('/api/training/guidance/snooze', json={'revision': before['revision']}).status_code == 409,
           'stale snooze after source deletion')
    print('Login, refresh, profile, plan, workout retry, deletion, reports, guidance and feedback passed.')
    meal = {'day': day, 'items': [{'food_id': 'usda_168878', 'grams': 100, 'portion_source': 'weighed'},
                                   {'food_id': 'usda_168877', 'grams': 30, 'portion_source': 'estimated'}]}
    preview = call('nutrition/preview', meal)
    verify(not call('meals'), 'read-only preview')
    call('meals/batch', {**meal, 'confirmed': True, 'meal_type': 'lunch', 'request_id': 'release-check-meal'})
    verify(call('nutrition/today')['totals'] == preview['totals'], 'meal totals')
    verify(call('knowledge/search?q=&exercise_id=bench')['items'], 'bench knowledge')
    verify(call('online-coaching/orders') == [], 'empty orders')
    call('health-data/settings', {'storage_enabled': True}, 'PUT')
    state = call('health-data/import-state')
    verify(bool(state['revision']), 'import state')
    call('health-data/settings', {'storage_enabled': False}, 'PUT')
    verify(client.get('/api/health-data/import-state').status_code == 403, 'withdrawal')
    call('auth/logout', method='POST')
    for route in ('profile', 'training/guidance?compact=true', 'training/fuel', 'training/decisions'):
        verify(client.get('/api/' + route).status_code == 401, 'logout ' + route)
    print('Meal, knowledge, orders, health permissions and logout passed.')


def main():
    sys.path.insert(0, str(ROOT))
    from scripts.cloud_workspace import environment
    with tempfile.TemporaryDirectory(prefix='lianban-web-') as folder:
        os.environ.update(environment(test=True), FIT_DATA_DIR=folder)
        import httpx
        import uvicorn
        from backend.app import app
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            server = uvicorn.Server(uvicorn.Config(app, log_level='warning', access_log=False))
            worker = Thread(target=server.run, kwargs={'sockets': [sock]}, daemon=True)
            worker.start()
            try:
                deadline = monotonic() + 60
                while not server.started:
                    if not worker.is_alive() or monotonic() > deadline:
                        raise RuntimeError('Server did not become ready')
                    sleep(.1)
                with httpx.Client(base_url=f'http://127.0.0.1:{sock.getsockname()[1]}',
                                  timeout=30, trust_env=False) as client:
                    check_surface(client, ROOT / 'mobile/build/web')
                    check_session(client, folder)
            finally:
                server.should_exit = True
                worker.join(30)
                if worker.is_alive():
                    raise RuntimeError('Local test listener did not stop')
    print('Local HTTP checks passed and listener stopped.')


if __name__ == '__main__':
    main()
