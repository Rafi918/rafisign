"""`rafiboot fix-all` (2.6.6): the quota-ledger prune keeps only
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


class Dispatch(unittest.TestCase):
    def test_usage_names_fix_all(self):
        self.assertIn("fix-all", main_mod.USAGE)


if __name__ == "__main__":
    unittest.main()
