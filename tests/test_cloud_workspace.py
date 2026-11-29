"""Cloud dev commands must never inherit a workstation's production settings."""
from pathlib import Path
import argparse
import pytest

from scripts import cloud_workspace as cloud


def test_cloud_preview_rejects_reserved_system_ports():
    assert cloud.preview_port('3000') == 3000
    for port in cloud.RESERVED_PORTS:
        with pytest.raises(argparse.ArgumentTypeError):
            cloud.preview_port(str(port))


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
