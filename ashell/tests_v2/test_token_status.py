import os
import sys
import plistlib
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from siboot import v3
from siboot.apple import gsa


class Status(unittest.TestCase):
    def setUp(self):
        quiet = patch.object(gsa, "log")
        self.log = quiet.start()
        self.addCleanup(quiet.stop)
        self.acc = gsa.Account(xcode_token="previous", xcode_expiry_ms=1234)
        self.gs = Mock()
        self.gs.plist_post.return_value = {"Status": {"ec": "0"}, "et": b"XYZ" + bytes(48)}

    def test_refusal_codes_do_not_include_apple_message(self):
        for ec in (-22411, "-22411", "1100", -29004, "-22406"):
            with self.assertRaises(gsa.LoginError) as found:
                gsa.check({"Status": {"ec": ec, "em": "private@example.com"}})
            self.assertEqual(v3.reason(found.exception), "Apple GSA · ec=%s" % ec)
            self.assertNotIn("private", str(found.exception))

    def test_invalid_status_is_never_success_or_exported(self):
        for status in (False, None, "private", "123456", 0.0, "-"):
            with self.assertRaises(gsa.InvalidAppleReply) as found:
                gsa.check({"Status": {"ec": status}})
            self.assertEqual(v3.reason(found.exception), "Apple GSA · invalid status code")
        self.log.assert_not_called()

    def test_http_success_can_still_mean_action_unavailable(self):
        self.gs.plist_post.return_value = {"Status": {"ec": "-22411"}}
        with self.assertRaises(gsa.ActionUnavailable) as result:
            gsa.app_token(self.gs, self.acc)
        self.assertIsInstance(result.exception, gsa.Stop)
        self.assertEqual(v3.reason(result.exception), "Apple GSA · ec=-22411")
        self.gs.plist_post.assert_called_once()
        self.assertEqual((self.acc.xcode_token, self.acc.xcode_expiry_ms), ("previous", 1234))

    def test_missing_envelope_field(self):
        self.gs.plist_post.return_value = {"Status": {"ec": 0}}
        with self.assertRaises(gsa.InvalidAppleReply) as found:
            gsa.app_token(self.gs, self.acc)
        self.assertEqual(v3.reason(found.exception), "Apple GSA · no encrypted token")

    def reply(self, status, entry):
        data = plistlib.dumps({"status-code": status, "t": {"com.apple.gs.xcode.auth": entry}})
        with patch.object(gsa.crypto, "aes_gcm_open", return_value=data):
            gsa.app_token(self.gs, self.acc)

    def test_malformed_or_refused_token_preserves_account(self):
        for status, entry in [(200, {}), ("200", {"token": "short", "expiry": 1}),
                              (200, {"token": "private", "expiry": True}), (401, {}), (503, {}), (429, {})]:
            with self.assertRaises(gsa.LoginError) as found:
                self.reply(status, entry)
            self.assertEqual((self.acc.xcode_token, self.acc.xcode_expiry_ms), ("previous", 1234))
            self.assertNotIn("private", v3.reason(found.exception))
            if status != 200 and status != "200":
                self.assertIn("status=%d" % status, v3.reason(found.exception))

    def test_numeric_strings_and_valid_expiry(self):
        expiry = int((time.time()+3600)*1000)
        self.reply("200", {"token": "replacement", "expiry": str(expiry)})
        self.assertEqual((self.acc.xcode_token, self.acc.xcode_expiry_ms), ("replacement", expiry))


if __name__ == "__main__":
    unittest.main()
