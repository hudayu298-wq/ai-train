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
                 '/api/nutrition-guidance/calibration', '/api/online-coaching/orders'):
        if client.get(path).status_code != 401:
            raise RuntimeError('Unexpected unauthenticated response: ' + path)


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
            finally:
                server.should_exit = True
                worker.join(30)
                if worker.is_alive():
                    raise RuntimeError('Local test listener did not stop')
    print('Local HTTP checks passed and listener stopped.')


if __name__ == '__main__':
    main()
