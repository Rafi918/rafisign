import os
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from siboot import maintenance, renew_history, state, v3


class DailyStatus(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        home = patch.dict(os.environ, SIBOOT_HOME=folder.name)
        home.start()
        self.addCleanup(home.stop)

    def test_rolling_window_and_redaction(self):
        for i in range(34):
            renew_history.save(dict(run=str(i), phase="complete", verified=1, total=1, exit=0),
                               {"apps": [dict(name="YouTube\nuser@example.com", status="current",
                                              expires=int(time.time())+600000, password="private")]})
        self.assertEqual(len(renew_history.rows()), 30)
        self.assertEqual(renew_history.rows()[-1]["run"], "4")
        lines = []
        v3.run(["dashboard"], lines.append)
        self.assertIn("YouTube", str(lines))
        self.assertNotIn("example.com", state.read_text(renew_history.FILE))
        self.assertNotIn("private", state.read_text(renew_history.FILE))

    def test_alert_only_on_missing_or_failed_run(self):
        lines = []
        self.assertEqual(v3.run(["alert"], lines.append), 0)
        self.assertTrue(lines)
        def success(report):
            report.checkpoint("verify", 1, "verified", int(time.time()) + 600000)
            return 0
        maintenance.run("renew", success, lines.append)
        self.assertEqual(renew_history.snapshot()["latest"]["verified"], 1)
        lines.clear()
        v3.run(["alert"], lines.append)
        self.assertEqual(lines, [])
        maintenance.run("renew", lambda _: 1, lines.append)
        v3.run(["alert"], lines.append)
        self.assertIn("غير مكتمل", str(lines))

    def test_preview_does_not_use_stable_rollback(self):
        with patch("siboot.preview_update.run", return_value=0) as switch, \
                patch("siboot.maintenance.update.rollback") as stable:
            self.assertEqual(v3.run(["rollback"]), 0)
            switch.assert_called_once()
            stable.assert_not_called()


if __name__ == "__main__":
    unittest.main()
