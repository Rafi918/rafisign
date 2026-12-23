import os
import plistlib
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from rafiboot import handover
from siboot.device import services


class Receipt(unittest.TestCase):
    def setUp(self):
        self.afc = Mock(spec=services.Afc)
        self.afc._fopen.side_effect = services.ServiceError("AFC error 8 (operation 0xD)")
        self.receipt = dict(importedAt=100, runId="private", linkID="secret", team="TEAM")
        self.data = {"RafiBootHandoverImported.v1": self.receipt}
        self.account = Mock(link_id="secret")

    def status(self, whole=True):
        self.afc.read_file.return_value = plistlib.dumps(self.data, fmt=plistlib.FMT_BINARY)
        with patch.object(handover.handoff, "_container", return_value=(self.afc, whole)), \
                patch("siboot.apple.gsa.Account.load", return_value=self.account), \
                patch("siboot.app.saved_team", return_value=("TEAM", "", True)):
            result = handover.import_status(None, "test")
        self.afc.close.assert_called()
        self.afc.write_file.assert_not_called()
        self.afc.remove.assert_not_called()
        self.assertNotRegex(result, "secret|private|TEAM")
        return result

    def test_pending_beats_receipt_without_reading_seed(self):
        self.afc._fopen.side_effect = None
        self.assertIn("بعده موجود", self.status(False))
        self.afc._fopen.assert_called_once_with("/SideStore/Documents/RafiBootHandover.json", services.READ)
        self.afc.read_file.assert_not_called()
        self.afc._fclose.assert_called_once()

    def test_latest_delivery_needs_matching_run(self):
        with patch.object(handover.state, "read_text", return_value="private"):
            self.assertTrue(self.status().startswith("✓"))
        with patch.object(handover.state, "read_text", return_value="older"):
            self.assertFalse(self.status().startswith("✓"))

    def test_historical_only_and_matching(self):
        self.assertIn("سابق", self.status())
        self.receipt["team"] = "other"
        self.assertIn("ما نكدر", self.status())
        self.receipt.update(team="TEAM", linkID="legacy")
        self.account.link_id = "legacy"
        self.assertIn("ما نكدر", self.status())

    def test_newer_event_supersedes_receipt(self):
        self.data["RafiBootHandoverFailed.v1"] = dict(at=101, reason="private")
        self.assertIn("رفض", self.status())
        self.data["RafiBootHandoverSkipped.v1"] = dict(at=102, reason="guest-signed-out")
        self.assertIn("تسجيل الخروج", self.status())
        self.receipt["importedAt"] = 102
        self.assertIn("ما نكدر", self.status())

    def test_legacy_delivery_is_not_identity(self):
        self.account.link_id = "legacy"
        self.receipt.update(linkID="legacy", runId="a"*32)
        with patch.object(handover.state, "read_text", return_value="a"*32):
            result = self.status()
            self.assertIn("يطابق آخر تسليم", result)
            self.assertFalse(result.startswith("✓"))
            for change in (dict(team="other"), dict(team="TEAM", runId="b"*32),
                           dict(runId="a"*32, linkID="other")):
                self.receipt.update(change)
                self.assertNotIn("يطابق آخر تسليم", self.status())

    def test_safe_distinct_diagnostics(self):
        self.account.link_id = "legacy"
        self.assertIn("معرّف ربط", self.status())
        self.data.clear()
        self.assertIn("ما لقينا سجل", self.status())
        self.afc.read_file.side_effect = OSError("secret")
        self.assertIn("قراءة تفضيلات", self.status())

    def test_missing_unreadable_and_corrupt(self):
        self.receipt["importedAt"] = "private"
        self.assertIn("ما نكدر", self.status())
        self.data.clear()
        self.assertIn("ما نكدر", self.status())
        self.afc._fopen.side_effect = services.ServiceError("secret")
        self.assertIn("ما نكدر", self.status())


if __name__ == "__main__":
    unittest.main()
