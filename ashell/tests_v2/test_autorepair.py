"""RafiBoot 2.1's own tests — the auto-repair seam in siboot/app.py's
install flow (steps 2-3, the device link), and nothing else:

(a) NoRoute with a saved pairing record: the record is deleted exactly
    once, the run pairs fresh in-session and completes;
(b) NoRoute again after that repair: the run fails with the same
    message 2.0 gave, and no second repair is attempted;
(c) NotPaired with a saved record: upstream's own repair, unchanged —
    record deleted once, fresh pairing, run completes;
(d) NoRoute with no saved record (the run paired fresh at step 2
    already): no repair — the run fails with the same message, having
    paired only the once.

The flow is stood in for the way tests_v2/test_v2.py stands it in:
App.device and App.pair_now are scripted, the rest of upstream's
eight steps are faked at the same seams, and the pairing record is a
real file in the scratch SIBOOT_HOME, read and deleted through the
engine's own flow.load_record / flow.record_path. app.py's retry
sleeps are shimmed out (only in app.py's namespace) so the scripted
retries don't take real seconds.

Run with cryptography 3.4.8 (a-Shell's), from the ashell folder:
    python3 -I tests_v2/test_autorepair.py
"""

import os
import sys
import threading
import time
import types
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tests"))

import helpers  # noqa: E402  (upstream's: a scratch SIBOOT_HOME, identities, IPAs)
from helpers import identity, scratch  # noqa: E402

from siboot import app as app_mod, catalog, handoff, install  # noqa: E402
from siboot.apple import portal  # noqa: E402
from rafiboot import payload  # noqa: E402

import test_v2  # noqa: E402  (the suite's own fakes: FakeAFC, Session, record)
from test_v2 import FakeAFC, Session, record  # noqa: E402

NO_ROUTE = app_mod.session_mod.NO_ROUTE


def noroute():
    return app_mod.session_mod.NoRoute(NO_ROUTE)


class AutoRepair(unittest.TestCase):
    def setUp(self):
        self.saved = {}

        def patch(owner, name, value):
            self.saved[(owner, name)] = getattr(owner, name)
            setattr(owner, name, value)
        self.patch = patch

        ident, _, _ = identity()
        self.cert = portal.DevCert(ident.leaf, ident.key, "ABC123", "MACHINE-ID-1")

        class Account:
            email = "Student@Example.com"
            adsid = "123456789"
            xcode_token = "TOKEN-XYZ"
            xcode_expiry_ms = 1893456000000

        class Anisette:
            keychain_id, adi_pb, server = b"keychain-id", b"adi-pb", payload.ANISETTE_SERVER

        class GS:
            anisette_lock = threading.Lock()
            anisette = Anisette()
        self.account, self.gs = Account(), GS()
        self.team = portal.Team("TEAMID1234", "Test Team", "", True)

        self.ipa = os.path.join(scratch("dl"), "LiveContainer+SideStore.ipa")
        with open(self.ipa, "wb") as f:
            f.write(b"PK\x03\x04 fake rafisign")
        self.afc = FakeAFC()
        self.rec = record()
        self.record_file = app_mod.flow.record_path()
        self._write_record()

        self.script = []          # device() outcomes: "ok" or an exception
        self.device_calls = 0
        self.pair_calls = 0
        self.removals = 0

        real_remove = os.remove

        def counting_remove(path, *a, **k):
            if os.fspath(path) == self.record_file:
                self.removals += 1
            return real_remove(path, *a, **k)
        patch(os, "remove", counting_remove)

        # app.py's namespace only: retries without the real 3 s sleeps.
        shim = types.ModuleType("time")
        shim.__dict__.update(vars(time))
        shim.sleep = lambda s: None
        patch(app_mod, "time", shim)

        patch(app_mod.session_mod, "route", lambda: None)
        from siboot.device import services
        patch(app_mod.App, "device", lambda a: self._device(a))
        patch(services, "installed_apps", lambda session: [])
        patch(app_mod.App, "pair_now", lambda a: self._pair_now(a))
        patch(app_mod.App, "apple", lambda a: (self.gs, self.account))
        patch(app_mod.App, "team", lambda a, apple: self.team)
        patch(catalog, "download", lambda build, channel, release, dest, progress: self.ipa)
        patch(install, "shared", lambda ctx: install.Shared(self.cert, []))
        patch(install, "sign", lambda ctx, sh, ipa, build, rec: install.Prepared(
            ipa=ipa, source=ipa, bundle_id="me.dev-rafi.rafisign.TEAMID1234",
            original_id="me.dev-rafi.rafisign", name="RafiSign", version="1.0.0",
            build=catalog.LIVECONTAINER, expires=1900000000, cert_serial="ABC123",
            info={}, executable="Payload/LiveContainer.app/LiveContainer",
            sidestore_executable="Payload/LiveContainer.app/Frameworks/SideStoreApp.framework/SideStoreApp"))
        patch(install, "install", lambda session, prepared, status: status("Uploading", 50))
        patch(handoff, "_container", lambda session, bundle_id: (self.afc, True))
        install.save([])

    def tearDown(self):
        for (owner, name), value in self.saved.items():
            setattr(owner, name, value)

    # -- the scripted pieces -------------------------------------------

    def _write_record(self):
        with open(self.record_file, "wb") as f:
            f.write(self.rec.to_xml())

    def _drop_record(self):
        try:
            os.remove(self.record_file)
        except OSError:
            pass

    def _device(self, app):
        self.device_calls += 1
        action = self.script.pop(0) if self.script else "ok"
        if action == "ok":
            with app.lock:
                app.i["device"].update(devmode=True, ios="27.2", udid="00008140-TEST")
            return Session()
        raise action

    def _pair_now(self, app):
        self.pair_calls += 1
        self._write_record()
        return self.rec

    def run_install(self):
        self.device_calls = self.pair_calls = self.removals = 0
        app = app_mod.App()
        app.start_install()
        for _ in range(400):
            if not app.snapshot()["run"]["running"]:
                break
            time.sleep(0.05)
        return app.snapshot()["run"]

    # -- the four cases -------------------------------------------------

    def test_noroute_with_saved_record_repairs_once_and_completes(self):
        self.script = [noroute(), "ok"]
        run = self.run_install()
        self.assertEqual(run["error"], "", run)
        self.assertEqual([s["state"] for s in run["steps"]], ["done"] * 8)
        self.assertEqual(self.removals, 1)      # the saved record, deleted once
        self.assertEqual(self.pair_calls, 1)    # then one fresh pairing
        self.assertEqual(self.device_calls, 2)  # the failure, then the success

    def test_noroute_after_repair_stays_a_failure(self):
        # One attempt before the repair, three after it (paired fresh):
        # all four find no route, and the run stops with 2.0's message.
        self.script = [noroute(), noroute(), noroute(), noroute()]
        run = self.run_install()
        self.assertEqual(run["error"], NO_ROUTE, run)
        self.assertEqual(self.removals, 1)      # repaired once, never twice
        self.assertEqual(self.pair_calls, 1)
        self.assertEqual(self.device_calls, 4)

    def test_notpaired_with_saved_record_repairs_as_before(self):
        self.script = [app_mod.session_mod.NotPaired("record refused"), "ok"]
        run = self.run_install()
        self.assertEqual(run["error"], "", run)
        self.assertEqual([s["state"] for s in run["steps"]], ["done"] * 8)
        self.assertEqual(self.removals, 1)
        self.assertEqual(self.pair_calls, 1)
        self.assertEqual(self.device_calls, 2)

    def test_noroute_without_saved_record_does_not_repair(self):
        self._drop_record()
        # Paired fresh at step 2, so the link is tried three times; a
        # NoRoute then is not the stale-record case and must not repair.
        self.script = [noroute(), noroute(), noroute()]
        run = self.run_install()
        self.assertEqual(run["error"], NO_ROUTE, run)
        self.assertEqual(self.removals, 0)
        self.assertEqual(self.pair_calls, 1)    # step 2's own pairing only
        self.assertEqual(self.device_calls, 3)


if __name__ == "__main__":
    unittest.main()
