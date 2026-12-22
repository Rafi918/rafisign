import os
import sys
import time
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch, Mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from siboot import diagnostics as d, v3, http, state
from siboot.apple import gsa, anisette


class Report(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.path = Path(root.name) / "RafiBoot-report.txt"
        for context in (patch.dict(os.environ, SIBOOT_HOME=str(Path(root.name) / ".siboot")),
                        patch.object(d.session, "route", return_value=d.session.NO_VPN)):
            context.start()
            self.addCleanup(context.stop)
        self.account = gsa.Account("private@example.org", "secret-id", xcode_token="secret-token",
                                   xcode_expiry_ms=1)
        self.account.save()
        state.write_private(state.path("team"), "private-team")
        state.write_private(state.path("siboot.log"), "private-log")
        anisette.choose("https://private-server.invalid")

    def test_timeout_file_is_safe_and_existing_account_unchanged(self):
        raw = Path(state.path("account.plist")).read_bytes()
        def slow(check):
            check.mark("Anisette get_headers response")
            time.sleep(0.15)
            raise ValueError("private-error")
        real_resume = gsa.resume
        def bounded(**kwargs):
            self.assertFalse(kwargs["persist"])
            return real_resume(timeout=0.05, **kwargs)
        with patch.object(v3, "wifi", return_value=0), patch.object(gsa, "resume", bounded), \
             patch.object(gsa, "_resume_saved", slow):
            self.assertEqual(v3.run(["report"], Mock()), 1)
        text = self.path.read_text()
        self.assertIn("expired", text)
        self.assertIn("Anisette get_headers response", text)
        self.assertIn("session or team not verified", text)
        self.assertNotIn("private", text)
        self.assertNotIn("secret", text)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(Path(state.path("account.plist")).read_bytes(), raw)

    def test_failed_public_probe_skips_session_and_replaces_stale_file(self):
        self.path.write_text("old success")
        with patch.object(http.Client, "get", side_effect=http.HttpError("private-error")), \
             patch.object(gsa, "resume") as auth:
            self.assertEqual(v3.run(["report"], Mock()), 1)
            auth.assert_not_called()
        text = self.path.read_text()
        self.assertNotIn("old success", text)
        self.assertNotIn("private", text)
        self.assertIn("session check skipped", text)

    def test_matching_team(self):
        with patch.object(v3, "wifi", return_value=0), \
             patch.object(gsa, "resume", return_value=(Mock(), self.account)), \
             patch.object(v3.portal, "Portal") as client:
            client.return_value.teams.return_value = [Mock(id="private-team")]
            self.assertEqual(v3.run(["report"], Mock()), 0)
            self.assertFalse(client.call_args.kwargs["persist"])
        self.assertNotIn("private", self.path.read_text())
        self.assertIn("session and team verified", self.path.read_text())

    def test_deadline_caps_http_timeout_before_transmission(self):
        def worker(check):
            self.assertLessEqual(check.budget(30), 1)
            client = gsa.http_client()
            client.attempt = check
            conn = Mock()
            conn.getresponse.side_effect = TimeoutError()
            with patch.object(client, "_take", return_value=(conn, False)):
                with self.assertRaises(http.HttpError):
                    client.post("https://example.org/v3/get_headers", body=b"private")
            self.assertLessEqual(conn.sock.settimeout.call_args.args[0], 1)
            conn.endheaders.assert_called_once()
            return Mock(), self.account, False
        events = []
        with patch.object(gsa, "_resume_saved", worker):
            gsa.resume(timeout=1, persist=False, progress=events.append)
        self.assertIn("Anisette get_headers response", events)


if __name__ == "__main__":
    unittest.main()
