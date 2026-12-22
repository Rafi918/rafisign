import json
import os
from pathlib import Path
import plistlib
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from siboot import http, state, v3
from siboot.apple import anisette, gsa, portal


class Recovery(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.report = Path(tmp.name) / "RafiBoot-recovery.txt"
        env = patch.dict(os.environ, SIBOOT_HOME=tmp.name + "/.siboot")
        env.start()
        self.addCleanup(env.stop)
        self.route = anisette.SERVERS[1]
        self.info = {"client_info": "sample", "user_agent": "sample"}
        self.identity = anisette.Anisette(self.route, self.info)
        self.identity.adi_pb = b"old"
        self.identity._save()
        self.account = gsa.Account("private@example.invalid", "private", "private", b"test", b"test")
        self.account.save()
        state.write_private(state.path("team"), "TEAM\nprivate\nfree")
        gsa._save_route(self.route, anisette.ADVERTISED)
        self.original = {p: p.read_bytes() for p in map(Path, (self.identity.state_path(),
                         state.path("team"), state.path("account.plist"), state.path("anisette-server")))}
        self.ws = Mock()
        self.frames = [{"result": "GiveIdentifier"}, {"result": "GiveStartProvisioningData"},
                       {"result": "GiveEndProvisioningData", "cpim": "test"},
                       {"result": "ProvisioningSuccess", "adi_pb": "bmV3"}]
        self.ws.next_text.side_effect = list(map(json.dumps, self.frames))
        self.headers = {"result": "Headers", "X-Apple-I-MD-M": "private", "X-Apple-I-MD": "private"}
        self.requests = []
        self.replies = [{"spim": "test"}, {"ptm": "test", "tk": "test"},
                        {"Status": {"ec": 0}, "et": b"XYZ" + bytes(48)}]
        self.teams = {"teams": [{"teamId": "TEAM"}]}

    def invoke(self, expected):
        token = {"token": "private", "expiry": int((time.time() + 3600)*1000)}
        opened = plistlib.dumps({"status-code": 200, "t": {"com.apple.gs.xcode.auth": token}})
        replies = [{"message": "-45061"}, self.headers, self.headers]

        def get_headers(client, body, guard):
            self.requests.append(body["identifier"])
            return replies.pop(0)

        with patch.object(anisette, "advertised", return_value=self.info), \
             patch.object(anisette.Anisette, "_get_headers", side_effect=get_headers), \
             patch.object(http, "websocket", return_value=self.ws), \
             patch.object(gsa.GrandSlam, "url", side_effect=lambda key: key), \
             patch.object(gsa.GrandSlam, "plist_post", side_effect=self.replies) as post, \
             patch.object(gsa.crypto, "aes_gcm_open", return_value=opened), \
             patch.object(portal.Portal, "_post", side_effect=[self.teams]) as teams:
            self.assertEqual(v3.run(["recover"], Mock()), expected)
        self.out = self.report.read_text()
        self.assertNotIn("private", self.out)
        if expected:
            for path, previous in self.original.items():
                self.assertEqual(path.read_bytes(), previous)
        return post, teams

    def test_verified_recovery_keeps_identifier(self):
        post, teams = self.invoke(0)
        self.assertEqual([c.args[0] for c in post.call_args_list],
                         ["midStartProvisioning", "midFinishProvisioning", "gsService"])
        teams.assert_called_once()
        self.assertEqual(len(set(self.requests)), 1)
        stored = anisette.Anisette(self.route, self.info)
        self.assertEqual(stored.adi_pb, b"new")
        self.assertEqual(stored.keychain_id, self.identity.keychain_id)
        self.assertTrue(gsa.Account.load().token_fresh())

    def test_token_lost_after_reprovision(self):
        failure = RuntimeError("private")
        failure.__cause__ = http.HttpError("HTTP response", timeout=True)
        self.replies[-1] = failure
        post, teams = self.invoke(1)
        self.assertEqual(post.call_count, 3)
        teams.assert_not_called()
        self.assertIn("apptokens", self.out)
        self.assertIn("timeout", self.out)
        self.assertEqual(len(set(self.requests)), 1)

    def test_unexpected_team(self):
        self.teams = {"teams": [{"teamId": "other"}]}
        self.invoke(1)
        self.assertIn("saved team not confirmed", self.out)

    def test_1100_no_replay(self):
        self.teams = portal.PortalError("private", 1100)
        post, teams = self.invoke(1)
        self.assertEqual(post.call_count, 3)
        teams.assert_called_once()
        self.assertIn("تسجيل الدخول", self.out)

    def test_duplicate_start_does_not_replay_post(self):
        self.ws.next_text.side_effect = list(map(json.dumps, self.frames[:2] + self.frames[1:]))
        post, teams = self.invoke(1)
        post.assert_called_once()
        teams.assert_not_called()
        self.ws.close.assert_called_once()

    def test_empty_start_never_forwarded(self):
        self.replies[0] = {}
        post, teams = self.invoke(1)
        post.assert_called_once()
        self.ws.send_text.assert_called_once()
        teams.assert_not_called()

    def test_metadata_change_never_creates_new_identity(self):
        self.info = {"client_info": "changed", "user_agent": "sample"}
        post, teams = self.invoke(1)
        post.assert_not_called()
        teams.assert_not_called()
        self.assertIn("missing saved provisioning", self.out)

    def test_provider_change_stops_before_any_requests(self):
        anisette.choose(anisette.SERVERS[2])
        post, teams = self.invoke(1)
        post.assert_not_called()
        teams.assert_not_called()
        self.assertFalse(self.requests)

    def test_setup_does_not_consume_token_window_or_override_explicit_timeout(self):
        for timeout, expected in [(None, 15.75), (20, 1.75)]:
            now = [0.]
            def setup(guard):
                now[0] = 18.
                guard.reserve_token()
                self.assertAlmostEqual(guard.budget(60), expected)
                self.assertIsNone(guard.reserve_token)
                return Mock(), self.account, False
            with patch.object(gsa, "_resume_saved", side_effect=setup), \
                 patch.object(gsa.time, "monotonic", side_effect=lambda: now[0]):
                gsa.resume(timeout=timeout, persist=False)


if __name__ == "__main__":
    unittest.main()
