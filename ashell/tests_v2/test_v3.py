import os
import sys
import tempfile
import unittest
from unittest.mock import patch, Mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from siboot import v3, http
from siboot.apple import gsa, anisette


class Preview(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        env = patch.dict(os.environ, SIBOOT_HOME=home.name)
        env.start()
        self.addCleanup(env.stop)

    def test_single_otp_even_if_apple_repeats_challenge(self):
        with patch.object(gsa, "srp_login", return_value=("devices", {}, True)), \
             patch.object(gsa, "second_factor") as verify:
            with self.assertRaises(gsa.Other):
                gsa.login_on(Mock(), "", "", Mock())
            verify.assert_called_once()

    def test_no_automatic_trust_of_saved_custom_server(self):
        client = Mock()
        with patch.object(gsa, "saved_route", return_value=("https://untrusted.invalid", "advertised")):
            self.assertEqual(gsa.candidate_servers(client), anisette.SERVERS)
        client.get.assert_not_called()

    def test_selected_server_only(self):
        anisette.choose("https://ani.iloader.app")
        self.assertEqual(gsa.candidate_servers(None), ["https://ani.iloader.app"])
        for origin in ["http://example.org", "https://user@example.org", "https://host?q=token"]:
            with self.assertRaises(ValueError):
                anisette.choose(origin)

    def test_metadata_rejects_invalid_headers(self):
        client = Mock()
        client.get.return_value.json.return_value = {"client_info": "ok", "user_agent": "x\ny"}
        with self.assertRaises(anisette.Unavailable):
            anisette.advertised(client, anisette.SERVERS[0])
        self.assertFalse(client.get.call_args.kwargs["follow"])

    def test_same_origin_307_does_not_replay_signing_post(self):
        client = gsa.http_client()
        with patch.object(client, "_send", return_value=Mock(status=307, headers={"Location": "/next"})) as send:
            with self.assertRaises(http.HttpError):
                client.post("https://gsa.apple.com/start", body=b"test")
            send.assert_called_once()

    def test_public_http_200_is_not_proof_of_compatibility(self):
        response = Mock(ok=True, status=200)
        response.read.return_value = b"<html>captive portal</html>"
        with patch.object(http.Client, "get", return_value=response), patch.object(gsa, "resume") as auth:
            self.assertEqual(v3.wifi(Mock()), 1)
            auth.assert_not_called()

    def test_session_checks_team_without_persisting(self):
        with patch.object(gsa.Account, "load", return_value=Mock()), \
             patch("siboot.app.saved_team", return_value=("team", "", True)), \
             patch.object(gsa, "resume", return_value=(Mock(), Mock())) as resume, \
             patch.object(v3.portal, "Portal") as service:
            service.return_value.teams.return_value = [Mock(id="different")]
            self.assertEqual(v3.check_session(Mock()), 1)
            resume.assert_called_once_with(persist=False)
            self.assertFalse(service.call_args.kwargs["persist"])
            service.return_value.teams.return_value = [Mock(id="team")]
            self.assertEqual(v3.check_session(Mock()), 0)

    def test_token_timeout_reports_socket_family_without_peer_or_replay(self):
        import socket
        client = gsa.http_client()
        connection = Mock()
        connection.sock.family = socket.AF_INET6
        connection.getresponse.side_effect = TimeoutError()
        with patch.object(client, "_take", return_value=(connection, False)):
            with self.assertRaisesRegex(http.HttpError, r"HTTP response: .*IPv6") as failure:
                client.post("https://gsa.apple.com/path", body=b"sensitive")
            self.assertNotIn("sensitive", str(failure.exception))
            connection.endheaders.assert_called_once()
            connection.close.assert_called_once()

    def test_session_transport_error_is_attributed_without_replay(self):
        import socket
        gs = gsa.GrandSlam.__new__(gsa.GrandSlam)
        gs.http = gsa.http_client()
        gs.check_attempt = Mock()
        gs.info = {"client_info": "client", "user_agent": "test"}
        conn = Mock()
        conn.sock.family = socket.AF_INET
        conn.getresponse.side_effect = ConnectionResetError("private@example.org")
        with patch.object(gs.http, "_take", return_value=(conn, False)):
            try:
                gsa._post(gs, "https://gsa.apple.com/private", gsa.request_body({"o": "apptokens"}))
            except gsa.SignInNetworkError as exc:
                report = v3.reason(exc)
            else:
                self.fail("a reset is not a successful response")
        self.assertIn("Apple GSA · apptokens · HTTP response · connection reset · IPv4", report)
        self.assertNotIn("private", report)
        conn.endheaders.assert_called_once()

    def test_anisette_close_and_timeout_are_distinct(self):
        from http.client import RemoteDisconnected
        for exc, expected in [(RemoteDisconnected(), "closed without reply"), (TimeoutError(), "timeout")]:
            conn = Mock()
            conn.getresponse.side_effect = exc
            client = gsa.http_client()
            with patch.object(client, "_take", return_value=(conn, False)):
                with self.assertRaises(http.HttpError) as error:
                    client.post("https://host.invalid/v3/get_headers?private", body=b"secret")
            report = v3.reason(error.exception)
            self.assertIn("Anisette get_headers · HTTP response · " + expected, report)
            self.assertNotIn("private", report)
            self.assertNotIn("secret", report)

    def test_redact_failure(self):
        msg = v3.reason(http.HttpError("HTTP response: user@secret 123456", timeout=True))
        self.assertIn("HTTP response", msg)
        self.assertNotIn("secret", msg)
        self.assertNotIn("123456", msg)


if __name__ == "__main__":
    unittest.main()
