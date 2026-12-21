"""Check tool selection without opening any database."""
import os
from pathlib import Path

import pytest

from scripts import run_postgres_acceptance as audit


def test_missing_local_tool_is_not_replaced_by_a_download(tmp_path, monkeypatch):
    monkeypatch.setattr(audit, 'setup', lambda: pytest.fail('unexpected download'))
    with pytest.raises(ValueError, match='Missing PostgreSQL tool'):
        audit.postgres_tools(tmp_path)


@pytest.mark.parametrize('dump_version', ['16.2', '16.3', '15.4'])
def test_require_matching_pg16_tools(tmp_path, monkeypatch, dump_version):
    suffix = '.exe' if os.name == 'nt' else ''
    for name in ('postgres', 'initdb', 'pg_ctl', 'pg_dump', 'pg_restore'):
        tool = tmp_path / (name + suffix)
        tool.touch(mode=0o700)

    def version(args, **kwargs):
        executable = Path(args[0])
        assert executable.parent == tmp_path.resolve() and args[1:] == ['--version']
        release = dump_version if executable.stem == 'pg_dump' else '16.2'
        return f'{executable.stem} (PostgreSQL) {release} (test)'

    monkeypatch.setattr(audit.subprocess, 'check_output', version)
    if dump_version != '16.2':
        with pytest.raises(ValueError, match='matching PostgreSQL 16'):
            audit.postgres_tools(tmp_path)
    else:
        directory, tools, selected = audit.postgres_tools(tmp_path)
        assert selected == dump_version and directory == tmp_path.resolve()
        assert tools['pg_ctl'] == directory / ('pg_ctl' + suffix)
