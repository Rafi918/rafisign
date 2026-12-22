import http.client as wire
import os
import plistlib
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from siboot import diagnostics, http, v3
from siboot.apple import gsa, anisette


class Routes(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / "RafiBoot-routes.txt"
        env = patch.dict(os.environ, SIBOOT_HOME=temp.name + "/.siboot")
        env.start()
        self.addCleanup(env.stop)

    def test_public_only(self):
        def info(client, server, **kwargs):
            if "iloader" in server:
                raise RuntimeError("PRIVATE")
            return {"client_info": "<macOS;27.0;PRIVATE>"}
        with patch.object(anisette, "advertised", side_effect=info), \
             patch.object(gsa.Account, "load") as load, \
             patch.object(diagnostics, "provisioning_probe", return_value=True) as probe:
            self.assertEqual(v3.run(["routes"], lambda _: None), 1)
        probe.assert_called_once()
        load.assert_not_called()
        report = self.path.read_text()
        self.assertIn("PASS", report)
        self.assertIn("FAIL", report)
        self.assertNotIn("PRIVATE", report)

    def test_deadline_no_late_overwrite(self):
        release = threading.Event()
        def slow(*args, **kwargs):
            release.wait(2)
            raise RuntimeError("PRIVATE")
        with patch.object(anisette, "advertised", side_effect=slow):
            try:
                self.assertEqual(diagnostics.routes(lambda _: None, timeout=.05), 1)
                self.assertEqual(self.path.read_text().count("TIMEOUT"), 2)
            finally:
                release.set()

    def test_profile_is_scoped(self):
        saved = (anisette.SERVERS[0], anisette.CURRENT_MAC)
        self.assertEqual(gsa._route_claim(saved[0], saved), saved[1])
        self.assertEqual(gsa._route_claim(anisette.SERVERS[1], saved), anisette.ADVERTISED)

    def test_post_no_reply_vs_apple_error(self):
        seen = []

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                seen.append(plistlib.loads(body)["Request"]["o"])
                if seen[-1] == "init":
                    self.close_connection = True
                    return
                reply = plistlib.dumps({"Response": {"Status": {"ec": -22411}}})
                self.send_response(200)
                self.send_header("Content-Length", str(len(reply)))
                self.end_headers()
                self.wfile.write(reply)

        with HTTPServer(("127.0.0.1", 0), Handler) as server, patch.object(http, "_proxy_for", return_value=None):
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                url = "http://127.0.0.1:%d/" % server.server_port
                gs = gsa.GrandSlam(anisette.SERVERS[0], {"client_info": "test", "user_agent": "test"},
                                   anisette.ADVERTISED)
                with self.assertRaises(gsa.SignInNetworkError) as caught:
                    gsa._post(gs, url, gsa.request_body({"o": "init"}))
                self.assertIn("closed without HTTP response", str(caught.exception))
                self.assertIn("closed without reply", v3.reason(caught.exception))
                result = gsa._post(gs, url, gsa.request_body({"o": "apptokens"}))
                self.assertEqual(result["Status"]["ec"], -22411)
                self.assertEqual(seen, ["init", "apptokens"])
                self.assertEqual(http.cause(ConnectionResetError()), "connection reset")
                self.assertEqual(http.cause(wire.IncompleteRead(b"")), "incomplete HTTP body")
            finally:
                server.shutdown()
                worker.join()


if __name__ == "__main__":
    unittest.main()
