import json
import sys
import zipfile

import pytest

from scripts import release_private_web as web
from scripts.build_private_apk import verify_package


def test_package_identity_and_version():
    sample = ("package: name='com.liftlab.liftlab' versionCode='9' versionName='0.5.2'\n"
              "uses-permission: name='android.permission.health.READ_WEIGHT'")
    verify_package(sample, '0.5.2', '9')
    for text in (sample.replace('liftlab', 'other'), sample.replace('9', '8'),
                 sample.replace('0.5.2', '0.5.1'), sample.replace('READ_WEIGHT', 'READ_SLEEP')):
        with pytest.raises(ValueError):
            verify_package(text, '0.5.2', '9')


def test_bundle_checks_and_staging(tmp_path):
    source = tmp_path / 'source'
    (source / 'canvaskit').mkdir(parents=True)
    for name in web.CORE:
        (source / name).write_bytes(b'test')
    (source / 'index.html').write_bytes(b'<base href="/app/">')
    (source / 'version.json').write_text(json.dumps(
        dict(app_name='liftlab', version='0.5.2', build_number='9')))
    (source / 'canvaskit/canvaskit.wasm').write_bytes(b'test')
    target = tmp_path / 'test.zip'
    version, sha = web.pack(source, target)
    assert version == '0.5.2+9'
    with pytest.raises(RuntimeError, match='mismatch'):
        web.unpack(target.read_bytes(), 'invalid', tmp_path / 'bad')
    assert web.unpack(target.read_bytes(), sha, tmp_path / 'new') == version
    assert (tmp_path / 'new/main.dart.js').read_bytes() == b'test'


@pytest.mark.parametrize('name', ['../outside', '/root', 'assets/.env', 'assets/../file', 'a\\file'])
def test_unsafe_web_entry_rejected(tmp_path, name):
    archive = tmp_path / 'bad.zip'
    with zipfile.ZipFile(archive, 'w') as z:
        z.writestr(name, 'data')
    payload = archive.read_bytes()
    with pytest.raises(RuntimeError, match='invalid path'):
        web.unpack(payload, web.digest(payload), tmp_path / 'stage')


@pytest.mark.skipif(not sys.platform.startswith('linux'), reason='Linux deployment target')
def test_atomic_web_update_and_rollback(tmp_path):
    live, staged = tmp_path / 'live', tmp_path / 'staged'
    for folder, data in ((live, 'old'), (staged, 'new')):
        folder.mkdir()
        (folder / 'index.html').write_text(data)

    def fail(folder):
        assert (folder / 'index.html').read_text() == 'new'
        raise RuntimeError('private check failed')

    with pytest.raises(RuntimeError, match='private check failed'):
        web.switch(live, staged, fail)
    assert (live / 'index.html').read_text() == 'old'
    web.switch(live, staged, lambda folder: None)
    assert (live / 'index.html').read_text() == 'new'
    assert (staged / 'index.html').read_text() == 'old'


@pytest.mark.parametrize('apply', [True, False])
def test_workstation_uses_pinned_host_and_explicit_apply(tmp_path, monkeypatch, apply):
    from scripts import send_private_web as sender
    from pathlib import Path
    calls = []
    monkeypatch.setattr(Path, 'home', lambda: tmp_path)
    (tmp_path / '.ssh').mkdir()
    (tmp_path / '.ssh/liftlab_huawei_ed25519').touch()
    archive = tmp_path / 'test.zip'
    archive.write_bytes(b'test')
    monkeypatch.setattr(sender.subprocess, 'run', lambda cmd, **kw: calls.append(cmd))
    with pytest.raises(ValueError):
        sender.send(archive, 'bad', apply)
    assert not calls
    sender.send(archive, web.digest(b'test'), apply)
    assert [c[0] for c in calls] == ['ssh', 'scp', 'scp', 'ssh']
    assert all('StrictHostKeyChecking=yes' in c for c in calls)
    assert sender.ACTIVE in calls[0][-1]
    assert ('--apply' in calls[-1][-1]) == apply
