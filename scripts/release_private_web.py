"""Publish only the Flutter Web tree on the existing Ubuntu host. No API restart."""
import argparse
import ctypes
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

HOST = 'lianban-test.tail33f536.ts.net'
CURRENT = Path('/opt/liftlab/current')
CORE = ('index.html', 'flutter_bootstrap.js', 'main.dart.js', 'version.json')
LIMIT = 256 * 1024**2


def require(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def validate(root):
    for name in CORE:
        require((root / name).stat().st_size > 0, name)
    require(b'<base href="/app/">' in (root / 'index.html').read_bytes(), 'incorrect base')
    require((root / 'canvaskit/canvaskit.wasm').is_file(), 'missing local renderer')
    version = json.loads((root / 'version.json').read_text())
    require(version['app_name'] == 'liftlab', 'wrong app')
    return version['version'] + '+' + version['build_number']


def pack(root, target):
    version = validate(root)
    with zipfile.ZipFile(target, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=3) as bundle:
        for path in sorted(root.rglob('*')):
            require(not path.is_symlink(), 'unexpected symlink')
            if path.is_file() and path.name != '.last_build_id':
                rel = path.relative_to(root)
                require(not any(part.startswith('.') for part in rel.parts), 'unexpected hidden file')
                require(path.suffix.lower() not in ('.key', '.pem', '.db', '.p12', '.jks'), 'unexpected file')
                bundle.write(path, rel.as_posix())
    return version, digest(target.read_bytes())


def unpack(payload, sha, stage):
    require(digest(payload) == sha, 'archive mismatch')
    with zipfile.ZipFile(io.BytesIO(payload)) as bundle:
        require(sum(i.file_size for i in bundle.infolist()) <= LIMIT, 'oversized bundle')
        for entry in bundle.infolist():
            name = entry.filename
            require(not entry.is_dir() and '\\' not in name and
                    all(part and not part.startswith('.') for part in name.split('/')), 'invalid path')
            dest = stage / name
            require(dest.resolve().is_relative_to(stage.resolve()), 'path outside staging area')
            dest.parent.mkdir(parents=True, exist_ok=True)
            with dest.open('xb') as stream:
                stream.write(bundle.read(entry))
    return validate(stage)


def exchange(a, b):
    # Linux renameat2(RENAME_EXCHANGE). A failed syscall leaves both trees untouched.
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renameat2(-100, os.fsencode(a), -100, os.fsencode(b), 2):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


def switch(live, staged, check):
    exchange(live, staged)
    try:
        check(live)
    except BaseException:
        exchange(live, staged)
        raise


def verify(live):
    ip = subprocess.check_output(['tailscale', 'ip', '-4'], text=True, timeout=15).strip()
    for path in ['api/health', 'api/profile', *['app/' + ('' if f == 'index.html' else f) for f in CORE]]:
        output = subprocess.check_output([
            'curl', '-sS', '--max-time', '30', '--socks5', '127.0.0.1:1055',
            '--resolve', f'{HOST}:443:{ip}', '-w', '%{http_code}', f'https://{HOST}/{path}'])
        body, code = output[:-3], output[-3:]
        require(code == (b'401' if path == 'api/profile' else b'200'), path)
        if path.startswith('app/'):
            require(body == (live / (path[4:] or 'index.html')).read_bytes(), 'stale ' + path)
        elif path == 'api/health':
            require(json.loads(body)['status'] == 'ok', 'unhealthy API')


def publish(args):
    import fcntl
    import grp
    with Path('/var/lib/liftlab-release/lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        release = CURRENT.resolve(strict=True)
        require(release.parent == Path('/opt/liftlab/releases') and release.name == args.active,
                'active release mismatch')
        live = release / 'mobile/build/web'
        require(live.resolve(strict=True) == live, 'unexpected web path')
        verify(live)
        require(args.archive.stat().st_size <= LIMIT, 'archive too large')
        stage = Path(tempfile.mkdtemp(prefix='web-backup-', dir=live.parent))
        version = unpack(args.archive.read_bytes(), args.sha256, stage)
        gid = grp.getgrnam('liftlab').gr_gid
        for path in [stage, *stage.rglob('*')]:
            os.chown(path, 0, gid)
            path.chmod(0o750 if path.is_dir() else 0o640)
        require(CURRENT.resolve() == release, 'release changed')
        if args.apply:
            switch(live, stage, verify)
            print('Verified', version, 'previous Web retained at', stage)
        else:
            print('Preflight only', version, 'staged at', stage)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('--active', required=True, help='Expected backend release directory name')
    parser.add_argument('--sha256', required=True)
    parser.add_argument('--apply', action='store_true')
    publish(parser.parse_args())
