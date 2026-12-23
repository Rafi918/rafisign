import fcntl
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = ROOT / "bin/boot3.pyz"


class Bootstrap(unittest.TestCase):
    def test_matches_engine(self):
        data = (ROOT / "bin/siboot.zip").read_bytes()
        with zipfile.ZipFile(BUNDLE) as z:
            self.assertEqual(z.read("engine.zip"), data)
            self.assertEqual(z.read("sha256").decode(), hashlib.sha256(data).hexdigest())
            self.assertEqual(z.read("__main__.py"), (ROOT / "bootstrap3.py").read_bytes())

    def test_no_shell_or_external_tools_needed(self):
        with tempfile.TemporaryDirectory() as home:
            env = dict(os.environ, HOME=home, PATH="", SIBOOT_HOME="")
            def invoke(*args):
                return subprocess.run([sys.executable, "-I", *args], cwd=home, env=env,
                                      capture_output=True, text=True, timeout=15)
            docs = Path(home) / "Documents"
            launcher = docs / "bin/rafiboot3"
            launcher.parent.mkdir(parents=True)
            launcher.write_text("previous")
            broken = Path(home) / "broken.pyz"
            with zipfile.ZipFile(BUNDLE) as src, zipfile.ZipFile(broken, "w") as dst:
                for name in src.namelist():
                    dst.writestr(name, b"short" if name == "engine.zip" else src.read(name))
            self.assertNotEqual(invoke(broken).returncode, 0)
            self.assertEqual(launcher.read_text(), "previous")
            state = docs / ".siboot"
            state.mkdir()
            protected = ["account.plist", "anisette-server", "anisette-choice", "team",
                         "signing-key.der", "installed.json", "anisette-test.plist", "pairing.plist"]
            for name in protected:
                (state / name).write_bytes(b"fixture")
            with (state / "maintenance.lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                self.assertNotEqual(invoke(BUNDLE).returncode, 0)
                self.assertEqual(launcher.read_text(), "previous")
            result = invoke(BUNDLE)
            for name in protected:
                self.assertEqual((state / name).read_bytes(), b"fixture")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("recover", invoke(launcher, "help").stdout)
            self.assertFalse((docs / "RafiBoot-recovery.txt").exists())
            self.assertEqual(invoke(BUNDLE, "recover").returncode, 1)
            self.assertIn("missing account", (docs / "RafiBoot-recovery.txt").read_text())


if __name__ == "__main__":
    unittest.main()
