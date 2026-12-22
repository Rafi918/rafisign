"""Apple sign-in against a scripted GrandSlam: the SRP exchange
(s2k and s2k_fo, session data keyed on S or H(S)), what Apple's Status asks
for next (a code from the devices or by phone, hsc 409, `au=repair` for an
Apple ID without a second factor), the second factor's ways (texts and calls
per trusted number, the devices, again; nowhere to send one), and the
GrandSlam client against the rootshell build's Rust code (ORACLE, as in test_pairing.py).

    python3 -I tests/test_apple.py"""

import hashlib
import hmac
import json
import os
import plistlib
import subprocess
import sys
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import helpers  # noqa: E402,F401  (a scratch SIBOOT_HOME)
from siboot import crypto, http, srp  # noqa: E402
from siboot.apple import anisette, gsa, portal  # noqa: E402

ORACLE = os.environ.get("ORACLE")


class Headers:
    routing_info = "17106176"

    def cpd(self):
        return {"bootstrap": True}

    def pairs(self):
        return [("X-Apple-I-MD", "x")]


class Response:
    def __init__(self, status, body=b""):
        self.status, self.body = status, body
        self.ok = 200 <= status < 300

    def read(self):
        return self.body


class Apple:
    """GrandSlam's two SRP requests, and the second factor's endpoints."""

    def __init__(self, password, status=None, protocol="s2k", key_on_hash=False, numbers=(), no_devices=False):
        self.password, self.status, self.protocol, self.key_on_hash = password, status or {}, protocol, key_on_hash
        self.numbers, self.no_devices = list(numbers), no_devices
        self.calls, self.code, self.refuse_send = [], "123456", None
        self.http = self

    # GrandSlam (gsa.GrandSlam's interface)
    def url(self, key):
        return "https://gsa.example/" + key

    def headers(self):
        return Headers()

    def base_headers(self, as_json):
        return {}

    def plist_post(self, url, body):
        r = body["Request"]
        if r["o"] == "init":
            self.email = r["u"]
            self.salt, iterations = os.urandom(16), 1000
            digest = hashlib.sha256(self.password.encode()).digest()
            pin = digest.hex().encode() if self.protocol == "s2k_fo" else digest
            x = srp.x_without_user(srp.GRANDSLAM, self.salt, hashlib.pbkdf2_hmac("sha256", pin, self.salt,
                                                                                  iterations, 32))
            self.server = srp.Server(srp.GRANDSLAM, self.email.encode(), self.salt, x)
            self.a = r["A2k"]
            return {"s": self.salt, "B": self.server.public(), "i": iterations, "c": "c-value", "sp": self.protocol,
                    "Status": {"ec": 0}}
        session = self.server.process(self.a)
        if r["M1"] != session.client_proof:
            return {"Status": {"ec": -20101, "em": "Your Apple ID or password was entered incorrectly."}}
        base = hashlib.sha256(session.premaster).digest() if self.key_on_hash else session.premaster
        key = hmac.new(base, b"extra data key:", hashlib.sha256).digest()
        iv = hmac.new(base, b"extra data iv:", hashlib.sha256).digest()[:16]
        spd = plistlib.dumps({"adsid": "000123", "GsIdmsToken": "token", "fn": "Test"})
        return {"M2": session.server_proof, "spd": crypto.aes_cbc(key, iv, crypto.pkcs7_pad(spd), True),
                "Status": dict({"ec": 0}, **self.status)}

    # The second factor's endpoints (gs.http)
    def get(self, url, headers=None):
        self.calls.append(("GET", url, None))
        if url == "https://gsa.apple.com/auth":
            return Response(200, json.dumps({"trustedPhoneNumbers": [
                {"id": i, "numberWithDialCode": shown, "pushMode": "voice" if calls else "sms"}
                for i, shown, calls in self.numbers], "noTrustedDevices": self.no_devices}).encode())
        if url.endswith("trustedDeviceSecondaryAuth"):
            return Response(200)
        if url.endswith("validateCode"):
            ok = headers["security-code"] == self.code
            return Response(200, plistlib.dumps({"Status": {"ec": 0 if ok else -21669}}))
        raise AssertionError(url)

    def put(self, url, headers=None, json=None):
        self.calls.append(("PUT", url, json))
        number = json["phoneNumber"]["id"]
        if self.refuse_send:
            return Response(self.refuse_send, b"")
        if number not in [n[0] for n in self.numbers]:
            return Response(412, _json({"trustedPhoneNumbers": [{"id": self.numbers[0][0]}]}))
        return Response(200, b"{}")

    def post(self, url, headers=None, json=None):
        self.calls.append(("POST", url, json))
        if json["securityCode"]["code"] == self.code:
            return Response(200, b"{}")
        return Response(400, _json({"serviceErrors": [{"code": "-21669", "message": "Incorrect code"}]}))


def _json(v):
    return json.dumps(v).encode()


class SignIn(unittest.TestCase):
    def login(self, apple, password="right"):
        return gsa.srp_login(apple, "a@example.com", password)

    def test_logged_in_and_the_session_data(self):
        for protocol in ("s2k", "s2k_fo"):
            for key_on_hash in (False, True):
                stage = self.login(Apple("right", protocol=protocol, key_on_hash=key_on_hash))
                self.assertEqual(stage[0], "logged_in")
                self.assertEqual(stage[1]["adsid"], "000123")

    def test_wrong_password(self):
        with self.assertRaises(gsa.WrongPassword):
            self.login(Apple("right"), "wrong")

    def test_what_comes_next(self):
        self.assertEqual(self.login(Apple("right", {"au": "trustedDeviceSecondaryAuth"}))[::2],
                         ("devices", False))
        self.assertEqual(self.login(Apple("right", {"au": "secondaryAuth"}))[0], "phone")
        self.assertEqual(self.login(Apple("right", {"hsc": 409}))[::2], ("devices", True))
        # An Apple ID with no second factor: au=repair is signed in, even with hsc 409 (main 1.2.x's fix).
        self.assertEqual(self.login(Apple("right", {"au": "repair", "hsc": 409}))[0], "logged_in")

    @unittest.skipUnless(ORACLE, "no oracle")
    def test_grandslam_client_against_the_rust_code(self):
        salt, password = os.urandom(16), hashlib.sha256(b"pw").digest()
        x = srp.x_without_user(srp.GRANDSLAM, salt, password)
        server = srp.Server(srp.GRANDSLAM, b"a@example.com", salt, x)
        a_hex, m1_hex = subprocess.check_output(
            [ORACLE, "gsclient", salt.hex(), server.public().hex(), "a@example.com", password.hex()],
            text=True).split()
        self.assertEqual(server.process(bytes.fromhex(a_hex)).client_proof.hex(), m1_hex)


class SecondFactor(unittest.TestCase):
    NUMBERS = [(1, "+90 ••• •• 12", False), (3, "+1 ••• 77", True)]

    def run_with(self, apple, answers, by_phone=False, sent=False):
        asked = []

        def ask(prompt):
            asked.append(prompt)
            return answers.pop(0) if answers else None

        gsa.second_factor(apple, {"adsid": "1", "GsIdmsToken": "t"}, by_phone, sent, ask)
        return asked

    def test_ways_offered(self):
        apple = Apple("x", numbers=self.NUMBERS)
        asked = self.run_with(apple, ["123456"])
        labels = [label for _, label in asked[0].options]
        self.assertEqual(labels, ["Text +90 ••• •• 12", "Call +90 ••• •• 12", "Call +1 ••• 77",
                                  "Send it to my Apple devices", "Send the code again"])
        self.assertIn("Apple devices", asked[0].message)
        self.assertEqual(apple.calls[-1][0], "GET")       # validated with the devices

    def test_another_way_then_the_code(self):
        apple = Apple("x", numbers=self.NUMBERS)
        asked = self.run_with(apple, ["call:3", "123456"])
        self.assertIn("Apple is calling +1 ••• 77", asked[1].message)
        self.assertEqual(apple.calls[-2][2], {"phoneNumber": {"id": 3}, "mode": "voice"})
        self.assertEqual(apple.calls[-1][2]["mode"], "voice")

    def test_wrong_code_then_right(self):
        apple = Apple("x", numbers=self.NUMBERS)
        asked = self.run_with(apple, ["text:1", "654321", "123456"], by_phone=False)
        self.assertTrue(asked[2].message.startswith("That code was wrong."))

    def test_by_phone_texts_the_first_number_that_takes_texts(self):
        apple = Apple("x", numbers=[(3, "+1 ••• 77", True), (5, "+44 ••• 01", False)])
        asked = self.run_with(apple, ["123456"], by_phone=True)
        self.assertEqual(apple.calls[1][2], {"phoneNumber": {"id": 5}, "mode": "sms"})
        self.assertIn("texted to +44 ••• 01", asked[0].message)

    def test_412_names_the_number_apple_has(self):
        apple = Apple("x", numbers=[(4, "+90 ••• 44", False)])
        self.run_with(apple, ["text:9", "123456"])
        puts = [c[2]["phoneNumber"]["id"] for c in apple.calls if c[0] == "PUT"]
        self.assertEqual(puts, [9, 4])

    def test_nowhere_to_send_a_code(self):
        with self.assertRaises(gsa.NoCode):
            self.run_with(Apple("x", no_devices=True), [])

    def test_refused_before_a_choice_is_nocode_after_one_a_hint(self):
        apple = Apple("x", numbers=self.NUMBERS)
        apple.refuse_send = 403
        with self.assertRaises(gsa.NoCode):
            self.run_with(apple, [], by_phone=True)
        apple = Apple("x", numbers=self.NUMBERS)
        apple.refuse_send = 403
        asked = self.run_with(apple, ["text:1", "123456"])
        self.assertTrue(asked[1].message.startswith("Apple did not send it that way (HTTP 403)"))

    def test_cancel(self):
        with self.assertRaises(gsa.Cancelled):
            self.run_with(Apple("x", numbers=self.NUMBERS), [])


class PortalAnisette(unittest.TestCase):
    def setUp(self):
        self.gs = gsa.GrandSlam.__new__(gsa.GrandSlam)
        self.gs.http = Mock()
        self.gs.anisette = Mock(server=anisette.SERVERS[0])
        self.gs.claim = anisette.CURRENT_MAC
        self.gs.anisette_lock = gsa.threading.Lock()
        self.gs.recent = None
        self.gs.check_attempt = lambda: None
        self.gs.info = {"client_info": "old", "user_agent": "old"}

    def test_limited_phone_does_not_request_a_second_code(self):
        self.gs.http.put.return_value = Response(412, b'{"serviceErrors":[{"code":-22979}]}')
        with patch.object(gsa, "account_ways", return_value=gsa.Ways([], False)), \
             patch.object(gsa, "_second_factor_headers", return_value={}), self.assertRaises(gsa.Stop):
            gsa.second_factor(self.gs, {}, True, False, lambda _: "again")
        self.gs.http.put.assert_called_once()

    def test_environment_mismatch_stops_login(self):
        with self.assertRaisesRegex(gsa.Stop, "-29004"):
            gsa.check({"Status": {"ec": -29004}})

    def test_decimal_code_normalization(self):
        self.assertEqual(gsa.answer_of("١۲ ٣-۴56"), ("code", "123456"))

    def test_auth_redirect_does_not_relay_headers_or_body(self):
        client = gsa.http_client()
        for location in ("https://other.example/", "http://gsa.apple.com/", "https://gsa.apple.com:444/"):
            redirect = Mock(status=307, headers={"Location": location})
            with patch.object(client, "_send", return_value=redirect) as send:
                with self.assertRaisesRegex(gsa.http.HttpError, "redirect"):
                    client.post("https://gsa.apple.com/auth", body=b"private")
                send.assert_called_once()
                redirect.close.assert_called_once()

    def test_reset_phase_survives_gsa_error(self):
        self.gs.http = gsa.http_client()
        conn = Mock()
        conn.getresponse.side_effect = ConnectionResetError()
        with patch.object(self.gs.http, "_connect", return_value=conn), patch.object(gsa.time, "sleep"):
            with self.assertRaisesRegex(gsa.SignInNetworkError, "HTTP response"):
                gsa._post(self.gs, "https://gsa.apple.com/", gsa.request_body({"o": "init"}))

        conn.endheaders.assert_called_once()

    def test_limit_never_replays_request_or_logs_body(self):
        self.gs.http.post.return_value = Response(429, b"secret")
        with self.assertRaises(gsa.Stop) as error:
            gsa._post(self.gs, "https://gsa.apple.com/", gsa.request_body({"o": "complete"}))
        self.gs.http.post.assert_called_once()
        self.assertNotIn("secret", str(error.exception))

    def test_failed_route_change_preserves_token(self):
        self.gs.portal_route_changed = True
        self.gs.anisette.headers.return_value = Headers()
        account = gsa.Account(xcode_token="old", xcode_expiry_ms=123)
        def failed(gs, saved):
            saved.xcode_token = ""
            raise gsa.Other("missing token")
        with patch.object(gsa, "app_token", side_effect=failed), patch.object(account, "save") as save:
            with self.assertRaises(portal.PortalError) as error:
                portal.Portal(self.gs, account).teams()
            self.assertNotIsInstance(error.exception, portal.SignInRequired)
            self.assertEqual((account.xcode_token, account.xcode_expiry_ms), ("old", 123))
            save.assert_not_called()

    def test_bad_portal_responses_are_not_success(self):
        self.gs.anisette.headers.return_value = Headers()
        for code, reply in [(503, {}), (200, {"resultCode": "bad"}), (429, {"resultCode": 1100})]:
            self.gs.http.post.return_value = Response(code, plistlib.dumps(reply))
            with self.assertRaises(portal.PortalError) as error:
                portal.Portal(self.gs, gsa.Account(xcode_token="old")).teams()
            self.assertNotIsInstance(error.exception, portal.SignInRequired)

    def test_incomplete_anisette_headers_fail_before_apple(self):
        server = anisette.Anisette(anisette.SERVERS[0], {"client_info": "test"})
        server.adi_pb = b"test"
        with patch.object(server, "_get_headers", return_value={"result": "Headers"}):
            with self.assertRaises(anisette.Unavailable):
                server.headers(self.gs.http, self.gs)
        self.gs.http.post.assert_not_called()

    def test_initial_reset_retried_once_without_replaying_other_requests(self):
        error = gsa.http.HttpError("connection reset")
        error.before_send = True
        error.__cause__ = ConnectionResetError()
        url = "https://gsa.apple.com/grandslam/GsService2"
        with patch.object(gsa.time, "sleep"):
            self.gs.http.post.side_effect = [error, Response(200, plistlib.dumps({"ok": True}))]
            self.assertTrue(gsa._post(self.gs, url, gsa.request_body({"o": "init"}))["ok"])
            for operation, count in (("init", 2), ("complete", 1), ("apptokens", 1)):
                self.gs.http.post.reset_mock()
                self.gs.http.post.side_effect = error
                with self.assertRaises(gsa.SignInNetworkError):
                    gsa._post(self.gs, url, gsa.request_body({"o": operation}))
                self.assertEqual(self.gs.http.post.call_count, count)

    def test_initial_reset_respects_cancellation(self):
        error = gsa.http.HttpError("connection reset")
        error.before_send = True
        error.__cause__ = ConnectionResetError()
        self.gs.http.post.side_effect = error
        self.gs.check_attempt = Mock(side_effect=[None, gsa.Cancelled()])
        with patch.object(gsa.time, "sleep"), self.assertRaises(gsa.Cancelled):
            gsa._post(self.gs, "https://gsa.apple.com/", gsa.request_body({"o": "init"}))
        self.gs.http.post.assert_called_once()

    def test_portal_switches_before_sending_the_apple_request(self):
        self.gs.anisette.headers.side_effect = anisette.Unavailable("timed out")
        fallback = Mock(info={"client_info": "new", "user_agent": "new"})
        fallback.anisette.server = anisette.SERVERS[1]
        fallback.headers.return_value = Headers()
        self.gs.http.post.return_value = Response(200, plistlib.dumps({"devices": [{"deviceNumber": "same"}]}))
        account = gsa.Account(xcode_token="token", adsid="user")
        def mint(gs, saved):
            saved.xcode_token = "on-backup"
            saved.xcode_expiry_ms = int(time.time() * 1000) + 3600000
        with patch.object(anisette, "chosen", return_value=None), \
             patch.object(anisette, "advertised"), patch.object(gsa, "GrandSlam", return_value=fallback), \
             patch.object(gsa, "_save_route") as save, patch.object(account, "save"), \
             patch.object(gsa, "app_token", side_effect=mint) as refresh:
            portal.Portal(self.gs, account).ensure_device("team", "same", "iPhone")
            self.assertIs(self.gs.portal_headers(), fallback.headers.return_value)
        self.assertEqual(self.gs.http.post.call_count, 1)
        self.assertIn("listDevices", self.gs.http.post.call_args.args[0])
        self.assertEqual(self.gs.http.post.call_args.kwargs["headers"].get("X-Mme-Client-Info"), "new")
        self.assertEqual(self.gs.http.post.call_args.kwargs["headers"].get("X-Apple-GS-Token"), "on-backup")
        fallback.headers.assert_called_once()
        refresh.assert_called_once_with(self.gs, account)
        save.assert_called_once_with(anisette.SERVERS[1], self.gs.claim)

    def test_connection_reset_from_live_headers_uses_fallback(self):
        server = anisette.Anisette(anisette.SERVERS[0], self.gs.info)
        server.adi_pb = b"already provisioned"
        self.gs.anisette = server

        def reset(*args, **kwargs):
            try:
                raise ConnectionResetError()
            except ConnectionResetError as error:
                raise http.HttpError(http.cause(error)) from error

        self.gs.http.post.side_effect = reset
        headers = Headers()
        with patch.object(anisette, "chosen", return_value=None), \
             patch.object(gsa.GrandSlam, "_portal_fallback", return_value=headers) as fallback:
            self.assertIs(self.gs.portal_headers(), headers)
            fallback.assert_called_once()

    def test_configured_server_and_429_do_not_rotate(self):
        with patch.object(gsa.GrandSlam, "_portal_fallback") as fallback:
            self.gs.anisette.headers.side_effect = RuntimeError("HTTP 429")
            with self.assertRaisesRegex(RuntimeError, "429"):
                self.gs.portal_headers()
            self.gs.anisette.headers.side_effect = anisette.Unavailable("timed out")
            with patch.object(anisette, "chosen", return_value=self.gs.anisette.server):
                with self.assertRaises(anisette.Unavailable):
                    self.gs.portal_headers()
            fallback.assert_not_called()

    def test_apple_1100_refreshes_the_token_and_retries_once(self):
        expired = Response(200, plistlib.dumps({"resultCode": 1100, "userString": "Session expired"}))
        registered = Response(200, plistlib.dumps({"devices": [{"deviceNumber": "same"}]}))
        self.gs.http.post.side_effect = [expired, registered]
        self.gs.anisette.headers.return_value = Headers()
        account = gsa.Account("rafi@example.test", "user", xcode_token="rejected",
                              xcode_expiry_ms=int(time.time() * 1000) + 3600000)
        def mint(gs, saved):
            self.assertEqual(saved.link_id, account.link_id)
            saved.xcode_token = "renewed"
        with patch.object(gsa, "app_token", side_effect=mint) as refresh, patch.object(account, "save") as save:
            api = portal.Portal(self.gs, account)
            api.ensure_device("team", "same", "iPhone")
            self.assertEqual(api._headers(rejected="rejected").get("X-Apple-GS-Token"), "renewed")
        refresh.assert_called_once_with(self.gs, account)
        save.assert_called_once()
        posts = self.gs.http.post.call_args_list
        self.assertEqual([call.kwargs["headers"].get("X-Apple-GS-Token") for call in posts], ["rejected", "renewed"])
        self.assertEqual(posts[0].kwargs["body"], posts[1].kwargs["body"])

    def test_repeated_1100_invalidates_the_session_without_looping(self):
        expired = Response(200, plistlib.dumps({"resultCode": 1100}))
        self.gs.http.post.side_effect = [expired, expired]
        self.gs.anisette.headers.return_value = Headers()
        account = gsa.Account("rafi@example.test", "user", xcode_token="old",
                              xcode_expiry_ms=int(time.time() * 1000) + 3600000)
        def mint(gs, saved):
            saved.xcode_token = "new"
        with patch.object(gsa, "app_token", side_effect=mint) as refresh, patch.object(account, "save"):
            with self.assertRaises(portal.PortalError) as error:
                portal.Portal(self.gs, account).teams()
        self.assertEqual(error.exception.code, 1100)
        self.assertEqual(account.xcode_token, "")
        self.assertFalse(account.token_fresh())
        self.assertEqual(self.gs.http.post.call_count, 2)
        refresh.assert_called_once()

    def test_other_apple_error_leaves_session_alone(self):
        self.gs.http.post.return_value = Response(200, plistlib.dumps({"resultCode": 2160}))
        self.gs.anisette.headers.return_value = Headers()
        account = gsa.Account(xcode_token="old")
        with patch.object(gsa, "app_token") as refresh:
            with self.assertRaises(portal.PortalError) as error:
                portal.Portal(self.gs, account).teams()
        self.assertEqual(error.exception.code, 2160)
        self.assertEqual(account.xcode_token, "old")
        refresh.assert_not_called()

    def test_expired_session_requests_sign_in_but_throttling_does_not(self):
        self.gs.anisette.headers.return_value = Headers()
        expired = Response(200, plistlib.dumps({"resultCode": 1100}))
        for response, expected in [(gsa.Other("App token refused"), portal.SignInRequired),
                                   (gsa.Stop("Apple is limiting sign-ins"), portal.PortalError)]:
            with self.subTest(response=response):
                self.gs.http.post.return_value = expired
                account = gsa.Account(xcode_token="old")
                with patch.object(gsa, "app_token", side_effect=response), patch.object(account, "save"):
                    with self.assertRaises(expected) as error:
                        portal.Portal(self.gs, account).teams()
                self.assertIsInstance(error.exception, portal.PortalError)
                if expected is portal.PortalError:
                    self.assertNotIsInstance(error.exception, portal.SignInRequired)
                    self.assertEqual(account.xcode_token, "old")
                else:
                    self.assertEqual(account.xcode_token, "")

    def test_fresh_saved_token_skips_token_request_and_save(self):
        account = gsa.Account(xcode_token="valid", xcode_expiry_ms=int(time.time() * 1000) + 3600000)
        server = anisette.SERVERS[0]
        with patch.object(gsa.Account, "load", return_value=account), patch.object(account, "save") as save, \
             patch.object(gsa, "saved_route", return_value=(server, anisette.ADVERTISED)), \
             patch.object(anisette, "chosen", return_value=server), patch.object(gsa, "app_token") as mint, \
             patch.object(anisette, "advertised", return_value={"client_info": "test", "user_agent": "test"}):
            gs, result = gsa.resume()
        self.assertIs(result, account)
        self.assertFalse(gs.provisional)
        mint.assert_not_called()
        save.assert_not_called()

    def test_saved_token_response_timeout_does_not_rotate_or_replay(self):
        account = gsa.Account(xcode_token="expired")
        with patch.object(gsa.Account, "load", return_value=account), patch.object(account, "save") as save, \
             patch.object(gsa, "saved_route", return_value=None), patch.object(anisette, "chosen", return_value=None), \
             patch.object(gsa, "GrandSlam") as session, patch.object(anisette, "advertised", return_value={}), \
             patch.object(gsa, "app_token", side_effect=gsa.SignInNetworkError("HTTP response")) as mint:
            with self.assertRaisesRegex(gsa.SignInNetworkError, "HTTP response"):
                gsa.resume()
        mint.assert_called_once()
        session.assert_called_once()
        save.assert_not_called()

    def test_diagnostic_never_publishes_new_token_or_identity(self):
        account = gsa.Account(xcode_token="valid", xcode_expiry_ms=int(time.time() * 1000) + 3600000)
        gs = Mock(provisional=True)
        gs.anisette.persist = False
        with patch.object(gsa, "_resume_saved", return_value=(gs, account, True)), \
             patch.object(account, "save") as save, patch.object(gsa, "_save_route") as route:
            self.assertEqual(gsa.resume(persist=False), (gs, account))
        save.assert_not_called()
        route.assert_not_called()
        self.assertTrue(gs.provisional)
        self.assertFalse(gs.anisette.persist)
        gs.anisette._save.assert_not_called()
        gs.check_attempt()

    def test_signout_during_resume_rejects_late_token(self):
        account = gsa.Account()
        with patch.object(gsa, "_session_revision", side_effect=[("old",), (None,)]), \
             patch.object(gsa, "_resume_saved", return_value=(Mock(), account, True)), \
             patch.object(account, "save") as save, patch.object(gsa, "_accept_attempt") as accept:
            with self.assertRaises(gsa.Cancelled):
                gsa.resume()
        save.assert_not_called()
        accept.assert_not_called()

    def test_resume_save_failure_never_accepts_candidate(self):
        account = gsa.Account()
        with patch.object(gsa, "_resume_saved", return_value=(Mock(), account, True)), \
             patch.object(account, "save", side_effect=OSError("full")), \
             patch.object(gsa, "_accept_attempt") as accept, patch.object(gsa, "_save_route") as route:
            with self.assertRaisesRegex(gsa.SignInNetworkError, "حفظ"):
                gsa.resume()
        accept.assert_not_called()
        route.assert_not_called()

    def test_saved_resume_does_not_use_untrusted_stale_server(self):
        account = gsa.Account()
        with patch.object(gsa.Account, "load", return_value=account), \
             patch.object(gsa, "saved_route", return_value=("https://untrusted.example", anisette.ADVERTISED)), \
             patch.object(anisette, "chosen", return_value=None), \
             patch.object(gsa, "_available_routes", return_value=[]) as probe:
            with self.assertRaises(gsa.SignInNetworkError):
                gsa.resume()
        self.assertEqual(probe.call_args.args[0], anisette.SERVERS[:5])

    def test_timeout_holds_session_lock_until_worker_finishes(self):
        release = gsa.threading.Event()
        def slow(guard):
            release.wait(2)
            guard()
        with patch.object(gsa, "_resume_saved", side_effect=slow) as work:
            try:
                for _ in range(2):
                    with self.assertRaises(gsa.ResumeTimeout):
                        gsa.resume(timeout=0.05)
                work.assert_called_once()
            finally:
                release.set()

    def test_resume_mints_on_new_route_even_if_saved_token_has_time_left(self):
        account = gsa.Account(xcode_token="old", xcode_expiry_ms=int(time.time() * 1000) + 3600000)
        gs = Mock(claim=anisette.ADVERTISED)
        gs.anisette.server = anisette.SERVERS[1]
        def advertised(client, server):
            if server == anisette.SERVERS[0]:
                raise RuntimeError("server unavailable")
            return {}
        def mint(session, saved):
            saved.xcode_token = "on-backup"
        with patch.object(gsa.Account, "load", return_value=account), patch.object(account, "save"), \
             patch.object(gsa, "GrandSlam", return_value=gs) as create, patch.object(gsa, "_save_route") as save, \
             patch.object(gsa, "saved_route", return_value=(anisette.SERVERS[0], anisette.CURRENT_MAC)), \
             patch.object(anisette, "chosen", return_value=None), patch.object(anisette, "advertised", side_effect=advertised), \
             patch.object(gsa, "app_token", side_effect=mint) as refresh:
            self.assertEqual(gsa.resume(), (gs, account))
        refresh.assert_called_once_with(gs, account)
        self.assertEqual(create.call_args.args[2], anisette.ADVERTISED)
        save.assert_called_once_with(anisette.SERVERS[1], anisette.ADVERTISED)

    def test_slow_saved_signin_times_out_and_cannot_save_late(self):
        blocked = gsa.threading.Event()
        finished = gsa.threading.Event()
        account = gsa.Account(xcode_token="late")
        gs = Mock()

        def delayed(guard):
            try:
                blocked.wait(1)
                return gs, account, True
            finally:
                finished.set()

        with patch.object(gsa, "_resume_saved", side_effect=delayed), \
             patch.object(account, "save") as save, patch.object(gsa, "_save_route") as route:
            with self.assertRaises(gsa.ResumeTimeout):
                gsa.resume(timeout=0.04)
            blocked.set()
            self.assertTrue(finished.wait(1))
        save.assert_not_called()
        route.assert_not_called()
        gs.anisette._save.assert_not_called()

    def test_saved_signin_wait_respects_cancellation(self):
        blocked = gsa.threading.Event()
        def delayed(guard):
            blocked.wait(1)
            guard()
        with patch.object(gsa, "_resume_saved", side_effect=delayed):
            try:
                def cancelled():
                    raise gsa.Cancelled()
                with self.assertRaises(gsa.Cancelled):
                    gsa.resume(check_cancel=cancelled)
            finally:
                blocked.set()

    def test_full_signin_pauses_budget_for_verification_code(self):
        order = []
        caller = gsa.threading.get_ident()
        gs = Mock()
        account = gsa.Account(xcode_token="new")

        def network(email, password, ask, status, client, guard):
            self.assertEqual(ask(gsa.CodePrompt("code", [])), "123456")
            guard()
            return gs, account

        def answer(prompt):
            self.assertEqual(gsa.threading.get_ident(), caller)
            time.sleep(0.3)
            order.append("code")
            return "123456"

        def verify(session, candidate):
            self.assertIs(candidate, account)
            order.append("verify")

        with patch.object(gsa, "_login", side_effect=network), \
             patch.object(gsa, "_save_route", side_effect=lambda *_: order.append("save")):
            self.assertEqual(gsa.login("same@example.test", "test-only", answer, lambda _: None, None,
                                      timeout=0.2, verify=verify), (gs, account))
        self.assertEqual(order, ["code", "verify", "save"])

    def test_full_signin_timeout_keeps_previous_session(self):
        release = gsa.threading.Event()
        validation_done = gsa.threading.Event()
        gs = Mock()
        account = gsa.Account(xcode_token="late")

        def verify(*args):
            release.wait(1)
            validation_done.set()

        with patch.object(gsa, "_login", return_value=(gs, account)), \
             patch.object(gsa, "_save_route") as save, patch.object(gsa, "_accept_attempt") as accept:
            with self.assertRaisesRegex(gsa.SignInTimeout, "فريق Apple"):
                gsa.login("same@example.test", "test-only", lambda _: None, lambda _: None, None,
                          timeout=0.2, verify=verify)
            release.set()
            self.assertTrue(validation_done.wait(1))
        save.assert_not_called()
        accept.assert_not_called()

    def test_server_rotation_stops_after_the_user_gets_a_code(self):
        gs = Mock(info={"client_info": "test"})

        def rejected(session, email, password, ask, status):
            self.assertEqual(ask(gsa.CodePrompt("code", [])), "123456")
            raise gsa.Other("Apple did not accept the session")

        with patch.object(gsa, "candidate_servers", return_value=anisette.SERVERS[:2]), \
             patch.object(gsa, "saved_route", return_value=None), \
             patch.object(anisette, "advertised", return_value={}), \
             patch.object(gsa, "GrandSlam", return_value=gs), \
             patch.object(gsa, "login_on", side_effect=rejected) as attempt:
            with self.assertRaisesRegex(gsa.Other, "did not accept"):
                gsa.login("same@example.test", "test-only", lambda _: "123456", lambda _: None, None)
        attempt.assert_called_once()

    def test_full_signin_never_replays_after_apple_refusal(self):
        gs = Mock(info={"client_info": "test"})
        with patch.object(gsa, "candidate_servers", return_value=anisette.SERVERS[:3]), \
             patch.object(gsa, "saved_route", return_value=None), \
             patch.object(anisette, "advertised", return_value={}), \
             patch.object(gsa, "GrandSlam", return_value=gs), \
             patch.object(gsa, "login_on", side_effect=gsa.Other("server refused")) as attempt:
            with self.assertRaisesRegex(gsa.Other, "server refused"):
                gsa.login("same@example.test", "test-only", lambda _: None, lambda _: None, None)
        attempt.assert_called_once()

    def test_saved_token_does_not_fetch_url_bag_before_it_is_needed(self):
        client = Mock()
        server = Mock(info={"client_info": "test", "user_agent": "test"})
        with patch.object(gsa, "http_client", return_value=client), \
             patch.object(anisette.Anisette, "for_claim", return_value=server):
            gsa.GrandSlam(anisette.SERVERS[0], {}, anisette.ADVERTISED)
        client.get.assert_not_called()

    def test_unavailable_bag_identifies_apple_before_signin(self):
        self.gs.http.get.return_value = Response(503, b"upstream connection failed")
        with self.assertRaisesRegex(gsa.SignInNetworkError, "gsa.apple.com.*HTTP 503"):
            self.gs._load_bag()
        self.gs.http.post.assert_not_called()

    def test_incomplete_bag_is_fetched_with_mac_headers_without_changing_identity(self):
        from urllib.parse import urlsplit
        self.gs.info["client_info"] = "<Windows>"
        incomplete = {"gsService": "https://gsd.apple.com/grandslam/GsService2"}
        complete = {key: "https://gsa.apple.com/" + key for key in gsa.BAG_KEYS}
        self.gs.http.get.side_effect = [
            Response(200, plistlib.dumps({"urls": urls})) for urls in (incomplete, complete)]
        self.assertEqual(self.gs._load_bag(), complete)
        calls = self.gs.http.get.call_args_list
        self.assertEqual(urlsplit(calls[1].args[0]).hostname, "gsa.apple.com")
        self.assertEqual(calls[1].kwargs["headers"].get("X-Mme-Client-Info"), anisette.CURRENT_MAC_CLIENT_INFO)
        self.assertEqual(self.gs.info["client_info"], "<Windows>")

    def test_verification_reads_flat_apple_status_codes(self):
        apple = Apple("x")
        credentials = {"adsid": "000123", "GsIdmsToken": "token"}
        for code, accepted in ((0, True), (-21669, False)):
            with self.subTest(code=code):
                with patch.object(apple, "get", return_value=Response(200, plistlib.dumps({"ec": code}))):
                    self.assertEqual(gsa.check_code(apple, credentials, gsa.DEVICES, "123456"), accepted)
        with patch.object(apple, "get", return_value=Response(403, plistlib.dumps({"ec": 0}))):
            with self.assertRaises(gsa.Other):
                gsa.check_code(apple, credentials, gsa.DEVICES, "123456")

    def test_device_envelopes_and_phone_errors(self):
        apple = Apple("x")
        credentials = {"adsid": "000123", "GsIdmsToken": "token"}
        for code, accepted in (("0", True), ("-21669", False)):
            body = plistlib.dumps({"Response": {"Status": {"ec": code}}})
            with patch.object(apple, "get", return_value=Response(200, body)):
                self.assertEqual(gsa.check_code(apple, credentials, gsa.DEVICES, "123456"), accepted)
        with patch.object(apple, "post", return_value=Response(200, b"<html>error</html>")):
            with self.assertRaises(gsa.Other):
                gsa.check_code(apple, credentials, ("phone", 1, False), "123456")

    def test_verification_does_not_accept_an_html_error_as_a_valid_code(self):
        apple = Apple("x")
        credentials = {"adsid": "000123", "GsIdmsToken": "token"}
        with patch.object(apple, "get", return_value=Response(503, b"<html>error</html>")):
            with self.assertRaisesRegex(gsa.SignInNetworkError, "HTTP 503"):
                gsa.check_code(apple, credentials, gsa.DEVICES, "123456")
        with patch.object(apple, "get", return_value=Response(200, b"<html>error</html>")):
            with self.assertRaises(gsa.Other):
                gsa.check_code(apple, credentials, gsa.DEVICES, "123456")

    def test_anisette_timeout_has_a_distinct_error(self):
        client = Mock()
        client.post.side_effect = http.HttpError("it did not answer in time", timeout=True)
        server = anisette.Anisette(anisette.SERVERS[0], {"client_info": "test"})
        with self.assertRaises(anisette.Unavailable):
            server._get_headers(client, {})


if __name__ == "__main__":
    unittest.main()
