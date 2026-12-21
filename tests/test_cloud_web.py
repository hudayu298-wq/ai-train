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
