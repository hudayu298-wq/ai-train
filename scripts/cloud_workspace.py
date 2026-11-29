"""Reproducible Codex Cloud development workspace; never imports local secrets."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import urllib.request
from uuid import uuid4

ROOT = Path(__file__).resolve().parent.parent
STATE = ROOT / '.tools/codex-cloud'
FLUTTER_VERSION = '3.47.7'
FLUTTER_REVISION = 'abaf9c523780a608bd46686fd5e53740a07077f8'
FLUTTER_LINUX_SHA256 = 'af7455f540df951184c7953fbe3cf884766e7541dacf8571f9f582db03dd6230'
RESERVED_PORTS = {22, 8000, 8001, 8080, 8081, 8082, 8083, 8085, 9222, 31460, 50002}


def preview_port(value):
    port = int(value)
    if not 1024 <= port <= 65535 or port in RESERVED_PORTS:
        raise argparse.ArgumentTypeError('Choose an unreserved Cloud HTTP preview port, normally 3000')
    return port


def environment(*, test=False, real_ai=False):
    env = os.environ.copy()
    # Explicit empty keys prevent python-dotenv from loading a workstation .env.
    for line in (ROOT / '.env.example').read_text(encoding='utf-8').splitlines():
        if line and not line.startswith('#') and '=' in line:
            key = line.split('=', 1)[0]
            env[key] = ''
    if real_ai:
        for key in ('AI_API_KEY', 'AI_BASE_URL', 'AI_MODEL', 'VISION_API_KEY', 'VISION_BASE_URL', 'VISION_MODEL'):
            env[key] = os.environ.get(key, '')
    env.update(APP_ENV='test' if test else 'development', DATABASE_URL='',
               FIT_DATA_DIR=str(STATE / ('test-data' if test else 'preview-data')),
               REGISTRATION_OPEN='false', REDIS_CACHE_ENABLED='false', REDIS_URL='',
               AGENT_ROUTING_MODE='rules', KNOWLEDGE_RETRIEVAL_MODE='bm25',
               KNOWLEDGE_MODEL_DIR=str(STATE / 'models'), KNOWLEDGE_CPU_THREADS='1',
               PYTHONUTF8='1', PYTHONDONTWRITEBYTECODE='1')
    return env


def python_path():
    return STATE / 'venv' / ('Scripts/python.exe' if os.name == 'nt' else 'bin/python')


def run(args, **kwargs):
    subprocess.run([str(a) for a in args], cwd=ROOT, check=True, **kwargs)


def checksum(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(2 * 1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def install_flutter():
    """Resolve the pinned release from the official manifest and verify its SHA."""
    if platform.system() != 'Linux' or platform.machine() not in ('x86_64', 'AMD64'):
        raise RuntimeError('Automatic Flutter setup targets Linux x86_64 cloud environments')
    sdk = STATE / 'flutter'
    if (sdk / 'bin/cache/dart-sdk/bin/dart').exists():
        try:
            info = json.loads(subprocess.check_output([str(sdk / 'bin/flutter'), '--version', '--machine'], text=True))
        except (subprocess.CalledProcessError, OSError, ValueError):
            info = None
        if info:
            if info['frameworkVersion'] == FLUTTER_VERSION and info['frameworkRevision'] == FLUTTER_REVISION:
                return sdk / 'bin/flutter'
            raise RuntimeError('Existing cloud Flutter differs from the pinned version; use a fresh cloud setup')
    if sdk.exists():
        incomplete = STATE / ('flutter-incomplete-' + uuid4().hex)
        assert sdk.resolve().is_relative_to(STATE.resolve()) and incomplete.resolve().is_relative_to(STATE.resolve())
        sdk.rename(incomplete)  # Preserve interrupted extraction for diagnosis.
    base = 'https://storage.googleapis.com/flutter_infra_release/releases'
    with urllib.request.urlopen(base + '/releases_linux.json', timeout=60) as response:
        releases = json.load(response)['releases']
    release = next((r for r in releases if r['version'] == FLUTTER_VERSION and r['channel'] == 'stable'
                    and r.get('dart_sdk_arch', 'x64') == 'x64'), None)
    if not release or release['hash'] != FLUTTER_REVISION or release['sha256'] != FLUTTER_LINUX_SHA256:
        raise RuntimeError('Pinned Flutter release metadata mismatch; do not silently upgrade')
    archive = STATE / 'flutter-linux.tar.xz'
    if not archive.is_file() or checksum(archive) != release['sha256']:
        urllib.request.urlretrieve(base + '/' + release['archive'], archive)
    if checksum(archive) != release['sha256']:
        archive.unlink()
        raise RuntimeError('Flutter official archive checksum mismatch')
    # Python's data filter rejects archive traversal and unsafe link targets.
    import tarfile
    staging = STATE / ('flutter-extract-' + uuid4().hex)
    staging.mkdir()
    assert staging.resolve().is_relative_to(STATE.resolve())
    with tarfile.open(archive) as bundle:
        bundle.extractall(staging, filter='data')
    (staging / 'flutter').rename(sdk)
    staging.rmdir()
    archive.unlink()
    flutter = sdk / 'bin/flutter'
    run([flutter, '--disable-analytics'])
    return flutter


def setup(args):
    STATE.mkdir(parents=True, exist_ok=True)
    version = json.loads(subprocess.check_output([args.python, '-c',
        'import sys,json;print(json.dumps(list(sys.version_info[:2])))'], text=True))
    if version != [3, 12]:
        raise RuntimeError('Use Python 3.12 to match the validated backend lock')
    if not python_path().exists():
        run([args.python, '-m', 'venv', STATE / 'venv'])
    run([python_path(), '-m', 'pip', 'install', '-r', ROOT / 'backend/requirements.lock.txt'])
    run([python_path(), '-m', 'pip', 'check'])
    if not args.no_models:
        run([python_path(), ROOT / 'scripts/download_retrieval_models.py', '--directory', STATE / 'models'], env=environment())
        run([sys.executable, __file__, 'check-models'])
    if args.flutter:
        flutter = install_flutter()
        run([flutter, 'config', '--enable-web'])
        subprocess.run([str(flutter), 'pub', 'get', '--enforce-lockfile'], cwd=ROOT / 'mobile', check=True)
    (STATE / 'setup.json').write_text(json.dumps({
        'python': '3.12', 'flutter': FLUTTER_VERSION if args.flutter else None,
        'models_prepared': not args.no_models, 'production_database': False,
        'real_ai_credentials_copied': False}, indent=2), encoding='utf-8')
    print('Cloud dependencies prepared. Run test, check-models or seed-preview next.')


def seed_preview():
    code = '''
import json,os,secrets
from pathlib import Path
from sqlalchemy import select
from backend import runtime,auth,database as d
runtime.initialize()
email='cloud-demo@example.test'
with d.get_engine(runtime.DB).begin() as conn:
    existing=conn.execute(select(d.users.c.id).where(d.users.c.email==email)).first()
    if not existing:
        password=secrets.token_urlsafe(24)
        auth.new_user(conn,email,auth.passwords.hash(password),'Cloud demo - synthetic data')
        target=Path(os.environ['FIT_DATA_DIR'])/'preview-login.json'
        target.write_text(json.dumps({'email':email,'password':password}),encoding='utf-8')
        target.chmod(0o600)
print('Synthetic preview ready; credentials are in preview-data/preview-login.json (not printed).')
'''
    run([python_path(), '-c', code], env=environment())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    install = sub.add_parser('setup')
    install.add_argument('--python', default='python3.12')
    install.add_argument('--no-models', action='store_true')
    install.add_argument('--flutter', action='store_true')
    tests = sub.add_parser('test')
    tests.add_argument('paths', nargs='*', default=['backend', 'tests'])
    sub.add_parser('check-models')
    sub.add_parser('seed-preview')
    serve = sub.add_parser('serve')
    serve.add_argument('--real-ai', action='store_true')
    serve.add_argument('--host', choices=['127.0.0.1', '0.0.0.0'], default='127.0.0.1')
    serve.add_argument('--port', type=preview_port, default=3000)
    args = parser.parse_args()
    if args.command == 'setup':
        setup(args)
    elif args.command == 'test':
        STATE.mkdir(parents=True, exist_ok=True)
        run([python_path(), '-m', 'pytest', *args.paths, '-q', '--tb=short',
             '--junitxml=' + str(STATE / 'tests.xml')], env=environment(test=True))
    elif args.command == 'check-models':
        run([python_path(), '-c', '''
import math
from backend.services import retrieval_inference as r
vectors=r.embed(['training knowledge smoke check'],query=True)
scores=r.rerank('training',['training knowledge smoke check'])
assert len(vectors)==1 and len(vectors[0])==512 and len(scores)==1
assert all(math.isfinite(x) for x in vectors[0]+scores)
print('Pinned embedding and reranker integrity + real CPU inference passed (not a quality evaluation).')
'''], env=environment())
    elif args.command == 'seed-preview':
        seed_preview()
    else:
        run([python_path(), '-m', 'uvicorn', 'backend.app:app', '--host', args.host, '--port', str(args.port)],
            env=environment(real_ai=args.real_ai))


if __name__ == '__main__':
    main()
