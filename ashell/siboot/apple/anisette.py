"""Anisette v3: device-identity headers minted by a remote server that runs
Apple's ADI. The server never sees the Apple ID or password: it gets a
random keychain identifier and relays Apple's provisioning blobs.

What Apple accepts changed in October/November 2026 (SideInstaller's
`client_info_to_use`, siboot 0.20): servers on Apple's Android ADI library
lead to -80046 at the token request, so only macOS- and Windows-library
servers are used; the Mac older than 10.13 the macOS-library servers name
is answered with -23782/-22406 for some accounts and refused the text
message for others, so sign-in reports a current Mac first. An identity is
provisioned under the client info it signs in with, so each (server,
client info) pair keeps its own identity."""

import base64
import hashlib
import json
import os
import plistlib
import time
import uuid
from urllib.parse import urlsplit

from .. import http, state
from ..log import line as log

# macOS-library servers in siboot's (SideInstaller Auto's) order, then the
# Windows-library ones.
SERVERS = [
    "https://new.ani.sidestore.io",
    "https://mac-ani.jkcoxson.com",
    "https://ani.iloader.app",
    "https://ani3.stikstore.app",
    "https://ani.jkcoxson.com",
    "https://ani2.stikstore.app",
    "https://win.ani.sidestore.io",
]

AKD_USER_AGENT = "akd/1.0 CFNetwork/808.1.4"
# "Mac OS X", not "macOS": since 2026-11-19 Apple answers a client info with
# `<macOS;` with HTTP 503 (iloader #1203/#1205), the same Mac as
# `<Mac OS X;26.6;25F84>` is taken.
CURRENT_MAC_CLIENT_INFO = "<MacBookPro18,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
CURRENT_MAC_USER_AGENT = "AuthKit/1 (Macintosh; OS X 26.6) (com.apple.akd/1.0)"
# Stock client infos of anisette-v3-server/omnisette: every public server
# that still hands them out runs Apple's Android library.
STOCK_CLIENTS = ("<MacBookPro13,2> <macOS;13.1;22C65>", "<MacBookPro15,1> <Mac OS X;10.15.2;19C57>")


def validate_server(url):
    parsed = urlsplit(url)
    if (parsed.scheme != "https" or not parsed.hostname or parsed.username is not None
            or parsed.query or parsed.fragment or (parsed.port is not None and not parsed.port)
            or any(c.isspace() or not c.isprintable() or c == chr(92) for c in url)):
        raise ValueError("Anisette needs a valid HTTPS server address")
    return url


def chosen():
    """The server picked under Settings › Anisette server, if any: sign-in
    then uses only it ("Auto" tries them all)."""
    url = state.read_text("anisette-choice").strip().rstrip("/")
    return validate_server(url) if url else None


def choose(url):
    """Picks `url`, or Auto for ""."""
    url = url.strip().rstrip("/")
    if not url:
        try:
            os.remove(state.path("anisette-choice"))
        except OSError:
            pass
        return
    validate_server(url)
    state.write_private(state.path("anisette-choice"), url)


def android_adi(info):
    c = info["client_info"].strip()
    return any(c.startswith(s) for s in STOCK_CLIENTS) or "<Android;" in c


def mac_version(client):
    """The macOS version a client info names, as (major, minor), or None."""
    for marker in ("<macOS;", "<Mac OS X;"):
        if marker in client:
            rest = client.split(marker, 1)[1]
            text = rest.replace(">", ";").split(";")[0].strip().split(".")
            try:
                return int(text[0]), int(text[1]) if len(text) > 1 and text[1].isdigit() else 0
            except ValueError:
                return None
    return None


# Which client GrandSlam is told it is talking to: a current Mac (as
# SideStore and SideInstaller report), or exactly what the server
# advertises. Apple's front end has answered one or another with HTTP 503 at
# different times, so sign-in rotates through them (gsa.login).
CURRENT_MAC, ADVERTISED = "current-mac", "advertised"
CLAIMS = (CURRENT_MAC, ADVERTISED)


def claim_info(claim, advertised):
    if claim == ADVERTISED:
        ua = advertised["user_agent"].strip()
        return {"client_info": advertised["client_info"].strip(), "user_agent": ua or AKD_USER_AGENT}
    return {"client_info": CURRENT_MAC_CLIENT_INFO, "user_agent": CURRENT_MAC_USER_AGENT}


class Unavailable(RuntimeError):
    """An Anisette endpoint could not supply data because of an outage."""


def _transport_interrupted(error):
    return error.timeout or isinstance(error.__cause__, ConnectionError)


def advertised(client, server, *, timeout=8):
    """What `server` advertises (/v3/client_info). Servers on Apple's Android
    library are refused: Apple turns down their token (-80046)."""
    try:
        r = client.get(validate_server(server) + "/v3/client_info", timeout=timeout, follow=False)
        if not r.ok:
            r.close(False)
            raise http.HttpError("HTTP %d" % r.status)
        info = r.json()
    except http.HttpError as e:
        raise RuntimeError("%s: %s" % (server, e)) from e
    if not isinstance(info, dict) or not isinstance(info.get("client_info"), str):
        raise RuntimeError("%s: bad client_info" % server)
    info = {"client_info": info["client_info"], "user_agent": info.get("user_agent") or ""}
    if not all(isinstance(v, str) and len(v) <= 1024 and (not v or v.isascii() and v.isprintable())
               for v in info.values()):
        raise Unavailable("Anisette V3 returned invalid metadata")
    if android_adi(info) or not info["client_info"].strip():
        raise RuntimeError("%s runs Apple's Android ADI library, which Apple refuses (-80046)" % server)
    return info


class Headers:
    def __init__(self, machine_id, otp, routing_info, device_id):
        self.machine_id, self.otp, self.routing_info, self.device_id = machine_id, otp, routing_info, device_id

    def pairs(self):
        return [("X-Mme-Device-Id", self.device_id), ("X-Apple-I-MD", self.otp), ("X-Apple-I-MD-M", self.machine_id)]

    def cpd(self):
        """The cpd ("client provided data") dictionary GrandSlam requests carry."""
        d = {"bootstrap": "true", "icscrec": "true", "loc": "en_US", "pbe": "false", "prkgen": "true",
             "svct": "iCloud"}
        d.update(dict(self.pairs()))
        return d


class Anisette:
    def __init__(self, server, info):
        self.server = server
        self.info = info
        self.keychain_id = os.urandom(16)
        self.adi_pb = None
        self.persist = True
        try:
            with open(self.state_path(), "rb") as f:
                d = plistlib.load(f)
            if len(d["keychain_identifier"]) == 16 and d["adi_pb"]:
                self.keychain_id, self.adi_pb = bytes(d["keychain_identifier"]), bytes(d["adi_pb"])
        except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException):
            pass

    @classmethod
    def for_claim(cls, server, adv, claim):
        """None when the claim does not fit: only a server naming a Mac can
        claim another."""
        if claim == CURRENT_MAC and mac_version(adv["client_info"]) is None:
            return None
        return cls(server, claim_info(claim, adv))

    def state_path(self):
        host = self.server.removeprefix("https://").replace("/", "_").replace(":", "_")
        kind = hashlib.sha256(self.info["client_info"].encode()).hexdigest()[:8]
        return state.path("anisette-%s-%s.plist" % (host, kind))

    def device_id(self):
        return str(uuid.UUID(bytes=self.keychain_id))

    def local_user(self):
        return hashlib.sha256(self.keychain_id).hexdigest()

    def forget(self):
        self.keychain_id, self.adi_pb = os.urandom(16), None
        if not self.persist:
            return
        try:
            os.remove(self.state_path())
        except OSError:
            pass

    def _save(self):
        if not self.persist:
            return
        d = {"keychain_identifier": self.keychain_id}
        if self.adi_pb:
            d["adi_pb"] = self.adi_pb
        try:
            state.write_private(self.state_path(), plistlib.dumps(d, fmt=plistlib.FMT_XML))
        except OSError:
            pass

    def headers(self, client, gs, sim=None):
        """Fresh headers, provisioning first when needed. With `sim`, the
        server first applies the resync data GrandSlam sent with an hsc 434."""
        previous = self.keychain_id, self.adi_pb
        try:
            return self._validated_headers(client, gs, sim)
        except BaseException:
            self.keychain_id, self.adi_pb = previous
            raise

    def _validated_headers(self, client, gs, sim):
        mark = getattr(gs.check_attempt, "mark", lambda stage: None)
        provisioned = False
        for _ in range(2):
            gs.check_attempt()
            if self.adi_pb is None:
                self._provision(gs)
                provisioned = True
            body = {"identifier": base64.b64encode(self.keychain_id).decode(),
                    "adi_pb": base64.b64encode(self.adi_pb).decode()}
            if sim is not None:
                body.update({"sim": sim, "device_id": self.device_id(), "md_lu": self.local_user()})
            reply = self._get_headers(client, body, gs.check_attempt)
            gs.check_attempt()
            if reply.get("result") == "Headers":
                machine, otp = reply.get("X-Apple-I-MD-M"), reply.get("X-Apple-I-MD")
                if not all(isinstance(v, str) and v.isascii() and v.isprintable() and v.strip()
                           for v in (machine, otp)):
                    raise Unavailable("%s: incomplete Anisette V3 headers" % self.server)
                if provisioned:
                    mark("Anisette provisioning validated")
                    self._save()
                return Headers(machine, otp,
                               str(reply.get("X-Apple-I-MD-RINFO") or "17106176"), self.device_id())
            message = str(reply.get("message") or json.dumps(reply))
            log("anisette: %s get_headers refused" % self.server)
            if "-45061" in message:
                mark("Anisette get_headers -45061")
                if provisioned or sim is not None or getattr(gs, "verification_started", False) is True:
                    raise Unavailable("Anisette rejected the current identity (-45061)")
                # The provider rejected the provisioning blob. Keep the identifier
                # used by this account on this route, including on a failed retry.
                self.adi_pb = None
                mark("Anisette reprovision with existing identifier")
                continue
            raise RuntimeError("anisette server refused get_headers")
        raise RuntimeError("anisette provisioning kept failing")

    def _get_headers(self, client, body, check_attempt=lambda: None):
        """POST /v3/get_headers; a 5xx is asked again twice (servers have
        answered one request in three with 502 at times)."""
        for asked in range(1, 4):
            check_attempt()
            try:
                r = client.post(self.server + "/v3/get_headers", json=body, timeout=20)
                if r.status >= 500 and asked < 3:
                    r.read()
                    log("anisette: %s answered %d; asking again" % (self.server, r.status))
                    time.sleep(1)
                    continue
                if 500 <= r.status < 600:
                    r.read()
                    raise Unavailable("%s: HTTP %d" % (self.server, r.status))
                if not r.ok:
                    r.close(False)
                    raise http.HttpError("HTTP %d" % r.status)
                reply = r.json()
                return reply if isinstance(reply, dict) else {}
            except http.HttpError as e:
                if _transport_interrupted(e):
                    raise Unavailable("%s: %s" % (self.server, e)) from e
                raise RuntimeError("%s: %s" % (self.server, e)) from e

    def _provision(self, gs):
        start, finish = gs.url("midStartProvisioning"), gs.url("midFinishProvisioning")
        # https -> wss; a custom server on the local network may be http -> ws.
        ws_url = "ws" + self.server[len("http"):] + "/v3/provisioning_session"
        gs.check_attempt()
        budget = getattr(gs.check_attempt, "budget", lambda seconds: seconds)
        mark = getattr(gs.check_attempt, "mark", lambda stage: None)
        mark("Anisette provisioning connect")
        try:
            ws = http.websocket(ws_url, timeout=budget(8), mark=mark)
        except http.HttpError as e:
            if _transport_interrupted(e):
                raise Unavailable("%s: provisioning socket: %s" % (self.server, e)) from e
            raise RuntimeError("anisette provisioning socket: %s" % e) from e
        extra = {"X-Apple-I-MD-LU": self.local_user(), "X-Mme-Device-Id": self.device_id()}
        try:
            # Never allow a duplicate frame to replay an Apple POST.
            steps = ("GiveIdentifier", "GiveStartProvisioningData", "GiveEndProvisioningData", "ProvisioningSuccess")
            for expected in steps:
                gs.check_attempt()
                try:
                    mark("Anisette provisioning read")
                    text = ws.next_text(budget(30))
                except http.HttpError as e:
                    if _transport_interrupted(e):
                        raise Unavailable("%s: provisioning: %s" % (self.server, e)) from e
                    raise RuntimeError("anisette provisioning: %s" % e) from e
                gs.check_attempt()
                if text is None:
                    raise Unavailable("%s: provisioning socket closed" % self.server)
                try:
                    m = json.loads(text)
                except (ValueError, TypeError):
                    raise Unavailable("Invalid Anisette provisioning frame") from None
                if not isinstance(m, dict) or m.get("result") != expected:
                    raise Unavailable("Unexpected Anisette provisioning step")
                result = expected
                if result == "GiveIdentifier":
                    reply = {"identifier": base64.b64encode(self.keychain_id).decode()}
                elif result == "GiveStartProvisioningData":
                    r = gs.plist_post(start, {"Header": {}, "Request": {}}, extra)
                    reply = {"spim": r.get("spim")}
                elif result == "GiveEndProvisioningData":
                    if not isinstance(m.get("cpim"), str) or not m["cpim"].strip():
                        raise Unavailable("Invalid provisioning challenge")
                    r = gs.plist_post(finish, {"Header": {}, "Request": {"cpim": m["cpim"]}}, extra)
                    reply = {"ptm": r.get("ptm"), "tk": r.get("tk")}
                elif result == "ProvisioningSuccess":
                    try:
                        self.adi_pb = base64.b64decode(m.get("adi_pb") or "", validate=True)
                    except (TypeError, ValueError):
                        raise Unavailable("Invalid Anisette provisioning reply") from None
                    if not self.adi_pb:
                        raise Unavailable("Empty Anisette provisioning reply")
                    log("anisette: provisioned with %s" % self.server)
                    return
                if not all(isinstance(v, str) and v.strip() for v in reply.values()):
                    raise Unavailable("Incomplete provisioning data")
                gs.check_attempt()
                try:
                    ws.send_text(json.dumps(reply))
                except (ConnectionError, TimeoutError) as e:
                    raise Unavailable("%s: provisioning: %s" % (self.server, e)) from e
        finally:
            ws.close()
