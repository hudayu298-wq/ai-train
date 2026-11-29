"""Regression checks for module boundaries and publication source coverage."""
import ast
import os
from pathlib import Path
import subprocess
import sys

from backend.services import prompt_registry

ROOT = Path(__file__).resolve().parent


def test_nutrition_does_not_import_http_entry_or_legacy_module():
    for path in (ROOT / 'modules/nutrition').glob('*.py'):
        tree = ast.parse(path.read_text(encoding='utf-8'))
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                assert not any(n.name.split('.')[-1] in {'app', 'bootstrap', 'legacy_api'} for n in node.names), path
            if isinstance(node, ast.ImportFrom):
                assert (node.module or '').split('.')[-1] not in {'app', 'bootstrap', 'legacy_api'}, path
                assert not any(n.name in {'app', 'bootstrap', 'legacy_api'} for n in node.names), path


def test_nested_business_code_and_prompt_changes_invalidate_fingerprint(tmp_path, monkeypatch):
    monkeypatch.setattr(prompt_registry, 'ROOT', tmp_path)
    nested = tmp_path / 'modules/nutrition/service.py'
    nested.parent.mkdir(parents=True)
    nested.write_text('value = 1\n', encoding='utf-8')
    original = prompt_registry.runtime_fingerprint()
    nested.write_text('value = 2\n', encoding='utf-8')
    changed = prompt_registry.runtime_fingerprint()
    assert original != changed
    prompt = tmp_path / 'prompts/coaches/steady.md'
    prompt.parent.mkdir(parents=True)
    prompt.write_text('new instruction', encoding='utf-8')
    assert prompt_registry.runtime_fingerprint() != changed
    tests = tmp_path / 'tests/nutrition/support.py'
    tests.parent.mkdir(parents=True)
    before = prompt_registry.runtime_fingerprint()
    tests.write_text('synthetic test helper', encoding='utf-8')
    assert prompt_registry.runtime_fingerprint() == before


def test_runtime_import_does_not_initialize_storage_or_http(tmp_path):
    target = tmp_path / 'not-created'
    env = {**os.environ, 'APP_ENV': 'test', 'DATABASE_URL': '', 'FIT_DATA_DIR': str(target)}
    result = subprocess.run([sys.executable, '-c',
        'import sys; from backend import runtime; '
        'assert not runtime.DATA.exists(); '
        'assert "backend.app" not in sys.modules; '
        'assert "backend.bootstrap" not in sys.modules'],
        cwd=ROOT.parent, env=env, capture_output=True, text=True, timeout=30)
    assert result.returncode == 0, result.stderr
    assert not target.exists()
