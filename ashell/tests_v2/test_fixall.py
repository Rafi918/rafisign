"""`rafiboot fix-all` (2.6.8): the quota-ledger prune keeps only
entries whose app is actually installed and never RafiSign itself
or a built-in component; main dispatches `fix-all` and its usage
names it. Run from the ashell folder:
    python3 -I tests_v2/test_fixall.py
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tests"))

import helpers  # noqa: E402,F401

from rafiboot import fixall  # noqa: E402
from siboot import main as main_mod  # noqa: E402


def entry(bid, name):
    return {"bundleID": bid, "name": name, "installedAt": 1.0, "state": "pending"}


class PruneLedger(unittest.TestCase):
    def test_keeps_installed_removes_gone_and_self(self):
        entries = [
            entry("com.google.ios.youtube.TEAM", "YouTube"),
            entry("com.gone.rfs", "RFS"),
            entry("me.dev-rafi.rafisign.TEAM", "RafiSign"),
            entry("com.SideStore.SideStore", "SideStore"),
            entry("com.old.panel", "Panel"),
            "junk",
        ]
        installed = {"com.google.ios.youtube.TEAM",
                     "me.dev-rafi.rafisign.TEAM", "com.SideStore.SideStore"}
        kept, removed = fixall.prune_ledger(entries, installed)
        self.assertEqual([e["name"] for e in kept], ["YouTube"])
        self.assertEqual(removed, ["RFS", "RafiSign", "SideStore", "Panel"])

    def test_empty(self):
        self.assertEqual(fixall.prune_ledger([], set()), ([], []))


class ReconcileLedger(unittest.TestCase):
    def test_adds_back_installed_team_apps(self):
        entries = [entry("com.google.ios.youtube", "YouTube"),
                   entry("com.gone.rfs", "RFS")]
        apps = [
            {"CFBundleIdentifier": "me.dev-rafi.rafisign.TEAM1",
             "CFBundleDisplayName": "RafiSign"},
            {"CFBundleIdentifier": "com.google.ios.youtube.TEAM1",
             "CFBundleDisplayName": "YouTube"},
            {"CFBundleIdentifier": "com.enterprise.app",
             "CFBundleDisplayName": "Enterprise"},
        ]
        kept, removed, added = fixall.reconcile_ledger(
            entries, apps, "me.dev-rafi.rafisign.TEAM1")
        self.assertEqual([e["bundleID"] for e in kept],
                         ["com.google.ios.youtube.TEAM1"])
        self.assertEqual(removed, ["YouTube", "RFS"])
        self.assertEqual(added, ["YouTube"])


class Dispatch(unittest.TestCase):
    def test_usage_names_fix_all(self):
        self.assertIn("fix-all", main_mod.USAGE)


class StrongLog(unittest.TestCase):
    def test_mask_and_write(self):
        import tempfile
        self.assertEqual(fixall._mask("user a.b@example.com ok"),
                         "user <email> ok")
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "log.txt")
            out = fixall.write_log(["خطوة أولى", "mail x@y.z"], path=path)
            self.assertEqual(out, path)
            text = open(path, encoding="utf-8").read()
            self.assertIn("خطوة أولى", text)
            self.assertNotIn("x@y.z", text)




class StrongFixAll(unittest.TestCase):
    """2.7.0: fix-all updates engine, then app, then renews/plants;
    the launcher evicts rafiboot modules across an engine restart."""

    def test_launcher_evicts_rafiboot(self):
        import pathlib
        src = pathlib.Path(__file__).resolve().parents[1].joinpath(
            "siboot", "launcher.py").resolve().read_text(encoding="utf-8")
        self.assertIn('("siboot", "rafiboot")', src)

    def test_order_engine_app_renew(self):
        import pathlib
        src = pathlib.Path(__file__).resolve().parents[1].joinpath(
            "rafiboot", "fixall.py").resolve().read_text(encoding="utf-8")
        body = src[src.index("def _fix_all"):]
        self.assertLess(body.index("_engine_first"), body.index("appupdate.update"))
        self.assertLess(body.index("appupdate.update"), body.index("renew_mod.renew"))

    def test_engine_restart_sentinel(self):
        from unittest import mock
        with mock.patch("siboot.update.run", return_value="9.9.9"):
            lines = []
            self.assertEqual(fixall._engine_first(lines.append), fixall.UPDATED)
        with mock.patch("siboot.update.run", return_value=None):
            self.assertIsNone(fixall._engine_first(lambda s: None))


if __name__ == "__main__":
    unittest.main()
