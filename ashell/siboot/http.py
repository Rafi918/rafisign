"""HTTP/1.1 client: what siboot asks of one. GET, HEAD, POST, PUT and
PATCH with headers and a body, redirects followed, gzip and deflate answers
unpacked, a body read whole or a piece at a time, a time limit, and a
connection kept for the next request to the same host (GrandSlam's client
keeps none). Plus the WebSocket anisette provisioning talks over.

TLS checks against the system's roots and Apple's own root (GrandSlam and
the developer services present certificates under it). Errors name their
cause (DNS, refused, reset, TLS, time), not only "request failed"."""

import base64
import http.client
import hashlib
import json as _json
import os
import pkgutil
import socket
import ssl
import struct
import threading
import time
import urllib.parse
import urllib.request
import zlib

IDLE = 45.0          # an idle kept connection older than this is dropped


def _service(url):
    """Classify locally. URLs, identifiers and request fields never reach the report."""
    target = urllib.parse.urlsplit(url)
    if target.hostname == "gsa.apple.com":
        return "Apple lookup" if target.path.endswith("/lookup") else "Apple GSA"
    if target.hostname == "developerservices2.apple.com":
        return "Apple Developer"
    if target.path.endswith("/v3/client_info"):
        return "Anisette client_info"
    if target.path.endswith("/v3/get_headers"):
        return "Anisette get_headers"
    return "HTTPS"


class HttpError(Exception):
    def __init__(self, message, timeout=False):
        super().__init__(message)
        self.timeout = timeout
        self.service = self.phase = self.network = self.elapsed = None
        self.before_send = False


def _tls_context():
    ctx = ssl.create_default_context()
    if not ctx.cert_store_stats().get("x509_ca"):
        try:
            import certifi
            ctx.load_verify_locations(certifi.where())
        except (ImportError, OSError):
            pass
    for name in ("AppleRootCA.cer", "AppleRootCAG3.cer"):
        ctx.load_verify_locations(cadata=pkgutil.get_data(__package__, "certs/" + name))
    return ctx


_CTX = None
_CTX_LOCK = threading.Lock()


def tls_context():
    global _CTX
    with _CTX_LOCK:
        if _CTX is None:
            _CTX = _tls_context()
        return _CTX


def cause(e):
    """What went wrong, in words."""
    if isinstance(e, HttpError):
        return str(e)
    if isinstance(e, socket.gaierror):
        return "DNS lookup failed (%s)" % (e.strerror or e)
    if isinstance(e, (socket.timeout, TimeoutError)):
        return "it did not answer in time"
    if isinstance(e, ConnectionRefusedError):
        return "connection refused"
    # RemoteDisconnected also inherits ConnectionResetError.
    if isinstance(e, http.client.RemoteDisconnected):
        return "closed without HTTP response"
    if isinstance(e, ConnectionResetError):
        return "connection reset"
    if isinstance(e, ssl.SSLCertVerificationError):
        return "TLS certificate not trusted (%s)" % e.verify_message
    if isinstance(e, ssl.SSLError):
        return "TLS failed (%s)" % (e.reason or e)
    if isinstance(e, http.client.IncompleteRead):
        return "incomplete HTTP body"
    if isinstance(e, OSError) and e.strerror:
        return e.strerror
    return str(e) or type(e).__name__


class Headers:
    """Header fields in order; names compare without case."""

    def __init__(self, pairs=()):
        self.pairs = []
        for k, v in (pairs.items() if isinstance(pairs, dict) else pairs):
            self[k] = v

    def get(self, name, default=None):
        low = name.lower()
        for k, v in self.pairs:
            if k.lower() == low:
                return v
        return default

    def __contains__(self, name):
        return self.get(name) is not None

    def __setitem__(self, name, value):
        value = str(value).replace("\r", " ").replace("\n", " ")
        low = name.lower()
        self.pairs = [(k, v) for k, v in self.pairs if k.lower() != low] + [(name, value)]

    def update(self, other):
        for k, v in (other.pairs if isinstance(other, Headers) else other.items()):
            self[k] = v

    def copy(self):
        return Headers(self.pairs)


class Response:
    def __init__(self, raw, conn, url, release):
        self.raw = raw
        self.status = raw.status
        self.url = url
        self.headers = Headers(raw.getheaders())
        self._conn = conn
        self._release = release
        encoding = (self.headers.get("Content-Encoding") or "").lower()
        self._inflate = zlib.decompressobj(47) if encoding in ("gzip", "x-gzip", "deflate") else None
        self._done = False

    @property
    def ok(self):
        return 200 <= self.status < 300

    def content_length(self):
        if self._inflate is not None:
            return None
        try:
            return int(self.headers.get("Content-Length"))
        except (TypeError, ValueError):
            return None

    def chunk(self, size=1 << 20):
        try:
            return self._chunk(size)
        except HttpError as error:
            error.service = _service(self.url)
            error.phase = "HTTP body"
            raise

    def _chunk(self, size):
        """The next piece of the body as the server meant it (b"" at its
        end)."""
        while not self._done:
            try:
                data = self.raw.read1(size) if hasattr(self.raw, "read1") else self.raw.read(size)
            except Exception as e:
                self.close(False)
                raise HttpError("the answer broke off: %s" % cause(e), isinstance(e, socket.timeout)) from e
            if not data:
                # read1 can report EOF without raising IncompleteRead.
                if getattr(self.raw, "length", None) or (self._inflate and not self._inflate.eof
                                                        and self.status not in (204, 304)
                                                        and self.raw.getheader("Content-Length") != "0"
                                                        and getattr(self.raw, "_method", None) != "HEAD"):
                    self.close(False)
                    raise HttpError("HTTP body: incomplete response")
                self._done = True
                tail = self._inflate.flush() if self._inflate is not None else b""
                self.close(not self.raw.will_close)
                return tail
            if self._inflate is not None:
                try:
                    data = self._inflate.decompress(data)
                except zlib.error as error:
                    self.close(False)
                    raise HttpError("HTTP body: invalid compression") from error
                if not data:
                    continue
            return data
        return b""

    def read(self):
        parts = []
        while True:
            piece = self.chunk()
            if not piece:
                return b"".join(parts)
            parts.append(piece)

    def text(self):
        return self.read().decode("utf-8", "replace")

    def json(self):
        try:
            return _json.loads(self.read() or b"null")
        except ValueError as e:
            raise HttpError("the answer is not JSON (%s)" % e) from e

    def close(self, keep=False):
        if self._conn is not None:
            self._release(self._conn, keep and self._done)
            self._conn = None


def _proxy_for(scheme, host):
    if urllib.request.proxy_bypass(host):
        return None
    proxy = urllib.request.getproxies().get(scheme)
    if not proxy:
        return None
    p = urllib.parse.urlsplit(proxy if "://" in proxy else "http://" + proxy)
    return p.hostname, p.port or 80


class Client:
    """`fresh`: a new connection for every request. Thread-safe."""

    def __init__(self, timeout=30.0, user_agent=None, fresh=False, same_origin=False):
        self.timeout = timeout
        self.user_agent = user_agent
        self.fresh = fresh
        self.same_origin = same_origin
        self.attempt = None
        self._idle = {}
        self._lock = threading.Lock()

    def _connect(self, scheme, host, port, timeout):
        proxy = _proxy_for(scheme, host)
        if scheme == "https":
            if proxy:
                c = http.client.HTTPSConnection(proxy[0], proxy[1], timeout=timeout, context=tls_context())
                c.set_tunnel(host, port)
            else:
                c = http.client.HTTPSConnection(host, port, timeout=timeout, context=tls_context())
        elif proxy:
            c = http.client.HTTPConnection(proxy[0], proxy[1], timeout=timeout)
            c.set_tunnel(host, port)
        else:
            c = http.client.HTTPConnection(host, port, timeout=timeout)
        return c

    def _take(self, key, timeout):
        if not self.fresh:
            with self._lock:
                pool = self._idle.get(key, [])
                while pool:
                    conn, since = pool.pop()
                    if time.monotonic() - since < IDLE:
                        conn.timeout = timeout
                        if conn.sock is not None:
                            conn.sock.settimeout(timeout)
                        return conn, True
                    conn.close()
        return self._connect(key[0], key[1], key[2], timeout), False

    def _release_to(self, key):
        def release(conn, keep):
            if keep and not self.fresh:
                with self._lock:
                    self._idle.setdefault(key, []).append((conn, time.monotonic()))
            else:
                conn.close()
        return release

    def request(self, method, url, headers=None, body=None, json=None, timeout=None, redirects=10, follow=True):
        """The answer's head; read its body with `read`, `json`, `chunk`.
        `follow=False` answers a redirect itself (its Location)."""
        if json is not None:
            body = _json.dumps(json, separators=(",", ":")).encode()
            headers = Headers(headers or {})
            if "Content-Type" not in headers:
                headers["Content-Type"] = "application/json"
        headers = headers.copy() if isinstance(headers, Headers) else Headers(headers or {})
        if self.user_agent and "User-Agent" not in headers:
            headers["User-Agent"] = self.user_agent
        if "Accept-Encoding" not in headers:
            headers["Accept-Encoding"] = "gzip, deflate"
        timeout = self.timeout if timeout is None else timeout
        if isinstance(body, str):
            body = body.encode()
        for _ in range(redirects + 1):
            u = urllib.parse.urlsplit(url)
            if u.scheme not in ("http", "https") or not u.hostname:
                raise HttpError("not a web address: %s" % url[:80])
            port = u.port or (443 if u.scheme == "https" else 80)
            key = (u.scheme, u.hostname, port)
            target = (u.path or "/") + ("?" + u.query if u.query else "")
            if self.attempt:
                self.attempt.mark(_service(url) + " connect")
                timeout = self.attempt.budget(timeout)
            resp = self._send(key, method, target, headers, body, timeout, url)
            if self.attempt:
                try:
                    self.attempt.mark(_service(url) + " HTTP " + str(resp.status))
                except Exception:
                    resp.close(False)
                    raise
            if follow and resp.status in (301, 302, 303, 307, 308) and resp.headers.get("Location"):
                if self.same_origin and method not in ("GET", "HEAD"):
                    resp.close(False)
                    raise HttpError("blocked authentication request redirect")
                location = urllib.parse.urljoin(url, resp.headers.get("Location"))
                if self.same_origin:
                    try:
                        dest = urllib.parse.urlsplit(location)
                        origin = (dest.scheme, dest.hostname, dest.port or (443 if dest.scheme == "https" else 80))
                        if origin != key or dest.username is not None:
                            raise ValueError()
                    except ValueError:
                        resp.close()
                        raise HttpError("blocked redirect outside authentication origin") from None
                resp.read()
                if resp.status == 303 or (resp.status in (301, 302) and method == "POST"):
                    method, body = "GET", None
                url = location
                continue
            return resp
        raise HttpError("too many redirects")

    def _send(self, key, method, target, headers, body, timeout, url):
        for attempt in range(2):
            conn, kept = self._take(key, timeout)
            started = time.monotonic()
            family = None
            phase = "TCP"
            before_send = True
            try:
                # Connect explicitly so resets before the request are
                # distinguishable from a lost reply after sending it.
                if conn.sock is None:
                    conn.connect()
                family = getattr(conn.sock, "family", None)
                phase = "HTTP send"
                conn.putrequest(method, target, skip_accept_encoding=True)
                for k, v in headers.pairs:
                    conn.putheader(k, v)
                if body is not None or method in ("POST", "PUT", "PATCH"):
                    conn.putheader("Content-Length", str(len(body or b"")))
                if self.attempt:
                    self.attempt.mark(_service(url) + " send")
                    conn.sock.settimeout(self.attempt.budget(timeout))
                before_send = False
                conn.endheaders(body)
                started = time.monotonic()
                phase = "HTTP response"
                if self.attempt:
                    self.attempt.mark(_service(url) + " response")
                    conn.sock.settimeout(self.attempt.budget(timeout))
                raw = conn.getresponse()
            except Exception as e:
                if isinstance(e, socket.gaierror):
                    phase = "DNS"
                elif isinstance(e, ssl.SSLError):
                    phase = "TLS"
                elif phase == "TCP" and conn.sock is not None:
                    # HTTPConnection assigns sock after TCP, before CONNECT
                    # and before HTTPSConnection wraps it in TLS.
                    phase = "proxy/TLS" if getattr(conn, "_tunnel_host", None) else "TLS"
                conn.close()
                if kept and attempt == 0 and method in ("GET", "HEAD") and isinstance(
                        e, (http.client.RemoteDisconnected, BrokenPipeError, ConnectionResetError)):
                    continue
                detail = cause(e) if isinstance(e, OSError) else type(e).__name__
                elapsed = time.monotonic() - started
                network = {socket.AF_INET: "IPv4", socket.AF_INET6: "IPv6"}.get(family)
                if self.same_origin and phase == "HTTP response":
                    detail += " [%s %.1fs]" % (network or "IP", elapsed)
                error = HttpError("%s: %s" % (phase, detail), isinstance(e, (socket.timeout, TimeoutError)))
                error.service, error.phase = _service(url), phase
                error.network, error.elapsed = network, elapsed
                error.before_send = before_send
                raise error from e
            return Response(raw, conn, url, self._release_to(key))
        raise HttpError("no answer")

    def get(self, url, **kw):
        return self.request("GET", url, **kw)

    def head(self, url, **kw):
        return self.request("HEAD", url, **kw)

    def post(self, url, **kw):
        return self.request("POST", url, **kw)

    def put(self, url, **kw):
        return self.request("PUT", url, **kw)

    def patch(self, url, **kw):
        return self.request("PATCH", url, **kw)


class WebSocket:
    """A WebSocket's text messages (RFC 6455, client side)."""

    def __init__(self, sock, rest):
        self.sock = sock
        self.buf = bytearray(rest)

    def _read(self, n):
        while len(self.buf) < n:
            data = self.sock.recv(65536)
            if not data:
                raise HttpError("the WebSocket closed")
            self.buf += data
        out = bytes(self.buf[:n])
        del self.buf[:n]
        return out

    def _send(self, opcode, payload):
        mask = os.urandom(4)
        n = len(payload)
        head = bytes((0x80 | opcode,))
        if n < 126:
            head += bytes((0x80 | n,))
        elif n < 65536:
            head += bytes((0x80 | 126,)) + struct.pack(">H", n)
        else:
            head += bytes((0x80 | 127,)) + struct.pack(">Q", n)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        self.sock.sendall(head + mask + masked)

    def send_text(self, text):
        self._send(1, text.encode())

    def next_text(self, timeout):
        """The next text message (pings answered); None once it closed."""
        self.sock.settimeout(timeout)
        message, kind = bytearray(), None
        try:
            while True:
                b0, b1 = self._read(2)
                n = b1 & 0x7F
                if n == 126:
                    n = struct.unpack(">H", self._read(2))[0]
                elif n == 127:
                    n = struct.unpack(">Q", self._read(8))[0]
                mask = self._read(4) if b1 & 0x80 else None
                payload = self._read(n)
                if mask:
                    payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
                opcode = b0 & 0x0F
                if opcode == 8:
                    return None
                if opcode == 9:
                    self._send(10, payload)
                    continue
                if opcode == 10:
                    continue
                if opcode in (1, 2):
                    kind = opcode
                message += payload
                if b0 & 0x80:
                    if kind == 1:
                        return message.decode("utf-8", "replace")
                    message, kind = bytearray(), None
        except (socket.timeout, TimeoutError) as e:
            raise HttpError("the WebSocket did not answer in time", True) from e
        except OSError as e:
            raise HttpError(cause(e)) from e

    def close(self):
        try:
            self._send(8, b"\x03\xe8")
        except OSError:
            pass
        try:
            self.sock.close()
        except OSError:
            pass


def websocket(url, timeout=30.0, *, mark=lambda stage: None):
    """Validate the upgrade before sending any Anisette identity data."""
    u = urllib.parse.urlsplit(url)
    secure = u.scheme == "wss"
    port = u.port or (443 if secure else 80)
    start = time.monotonic()
    sock = None
    family = None
    phase = "TCP"

    def remaining():
        seconds = timeout - (time.monotonic() - start)
        if seconds <= 0:
            raise TimeoutError()
        return seconds

    def step(label):
        nonlocal phase
        phase = label
        mark("Anisette WebSocket " + label)
        if sock is not None:
            sock.settimeout(remaining())

    def read_head():
        data = bytearray()
        while b"\r\n\r\n" not in data:
            sock.settimeout(remaining())
            part = sock.recv(4096)
            if not part:
                raise http.client.RemoteDisconnected()
            data.extend(part)
            if len(data) > 65536:
                raise HttpError("oversize WebSocket handshake")
        head, _, rest = bytes(data).partition(b"\r\n\r\n")
        return head.split(b"\r\n"), rest

    try:
        proxy = _proxy_for("https" if secure else "http", u.hostname)
        step("TCP")
        sock = socket.create_connection(proxy or (u.hostname, port), timeout=remaining())
        family = {socket.AF_INET: "IPv4", socket.AF_INET6: "IPv6"}.get(sock.family)
        authority = "[%s]" % u.hostname if ":" in u.hostname else u.hostname
        hostport = "%s:%d" % (authority, port)
        if proxy:
            step("proxy/TLS")
            sock.sendall(("CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n" % (hostport, hostport)).encode())
            lines, _ = read_head()
            if lines[0].split()[1:2] != [b"200"]:
                raise HttpError("proxy refused WebSocket")
        if secure:
            step("TLS")
            sock = tls_context().wrap_socket(sock, server_hostname=u.hostname)
        key = base64.b64encode(os.urandom(16)).decode()
        target = (u.path or "/") + ("?" + u.query if u.query else "")
        host = authority if port == (443 if secure else 80) else hostport
        step("HTTP send")
        sock.sendall(("GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                      "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n" % (target, host, key)).encode())
        step("HTTP response")
        lines, rest = read_head()
        parts = lines[0].split()
        if len(parts) < 2 or parts[0] != b"HTTP/1.1" or parts[1] != b"101":
            code = parts[1] if len(parts) > 1 else b""
            label = code.decode() if len(code) == 3 and code.isdigit() else "invalid"
            mark("Anisette WebSocket HTTP " + label)
            raise HttpError("WebSocket HTTP " + label)
        headers = {}
        for line in lines[1:]:
            name, _, value = line.partition(b":")
            headers.setdefault(name.lower(), []).append(value.strip())
        expected = base64.b64encode(hashlib.sha1(
            (key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
        tokens = [v.strip().lower() for v in b",".join(headers.get(b"connection", [])).split(b",")]
        if (headers.get(b"sec-websocket-accept") != [expected] or b"upgrade" not in tokens
                or b",".join(headers.get(b"upgrade", [])).lower() != b"websocket"):
            raise HttpError("invalid WebSocket upgrade")
        mark("Anisette WebSocket HTTP 101")
        ws = WebSocket(sock, rest)
        sock = None
        return ws
    except (HttpError, OSError) as exc:
        if isinstance(exc, socket.gaierror):
            phase = "DNS"
        error = exc if isinstance(exc, HttpError) else HttpError(cause(exc), isinstance(exc, TimeoutError))
        error.service, error.phase = "Anisette WebSocket", phase
        error.elapsed, error.network = time.monotonic() - start, family
        if error is exc:
            raise
        raise error from exc
    finally:
        if sock is not None:
            sock.close()
