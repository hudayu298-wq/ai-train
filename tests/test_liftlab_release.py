import datetime as dt
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scripts import liftlab_release as release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.sha = "a" * 40
        tag = "liftlab-deploy-" + self.sha[:12] + "-20261221"
        stamp = "2026-12-21T10:00:00Z"
        self.now = dt.datetime.fromisoformat(stamp).timestamp()
        self.item = dict(id=123, name=tag, tag_name=tag, author=dict(id=release.OWNER),
                         draft=False, published_at=stamp, updated_at=stamp)

    def test_owner_only(self):
        self.assertEqual(release.parse_request(self.item, self.now)[:2], (123, "deploy"))
        for change in [dict(author=dict(id=1)), dict(draft=True), dict(name="release"),
                       dict(updated_at="2026-12-21T10:00:01Z"), dict(tag_name="../"),
                       dict(name="v1", tag_name="v1")]:
            self.assertIsNone(release.parse_request(self.item | change, self.now))
        for when in (self.now - 1, self.now + 1800):
            self.assertIsNone(release.parse_request(self.item, when))

    def test_tag_binding_and_replay(self):
        with tempfile.TemporaryDirectory() as d, patch.object(release, "STATE", Path(d)), \
                patch.object(release.time, "time", return_value=self.now), \
                patch.object(release, "main_sha", return_value=self.sha), patch.object(release, "api") as api:
            target = dict(type="commit", sha=self.sha)
            api.side_effect = lambda path: [self.item] if path.startswith("/releases") else dict(object=target)
            self.assertEqual(release.latest(), (123, "deploy", self.sha))
            target["sha"] = "b" * 40
            with self.assertRaises(RuntimeError):
                release.latest()
            (Path(d) / "123").touch()
            self.assertIsNone(release.latest())

    @unittest.skipUnless(os.name == "posix", "Linux release symlinks")
    def test_rollback(self):
        with tempfile.TemporaryDirectory() as d, patch.object(release, "BASE", Path(d)), \
                patch.object(release, "CURRENT", Path(d) / "current"), patch.object(release, "run") as run, \
                patch.object(release, "verify_private", side_effect=RuntimeError("bad health")):
            old = Path(d) / "releases/old"
            old.mkdir(parents=True)
            new = old.with_name("new")
            new.mkdir()
            release.CURRENT.symlink_to(new, target_is_directory=True)
            with self.assertRaisesRegex(RuntimeError, "bad health"):
                release.install(Path(d), "new", old)
            self.assertEqual(release.CURRENT.resolve(), old)
            run.assert_any_call("systemctl", "restart", "liftlab.service")

    def test_protected_inputs(self):
        for path in ["backend/requirements.lock.txt", "deploy/linux/install.sh",
                     "backend/migrations/versions/new.py", "scripts/backup_data.py"]:
            self.assertTrue(release.pinned({path: "changed"}))
        for path in ["backend/../file", "backend/.env", ".env", "backend/test.pem"]:
            self.assertFalse(release.selected(path))

    def test_preflight_and_revoked_request_never_switch(self):
        with tempfile.TemporaryDirectory() as d, patch.object(release, "BASE", Path(d)), \
                patch.object(release, "CURRENT", Path(d) / "releases/old"), \
                patch.object(release, "HOME", Path(d)), patch.object(release, "STATE", Path(d)), \
                patch.object(release, "prepare", return_value={}), patch.object(release, "run"), \
                patch.object(release, "main_sha", return_value=self.sha), \
                patch.object(release, "verify_private"), patch.object(release, "install") as install:
            web = release.CURRENT / "mobile/build/web"
            web.mkdir(parents=True)
            for name in ("index.html", "main.dart.js", "flutter_bootstrap.js"):
                (web / name).touch()
            (Path(d) / "pins.json").write_text("{}")
            self.assertEqual(release.execute(self.sha, "check", None)["active"], "old")
            with self.assertRaisesRegex(RuntimeError, "request changed"):
                release.execute(self.sha, "deploy", lambda: False)
            install.assert_not_called()
            release.execute(self.sha, "deploy", lambda: True)
            install.assert_called_once()
