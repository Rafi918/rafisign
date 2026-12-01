"""RafiBoot's page, in a-Shell's own browser: rafiboot serves it on
this iPhone's loopback and opens it there (main.py).

The page reads rafiboot's state (`api/state`), sends what's tapped
(`api/action`), and reads the log (`api/log`). The keeping-to-this-
iPhone discipline is the engine's (siboot.web), unchanged:

* Every path starts with 128 random bits, kept from run to run (the
  key). Any app on the iPhone, and any website open in Safari, can
  reach a loopback port, but none can guess the key.
* The listener takes connections on 127.0.0.1 alone, and the Host
  header must name the loopback and this port: no DNS rebinding.
* A POST must come from this page's own origin when the browser
  names one, and an action must be JSON, so a form on another site
  can't send one.
* The page loads its scripts from nowhere else, can't be framed and
  sends no referrer: its address carries the key.
* What's typed (an Apple ID's password, a code) goes to the question
  that asked for it and no further: it's never part of the state
  sent back.

iOS takes a suspended app's sockets: a listener that stops answering
is made again on the same port (`Web.watch`), and the page, which
keeps polling, goes on by itself.
"""

import json
import os
import pkgutil
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from siboot import app as app_mod
from siboot import state as engine_state
from siboot.log import line as log

CSP = ("default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; "
       "img-src 'self' data: https:; media-src 'self' blob: mediastream:; base-uri 'none'; form-action 'none'; "
       "frame-ancestors 'none'")
HEAD_WAIT = 15      # a request's head must come this soon
BODY_WAIT = 60      # a body that sends nothing for this long has stopped
# Links the page may hand to iOS (`open_url`): the app rafiboot
# installs, and web pages.
OPENABLE = ("livecontainer://", "sidestore://", "https://", "shortcuts://")


class Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def handle_error(self, request, client_address):
        # a-Shell's browser drops a request it no longer needs: no
        # traceback for that.
        import sys
        e = sys.exc_info()[1]
        if not isinstance(e, (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, socket.timeout,
                              TimeoutError)):
            log("web: %s" % e)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"       # every answer closes its connection
    timeout = HEAD_WAIT

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, body=b"", kind="text/plain", cache="no-store", extra=()):
        body = body.encode() if isinstance(body, str) else body
        try:
            self.send_response(code)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", cache)
            self.send_header("Content-Security-Policy", CSP)
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Referrer-Policy", "no-referrer")
            for k, v in extra:
                self.send_header(k, v)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, socket.timeout, TimeoutError):
            pass

    def _json(self, value):
        self._send(200, json.dumps(value), "application/json")

    def _ours(self):
        port = self.server.web.port
        return ("127.0.0.1:%d" % port, "localhost:%d" % port)

    def _route(self):
        """(route, query) for a request with the page's key, else None
        (and the answer sent)."""
        web = self.server.web
        if (self.headers.get("Host") or "") not in self._ours():
            self._send(403)
            return None
        rest = self.path.lstrip("/")
        key, slash, route = rest.partition("/")
        if key != web.key:
            self._send(404)
            return None
        if not slash:
            self._send(301, extra=[("Location", "/%s/" % web.key)])
            return None
        route, _, query = ("/" + route).partition("?")
        return route, query

    def _body(self, most):
        try:
            n = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            n = most + 1
        if n > most:
            self._send(413)
            return None
        self.connection.settimeout(BODY_WAIT)
        return self.rfile.read(n) if n else b""

    def do_GET(self):
        r = self._route()
        if r is None:
            return
        route, query = r
        app = self.server.web.app
        if route == "/":
            return self._send(200, pkgutil.get_data(__package__, "web.html"), "text/html; charset=utf-8")
        if route == "/api/state":
            return self._json(app.snapshot())
        if route == "/api/ping":
            return self._json({"rafiboot": True, "boot": app_mod.boot_id(), "busy": app.busy()})
        if route == "/api/log":
            text = engine_state.read_text("siboot.log")
            return self._send(200, "".join(l + "\n" for l in text.splitlines()[-400:]),
                              "text/plain; charset=utf-8")
        self._send(404)

    def do_POST(self):
        r = self._route()
        if r is None:
            return
        origin = self.headers.get("Origin")
        if origin is not None and origin not in ["http://" + h for h in self._ours()]:
            return self._send(403)
        route, _ = r
        app = self.server.web.app
        if route == "/api/hidden":
            # The page went hidden (a beacon): another app came in front.
            self._body(1 << 10)
            app.hidden_at = time.time()
            return self._send(204)
        body = self._body(1 << 20)
        if body is None:
            return
        if route == "/api/action" and (self.headers.get("Content-Type") or "").split(";")[0].strip().lower() == \
                "application/json":
            try:
                request = json.loads(body or b"null")
            except ValueError:
                request = None
            return self._json(action(app, request if isinstance(request, dict) else {}, self.server.web))
        self._send(404)


class Web:
    """The page's server at 127.0.0.1:`port`, under `key`."""

    every, late = 3, 8      # watch: seconds between checks; a check this late means a-Shell was stopped

    def __init__(self, app, port, key, on_quit):
        self.app, self.port, self.key, self.quit = app, port, key, on_quit
        self.server = None
        self.stopped = threading.Event()

    def start(self):
        """Raises OSError when the port can't be taken."""
        self.server = Server(("127.0.0.1", self.port), Handler)
        self.server.web = self
        threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.5}, daemon=True,
                         name="web").start()

    def stop(self):
        self.stopped.set()
        if self.server is not None:
            self.server.shutdown()
            self.server.server_close()

    def answers(self):
        try:
            with socket.create_connection(("127.0.0.1", self.port), timeout=3) as s:
                s.sendall(("GET /%s/api/ping HTTP/1.0\r\nHost: 127.0.0.1:%d\r\n\r\n" % (self.key, self.port)).encode())
                return s.recv(16).startswith(b"HTTP/1.0 200")
        except OSError:
            return False

    def watch(self):
        """Asks its own address every 3 s; two misses in a row make the
        listener again (iOS takes a suspended app's sockets)."""
        misses, last = 0, time.time()
        while not self.stopped.wait(self.every):
            if time.time() - last > self.late:
                misses = 0          # late by far: a-Shell was stopped; judge from now on
            answered = self.answers()
            last = time.time()      # after the check: one that hung is not a gap
            if answered:
                misses = 0
                continue
            misses += 1
            log("web: the page's address didn't answer (%d)" % misses)
            if misses >= 2:
                log("web: making the page's listener again")
                try:
                    self.server.shutdown()
                    self.server.server_close()
                except OSError:
                    pass
                for _ in range(20):
                    try:
                        self.start()
                        break
                    except OSError:
                        time.sleep(0.5)
                misses = 0


def _s(r, k):
    v = r.get(k)
    return v if isinstance(v, str) else ""


def _index(r, k):
    v = r.get(k)
    return v if isinstance(v, int) and not isinstance(v, bool) and v >= 0 else None


def reply(started_or_error):
    """A task started (True) or refused (False: busy), or an error (str)."""
    if started_or_error is True:
        return {"ok": True}
    return {"ok": False, "message": app_mod.BUSY if started_or_error is False else started_or_error}


def action(app, r, web):
    """What a tap on the page asks for. Long work runs as a task or
    the install run, and the page follows it in the state."""
    a = _s(r, "action")
    if a not in ("answer", "check"):
        log("page: %s" % a)
    ok = {"ok": True}
    task = lambda tool, title, job: reply(app.spawn_task(tool, title, job))
    try:
        if a == "install":
            app.start_install()
            return ok
        if a == "cancel":
            app.cancel_install()
            return ok
        if a == "cancel_task":
            app.cancel_task()
            return ok
        if a == "dismiss":
            app.dismiss()
            return ok
        if a == "answer":
            value = r.get("value")
            return {"ok": app.answer(_index(r, "id") or 0, value)}
        if a == "check":
            app.check_network()
            return ok
        if a == "update":
            return task("about", "البحث عن تحديث", lambda x: x.update_rafiboot())
        if a in ("devmode_show", "devmode_on"):
            on = a == "devmode_on"
            return task("settings", "وضع المطوّر", lambda x: x.developer_mode(on))
        if a == "refresh":
            only = r.get("bundle_id") if isinstance(r.get("bundle_id"), str) else None
            return task("apps", "التجديد", lambda x: x.refresh(only))
        if a == "open_url":
            url = _s(r, "url")
            if not url.startswith(OPENABLE):
                return {"ok": False, "message": "RafiBoot لا يفتح هذا الرابط."}
            return {"ok": app.open_app(url)}
        if a == "copy":
            from siboot import ashell
            return {"ok": ashell.copy(_s(r, "text"))}
        if a == "quit":
            log("quit from the page")
            threading.Thread(target=lambda: (time.sleep(0.3), web.quit()), daemon=True).start()
            return ok
        return {"ok": False, "message": "RafiBoot لا يعرف «%s»." % a}
    except Exception as e:
        return {"ok": False, "message": app_mod.words(e)}
