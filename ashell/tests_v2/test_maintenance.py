import json
import os
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from siboot import maintenance, state
from siboot.apple.gsa import Account
from rafiboot import handover


class Maintenance(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = patch.dict(os.environ, SIBOOT_HOME=tmp.name)
        home.start()
        self.addCleanup(home.stop)

    def test_today_rejects_old_and_incomplete_runs(self):
        import time
        lines = []
        self.assertEqual(maintenance.today(lines.append), 1)
        def action(report):
            report.checkpoint("verify", 1, "verified", int(time.time()) + 604800)
            return 0
        self.assertEqual(maintenance.run("renew", action, lines.append), 0)
        self.assertEqual(maintenance.today(lines.append), 0)
        self.assertIn("1 من 1", lines[-1])
        with patch("siboot.maintenance.time.strftime", return_value="2099-01-01 "):
            self.assertEqual(maintenance.today(lines.append), 1)
        state.write_private(state.path("renew-start.txt"), "new run")
        self.assertEqual(maintenance.today(lines.append), 1)

    def test_reports_are_redacted(self):
        def renew(say):
            say("example@test.org password=secret xcodeToken=abcdef")
            return 1
        self.assertEqual(maintenance.run("renew", renew, lambda line: None), 1)
        report = state.read_text("last-renew.txt")
        self.assertIn("exit=1", report)
        for secret in ("example@test.org", "secret", "abcdef"):
            self.assertNotIn(secret, report)

    def test_signing_network_distinguishes_apple_and_anisette(self):
        def get(url, **kwargs):
            code = 503 if "gsa.apple.com" in url else 401 if "developerservices2.apple.com" in url else 200
            return Mock(status=code, ok=code == 200)
        lines = []
        with patch.object(maintenance.http, "Client", return_value=Mock(get=get)):
            self.assertFalse(maintenance.signing_network(lines.append))
        self.assertTrue(any("gsa.apple.com" in line and "503" in line for line in lines))
        self.assertTrue(any("خدمات المطوّرين" in line and "يطلب مصادقة" in line for line in lines))
        self.assertTrue(any("Anisette" in line and "200" in line for line in lines))

    def test_interrupted_run_marks_the_old_report(self):
        def interrupted(report):
            raise KeyboardInterrupt()
        with self.assertRaises(KeyboardInterrupt):
            maintenance.run("renew", interrupted, print)
        self.assertTrue(state.read_text("renew-start.txt"))
        maintenance.run("renew", lambda report: 1, print)
        self.assertFalse(state.read_text("renew-start.txt"))
        self.assertIn("exit=1", state.read_text("last-renew.txt"))

    def test_open_page_records_failure_without_opening_a_window(self):
        from siboot import main
        with patch.object(main.Running, "load", return_value=Mock()), patch.object(main, "show_page") as show:
            self.assertEqual(main.main(["daily"]), 1)
            show.assert_not_called()
        self.assertIn("quit", state.read_text("last-renew.txt"))

    def test_parallel_renewals_are_refused(self):
        other = Mock()
        def renew(say):
            self.assertEqual(maintenance.run("renew", other, say), 1)
            return 0
        self.assertEqual(maintenance.run("renew", renew, lambda line: None), 0)
        other.assert_not_called()

    def test_shortcut_dispatches_after_report_without_private_data(self):
        from urllib.parse import parse_qs, urlsplit
        from siboot import ashell
        for code in (0, 1):
            def action(report):
                report("private-app-name")
                return code
            def dispatch(args):
                self.assertIn("exit=%d" % code, state.read_text("last-renew.txt"))
                self.assertEqual(args[0], "openurl")
                self.assertNotIn("private-app-name", args[1])
                query = parse_qs(urlsplit(args[1]).query)
                self.assertEqual(query["name"], ["RafiDone"])
                self.assertIn("1 من 2", query["text"][0])
                self.assertEqual("غير مكتمل" in query["text"][0], code == 1)
                return 0
            with patch.object(ashell, "_run", side_effect=dispatch) as call:
                self.assertEqual(maintenance.shortcut(action, dict(verified=1, total=2), print), code)
                call.assert_called_once()

    def test_dispatch_failure_is_visible_even_after_verified_renewal(self):
        from siboot import ashell
        from urllib.parse import unquote
        outcome = dict(verified=1, total=2, near_expiry=1)
        with patch.object(ashell, "_run", return_value=1) as call:
            self.assertEqual(maintenance.shortcut(lambda report: 1, outcome, print), 1)
            self.assertIn("أقل من يومين", unquote(call.call_args.args[0][1]))
            self.assertEqual(maintenance.shortcut(lambda report: 0, {}, print), 1)
        self.assertIn("RafiDone", state.read_text("last-renew.txt"))
        self.assertIn("shortcut_exit=1", state.read_text("last-renew.txt"))
        self.assertTrue(state.read_text("renew-success.txt"))
        self.assertTrue(state.read_text("renew-failure.txt"))

    def test_status_hides_previous_report_while_interrupted(self):
        state.write_private(state.path("last-renew.txt"), "old success exit=0")
        state.write_private(state.path("renew-start.txt"), "current run")
        lines = []
        maintenance.inspect(lines.append, False)
        self.assertIn("current run", " ".join(lines))
        self.assertNotIn("old success", " ".join(lines))

    def test_v2_lock_blocks_v3_and_dispatch(self):
        import fcntl
        from siboot import ashell
        with open(state.path("maintenance.lock"), "a") as lock, patch.object(ashell, "_run") as dispatch:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            work = Mock()
            self.assertEqual(maintenance.shortcut(work, {}, print), 1)
            work.assert_not_called()
            dispatch.assert_not_called()
        self.assertFalse(state.read_text("renew-journal.json"))

    def test_partial_journal_is_archived_never_resumed_as_success(self):
        def interrupted(report):
            report("user@example.org")
            report.checkpoint("registered", 1, "pending")
            raise KeyboardInterrupt()
        with self.assertRaises(KeyboardInterrupt):
            maintenance.run("renew", interrupted, print)
        previous = state.read_text("renew-start.txt")
        self.assertEqual(maintenance.run("renew", lambda report: 1, print), 1)
        old = json.loads(state.read_text("renew-interrupted.json"))
        self.assertEqual(old["run"], previous)
        self.assertEqual(old["phase"], "interrupted")
        self.assertNotIn("example.org", str(old))
        self.assertEqual(old["apps"]["1"]["status"], "pending")
        new = json.loads(state.read_text("renew-journal.json"))
        self.assertNotEqual(old["run"], new["run"])
        self.assertEqual(new["apps"], {})
        self.assertEqual(new["exit"], 1)

    def test_expired_pending_or_failed_cannot_count(self):
        def action(report):
            report.checkpoint("verify", 1, "verified", 1000)
            report.checkpoint("verify", 2, "pending")
            report.checkpoint("verify", 3, "failed")
            return 0
        self.assertEqual(maintenance.run("renew", action, print), 1)
        result = json.loads(state.read_text("renew-journal.json"))
        self.assertEqual(result["verified"], 0)
        self.assertEqual(result["total"], 3)
        self.assertEqual(result["apps"]["1"]["status"], "unverified")

    def test_busy_shortcut_does_not_disconnect_another_run(self):
        from siboot import ashell
        with patch.object(ashell, "_run") as call:
            maintenance.run("renew", lambda report: maintenance.shortcut(Mock(), {}, report), print)
            call.assert_not_called()

    def test_shortcut_cleans_up_after_error(self):
        from siboot import ashell
        with patch.object(ashell, "_run", return_value=0) as call:
            self.assertEqual(maintenance.shortcut(Mock(side_effect=ValueError()), {}, print), 1)
            call.assert_called_once()

    def test_link_survives_resume_but_not_another_login(self):
        account = Account("test@example.org", "001")
        account.save()
        self.assertEqual(Account.load().link_id, account.link_id)
        self.assertNotEqual(Account("test@example.org", "001").link_id, account.link_id)

    def test_sign_out_cancels_only_the_current_handover(self):
        account = Account("test@example.org", "001")
        afc = Mock()
        apps = [{"CFBundleIdentifier": handover.payload.BUNDLE_ID}]
        with patch.object(handover.services, "installed_apps", return_value=apps), \
             patch.object(handover.handoff, "_container", return_value=(afc, True)):
            for link in ("another", account.link_id):
                afc.read_file.return_value = json.dumps(dict(
                    email=account.email, adsid=account.adsid, linkID=link))
                handover.cancel_pending(None, account)
                self.assertEqual(afc.remove.call_count, int(link == account.link_id))


if __name__ == "__main__":
    unittest.main()
