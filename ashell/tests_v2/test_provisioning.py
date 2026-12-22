import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from siboot import http, diagnostics
from siboot.apple import gsa, anisette

ALT = "https://ani.iloader.app"


class Upgrade(unittest.TestCase):
    def connect(self, reply):
        self.sock = Mock()
        self.sock.recv.return_value = reply
        with patch.object(http.socket, "create_connection", return_value=self.sock), \
             patch.object(http, "_proxy_for", return_value=None), \
             patch.object(http.os, "urandom", return_value=b"the sample nonce"):
            return http.websocket("ws://localhost/ws")

    def test_upgrade_and_first_frame(self):
        ws = self.connect(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                          b"Connection: keep-alive, Upgrade\r\n"
                          b"Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n\x81\x02OK")
        self.assertEqual(ws.next_text(1), "OK")
        ws.close()

    def test_probe_sends_no_identity_and_closes(self):
        for data, valid in [('{"result":"GiveIdentifier"}', True), ("{}", False), ("bad", False)]:
            ws = Mock()
            ws.next_text.return_value = data
            with patch.object(http, "websocket", return_value=ws):
                self.assertEqual(diagnostics.provisioning_probe(ALT, Mock()), valid)
            ws.send_text.assert_not_called()
            ws.close.assert_called_once()

    def test_invalid_upgrade_is_closed(self):
        for reply in (b"HTTP/1.1 101 Switching Protocols\r\n\r\n", b"HTTP/1.1 503 private\r\n\r\n"):
            with self.assertRaises(http.HttpError) as error:
                self.connect(reply)
            self.assertNotIn("private", str(error.exception))
            self.sock.close.assert_called_once()
            self.sock.sendall.assert_called_once()

    def test_upgrade_timeout_identifies_phase(self):
        sock = Mock()
        sock.recv.side_effect = TimeoutError()
        phases = []
        with patch.object(http.socket, "create_connection", return_value=sock), \
             patch.object(http, "_proxy_for", return_value=None), self.assertRaises(http.HttpError) as error:
            http.websocket("ws://localhost/ws", mark=phases.append)
        self.assertTrue(error.exception.timeout)
        self.assertEqual(error.exception.service, "Anisette WebSocket")
        self.assertEqual(phases[-1], "Anisette WebSocket HTTP response")
        sock.close.assert_called_once()


class Recovery(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        env = patch.dict(os.environ, SIBOOT_HOME=tmp.name)
        env.start()
        self.addCleanup(env.stop)
        self.server = anisette.Anisette(anisette.SERVERS[1], {"client_info": "sample"})
        self.server.adi_pb = b"original"
        self.server._save()
        self.file = Path(self.server.state_path())
        self.previous = self.file.read_bytes()
        self.key = self.server.keychain_id
        self.gs = Mock(verification_started=False)
        self.server._get_headers = Mock(return_value={"message": "identity -45061"})

    def test_refused_then_socket_timeout_preserves_identity(self):
        with patch.object(http, "websocket", side_effect=http.HttpError("timeout", True)), \
             self.assertRaises(anisette.Unavailable):
            self.server.headers(Mock(), self.gs)
        self.assertEqual(self.previous, self.file.read_bytes())
        self.assertEqual(self.key, self.server.keychain_id)
        self.assertEqual(self.server.adi_pb, b"original")
        self.gs.check_attempt.mark.assert_any_call("Anisette get_headers -45061")

    def test_only_one_reprovision_attempt(self):
        self.server._provision = Mock(side_effect=lambda gs: setattr(self.server, "adi_pb", b"new"))
        with self.assertRaises(anisette.Unavailable):
            self.server.headers(Mock(), self.gs)
        self.server._provision.assert_called_once()
        self.assertEqual(self.previous, self.file.read_bytes())

    def test_never_change_identity_during_verification(self):
        self.gs.verification_started = True
        self.server._provision = Mock()
        with self.assertRaises(anisette.Unavailable):
            self.server.headers(Mock(), self.gs)
        self.server._provision.assert_not_called()
        self.assertEqual(self.key, self.server.keychain_id)

    def test_temporary_route_does_not_modify_saved_selection(self):
        anisette.choose(self.server.server)
        gsa._save_route(self.server.server, anisette.ADVERTISED)
        gsa.Account("sample@example.invalid").save()
        with patch.object(gsa, "_available_routes", return_value=[]) as probe, \
             self.assertRaises(gsa.SignInNetworkError):
            gsa.resume(persist=False, diagnostic_server=ALT)
        self.assertEqual(probe.call_args.args[0], [ALT])
        self.assertEqual(anisette.chosen(), self.server.server)
        self.assertEqual(gsa.saved_route()[0], self.server.server)
        with self.assertRaises(ValueError):
            gsa.resume(diagnostic_server=ALT)


if __name__ == "__main__":
    unittest.main()
