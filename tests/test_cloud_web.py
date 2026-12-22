import httpx
import pytest

from scripts.check_cloud_web import check_surface


@pytest.mark.parametrize('fault', [None, 'base', 'response', 'private', 'script_type', 'gateway'])
def test_cloud_web_checks_fail_closed(tmp_path, fault):
    html = b'<base href="/app/"><script src="flutter_bootstrap.js"></script>'
    files = {'index.html': html.replace(b'/app/', b'/') if fault == 'base' else html,
             'flutter_bootstrap.js': b'bootstrap', 'main.dart.js': b'main'}
    for name, data in files.items():
        (tmp_path / name).write_bytes(data)

    def respond(request):
        path = request.url.path
        if path == '/api/health':
            return httpx.Response(502 if fault == 'gateway' else 200, json={'status': 'ok'})
        if path == '/':
            return httpx.Response(307, headers={'location': '/app/'})
        if path.startswith('/api/'):
            return httpx.Response(200 if fault == 'private' else 401)
        data = files[path[5:] or 'index.html']
        if fault == 'response' and path.endswith('main.dart.js'):
            data = html
        return httpx.Response(200, content=data, headers={
            'content-type': 'text/html' if fault == 'script_type' else 'application/javascript'})

    with httpx.Client(base_url='http://test', transport=httpx.MockTransport(respond)) as client:
        if fault:
            with pytest.raises(RuntimeError):
                check_surface(client, tmp_path)
        else:
            check_surface(client, tmp_path)


@pytest.mark.parametrize('fault', [None, 'extra', 'missing', 'calendar', 'history', 'fuel', 'duplicate', 'followup'])
def test_training_snapshot_rejects_inconsistent_views(fault):
    from scripts.check_cloud_web import verify_training_snapshot

    day = '2026-12-22'
    banner = dict(kind='advance', title='下一周', day=day, completed=1, total=1, sets=1)
    detail = {**banner, 'personal': {'evaluation': {'current': {'sets': 1}}},
              'followups': [{'topic': 'after'}]}
    calendar = dict(today=day, done=1, recorded=1, total=1)
    report = dict(through=day, stats=dict(sets=1, sessions=1), days=[dict(day=day, sets=1, reps=5)])
    fuel = dict(day=day, trained=True)
    decisions = {'items': [{'exercise_id': 'bench'}]}
    if fault == 'extra':
        banner['personal'] = detail['personal']
    elif fault == 'missing':
        report['days'] = []
    elif fault == 'calendar':
        calendar['recorded'] = 0
    elif fault == 'history':
        decisions['items'][0]['exercise_id'] = 'another'
    elif fault == 'fuel':
        fuel['macros'] = {}
    elif fault == 'duplicate':
        report['stats']['sessions'] = 2
    elif fault == 'followup':
        detail['followups'] = []
    args = (detail, banner, calendar, report, fuel, decisions)
    if fault:
        with pytest.raises(RuntimeError):
            verify_training_snapshot(*args, recorded=True)
    else:
        verify_training_snapshot(*args, recorded=True)
