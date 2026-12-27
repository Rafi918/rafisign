"""Focused checks for the safe Custom IPA, renewal, and preview-hygiene UX.

    python3 -I tests_v2/test_safe_ux.py
"""
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tests"))

import helpers  # noqa: E402
from helpers import scratch  # noqa: E402
from siboot import app as app_mod, catalog, install, renew_history, web  # noqa: E402
from siboot.apple import portal  # noqa: E402
from siboot.device import services  # noqa: E402
from siboot.preview_update import prune_packages, _BASELINE  # noqa: E402
from test_siboot import ipa_bytes  # noqa: E402


class LinksAndSpace(unittest.TestCase):
    def test_rejects_obvious_non_direct_links(self):
        for url in (
            "https://example.com/disk.iso",
            "https://github.com/owner/repo/releases/tag/v1.0.0",
            "https://github.com/owner/repo/blob/main/App.ipa",
            "https://www.github.com/owner/repo/releases/tag/nightly",
        ):
            problem = catalog.custom_link_problem(url)
            self.assertIsNotNone(problem, url)
            self.assertIn("ipa", problem.lower())
            app = app_mod.App()
            with self.assertRaises(app_mod.Failure) as raised:
                app.custom_from_link(url)
            self.assertIn("مباشر", str(raised.exception))

    def test_direct_ipa_links_are_accepted_by_the_precheck(self):
        self.assertIsNone(catalog.custom_link_problem(
            "https://github.com/owner/repo/releases/download/v1.0.0/App.ipa"))
        self.assertIsNone(catalog.custom_link_problem("https://cdn.example.com/files/App.ipa"))

    def test_require_space_fails_cleanly_when_short(self):
        with patch.object(catalog, "free_bytes", return_value=10):
            with self.assertRaises(catalog.CatalogError) as raised:
                catalog.require_space(tempfile.gettempdir(), 100)
        self.assertIn("مساحة", str(raised.exception))
        self.assertEqual(catalog.space_needed(100), 250)

    def test_upload_refuses_when_space_is_short(self):
        app = app_mod.App()
        handler = object.__new__(web.Handler)
        handler.headers = {"Content-Length": "1000"}
        with patch.object(catalog, "free_bytes", return_value=10):
            result = handler._upload(app)
        self.assertFalse(result["ok"])
        self.assertIn("مساحة", result["message"])
        self.assertFalse(app.busy())


class MemoryLimitPlumbing(unittest.TestCase):
    def test_sign_records_the_already_computed_entitlement_flag(self):
        prepared, _, _ = self._sign(refuse=False)
        self.assertIs(prepared.increased_memory, False)
        refused, _, _ = self._sign(refuse=True)
        self.assertIs(refused.increased_memory, False)

    def _sign(self, refuse):
        from test_siboot import Install, info
        from helpers import macho, make_ipa
        case = Install()
        case.setUpClass()
        try:
            files = [("Payload/A.app/Info.plist", info("com.example.a", "A"), 0o644),
                     ("Payload/A.app/A", macho(0x8000), 0o755)]
            prepared, _, _ = case.sign(files, refuse_memory=refuse)
            return prepared, None, None
        finally:
            case.tearDownClass()

    def test_custom_install_done_carries_memory_status(self):
        app = app_mod.App()
        folder = catalog.downloads_dir()
        os.makedirs(folder, exist_ok=True)
        custom = os.path.join(folder, "Custom.ipa")
        with open(custom, "wb") as handle:
            handle.write(ipa_bytes("com.example.mine"))
        app.set_custom(custom)
        rec = __import__("test_siboot", fromlist=["record"]).record()
        patches = [
            patch.object(app_mod.session_mod, "route", lambda: None),
            patch.object(app_mod.flow, "load_record", lambda: rec),
            patch.object(app_mod.App, "device", lambda self: type("S", (), {"udid": "x", "close": lambda self: None})()),
            patch.object(services, "installed_apps", lambda session: []),
            patch.object(app_mod.App, "apple", lambda self: (None, None)),
            patch.object(app_mod.App, "team", lambda self, apple: portal.Team("TEAM123456", "Test", "", True)),
            patch.object(install, "shared", lambda ctx: install.Shared(portal.DevCert(b"der", None, "SERIAL", "MID"), [])),
            patch.object(install, "app_id_cost", lambda *a: None),
            patch.object(install, "sign", lambda *a: install.Prepared(
                ipa=custom, source=custom, bundle_id="com.example.mine.TEAM123456",
                original_id="com.example.mine", name="Mine", version="1.0", build=None,
                expires=1900000000, cert_serial="SERIAL", info={}, executable="",
                sidestore_executable=None, increased_memory=True)),
            patch.object(install, "install", lambda *a: None),
        ]
        for item in patches:
            item.start()
            self.addCleanup(item.stop)
        install.save([])
        app.start_install()
        for _ in range(200):
            snap = app.snapshot()
            if not snap["run"]["running"]:
                break
            time.sleep(0.05)
        done = app.snapshot()["run"]["done"]
        self.assertEqual(app.snapshot()["run"]["error"], "")
        self.assertIs(done["increased_memory"], True)
        page = (ROOT / "siboot" / "web.html").read_text(encoding="utf-8")
        self.assertIn("حد الذاكرة الإضافي: مفعّلة", page)
        self.assertIn("حد الذاكرة الإضافي: غير متاحة للحساب المجاني", page)


class SlotFeedback(unittest.TestCase):
    def test_skipped_preflight_sets_arabic_warning(self):
        app = app_mod.App()
        app.i["run"]["running"] = True
        team = portal.Team("TEAM123456", "Test", "", True)
        ipa = os.path.join(scratch("slot"), "a.ipa")
        with open(ipa, "wb") as handle:
            handle.write(ipa_bytes("com.example.mine"))
        with patch.object(services, "installed_apps", side_effect=services.ServiceError("no")):
            app.check_install_slot(object(), team, ipa)
        self.assertIn("حد التطبيقات الثلاثة", app.i["run"]["warning"])
        self.assertIsNone(app.snapshot()["slots"])

    def test_known_slots_are_exposed(self):
        app = app_mod.App()
        team = portal.Team("TEAM123456", "Test", "", True)
        ipa = os.path.join(scratch("slot"), "a.ipa")
        with open(ipa, "wb") as handle:
            handle.write(ipa_bytes("com.example.mine"))
        apps = [{"CFBundleIdentifier": "com.example.one.TEAM123456", "ProfileValidated": True,
                 "Entitlements": {"get-task-allow": True,
                                  "application-identifier": "TEAM123456.com.example.one.TEAM123456"}}]
        with patch.object(services, "installed_apps", lambda session: apps):
            app.check_install_slot(object(), team, ipa)
        self.assertEqual(app.snapshot()["slots"], {"used": 1, "max": 3})
        page = (ROOT / "siboot" / "web.html").read_text(encoding="utf-8")
        self.assertIn("المستخدم:", page)

    def test_install_limit_error_is_arabic(self):
        prepared = install.Prepared(ipa=os.path.join(scratch("ipa"), "signed.ipa"))
        with open(prepared.ipa, "wb") as handle:
            handle.write(b"PK")
        with patch.object(services, "install", side_effect=Exception("maximum number of installed apps")):
            with self.assertRaises(install.InstallError) as raised:
                install.install(object(), prepared, lambda *a: None)
        self.assertIn("ثلاثة تطبيقات", str(raised.exception))
        self.assertNotIn("free Apple Account", str(raised.exception))


class KeptDownloads(unittest.TestCase):
    def test_delete_requires_confirm_when_renewal_needs_the_ipa(self):
        folder = catalog.downloads_dir()
        os.makedirs(folder, exist_ok=True)
        name = "Custom (com.example.mine).ipa"
        path = os.path.join(folder, name)
        with open(path, "wb") as handle:
            handle.write(ipa_bytes("com.example.mine"))
        catalog.keep_info(path, {"build": catalog.CUSTOM, "channel": catalog.STABLE, "version": "1",
                                 "key": "", "size": os.path.getsize(path), "sha256": "", "name": "Mine"})
        install.save([install.Installed(bundle_id="com.example.mine.TEAM123456", original_id="com.example.mine",
                                        name="Mine", ipa=path, team="TEAM123456")])
        app = app_mod.App()
        snap = app.snapshot()
        self.assertEqual(snap["downloads_size"], os.path.getsize(path))
        self.assertTrue(snap["downloads"][0]["needed"])
        refused = web.action(app, {"action": "delete_download", "file": name}, None)
        self.assertFalse(refused["ok"])
        self.assertTrue(refused.get("needs_confirm"))
        self.assertIn("التجديد", refused["message"])
        self.assertTrue(os.path.isfile(path))
        ok = web.action(app, {"action": "delete_download", "file": name, "confirm": True}, None)
        self.assertTrue(ok["ok"])
        self.assertFalse(os.path.isfile(path))


class LastRenewal(unittest.TestCase):
    def test_snapshot_reads_history_without_apple(self):
        renew_history.save(dict(run="2026-12-27T10:00:00", phase="complete", verified=2, total=2, exit=0),
                           {"apps": [dict(name="Mine", status="verified", expires=int(time.time()) + 86400)]})
        app = app_mod.App()
        renewal = app.snapshot()["renewal"]
        self.assertEqual(renewal["latest"]["verified"], 2)
        self.assertEqual(renewal["latest"]["apps"][0]["name"], "Mine")
        page = (ROOT / "siboot" / "web.html").read_text(encoding="utf-8")
        self.assertIn("آخر تجديد", page)
        self.assertIn("function lastRenewalCard", page)
        self.assertIn("الصق رابط التحميل", page)
        self.assertIn("اختر ملف IPA", page)
        self.assertIn("جلب", page)


class PreviewHygiene(unittest.TestCase):
    def test_prune_keeps_active_and_rollback(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        store = Path(folder.name)
        active = "a" * 64
        rollback = _BASELINE[1]
        stale = "b" * 64
        for digest in (active, rollback, stale):
            (store / (digest + ".zip")).write_bytes(b"pkg")
        (store / "notes.txt").write_text("keep")
        prune_packages(store, active)
        self.assertTrue((store / (active + ".zip")).is_file())
        self.assertTrue((store / (rollback + ".zip")).is_file())
        self.assertFalse((store / (stale + ".zip")).exists())
        self.assertTrue((store / "notes.txt").is_file())

    def test_install3_takes_the_maintenance_lock_and_prunes(self):
        script = (ROOT / "install3.sh").read_text(encoding="utf-8")
        self.assertIn("maintenance.lock", script)
        self.assertIn("fcntl.flock", script)
        self.assertIn("prune_packages", script)
        command = (ROOT / "rafiboot" / "command.py").read_text(encoding="utf-8")
        self.assertIn("rafiboot-v3/ashell/install3.sh", command)
        self.assertNotIn("main/ashell/install.sh", command)


if __name__ == "__main__":
    unittest.main()
