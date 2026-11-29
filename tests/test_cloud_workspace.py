"""Cloud dev commands must never inherit a workstation's production settings."""
from pathlib import Path
import argparse
import pytest
import io
import json

from scripts import cloud_workspace as cloud


def test_cloud_preview_rejects_reserved_system_ports():
    assert cloud.preview_port('3000') == 3000
    for port in cloud.RESERVED_PORTS:
        with pytest.raises(argparse.ArgumentTypeError):
            cloud.preview_port(str(port))


def test_flutter_setup_rejects_bad_archive_and_uses_official_index(monkeypatch, tmp_path):
    monkeypatch.setattr(cloud, 'STATE', tmp_path)
    monkeypatch.setattr(cloud.platform, 'system', lambda: 'Linux')
    monkeypatch.setattr(cloud.platform, 'machine', lambda: 'x86_64')
    incomplete = tmp_path / 'flutter/bin/flutter'
    incomplete.parent.mkdir(parents=True)
    incomplete.write_text('incomplete extraction', encoding='utf-8')
    release = {'version': cloud.FLUTTER_VERSION, 'channel': 'stable', 'hash': cloud.FLUTTER_REVISION,
               'sha256': cloud.FLUTTER_LINUX_SHA256, 'archive': 'stable/linux/test.tar.xz'}
    def metadata(url, timeout):
        assert url == 'https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json'
        return io.BytesIO(json.dumps({'releases': [release]}).encode())
    monkeypatch.setattr(cloud.urllib.request, 'urlopen', metadata)
    monkeypatch.setattr(cloud.urllib.request, 'urlretrieve', lambda url, path: path.write_bytes(b'corrupted archive'))
    with pytest.raises(RuntimeError, match='checksum mismatch'):
        cloud.install_flutter()
    assert not (tmp_path / 'flutter-linux.tar.xz').exists()
    saved = list(tmp_path.glob('flutter-incomplete-*/bin/flutter'))
    assert len(saved) == 1 and saved[0].read_text() == 'incomplete extraction'


def test_cloud_commands_mask_database_credentials_and_external_side_effects(monkeypatch, tmp_path):
    monkeypatch.setattr(cloud, 'STATE', tmp_path)
    for key in ('DATABASE_URL', 'AUTH_SECRET', 'AI_API_KEY', 'SMTP_PASSWORD', 'WECHAT_APP_SECRET', 'REDIS_URL'):
        monkeypatch.setenv(key, 'synthetic-sensitive-value')
    env = cloud.environment(test=True)
    assert env['APP_ENV'] == 'test' and env['DATABASE_URL'] == ''
    assert all(env[key] == '' for key in ('AUTH_SECRET', 'AI_API_KEY', 'SMTP_PASSWORD', 'WECHAT_APP_SECRET', 'REDIS_URL'))
    assert Path(env['FIT_DATA_DIR']).is_relative_to(tmp_path)
    assert env['REDIS_CACHE_ENABLED'] == 'false'
    assert env['REGISTRATION_OPEN'] == 'false'


def test_real_ai_opt_in_only_passes_model_configuration(monkeypatch):
    monkeypatch.setenv('AI_API_KEY', 'synthetic-model-key')
    monkeypatch.setenv('DATABASE_URL', 'synthetic-production-db')
    monkeypatch.setenv('SMTP_PASSWORD', 'synthetic-mail-key')
    assert cloud.environment()['AI_API_KEY'] == ''
    env = cloud.environment(real_ai=True)
    assert env['AI_API_KEY'] == 'synthetic-model-key'
    assert env['DATABASE_URL'] == '' and env['SMTP_PASSWORD'] == ''
