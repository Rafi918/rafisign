"""RafiBoot 2.0's own tests — only what the seams add, nothing upstream
doesn't already cover:

(a) the default install target is the RafiSign Release, with its exact
    pin, reached without any network lookup;
(b) after a fake successful install run (upstream's own eight steps,
    stood in for the way upstream's Run tests stand in), the
    single-sign-in seed is in the installed app's container, in
    rafiboot.handover's format v1, with the modern anisette
    preferences re-asserted;
(c) the diff audit: every file of the vendored siboot package and of
    upstream's test suites is byte-identical to the pinned upstream
    tree, outside the named seam files (skipped when the upstream
    tree isn't beside this one; RAFIBOOT_UPSTREAM names it).

Run with cryptography 3.4.8 (a-Shell's), from the ashell folder:
    python3 -I tests_v2/test_v2.py
"""

import hashlib
import json
import os
import plistlib
import sys
import threading
import time
import types
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tests"))

import helpers  # noqa: E402  (upstream's: a scratch SIBOOT_HOME, identities, IPAs)
from helpers import identity, scratch  # noqa: E402

from siboot import app as app_mod, catalog, handoff, install, state  # noqa: E402
from siboot.apple import gsa, portal  # noqa: E402
from siboot.device import services
from siboot.pairing import identity as pairing_identity  # noqa: E402
from rafiboot import handover, payload  # noqa: E402

PIN = "4ee5f27e1a6fa1afc817c928df5461d3a418e7eec1d31dbce9360a263d7f2aac"
URL = "https://github.com/Rafi918/rafisign/releases/download/v2.6.11/RafiSign-2.6.11.ipa"


# ------------------------------------------------------------------ (a)

class DefaultTarget(unittest.TestCase):
    def test_latest_livecontainer_stable_is_rafisign_without_network(self):
        def no_network(url):
            raise AssertionError("the default target must not be looked up: %s" % url)
        saved = catalog.redirect_of
        catalog.redirect_of = no_network
        try:
            r = catalog.latest(catalog.LIVECONTAINER, catalog.STABLE, "27.2")
        finally:
            catalog.redirect_of = saved
        self.assertEqual(r.url, URL)
        self.assertEqual(r.sha256, PIN)
        self.assertEqual(r.key, PIN)
        self.assertEqual(r.version, "2.6.11")
        self.assertEqual(catalog.RAFISIGN_URL, URL)
        self.assertEqual(catalog.RAFISIGN_SHA256, PIN)
        self.assertEqual(payload.IPA_URL, URL)
        self.assertEqual(payload.IPA_SHA256, PIN)

    def test_the_app_defaults_to_livecontainer_stable(self):
        app = app_mod.App()
        snap = app.snapshot()
        self.assertEqual(snap["choice"], {"build": catalog.LIVECONTAINER, "channel": catalog.STABLE,
                                          "version": None})
        self.assertEqual(snap["run"]["build"], "")
        self.assertEqual([s["title"] for s in snap["run"]["steps"]][4], "Download SS + LiveContainer")

    def test_a_kept_rafisign_is_reused_by_its_pin(self):
        dest = catalog.kept_path(catalog.LIVECONTAINER, catalog.STABLE)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        with open(dest, "wb") as f:
            f.write(b"PK\x03\x04 kept")
        release = catalog.latest(catalog.LIVECONTAINER, catalog.STABLE, "27.2")
        catalog.keep_info(dest, {"build": catalog.LIVECONTAINER, "channel": catalog.STABLE,
                                 "version": release.version, "key": release.key,
                                 "size": os.path.getsize(dest), "sha256": "0" * 64})

        def no_fetch(url, part, progress):
            raise AssertionError("a kept copy with the pin's key must not be fetched again")
        saved = catalog.fetch
        catalog.fetch = no_fetch
        try:
            self.assertEqual(catalog.download(catalog.LIVECONTAINER, catalog.STABLE, release, dest,
                                              lambda done, total: None), dest)
        finally:
            catalog.fetch = saved

    def test_a_download_that_isnt_the_pin_is_refused(self):
        dest = catalog.kept_path(catalog.LIVECONTAINER, catalog.STABLE)
        release = catalog.latest(catalog.LIVECONTAINER, catalog.STABLE, "27.2")
        saved = catalog.fetch
        catalog.fetch = lambda url, part, progress: (4, "0" * 64)
        try:
            with self.assertRaises(catalog.CatalogError):
                catalog.download(catalog.LIVECONTAINER, catalog.STABLE, release, dest,
                                 lambda done, total: None)
        finally:
            catalog.fetch = saved


# ------------------------------------------------------------------ (b)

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


class Session:
    udid, properties = "00008140-TEST", {}

    def close(self):
        pass


def record():
    return pairing_identity.PairingRecord(pairing_identity.HostIdentity.generate(), pairing_identity.Peer(
        "00008140-TEST", "11111111-2222-3333-4444-555555555555", "Test iPhone", "iPhone17,1", bytes(16), bytes(32)))


class SeedAfterInstall(unittest.TestCase):
    def setUp(self):
        self.saved = {}

        def patch(owner, name, value):
            self.saved[(owner, name)] = getattr(owner, name)
            setattr(owner, name, value)
        self.patch = patch

        ident, _, _ = identity()
        self.cert = portal.DevCert(ident.leaf, ident.key, "ABC123", "MACHINE-ID-1")
        # The engine's DevCert carries no expiry of its own; the seed reads
        # it with a getattr (0 when absent) — the fake mirrors the real one.
        assert not hasattr(self.cert, "expires")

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

        patch(app_mod.session_mod, "route", lambda: None)
        patch(app_mod.flow, "load_record", lambda: self.rec)
        patch(app_mod.App, "device", lambda a: self._open_device(a))
        patch(services, "installed_apps", lambda session: [])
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

    def _open_device(self, app):
        with app.lock:
            app.i["device"].update(devmode=True, ios="27.2", udid="00008140-TEST")
        return Session()

    def tearDown(self):
        for (owner, name), value in self.saved.items():
            setattr(owner, name, value)

    def test_seed_written_by_the_install_run(self):
        app = app_mod.App()
        app.start_install()
        for _ in range(200):
            if not app.snapshot()["run"]["running"]:
                break
            time.sleep(0.05)
        run = app.snapshot()["run"]
        self.assertEqual(run["error"], "", run)
        self.assertEqual([s["state"] for s in run["steps"]], ["done"] * 8)
        self.assertEqual(run["done"]["title"], "RafiSign is installed")

        seed_path = "/Documents/SideStore/Documents/RafiBootHandover.json"
        self.assertIn(seed_path, self.afc.files)
        doc = json.loads(self.afc.files[seed_path])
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
        self.assertEqual(doc["certificate"]["p12Password"], "MACHINE-ID-1")
        self.assertEqual(doc["certificate"]["expiresAt"], 0)   # the real DevCert has none
        self.assertEqual(doc["anisetteServer"], payload.ANISETTE_SERVER)
        self.assertEqual(doc["deviceUDID"], "00008140-TEST")
        self.assertNotIn("password", {k.lower() for k in doc} - {"p12password"})
        # The engine's own hand-over ran too: the pairing files are in place.
        self.assertIn("/Documents/SideStore/Documents/PairingFile_RemoteRP.plist", self.afc.files)
        # And the anisette preferences carry the modern identity: the
        # engine's hand-over set its current Mac, and rafiboot's
        # re-assertion pins the same strings (never the old 10.12.6).
        prefs = plistlib.loads(self.afc.files[
            "/Documents/SideStore/Library/Preferences/com.SideStore.SideStore.plist"])
        self.assertEqual(prefs["menuAnisetteURL"], payload.ANISETTE_SERVER)
        self.assertEqual(prefs["customAnisetteClientInfo"], payload.ANISETTE_CLIENT_INFO)
        self.assertEqual(prefs["customAnisetteUserAgent"], payload.ANISETTE_USER_AGENT)
        self.assertNotIn("10.12.6", prefs["customAnisetteClientInfo"])
        self.assertIs(prefs["useOnDeviceAnisette"], False)
        self.assertIs(prefs["disableAnisetteRotation"], True)


# ------------------------------------------------------------------ (c)

SEAM_FILES = {  # package-relative names of the files the seams touch (apply_seams.py)
    "__init__.py", "catalog.py", "app.py", "command.py", "update.py", "main.py", "web.html",
    # 2.5.1 (rafiboot-cards-design.md §6.1, decision adopted in
    # batch251-spec.md W8): web.py joins the seams for exactly two new
    # page actions, cards_on / cards_reset — web.html is already a seam
    # and its Settings buttons are dead letters without their dispatch.
    "web.py", "log.py", "apple/gsa.py", "apple/anisette.py", "apple/portal.py", "install.py",
}


def _tree(root):
    out = {}
    for dirpath, dirs, names in os.walk(root):
        dirs[:] = [d for d in dirs if d != "__pycache__"]
        for name in names:
            if name.endswith(".pyc"):
                continue
            p = os.path.join(dirpath, name)
            with open(p, "rb") as f:
                out[os.path.relpath(p, root).replace(os.sep, "/")] = hashlib.sha256(f.read()).hexdigest()
    return out


class DiffAudit(unittest.TestCase):
    def test_everything_outside_the_seams_is_upstream_verbatim(self):
        upstream = os.environ.get("RAFIBOOT_UPSTREAM")
        if not upstream or not os.path.isdir(os.path.join(upstream, "siboot")):
            self.skipTest("the pinned upstream tree isn't beside this one (RAFIBOOT_UPSTREAM)")
        here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))   # ashell/
        mine, theirs = _tree(os.path.join(here, "siboot")), _tree(os.path.join(upstream, "siboot"))
        self.assertIn("maintenance.py", mine)
        del mine["maintenance.py"]
        self.assertEqual(set(mine), set(theirs), "the package's file set changed")
        changed = {n for n in mine if mine[n] != theirs[n]}
        self.assertTrue(changed <= SEAM_FILES, "files changed outside the seams: %s" % (changed - SEAM_FILES))
        self.assertEqual(changed, SEAM_FILES, "a seam file didn't change (or one is missing)")
        # Adapt launch text, asynchronous withdrawal and result metadata.
        my_tests, up_tests = _tree(os.path.join(here, "tests")), _tree(os.path.join(upstream, "tests"))
        self.assertEqual(set(my_tests), set(up_tests))
        self.assertEqual({k for k in my_tests if my_tests[k] != up_tests[k]},
                         {"test_apple.py", "test_install.py", "test_pairing.py", "test_siboot.py"})


if __name__ == "__main__":
    unittest.main()
