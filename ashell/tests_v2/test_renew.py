"""`rafiboot renew` (2.6.4) and the modern anisette identity:

(a) the command renews the registry's apps by the engine's own
    refresh, renews an unregistered app a profile proves carries the
    same certificate, skips another certificate's app with a line,
    re-plants RafiSign's sign-in seed with a freshly minted token,
    prints one Arabic line per app and exits 0;
(b) a dead saved session stops with the one-sign-in line, exit 1,
    the session resumed exactly once and no token minted; Apple's
    limiting (429) stops the same way with its own line;
(c) a seed that can't be planted warns and the shortcut exits 1;
(d) one app failing makes the exit 1 while the rest still renew;
(e) payload pins the engine's current Mac, _assert_phase8 replaces
    the old 10.12.6 identity with it and never overwrites an
    identity the engine already fixed;
(f) main dispatches `renew` and its usage names it.

The iPhone and Apple are stood in for the way tests_v2/test_v2.py
and upstream's Tools tests stand them in. Run from the ashell folder:
    python3 -I tests_v2/test_renew.py
"""

import datetime
import os
import plistlib
import sys
import threading
import types
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tests"))

import helpers  # noqa: E402,F401  (upstream's: a scratch SIBOOT_HOME, identities)
from helpers import identity  # noqa: E402

from siboot import app as app_mod, handoff, install, main as main_mod  # noqa: E402
from siboot.apple import anisette, gsa, portal  # noqa: E402
from siboot.device import services, session as session_mod  # noqa: E402
from siboot.pairing import flow  # noqa: E402
from rafiboot import handover, payload, renew as renew_mod  # noqa: E402

TEAM = "TEAMID1234"
RAFISIGN_BID = payload.BUNDLE_ID + "." + TEAM
GUEST_BID = "com.example.guest." + TEAM
OTHER_BID = "com.example.other." + TEAM
OLD_MAC = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
OLD_UA = "AuthKit/1 (Macintosh; OS X 10.12.6) (com.apple.akd/1.0)"


def profile_blob(bid, cert_der, team=TEAM):
    p = {"Entitlements": {"application-identifier": "%s.%s" % (team, bid), "get-task-allow": True},
         "TeamIdentifier": [team], "DeveloperCertificates": [cert_der],
         "ExpirationDate": datetime.datetime(2030, 1, 2, 3, 4, 5)}
    return b"cms-head" + plistlib.dumps(p) + b"cms-tail"


def device_app(bid, name):
    return {"CFBundleIdentifier": bid, "CFBundleDisplayName": name, "ProfileValidated": True,
            "SignerIdentity": "Apple Development: Test",
            "Entitlements": {"application-identifier": "%s.%s" % (TEAM, bid), "get-task-allow": True}}


class FakePortal:
    def __init__(self, cert):
        self.cert = cert

    def certificate(self, team):
        return self.cert

    own_certificate = certificate

    def ensure_device(self, team, udid, name):
        return True

    def app_ids(self, team):
        return [portal.AppId("A-" + bid, bid, bid, {}, 0) for bid in (RAFISIGN_BID, GUEST_BID, OTHER_BID)]

    def profile(self, team, app):
        return profile_blob(app.identifier, self.cert.der, team)


class Session:
    udid, properties = "00008140-TEST", {}

    def close(self):
        pass


class Renew(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        ident, _, _ = identity()
        cls.cert = portal.DevCert(ident.leaf, ident.key, "SERIAL", "MACHINE-ID-1")

    def setUp(self):
        self.saved = {}

        def patch(owner, name, value):
            self.saved.setdefault((owner, name), vars(owner).get(name, getattr(owner, name)))
            setattr(owner, name, value)
        self.patch = patch

        self.lines = []
        self.say = self.lines.append
        self.style = lambda code, text: text
        self.team = portal.Team(TEAM, "Test Team", "", True)
        self.fake = FakePortal(self.cert)
        self.account = types.SimpleNamespace(email="student@example.com", adsid="123456789",
                                             xcode_token="TOKEN-OLD", xcode_expiry_ms=1893456000000,
                                             save=lambda: None, token_fresh=lambda: True)
        self.gs = types.SimpleNamespace(
            anisette_lock=threading.Lock(),
            anisette=types.SimpleNamespace(server=payload.ANISETTE_SERVER))
        self.resume_calls = 0
        self.mint_calls = 0
        self.seeds = []
        self.installed_profiles = []

        record = types.SimpleNamespace(peer=types.SimpleNamespace(
            udid="00008140-TEST", name="Test iPhone", model="iPhone17,1"))
        patch(flow, "load_record", lambda: record)
        patch(session_mod, "route", lambda: None)
        patch(gsa.Account, "load", classmethod(lambda cls: self.account))
        patch(gsa, "resume", self._resume)
        patch(gsa, "saved_route", lambda: (payload.ANISETTE_SERVER, anisette.ADVERTISED))
        patch(app_mod, "saved_team", lambda: (TEAM, "Test Team", True))
        patch(gsa, "app_token", self._mint)
        patch(app_mod.App, "device", lambda a: self._device(a))
        patch(app_mod.App, "portal", lambda a, apple: self.fake)
        patch(app_mod.App, "team", lambda a, apple: self.team)
        patch(services, "installed_apps", lambda s: [
            device_app(RAFISIGN_BID, "RafiSign"), device_app(GUEST_BID, "Guest"),
            device_app(OTHER_BID, "Other"),
            {"CFBundleIdentifier": "com.apple.store", "ProfileValidated": False}])
        patch(services, "profiles", lambda s: [
            profile_blob(RAFISIGN_BID, self.cert.der), profile_blob(GUEST_BID, self.cert.der),
            profile_blob(OTHER_BID, b"another certificate")])
        patch(services, "install_profile", lambda s, profile: self.installed_profiles.append(profile))
        def seed(*args, **kwargs):
            self.preserved = kwargs.get("preserve_preferences", False)
            self.seeds.append(args)
        patch(handover, "place_seed", seed)
        install.save([install.Installed(bundle_id=RAFISIGN_BID, original_id=payload.BUNDLE_ID,
                                        name="RafiSign", team=TEAM, cert_serial="SERIAL")])

    def _resume(self, **kwargs):
        if kwargs:
            self.assertEqual(kwargs["recovery_route"], gsa.saved_route())
            kwargs["verify_team"](self.gs, self.account)
        self.resume_calls += 1
        return self.gs, self.account

    def _mint(self, gs, account):
        self.mint_calls += 1
        account.xcode_token = "TOKEN-FRESH"

    def _device(self, app):
        with app.lock:
            app.i["device"].update(devmode=True, ios="27.2", udid="00008140-TEST")
        return Session()

    def tearDown(self):
        for (owner, name), value in self.saved.items():
            setattr(owner, name, value)
        install.save([])

    def run_renew(self):
        return renew_mod.renew(self.say, self.style, "31")

    def test_renews_registered_and_same_certificate_and_replants_the_seed(self):
        self.assertEqual(self.run_renew(), 0, self.lines)
        self.assertTrue(any("تجدد RafiSign" in l and "2030-01-02" in l for l in self.lines), self.lines)
        self.assertTrue(any("تجدد Guest" in l for l in self.lines), self.lines)
        self.assertTrue(any("تخطّينا Other" in l for l in self.lines), self.lines)
        self.assertTrue(any("خلص التجديد: نجح 2 من 2" in l for l in self.lines), self.lines)
        self.assertEqual(len(self.installed_profiles), 2, "a new profile each, nothing signed")
        # The seed: one plant, into RafiSign, with a token minted for
        # the occasion (resume didn't mint: the saved one was fresh).
        self.assertEqual(self.resume_calls, 1)
        self.assertEqual(self.mint_calls, 1)
        self.assertEqual(len(self.seeds), 1)
        _session, bid, account, team, cert, udid, server = self.seeds[0]
        self.assertEqual((bid, team.id, cert.serial, udid), (RAFISIGN_BID, TEAM, "SERIAL", "00008140-TEST"))
        self.assertEqual(account.xcode_token, "TOKEN-FRESH")
        self.assertEqual(server, payload.ANISETTE_SERVER)
        self.assertTrue(any(renew_mod.SEED_OK_LINE in l for l in self.lines), self.lines)

    def test_sync_only_checks_installed_certificate_without_renewing(self):
        self.assertEqual(renew_mod.renew(self.say, self.style, "", sync_only=True), 0)
        self.assertEqual(len(self.seeds), 1)
        self.assertFalse(self.installed_profiles)
        self.patch(services, "profiles", lambda s: [profile_blob(RAFISIGN_BID, b"other")])
        self.assertEqual(renew_mod.renew(self.say, self.style, "", sync_only=True), 1)
        self.assertEqual(len(self.seeds), 1)

    def test_shortcut_returns_verified_counts_without_bundle_names(self):
        from unittest.mock import patch
        from urllib.parse import unquote
        with patch.object(main_mod.ashell, "_run", return_value=0) as dispatch:
            self.assertEqual(main_mod.main(["shortcut"]), 0)
        dispatch.assert_called_once()
        url = unquote(dispatch.call_args.args[0][1])
        self.assertIn("name=RafiDone", url)
        import json
        from siboot import state
        journal = json.loads(state.read_text("renew-journal.json"))
        self.assertEqual(journal["cleanup"], "requested")
        self.assertEqual(journal["verified"], 2)
        self.assertEqual(journal["total"], 2)
        self.assertNotIn(GUEST_BID, str(journal))
        self.assertNotIn("TOKEN", str(journal))
        self.assertEqual(journal["apps"]["1"]["status"], "verified")
        self.assertIn("2 من 2", url)
        self.assertNotIn("Guest", url)

    def test_smart_current_uses_phone_without_portal_writes(self):
        self.fake.ensure_device = self.fake.app_ids = lambda *args: self.fail("not due")
        outcome = {}
        self.assertEqual(renew_mod.renew(self.say, self.style, "", outcome, smart=True), 0, self.lines)
        self.assertEqual(outcome["current"], 2)
        self.assertEqual(outcome["skipped"], 1)
        self.assertEqual([a["status"] for a in outcome["apps"]], ["current", "current"])
        self.assertTrue(all(a["expires"] > 0 for a in outcome["apps"]))
        self.assertFalse(self.installed_profiles)
        self.assertFalse(self.seeds)
        self.assertNotIn("Other", str(self.lines))

    def test_daily_without_host_verifies_guest_without_handover(self):
        apps = services.installed_apps
        self.patch(services, "installed_apps", lambda s: [
            a for a in apps(s) if a["CFBundleIdentifier"] != RAFISIGN_BID])
        outcome = {}
        self.assertEqual(renew_mod.renew(self.say, self.style, "", outcome, repair_missing=True), 0, self.lines)
        self.assertEqual(outcome["verified"], 1)
        self.assertFalse(self.seeds)
        self.assertEqual(self.mint_calls, 0)
        self.assertNotIn("seeded", outcome)

    def test_smart_due_guest_repairs_exact_id_only(self):
        ids = self.fake.app_ids(TEAM)
        self.fake.app_ids = lambda team: []
        added = []
        self.fake.add_app_id = lambda team, bid, name: added.append(bid) or ids[1]
        guest = renew_mod.bundle.profile_plist(profile_blob(GUEST_BID, self.cert.der))
        guest["ExpirationDate"] = datetime.datetime.now(datetime.timezone.utc).replace(
            tzinfo=None) + datetime.timedelta(days=5)
        self.patch(services, "profiles", lambda s: [
            profile_blob(RAFISIGN_BID, self.cert.der), plistlib.dumps(guest)] + self.installed_profiles)
        outcome = {}
        self.assertEqual(renew_mod.renew(self.say, self.style, "", outcome, smart=True), 0, self.lines)
        self.assertEqual(added, [GUEST_BID])
        self.assertEqual(len(self.installed_profiles), 1)
        self.assertEqual([a["status"] for a in outcome["apps"]], ["current", "verified"])

    def test_smart_ignores_stale_registry_and_requires_readback(self):
        record = install.installed()[0]
        record.expires = 4102444800
        install.save([record])
        host = renew_mod.bundle.profile_plist(profile_blob(RAFISIGN_BID, self.cert.der))
        host["ExpirationDate"] = datetime.datetime(2020, 1, 1)
        self.patch(services, "profiles", lambda s: [
            plistlib.dumps(host), profile_blob(GUEST_BID, self.cert.der)])
        outcome = {}
        self.assertEqual(renew_mod.renew(self.say, self.style, "", outcome, smart=True), 1, self.lines)
        self.assertEqual(len(self.installed_profiles), 1)
        self.assertEqual([a["status"] for a in outcome["apps"]], ["failed", "current"])
        self.assertEqual(outcome["apps"][0]["expires"], 0)

    def test_daily_and_shortcut_real_resume_fresh_token(self):
        from unittest.mock import patch
        server = "https://mac-ani.jkcoxson.com"
        info = {"client_info": "fixture", "user_agent": "fixture"}
        identity = anisette.Anisette(server, info)
        identity.adi_pb = b"fixture"
        identity._save()
        with patch.object(gsa, "resume", self.saved[gsa, "resume"]), \
             patch.object(gsa, "saved_route", return_value=(server, anisette.ADVERTISED)), \
             patch.object(anisette, "chosen", return_value=server), \
             patch.object(anisette, "advertised", return_value=info), \
             patch.object(self.account, "save") as save, \
             patch.object(main_mod.ashell, "_run", return_value=0) as cleanup:
            for command in ("daily", "shortcut"):
                self.assertEqual(main_mod.main([command]), 0)
            self.assertEqual(len(self.installed_profiles), 2)  # daily forces both, shortcut checks only
            self.assertEqual(self.mint_calls, 0)
            save.assert_not_called()
            cleanup.assert_called_once()

    def test_daily_replacement_requires_saved_team_before_commit(self):
        from unittest.mock import patch, Mock
        replacement = types.SimpleNamespace(**vars(self.account))
        replacement.xcode_token = "replacement"
        replacement.save = Mock()
        gs = Mock()
        app = renew_mod.RenewApp()
        with patch.object(gsa, "resume", self.saved[gsa, "resume"]), \
             patch.object(gsa, "_resume_saved", return_value=(gs, replacement, True)), \
             patch.object(gsa, "_save_route"), patch.object(portal, "Portal") as service:
            service.return_value.teams.return_value = []
            with self.assertRaises(gsa.Cancelled):
                app._daily_session(self.account)
            replacement.save.assert_not_called()
            service.return_value.teams.return_value = [self.team]
            app._daily_session(self.account)
            replacement.save.assert_called_once()
            self.assertEqual(service.return_value.teams.call_count, 2)

    def test_daily_internal_exception_never_requests_login(self):
        from unittest.mock import patch
        with patch.object(gsa, "resume", side_effect=TypeError("private@example.invalid")):
            self.assertEqual(renew_mod.renew(self.say, self.style, "", repair_missing=True), 1)
        self.assertNotIn(renew_mod.DEAD_LINE, self.lines)
        self.assertNotIn("private", str(self.lines))
        self.assertFalse(self.installed_profiles)

    def test_daily_stale_serial_no_ipa_and_missing_registered_id(self):
        record = install.installed()[0]
        record.cert_serial = "OLD"
        install.save([record])
        ids = self.fake.app_ids(TEAM)
        self.fake.app_ids = lambda team: ids[1:]
        added = []
        self.fake.add_app_id = lambda team, bid, name: added.append(bid) or ids[0]
        self.assertEqual(main_mod.main(["daily"]), 0)
        self.assertEqual(added, [RAFISIGN_BID])
        self.assertEqual(install.installed()[0].cert_serial, "SERIAL")
        self.assertEqual(self.mint_calls, 0)
        self.assertEqual(self.seeds[0][2].xcode_token, "TOKEN-OLD")
        self.assertTrue(self.gs.route_locked)
        self.assertTrue(self.preserved)
        self.assertFalse(self.fake.persist)

    def test_daily_multicert_profiles_and_expired_history(self):
        # Both registered RafiSign and the unregistered guest have the
        # current cert alongside a second cert and a stale older profile.
        record = install.installed()[0]
        record.cert_serial = "OLD"
        install.save([record])
        profiles = []
        for bid in (RAFISIGN_BID, GUEST_BID):
            p = renew_mod.bundle.profile_plist(profile_blob(bid, self.cert.der))
            p["DeveloperCertificates"].insert(0, b"second")
            profiles.append(plistlib.dumps(p))
            p.update(ExpirationDate=datetime.datetime(2020, 1, 1), DeveloperCertificates=[b"old"])
            profiles.append(plistlib.dumps(p))
        self.patch(services, "profiles", lambda s: profiles + self.installed_profiles)
        self.assertEqual(main_mod.main(["daily"]), 0)
        self.assertEqual(len(self.installed_profiles), 2)
        self.assertEqual(len(self.seeds), 1)
        self.assertEqual(self.mint_calls, 0)

    def test_daily_expired_match_does_not_override_active_foreign_profile(self):
        old = renew_mod.bundle.profile_plist(profile_blob(RAFISIGN_BID, self.cert.der))
        old["ExpirationDate"] = datetime.datetime(2020, 1, 1)
        self.patch(services, "profiles", lambda s: [
            plistlib.dumps(old), profile_blob(RAFISIGN_BID, b"foreign")])
        self.assertEqual(main_mod.main(["daily"]), 1)
        self.assertFalse(self.installed_profiles)
        self.assertFalse(self.seeds)

    def test_daily_wrong_team_in_profile_is_blocked(self):
        p = renew_mod.bundle.profile_plist(profile_blob(RAFISIGN_BID, self.cert.der))
        p["TeamIdentifier"] = ["DIFFERENT"]
        self.patch(services, "profiles", lambda s: [plistlib.dumps(p)])
        self.assertEqual(main_mod.main(["daily"]), 1)
        self.assertFalse(self.installed_profiles)

    def test_daily_conflicting_certificate_never_repairs_or_reinstalls(self):
        old = services.profiles
        self.patch(services, "profiles", lambda s: old(s) + [profile_blob(RAFISIGN_BID, b"foreign")])
        self.fake.add_app_id = lambda *args: self.fail("unexpected repair")
        self.assertEqual(main_mod.main(["daily"]), 1)
        self.assertEqual(len(self.installed_profiles), 1)
        self.assertEqual(install.installed()[0].expires, 0)

    def test_daily_rejects_missing_certificate_without_replacement(self):
        self.fake.own_certificate = lambda team: None
        self.fake.certificate = lambda team: self.fail("no new certificates")
        self.assertEqual(main_mod.main(["daily"]), 1)
        self.assertFalse(self.installed_profiles)

    def test_daily_restores_only_an_exact_missing_id_and_registers_device_once(self):
        ids = self.fake.app_ids(TEAM)
        self.fake.app_ids = lambda team: [ids[0]]
        calls, devices = [], []
        self.fake.ensure_device = lambda *args: devices.append(args)
        def add(team, bid, name):
            calls.append((team, bid, name))
            return ids[1]
        self.fake.add_app_id = add
        self.assertEqual(main_mod.main(["daily"]), 0)
        self.assertEqual(calls, [(TEAM, GUEST_BID, "Guest")])
        self.assertEqual(len(devices), 1)

    def test_no_success_when_the_phone_does_not_return_a_profile(self):
        self.patch(services, "profiles", lambda s: [])
        self.assertEqual(self.run_renew(), 1)
        self.assertFalse(any("✓ تجدد" in line for line in self.lines))
        self.assertEqual(install.installed()[0].expires, 0)

    def test_broken_unrelated_profile_does_not_block_renewal(self):
        profiles = services.profiles
        # Keep the original stub for teardown.
        services.profiles = lambda s: [b"unreadable"] + profiles(s)
        self.assertEqual(self.run_renew(), 0, self.lines)

    def test_profile_alone_cannot_confirm_app_removed_during_run(self):
        apps = services.installed_apps
        self.patch(services, "installed_apps", lambda s: apps(s)[1:] if self.installed_profiles else apps(s))
        self.assertEqual(self.run_renew(), 1)
        self.assertFalse(any("✓ تجدد RafiSign" in line for line in self.lines))
        self.assertFalse(self.seeds)

    def test_repair_requires_readback_after_install(self):
        self.patch(services, "profiles", lambda session: [] if self.installed_profiles else
                   [profile_blob(GUEST_BID, self.cert.der)])
        self.assertEqual(renew_mod.renew(self.say, self.style, "", repair="Guest"), 1)
        self.assertEqual(len(self.installed_profiles), 1)
        self.assertFalse(any("✓ تجدد" in line for line in self.lines))

    def test_sync_never_seeds_other_apps_sharing_a_prefix(self):
        bid = payload.BUNDLE_ID + ".other." + TEAM
        self.patch(services, "profiles", lambda session: [profile_blob(bid, self.cert.der)])
        self.patch(services, "installed_apps", lambda session: [device_app(bid, "RafiSign")])
        self.assertEqual(renew_mod.renew(self.say, self.style, "", sync_only=True), 1)
        self.assertFalse(self.seeds)

    def test_repair_one_missing_id(self):
        ids = self.fake.app_ids(TEAM)
        self.fake.app_ids = lambda team: [ids[0]]
        calls = []
        def add(team, bid, name):
            calls.append((team, bid, name))
            return ids[1]
        self.fake.add_app_id = add
        for name in ("Other", "Missing"):
            self.assertEqual(main_mod.main(["repair-id", name]), 1)
        self.assertEqual(main_mod.main(["repair-id", "Guest"]), 0, self.lines)
        self.assertEqual(calls, [(TEAM, GUEST_BID, "Guest")])
        self.assertEqual(len(self.installed_profiles), 1)
        self.assertFalse(self.seeds)

    def test_repair_rejects_wrong_profile(self):
        self.fake.profile = lambda team, app: profile_blob(OTHER_BID, self.cert.der)
        self.assertEqual(main_mod.main(["repair-id", "Guest"]), 1)
        self.assertFalse(self.installed_profiles)

    def test_no_second_mint_when_resume_just_minted(self):
        def resume():
            self.resume_calls += 1
            fresh = types.SimpleNamespace(**vars(self.account))
            fresh.xcode_expiry_ms = self.account.xcode_expiry_ms + 3600000
            fresh.xcode_token = "TOKEN-RESUMED"
            return self.gs, fresh
        self.patch(gsa, "resume", resume)
        self.assertEqual(self.run_renew(), 0, self.lines)
        self.assertEqual(self.mint_calls, 0)
        self.assertEqual(self.seeds[0][2].xcode_token, "TOKEN-RESUMED")

    def test_action_unavailable_does_not_claim_expiry_or_rate_limit(self):
        def decline():
            self.resume_calls += 1
            gsa.check({"Status": {"ec": -22411}})
        self.patch(gsa, "resume", decline)
        self.assertEqual(self.run_renew(), 1)
        self.assertEqual(self.resume_calls, 1)
        self.assertNotIn(renew_mod.DEAD_LINE, self.lines)
        self.assertNotIn(renew_mod.THROTTLED_LINE, self.lines)
        self.assertTrue(any("-22411" in line for line in self.lines))
        self.assertFalse(self.seeds)

    def test_timeout_is_not_a_dead_account(self):
        def timeout():
            raise gsa.ResumeTimeout()
        self.patch(gsa, "resume", timeout)
        self.assertEqual(self.run_renew(), 1)
        self.assertNotIn(renew_mod.DEAD_LINE, self.lines)
        self.assertTrue(any("doctor" in line for line in self.lines))

    def test_a_dead_session_stops_with_one_sign_in_line(self):
        def resume():
            self.resume_calls += 1
            raise RuntimeError("-22406 the session is gone")
        self.patch(gsa, "resume", resume)
        self.assertEqual(self.run_renew(), 1)
        self.assertIn(renew_mod.DEAD_LINE, self.lines)
        self.assertEqual(self.resume_calls, 1, "resumed once, never retried")
        self.assertEqual((self.mint_calls, self.seeds, self.installed_profiles), (0, [], []))

    def test_no_saved_account_is_the_same_dead_line(self):
        self.patch(gsa.Account, "load", classmethod(lambda cls: None))
        self.assertEqual(self.run_renew(), 1)
        self.assertIn(renew_mod.DEAD_LINE, self.lines)
        self.assertEqual(self.resume_calls, 0)

    def test_apple_limiting_stops_at_once(self):
        def resume():
            self.resume_calls += 1
            raise RuntimeError("Apple is limiting sign-ins for this account or network. Wait a while")
        self.patch(gsa, "resume", resume)
        self.assertEqual(self.run_renew(), 1)
        self.assertIn(renew_mod.THROTTLED_LINE, self.lines)
        self.assertEqual(self.resume_calls, 1)

    def test_failed_sync_reports_partial_failure(self):
        def refuse(*args):
            raise RuntimeError("house_arrest refused")
        self.patch(handover, "place_seed", refuse)
        self.assertEqual(self.run_renew(), 1, self.lines)
        self.assertIn(renew_mod.SEED_WARNING_LINE, self.lines)
        self.assertTrue(any("خلص التجديد: نجح 2 من 2" in l for l in self.lines), self.lines)

    def test_a_refused_mint_plants_with_the_saved_token(self):
        # Apple -22411 on the extra mint (device, 2026-12-14): the
        # seed still plants, carrying the saved token, no warning.
        def refuse(gs, account):
            self.mint_calls += 1
            raise RuntimeError("Apple error -22411 This action cannot be completed at this time")
        self.patch(gsa, "app_token", refuse)
        self.assertEqual(self.run_renew(), 0, self.lines)
        self.assertEqual(self.mint_calls, 1)
        self.assertEqual(len(self.seeds), 1)
        self.assertEqual(self.seeds[0][2].xcode_token, "TOKEN-OLD")
        self.assertTrue(any(renew_mod.SEED_OK_LINE in l for l in self.lines), self.lines)
        self.assertNotIn(renew_mod.SEED_WARNING_LINE, self.lines)

    def test_an_expired_saved_token_is_never_planted(self):
        # 2026-12-17: mint kept failing (anisette timeouts/-22411)
        # and the EXPIRED saved token was planted all day; the guest
        # answered session expired -1. Expired + mint refused = no seed.
        def refuse(gs, account):
            self.mint_calls += 1
            raise RuntimeError("Apple error -22411 This action cannot be completed at this time")
        self.patch(gsa, "app_token", refuse)
        self.account.token_fresh = lambda: False
        self.run_renew()
        self.assertEqual(len(self.seeds), 0)
        self.assertTrue(any("التوكن المحفوظ منتهي" in l for l in self.lines), self.lines)

    def test_one_failure_exits_1_and_the_rest_still_renew(self):
        slow_bid = "com.example.slow." + TEAM
        install.save(install.installed() + [install.Installed(
            bundle_id=slow_bid, original_id="com.example.slow", name="Slow", team=TEAM,
            cert_serial="OLD", ipa="/nonexistent/slow.ipa")])
        apps = services.installed_apps
        self.patch(services, "installed_apps", lambda s: apps(s) + [device_app(slow_bid, "Slow")])
        self.assertEqual(self.run_renew(), 1, self.lines)
        self.assertTrue(any("ما تجدد Slow" in l for l in self.lines), self.lines)
        self.assertTrue(any("خلص التجديد: نجح 2 من 3" in l for l in self.lines), self.lines)
        self.assertEqual(len(self.seeds), 1, "RafiSign renewed, so its seed is still replanted")


class ModernIdentity(unittest.TestCase):
    def test_payload_pins_the_engines_current_mac(self):
        self.assertEqual(payload.ANISETTE_CLIENT_INFO, anisette.CURRENT_MAC_CLIENT_INFO)
        self.assertEqual(payload.ANISETTE_USER_AGENT, anisette.CURRENT_MAC_USER_AGENT)
        self.assertEqual(payload.ANISETTE_CLIENT_INFO, handoff.SIDESTORE_CLIENT_INFO)
        self.assertEqual(payload.ANISETTE_USER_AGENT, handoff.SIDESTORE_USER_AGENT)
        self.assertNotIn("10.12.6", payload.ANISETTE_CLIENT_INFO)
        self.assertIn("<Mac OS X;", payload.ANISETTE_CLIENT_INFO)
        self.assertTrue(handoff.keeps_client_info(payload.ANISETTE_CLIENT_INFO))

    def test_the_old_identity_is_replaced_with_the_modern_one(self):
        prefs = {"customAnisetteClientInfo": OLD_MAC, "customAnisetteUserAgent": OLD_UA}
        handover._assert_phase8(prefs)
        self.assertEqual(prefs["customAnisetteClientInfo"], payload.ANISETTE_CLIENT_INFO)
        self.assertEqual(prefs["customAnisetteUserAgent"], payload.ANISETTE_USER_AGENT)

    def test_an_identity_the_engine_fixed_is_never_overwritten(self):
        kept = "<MacBookPro15,1> <Mac OS X;10.15.2;19C57> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
        prefs = {"customAnisetteClientInfo": kept, "customAnisetteUserAgent": "keep-me"}
        handover._assert_phase8(prefs)
        self.assertEqual(prefs["customAnisetteClientInfo"], kept)
        self.assertEqual(prefs["customAnisetteUserAgent"], "keep-me")
        self.assertEqual(prefs["menuAnisetteURL"], payload.ANISETTE_SERVER)
        self.assertIs(prefs["useOnDeviceAnisette"], False)
        self.assertIs(prefs["disableAnisetteRotation"], True)


class Dispatch(unittest.TestCase):
    def test_main_dispatches_renew_and_usage_names_it(self):
        saved = {}

        def patch(owner, name, value):
            saved[(owner, name)] = getattr(owner, name)
            setattr(owner, name, value)
        lines = []
        try:
            patch(main_mod, "say", lines.append)
            patch(main_mod.Running, "load", classmethod(lambda cls: None))
            patch(renew_mod, "renew", lambda say, style, red, sync_only, outcome: 7 if not sync_only else 8)
            self.assertEqual(main_mod.main(["renew"]), 7)
            self.assertEqual(main_mod.main(["sync"]), 8)
            self.assertEqual(main_mod.main(["--help"]), 0)
            self.assertTrue(any("rafiboot renew" in l for l in lines), lines)
            self.assertEqual(main_mod.main(["bogus"]), 2)
            self.assertEqual(main_mod.main(["renew", "extra"]), 2)
        finally:
            for (owner, name), value in saved.items():
                setattr(owner, name, value)


if __name__ == "__main__":
    unittest.main()
