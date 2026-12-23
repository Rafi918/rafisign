import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from siboot import preview_update as update


def archive(version="3.1.2"):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        z.writestr("siboot/__init__.py", 'VERSION = "%s"\n' % version)
        z.writestr("siboot/v3.py", 'from . import VERSION\ndef run(args): print(VERSION)')
        z.writestr("siboot/maintenance.py", "")
    return out.getvalue()


class Updates(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name) / "Documents"
        home = patch.object(Path, "home", return_value=self.base.parent)
        home.start()
        self.addCleanup(home.stop)
        self.launcher = self.base / "bin" / "rafiboot3"
        self.launcher.parent.mkdir(parents=True)
        self.launcher.write_bytes(b"existing")
        self.store = self.base / ".siboot" / "v3"
        self.store.mkdir(parents=True)
        self.account = self.store.parent / "account.plist"
        self.account.write_bytes(b"private")
        self.package = archive()
        self.sha = hashlib.sha256(self.package).hexdigest()
        self.record = dict(head_branch="rafiboot-v3", head_sha="a"*40, event="push", conclusion="success",
                           status="completed", path=".github/workflows/rafiboot-preview.yml",
                           repository={"id": 1478233271}, head_repository={"id": 1478233271})
        self.notes = []

    def tearDown(self):
        self.assertEqual(self.account.read_bytes(), b"private")

    def fetch(self, url, limit):
        if url == update._RUNS:
            return json.dumps({"workflow_runs": [self.record]}).encode()
        self.assertTrue(url.startswith(update._RAW.format("a"*40)))
        if url.endswith("/install3.sh"):
            return ("SHA256=" + self.sha + "\nexit 1").encode()
        self.assertTrue(url.endswith("/bin/siboot.zip"))
        return self.package

    def install(self):
        with patch.object(update, "_get", side_effect=self.fetch), patch.object(update, "VERSION", "3.0.11"):
            return update.run("update", self.notes.append)

    def test_pin_and_launch(self):
        self.assertEqual(self.install(), 0, self.notes)
        self.assertEqual(subprocess.check_output([sys.executable, "-I", str(self.launcher)]), b"3.1.2\n")
        (self.store / (self.sha + ".zip")).write_bytes(b"changed")
        result = subprocess.run([sys.executable, "-I", str(self.launcher)], capture_output=True)
        self.assertNotEqual(result.returncode, 0)

    def test_old_launcher_survives_failure(self):
        replace = os.replace
        def fail(source, dest):
            if dest == self.launcher:
                raise OSError("interrupted")
            replace(source, dest)
        with patch.object(os, "replace", side_effect=fail):
            self.assertEqual(self.install(), 1)
        self.assertEqual(self.launcher.read_bytes(), b"existing")

    def test_invalid_run_never_published(self):
        for field, value in [("head_sha", "../main"), ("head_branch", "main"), ("conclusion", "failure"),
                             ("head_repository", {"id": 5}), ("event", "pull_request")]:
            with patch.dict(self.record, {field: value}):
                self.assertEqual(self.install(), 1)
        self.assertEqual(self.launcher.read_bytes(), b"existing")

    def test_bad_digest_invalid_zip_or_downgrade(self):
        self.package = b"broken"
        self.assertEqual(self.install(), 1)
        for self.package in [b"broken", archive("3.0.9")]:
            self.sha = hashlib.sha256(self.package).hexdigest()
            self.assertEqual(self.install(), 1)
        self.assertEqual(self.launcher.read_bytes(), b"existing")

    def test_offline_rollback_then_repair_corrupt_cache(self):
        data = archive("3.0.10")
        digest = hashlib.sha256(data).hexdigest()
        target = self.store / (digest + ".zip")
        target.write_bytes(data)
        with patch.object(update, "_BASELINE", ("b"*40, digest)), patch.object(update, "_get", return_value=data) as get:
            self.assertEqual(update.run("rollback", self.notes.append), 0)
            get.assert_not_called()
            target.write_bytes(b"broken")
            self.assertEqual(update.run("rollback", self.notes.append), 0)
            get.assert_called_once_with(update._RAW.format("b"*40) + "bin/siboot.zip", update._LIMIT)
            self.assertEqual(target.read_bytes(), data)


if __name__ == "__main__":
    unittest.main()
