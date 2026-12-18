"""RafiBoot's top half: the payload pin, the 7 steps' order and
titles, the single-sign-in seed (schema, write→read-back, the
phase-8 preferences), the self-update's place/pin machinery, the
built zip, the App's snapshot and questions, and the page's server.

Run with cryptography 3.4.8 (a-Shell's), from the ashell folder:
    /tmp/rb-venv/bin/python -I tests_rafiboot/test_top.py
"""

import hashlib
import http.client
import json
import os
import plistlib
import sys
import threading
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import helpers  # noqa: E402
from helpers import scratch  # noqa: E402

from siboot import update
from rafiboot import VERSION, flow, handover, payload, state  # noqa: E402


class Payload(unittest.TestCase):
    def test_pin_and_url(self):
        self.assertEqual(len(payload.IPA_SHA256), 64)
        int(payload.IPA_SHA256, 16)
        self.assertTrue(payload.IPA_URL.endswith("/RafiSign-%s.ipa" % payload.IPA_VERSION))
        self.assertIn("Rafi918/rafisign", payload.IPA_URL)
        self.assertEqual(payload.BUNDLE_ID, "me.dev-rafi.rafisign")

    def test_anisette_identity(self):
        self.assertEqual(payload.ANISETTE_SERVER, "https://new.ani.sidestore.io")
        self.assertIn("com.apple.akd", payload.ANISETTE_CLIENT_INFO)
        self.assertNotIn("Xcode", payload.ANISETTE_CLIENT_INFO)
        self.assertFalse(payload.ON_DEVICE_ANISETTE)
        self.assertFalse(payload.ANISETTE_ROTATION)


class Steps(unittest.TestCase):
    def test_order_and_titles(self):
        keys = [k for k, _ in flow.STEP_TITLES]
        self.assertEqual(keys, ["preflight", "pair", "connect", "signin", "sign", "install", "finish"])
        for _, title in flow.STEP_TITLES:
            self.assertTrue(any("؀" <= c <= "ۿ" for c in title), title)


class Step3Tunnel(unittest.TestCase):
    """Step 3's patience: a NoRoute against a saved pairing is
    retried (the tunnel drops the first knocks while a-Shell
    returns to the foreground); other failures are not."""

    class App:
        def __init__(self, outcomes):
            self.outcomes = list(outcomes)
            self.calls = 0
            self.statuses = []
            self.lock = threading.Lock()
            self.i = {"device": {"devmode": True}}

        def set_step(self, *args):
            pass

        def status(self, text):
            self.statuses.append(text)

        def check_cancel(self):
            pass

        def device(self):
            self.calls += 1
            outcome = self.outcomes.pop(0)
            if isinstance(outcome, Exception):
                raise outcome
            return outcome

    def run_step(self, app, paired_now):
        slept = flow.time.sleep
        flow.time.sleep = lambda seconds: None
        try:
            return flow.step3_tunnel(app, paired_now)
        finally:
            flow.time.sleep = slept

    def test_no_route_is_retried_with_a_saved_pairing(self):
        from siboot.device import session as session_mod
        session = object()
        app = self.App([session_mod.NoRoute(session_mod.NO_ROUTE), session])
        self.assertIs(self.run_step(app, paired_now=False), session)
        self.assertEqual(app.calls, 2)
        self.assertTrue(any("إعادة محاولة" in s for s in app.statuses))

    def test_no_route_gives_up_after_three(self):
        from siboot import app as app_mod
        from siboot.device import session as session_mod
        app = self.App([session_mod.NoRoute(session_mod.NO_ROUTE)] * 3)
        with self.assertRaises(app_mod.Failure):
            self.run_step(app, paired_now=False)
        self.assertEqual(app.calls, 3)

    def test_other_failures_are_not_retried_with_a_saved_pairing(self):
        from siboot import app as app_mod
        from siboot.device import session as session_mod
        app = self.App([session_mod.OpenError("boom")])
        with self.assertRaises(app_mod.Failure):
            self.run_step(app, paired_now=False)
        self.assertEqual(app.calls, 1)


class FakeAFC:
    """An AFC stand-in: files in a dict, write/read/mkdir/remove."""

    def __init__(self):
        self.files = {}
        self.closed = False

    def mkdir(self, path):
        pass

    def remove(self, path):
        self.files.pop(path, None)

    def write_file(self, path, f, total, progress=lambda done, total: None):
        data = b""
        while True:
            piece = f.read(1 << 16)
            if not piece:
                break
            data += piece
        assert len(data) == total
        self.files[path] = data

    def read_file(self, path, limit):
        if path not in self.files:
            from siboot.device import services
            raise services.ServiceError("no such file: %s" % path)
        return self.files[path][:limit]

    def close(self):
        self.closed = True


class FakeCert:
    def __init__(self, der, key):
        self.der, self.key = der, key
        self.machine_id = "MACHINE-ID-1"
        self.serial = "ABC123"
        self.expires = 1893456000


def fake_account_team_cert():
    import subprocess
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.backends import default_backend
    d = scratch("seed")
    key_pem, cert_der = os.path.join(d, "k.pem"), os.path.join(d, "c.der")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj",
                    "/CN=Apple Development: Test", "-days", "1", "-outform", "DER",
                    "-keyout", key_pem, "-out", cert_der], check=True, capture_output=True)
    with open(key_pem, "rb") as f:
        key = serialization.load_pem_private_key(f.read(), None, default_backend())
    with open(cert_der, "rb") as f:
        der = f.read()

    class Account:
        email = "Student@Example.com"
        adsid = "123456789"
        xcode_token = "TOKEN-XYZ"
        xcode_expiry_ms = 1893456000000

    class Team:
        id = "TEAMID1234"
        name = "Test Team"
        free = True

    return Account(), Team(), FakeCert(der, key)


class Seed(unittest.TestCase):
    def test_schema(self):
        account, team, cert = fake_account_team_cert()
        doc = json.loads(handover.seed_json(account, team, cert, "UDID-1", payload.ANISETTE_SERVER))
        self.assertEqual(set(doc), {"version", "runId", "linkID", "createdAt", "email", "adsid", "xcodeToken",
                                    "tokenExpires", "team", "certificate", "anisetteServer", "deviceUDID"})
        self.assertEqual(doc["version"], "1")
        self.assertEqual(doc["email"], "student@example.com")
        self.assertEqual(doc["adsid"], "123456789")
        self.assertEqual(doc["xcodeToken"], "TOKEN-XYZ")
        self.assertEqual(doc["tokenExpires"], 1893456000)
        self.assertEqual(doc["team"], {"identifier": "TEAMID1234", "name": "Test Team", "type": "free"})
        self.assertEqual(set(doc["certificate"]), {"p12Base64", "p12Password", "serial", "expiresAt"})
        self.assertEqual(doc["certificate"]["serial"], "ABC123")
        self.assertEqual(doc["anisetteServer"], payload.ANISETTE_SERVER)
        self.assertEqual(doc["deviceUDID"], "UDID-1")
        # By design (single-signin-handover.md §2.3): no password, no adi.pb.
        self.assertNotIn("password", doc)
        self.assertNotIn("adi", json.dumps(doc).lower().replace("p12password", ""))

    def test_place_seed_writes_and_verifies(self):
        from siboot import handoff
        account, team, cert = fake_account_team_cert()
        afc = FakeAFC()
        old = handoff._container
        handoff._container = lambda session, bundle_id: (afc, True)
        try:
            handover.place_seed(None, "me.dev-rafi.rafisign.TEAMID1234", account, team, cert,
                                "UDID-1", payload.ANISETTE_SERVER)
        finally:
            handoff._container = old
        seed_path = "/Documents/SideStore/Documents/RafiBootHandover.json"
        self.assertIn(seed_path, afc.files)
        doc = json.loads(afc.files[seed_path])
        self.assertEqual(doc["xcodeToken"], "TOKEN-XYZ")
        prefs_path = "/Documents/SideStore/Library/Preferences/com.SideStore.SideStore.plist"
        self.assertIn(prefs_path, afc.files)
        prefs = plistlib.loads(afc.files[prefs_path])
        self.assertEqual(prefs["menuAnisetteURL"], payload.ANISETTE_SERVER)
        self.assertEqual(prefs["customAnisetteClientInfo"], payload.ANISETTE_CLIENT_INFO)
        self.assertIs(prefs["useOnDeviceAnisette"], False)
        self.assertIs(prefs["disableAnisetteRotation"], True)
        self.assertIs(prefs["isPairingReset"], False)
        self.assertEqual(prefs["activePairingProtocol"], "rppairing")
        self.assertTrue(afc.closed)


class Update(unittest.TestCase):
    def test_published_sha256(self):
        text = "SHA256=%s\nVERSION=1.0.0\n" % ("a" * 64)
        self.assertEqual(update.published_sha256(text), "a" * 64)
        self.assertIsNone(update.published_sha256("nothing here"))

    def test_place_and_version_in(self):
        zip_path = os.path.join(helpers.ROOT, "bin", "siboot.zip")
        if not os.path.isfile(zip_path):
            self.skipTest("bin/siboot.zip not built yet")
        self.assertEqual(update.version_in(zip_path), VERSION)
        sha = update.sha256_of(zip_path)
        version = update.place(zip_path, sha)
        self.assertEqual(version, VERSION)
        current = update.current()
        self.assertIsNotNone(current)
        self.assertTrue(os.path.isfile(current))
        cmd = update.command_path()
        self.assertTrue(os.path.isfile(cmd))
        self.assertTrue(os.access(cmd, os.X_OK))
        with open(cmd, "rb") as f:
            self.assertTrue(f.read().startswith(b"#!/usr/bin/env python3"))


class Zip(unittest.TestCase):
    def test_contents_and_stamp(self):
        import zipfile
        zip_path = os.path.join(helpers.ROOT, "bin", "siboot.zip")
        if not os.path.isfile(zip_path):
            self.skipTest("bin/siboot.zip not built yet")
        with zipfile.ZipFile(zip_path) as z:
            names = set(z.namelist())
        for want in ("rafiboot/__init__.py", "rafiboot/command.py", "rafiboot/web.html",
                     "rafiboot/flow.py", "rafiboot/handover.py", "siboot/handoff.py",
                     "siboot/install.py", "siboot/command.py"):
            self.assertIn(want, names)
        with open(os.path.join(helpers.ROOT, "install.sh"), encoding="utf-8") as f:
            script = f.read()
        self.assertEqual(update.published_sha256(script), update.sha256_of(zip_path))


class Branding(unittest.TestCase):
    def test_no_full_name_in_our_files(self):
        # Rafi's order (1.0.1): his full name is out of the top half,
        # and the English byline is RAFI alone. The needles are built
        # in parts so this file doesn't carry them whole either. The
        # vendored engine (siboot/) is upstream's and not scanned.
        needles = ["رافي" + " رعد", "DEV " + "RAFI"]
        paths = [os.path.join(helpers.ROOT, "README.md"),
                 os.path.join(helpers.ROOT, "install.sh")]
        pkg = os.path.join(helpers.ROOT, "rafiboot")
        for dirpath, dirs, names in os.walk(pkg):
            dirs[:] = [d for d in dirs if d != "__pycache__"]
            for name in names:
                paths.append(os.path.join(dirpath, name))
        self.assertTrue(any(p.endswith("web.html") for p in paths))
        for path in paths:
            try:
                with open(path, encoding="utf-8") as f:
                    text = f.read()
            except (OSError, UnicodeDecodeError):
                continue
            for needle in needles:
                self.assertNotIn(needle, text, path)


class AppFace(unittest.TestCase):
    def test_snapshot_and_question_roundtrip(self):
        from rafiboot.app import RafiApp
        app = RafiApp()
        snap = app.snapshot()
        self.assertEqual(snap["payload"]["name"], "RafiSign")
        self.assertEqual([s["key"] for s in snap["run"]["steps"]],
                         [k for k, _ in flow.STEP_TITLES])
        got = {}

        def ask():
            got["v"] = app.ask("confirm", "عنوان", "رسالة", button="نعم")

        t = threading.Thread(target=ask)
        t.start()
        for _ in range(100):
            q = app.snapshot()["question"]
            if q:
                break
            time.sleep(0.05)
        self.assertIsNotNone(q)
        self.assertTrue(app.answer(q["id"], True))
        t.join(5)
        self.assertIs(got["v"], True)


class Page(unittest.TestCase):
    def test_server(self):
        from rafiboot import main as main_mod
        from rafiboot import web
        from rafiboot.app import RafiApp
        app = RafiApp()
        port = main_mod.free_port(None)
        server = web.Web(app, port, "k" * 32, lambda: None)
        server.start()
        try:
            def get(path, host=None, key="k" * 32):
                c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
                c.request("GET", "/%s%s" % (key, path), headers={"Host": host or "127.0.0.1:%d" % port})
                r = c.getresponse()
                body = r.read()
                c.close()
                return r.status, body

            status, body = get("/")
            self.assertEqual(status, 200)
            self.assertIn("RafiSign", body.decode("utf-8"))
            self.assertIn('dir="rtl"', body.decode("utf-8"))
            status, body = get("/api/ping")
            self.assertIs(json.loads(body)["rafiboot"], True)
            status, body = get("/api/state")
            self.assertIn("run", json.loads(body))
            status, _ = get("/api/state", key="x" * 32)
            self.assertEqual(status, 404)
            status, _ = get("/api/state", host="evil.example:80")
            self.assertEqual(status, 403)
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            c.request("POST", "/%s/api/action" % ("k" * 32), body=json.dumps({"action": "check"}),
                      headers={"Host": "127.0.0.1:%d" % port, "Content-Type": "application/json"})
            r = c.getresponse()
            self.assertEqual(r.status, 200)
            self.assertTrue(json.loads(r.read())["ok"])
            c.close()
        finally:
            server.stop()


class Download(unittest.TestCase):
    def test_kept_copy_and_pin_check(self):
        from siboot import catalog
        from siboot import app as app_mod
        from rafiboot.app import RafiApp
        data = b"fake-ipa-bytes" * 1000
        good = hashlib.sha256(data).hexdigest()
        old_pin, old_fetch = payload.IPA_SHA256, catalog.fetch
        app = RafiApp()

        def fake_fetch(url, dest, progress):
            with open(dest, "wb") as f:
                f.write(data)
            return len(data), good

        try:
            payload.IPA_SHA256 = good
            catalog.fetch = fake_fetch
            path = flow._download_payload(app)
            self.assertEqual(path, app.ipa_path)
            with open(path, "rb") as f:
                self.assertEqual(f.read(), data)
            # A second run reuses the kept copy (fetch would fail it).
            catalog.fetch = lambda *a: (_ for _ in ()).throw(AssertionError("fetched again"))
            self.assertEqual(flow._download_payload(app), path)
        finally:
            payload.IPA_SHA256, catalog.fetch = old_pin, old_fetch

    def test_wrong_pin_rejected(self):
        from siboot import catalog
        from siboot import app as app_mod
        from rafiboot.app import RafiApp
        old_fetch = catalog.fetch
        app = RafiApp()
        app.ipa_path = None
        dest = os.path.join(catalog.downloads_dir(), payload.KEPT_NAME)
        if os.path.isfile(dest):
            os.remove(dest)

        def bad_fetch(url, dest_path, progress):
            with open(dest_path, "wb") as f:
                f.write(b"not the pinned build")
            return 20, "0" * 64

        try:
            catalog.fetch = bad_fetch
            with self.assertRaises(app_mod.Failure):
                flow._download_payload(app)
        finally:
            catalog.fetch = old_fetch


if __name__ == "__main__":
    unittest.main(verbosity=2)
