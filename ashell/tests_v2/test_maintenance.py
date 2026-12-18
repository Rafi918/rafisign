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

    def test_reports_are_redacted(self):
        def renew(say):
            say("example@test.org password=secret xcodeToken=abcdef")
            return 1
        self.assertEqual(maintenance.run("renew", renew, lambda line: None), 1)
        report = state.read_text("last-renew.txt")
        self.assertIn("exit=1", report)
        for secret in ("example@test.org", "secret", "abcdef"):
            self.assertNotIn(secret, report)

    def test_parallel_renewals_are_refused(self):
        other = Mock()
        def renew(say):
            self.assertEqual(maintenance.run("renew", other, say), 1)
            return 0
        self.assertEqual(maintenance.run("renew", renew, lambda line: None), 0)
        other.assert_not_called()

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
