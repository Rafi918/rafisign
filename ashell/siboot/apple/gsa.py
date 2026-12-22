"""GrandSlam (gsa.apple.com): URL bag, SRP-6a sign-in (s2k / s2k_fo), the
second factor (trusted devices, or a trusted number texted or called), and
the Xcode app token the developer services take. The password never leaves
this device: it only feeds PBKDF2 and the SRP proof. Request shapes follow
nab138/isideload (MIT)."""

import base64
import hashlib
import hmac
import json
import os
import plistlib
import queue
import threading
import time
from urllib.parse import urlsplit

from .. import crypto, http, srp, state
from ..log import line as log
from . import anisette

URL_BAG = "https://gsa.apple.com/grandslam/GsService2/lookup"
# The anisette server list SideStore and iloader read.
BAG_KEYS = ("gsService", "midStartProvisioning", "midFinishProvisioning",
            "trustedDeviceSecondaryAuth", "validateCode")


def http_client():
    """GrandSlam's client: HTTP/1.1 with its fields as written (title
    case), a fresh connection per request (GSA has answered reused ones with
    5xx: SideSign 35993d7, isideload f6a4d5d)."""
    return http.Client(timeout=60, fresh=True, same_origin=True)


class LoginError(Exception):
    pass


class SignInNetworkError(LoginError):
    """A request failed before Apple returned a usable answer."""


class SignInTimeout(LoginError):
    """A network phase of the sign-in exceeded its time budget."""


class ResumeTimeout(LoginError):
    """The saved sign-in did not finish within the allowed time."""


class TokenUnavailable(LoginError):
    """The account authenticated but its signing token could not be obtained."""


class WrongPassword(LoginError):
    """-20101 / -20970 / -22406, with Apple's own words. -22406 can also mean
    Apple is throttling, or did not believe the anisette identity."""

    def __str__(self):
        return ("Apple rejected the email or password (%s). If they are right, Apple may be limiting sign-ins: "
                "wait a while" % self.args[0])


class IdentityRefused(LoginError):
    """Apple refused this anisette identity (-80045/-80046/-23782/-22410)."""

    def __str__(self):
        return "Apple refused the sign-in identity (%s)" % self.args[0]


class ServiceRefused(LoginError):
    """Apple's front end answered HTTP 503: it refuses the client claimed."""

    def __str__(self):
        return ("Apple's sign-in server refused every client siboot can claim to be (%s). Try again later or "
                "update siboot" % self.args[0])


class NoCode(LoginError):
    """Apple asked for a code and could not send one: another client may get one."""

    def __str__(self):
        return ("Apple could not send a verification code (%s). Add a trusted phone number at account.apple.com, "
                "or wait a while and try again" % self.args[0])


class Stop(LoginError):
    """Retrying cannot help now (429, locked account)."""


class ActionUnavailable(Stop):
    """Apple declined the action, without proving expiry or a rate limit."""

    def __init__(self):
        super().__init__("Apple -22411 · ما كدرت تكمل الطلب حالياً. ما غيّرنا الجلسة. لا تكرر الدخول هسه.")


class Cancelled(LoginError):
    def __str__(self):
        return "sign-in cancelled"


class Other(LoginError):
    pass


class InvalidAppleReply(SignInNetworkError):
    """No definitive credential rejection. Never discard an earlier token."""

    def __init__(self, stage):
        self.stage = stage
        super().__init__("تعذّر تأكيد رد Apple · " + stage)


def _integer(value):
    if type(value) is int:
        return value
    if isinstance(value, str) and len(value) <= 18 and value.isascii() and value.removeprefix("-").isdigit():
        return int(value)
    return None


def check(response):
    status = response.get("Status", response)
    if not isinstance(status, dict):
        raise InvalidAppleReply("invalid status")
    code = _integer(status.get("ec", 0))
    if code is None or not -99999 <= code <= 99999:
        raise InvalidAppleReply("invalid status code")
    if code == 0:
        return
    log("gsa: Apple answered %d" % code)
    if code == -22411:
        error = ActionUnavailable()
    elif code == -29004:
        error = Stop("Apple -29004: بيانات بيئة الدخول غير متطابقة. توقّف وجرب لاحقاً.")
    elif code in (-20101, -20970, -22406):
        error = WrongPassword(str(code))
    elif code in (-80045, -80046, -23782, -22410):
        error = IdentityRefused(str(code))
    elif code == -20209:
        error = Stop("Apple locked this Apple Account for security reasons (-20209)")
    else:
        error = Other("Apple error %d" % code)
    error.apple_code = code
    raise error


def request_body(request):
    return {"Header": {"Version": "1.0.1"}, "Request": request}


def bare_plist(data):
    """A plist dictionary, also when Apple sends a bare <dict> without the
    <plist> root."""
    try:
        text = data.decode("utf-8").strip()
        if text.startswith("<dict"):
            data = ('<plist version="1.0">%s</plist>' % text).encode()
    except UnicodeDecodeError:
        pass
    try:
        d = plistlib.loads(data)
    except Exception:
        return None
    return d if isinstance(d, dict) else None


class GrandSlam:
    def __init__(self, server, adv, claim, *, check_attempt=None):
        self.http = http_client()
        self.provisional = check_attempt is not None
        self.check_attempt = check_attempt or (lambda: None)
        if self.provisional:
            self.http.timeout = 15
        a = anisette.Anisette.for_claim(server, adv, claim)
        if a is None:
            raise RuntimeError("%s cannot sign in as %s" % (server, claim))
        self.anisette = a
        self.anisette.persist = not self.provisional
        self.claim = claim
        self.anisette_lock = threading.Lock()
        self.info = a.info
        self.recent = None
        self.portal_route_changed = False
        self.bag = None

    def _load_bag(self):
        urls = self._fetch_bag(self.base_headers(False))
        if _complete_bag(urls):
            return urls
        if anisette.mac_version(self.info["client_info"]) is None:
            # SideInstaller asks for the complete directory as a Mac.
            # This lookup sends no credentials, and later requests still
            # use the identity that actually signs in.
            headers = self.base_headers(False)
            headers["X-Mme-Client-Info"] = anisette.CURRENT_MAC_CLIENT_INFO
            headers["User-Agent"] = anisette.CURRENT_MAC_USER_AGENT
            urls = self._fetch_bag(headers)
            if _complete_bag(urls):
                return urls
        raise Other("دليل عناوين تسجيل الدخول من Apple ناقص")

    def _fetch_bag(self, headers):
        self.check_attempt()
        try:
            response = self.http.get(URL_BAG, headers=headers, timeout=12)
            data = response.read()
        except http.HttpError as error:
            raise SignInNetworkError("دليل تسجيل الدخول من gsa.apple.com: %s" % error) from error
        if response.status == 429:
            raise Stop("Apple حدّت الطلبات على تسجيل الدخول. انتظر قبل المحاولة مرة ثانية.")
        if not response.ok:
            raise SignInNetworkError("دليل تسجيل الدخول من gsa.apple.com أعاد HTTP %d" % response.status)
        bag = bare_plist(data)
        if bag is None:
            raise Other("Apple أرسلت دليل تسجيل دخول غير قابل للقراءة")
        return bag.get("urls")

    def base_headers(self, as_json):
        kind = "application/json" if as_json else "text/x-xml-plist"
        return http.Headers([("Content-Type", kind), ("Accept", kind),
                             ("X-Mme-Client-Info", self.info["client_info"]),
                             ("User-Agent", self.info["user_agent"]),
                             ("X-Xcode-Version", "14.2 (14C18)"),
                             ("X-Apple-App-Info", "com.apple.gs.xcode.auth")])

    def url(self, key):
        self.check_attempt()
        if self.bag is None:
            self.bag = self._load_bag()
        v = self.bag.get(key)
        if not isinstance(v, str):
            raise RuntimeError("Apple's URL bag has no %s" % key)
        return v

    def plist_post(self, url, body, extra=None):
        headers = self.base_headers(False)
        if extra:
            headers.update(extra)
        data = plistlib.dumps(body, fmt=plistlib.FMT_XML)
        # Retry only the initial challenge on a dropped transport. Never
        # replay a password proof, verification code, or token request.
        initial = body.get("Request", {}).get("o") == "init"
        for attempt in range(2):
            self.check_attempt()
            try:
                r = self.http.post(url, headers=headers, body=data)
                text = r.read()
            except http.HttpError as e:
                if (initial and attempt == 0 and e.before_send
                        and isinstance(e.__cause__, (ConnectionResetError, BrokenPipeError))):
                    log("gsa: initial connection interrupted, retrying once")
                    time.sleep(1)
                    continue
                raise RuntimeError(str(e)) from e
            if r.status == 429:
                raise Stop("Apple is limiting sign-ins (HTTP 429). Wait before trying again.")
            break
        if not r.ok:
            # GrandSlam explains some refusals (401) in a plist with a Status.
            d = bare_plist(text)
            if d and isinstance(d.get("Response"), dict) and "Status" in d["Response"]:
                log("gsa: HTTP %d with a Status" % r.status)
                return d["Response"]
            raise RuntimeError("HTTP %d from Apple" % r.status)
        d = bare_plist(text)
        if d is None:
            raise InvalidAppleReply("invalid plist")
        return d["Response"] if isinstance(d.get("Response"), dict) else d

    def headers(self):
        with self.anisette_lock:
            return self.anisette.headers(self.http, self)

    def portal_headers(self):
        """Headers for the developer services, reused for 30 s: a refresh asks
        for many profiles at once, and each new set costs the anisette server
        a round trip."""
        with self.anisette_lock:
            if self.recent and time.monotonic() - self.recent[0] < 30:
                return self.recent[1]
            try:
                headers = self.anisette.headers(self.http, self)
            except anisette.Unavailable:
                if anisette.chosen() or getattr(self, "route_locked", False):
                    raise
                headers = self._portal_fallback()
            self.recent = (time.monotonic(), headers)
            return headers

    def _portal_fallback(self):
        # Called before any developer portal request is sent, under the
        # Anisette lock so concurrent signing requests share the new server.
        previous = self.anisette.server
        alternatives = [server for server in anisette.SERVERS if server != previous]
        for server in alternatives[:2]:
            self.check_attempt()
            try:
                adv = anisette.advertised(self.http, server)
                guard = self.check_attempt if getattr(self, "provisional", False) else None
                fallback = GrandSlam(server, adv, anisette.ADVERTISED, check_attempt=guard)
                headers = fallback.headers()
            except (RuntimeError, http.HttpError) as error:
                message = str(error).lower()
                if "429" in message or "limiting" in message:
                    raise
                log("anisette: fallback %s unavailable (%s)" % (server, type(error).__name__))
                continue
            self.anisette, self.info = fallback.anisette, fallback.info
            self.claim = fallback.claim
            self.portal_route_changed = True
            log("anisette: switched developer requests from %s to %s" % (previous, server))
            return headers
        raise anisette.Unavailable("خوادم Anisette ما جاوبت. تأكد من الإنترنت وجرّب مرة ثانية.")

    def resync(self, sim):
        with self.anisette_lock:
            return self.anisette.headers(self.http, self, sim)


class Account:
    """What a signed-in account keeps (no password)."""

    def __init__(self, email="", adsid="", idms_token="", session_key=b"", c=b"", first_name="", last_name="",
                 xcode_token="", xcode_expiry_ms=0):
        self.token_lock = threading.Lock()
        self.link_id = os.urandom(16).hex()
        self.email, self.adsid, self.idms_token = email, adsid, idms_token
        self.session_key, self.c = session_key, c
        self.first_name, self.last_name = first_name, last_name
        self.xcode_token, self.xcode_expiry_ms = xcode_token, xcode_expiry_ms

    def save(self):
        d = {"linkID": self.link_id, "email": self.email, "adsid": self.adsid, "GsIdmsToken": self.idms_token, "sk": self.session_key,
             "c": self.c, "firstName": self.first_name, "lastName": self.last_name, "xcodeToken": self.xcode_token,
             "xcodeExpiry": int(self.xcode_expiry_ms)}
        state.write_private(state.path("account.plist"), plistlib.dumps(d, fmt=plistlib.FMT_XML))

    @classmethod
    def load(cls):
        try:
            with open(state.path("account.plist"), "rb") as f:
                d = plistlib.load(f)
        except Exception:
            return None
        s = lambda k: d.get(k) if isinstance(d.get(k), str) else ""
        b = lambda k: bytes(d.get(k)) if isinstance(d.get(k), bytes) else b""
        a = cls(s("email"), s("adsid"), s("GsIdmsToken"), b("sk"), b("c"), s("firstName"), s("lastName"),
                s("xcodeToken"), d.get("xcodeExpiry") if isinstance(d.get("xcodeExpiry"), int) else 0)
        a.link_id = s("linkID") or "legacy"
        return a if a.email else None

    def token_fresh(self):
        return self.xcode_expiry_ms > time.time() * 1000 + 10 * 60 * 1000


def _complete_bag(urls):
    if not isinstance(urls, dict):
        return False
    for key in BAG_KEYS:
        value = urls.get(key)
        if not isinstance(value, str):
            return False
        try:
            url = urlsplit(value)
            host = url.hostname or ""
        except ValueError:
            return False
        if (url.scheme != "https" or url.username is not None
                or not host.endswith(".apple.com")):
            return False
        if key == "gsService" and host != "gsa.apple.com":
            return False
    return True


def _session_hmac(key, label):
    return hmac.new(key, label.encode(), hashlib.sha256).digest()


def _gsa_failure(e):
    """HTTP failures from gsa.apple.com: a 503 is Apple refusing the request
    before it reads the anisette data, and a 429 is
    throttling, so no other server would do better."""
    text = str(e)
    if "HTTP 503" in text:
        return ServiceRefused("HTTP 503")
    if "HTTP 429" in text:
        return Stop("Apple is limiting sign-ins for this account or network. Wait a while: every attempt can "
                    "extend the wait")
    return Other(text)


def _resync_sim(response):
    """The resync data (base64) of a response whose Status asks for an
    anisette resync (hsc 434)."""
    status = response.get("Status")
    if not isinstance(status, dict) or status.get("hsc") != 434:
        return None
    v = status.get("X-Apple-I-MD-DATA")
    if isinstance(v, str):
        return v
    if isinstance(v, bytes):
        return base64.b64encode(v).decode()
    return None


def _post(gs, url, body):
    try:
        return gs.plist_post(url, body)
    except RuntimeError as e:
        if isinstance(e.__cause__, http.HttpError):
            operation = body.get("Request", {}).get("o")
            phase = {"init": "بدء تسجيل الدخول", "complete": "التحقق من جلسة الدخول",
                     "apptokens": "طلب رمز التوقيع"}.get(operation, "تسجيل الدخول")
            if operation in ("init", "complete", "apptokens"):
                e.__cause__.operation = operation
            if operation == "init" and isinstance(e.__cause__.__cause__, (ConnectionResetError, BrokenPipeError)):
                raise SignInNetworkError("انقطع الاتصال بـ gsa.apple.com عند بدء الدخول (%s)" % e) from e
            raise SignInNetworkError("%s عند gsa.apple.com: %s" % (phase, e)) from e
        raise _gsa_failure(e) from e


def _other(f, *args):
    try:
        return f(*args)
    except LoginError:
        raise
    except Exception as e:
        raise Other(str(e)) from e


# What srp_login ends in: ("logged_in", spd), ("devices", spd, sent) where
# `sent` means Apple pushed a code already (hsc 409), or ("phone", spd).

def srp_login(gs, email, password):
    url = _other(gs.url, "gsService")
    headers = _other(gs.headers)
    client = srp.Client(srp.GRANDSLAM)

    def init(h):
        return request_body({"A2k": client.public(), "cpd": h.cpd(), "o": "init", "ps": ["s2k", "s2k_fo"],
                             "u": email})

    r1 = _post(gs, url, init(headers))
    # Windows-library servers get hsc 434 (-22421) on a machine's first
    # sign-in, with resync data for ADI; once applied, the same request works.
    sim = _resync_sim(r1)
    if sim is not None:
        log("gsa: Apple asked for an anisette resync (hsc 434)")
        headers = _other(gs.resync, sim)
        r1 = _post(gs, url, init(headers))
    check(r1)

    def data(d, k):
        v = d.get(k)
        if not isinstance(v, bytes):
            raise Other("Apple's answer lacks %s" % k)
        return v

    salt, b_pub = data(r1, "s"), data(r1, "B")
    iterations, c = r1.get("i"), r1.get("c")
    if not isinstance(iterations, int):
        raise Other("no iteration count")
    if not isinstance(c, str):
        raise Other("no c")
    protocol = r1.get("sp") if isinstance(r1.get("sp"), str) else "s2k"
    if protocol not in ("s2k", "s2k_fo"):
        raise Other("Apple asked for an unsupported protocol: %s" % protocol)
    digest = hashlib.sha256(password.encode()).digest()
    pin = digest.hex().encode() if protocol == "s2k_fo" else digest
    derived = hashlib.pbkdf2_hmac("sha256", pin, salt, iterations, 32)
    x = srp.x_without_user(srp.GRANDSLAM, salt, derived)
    session = _other(client.process, email.encode(), salt, b_pub, x)

    r2 = _post(gs, url, request_body({"M1": session.client_proof, "c": c, "cpd": headers.cpd(), "o": "complete",
                                      "u": email}))
    check(r2)
    if not srp.same(data(r2, "M2"), session.server_proof):
        raise Other("Apple's server proof did not verify")
    sealed = data(r2, "spd")
    # isideload keys the session data on S, pysrp-based clients on H(S);
    # take whichever opens it (as the earlier Python sign-in did).
    spd = None
    for base in (session.premaster, hashlib.sha256(session.premaster).digest()):
        try:
            key, iv = _session_hmac(base, "extra data key:"), _session_hmac(base, "extra data iv:")[:16]
            spd = bare_plist(crypto.pkcs7_unpad(crypto.aes_cbc(key, iv, sealed, False)))
        except ValueError:
            spd = None
        if spd is not None:
            break
    if spd is None:
        raise Other("cannot decrypt Apple's session data")
    status = r2.get("Status") if isinstance(r2.get("Status"), dict) else {}
    au = status.get("au")
    if au == "trustedDeviceSecondaryAuth":
        log("gsa: Apple asks for a code from the trusted devices")
        return ("devices", spd, False)
    if au == "secondaryAuth":
        log("gsa: Apple asks for a code by phone")
        return ("phone", spd)
    # No second factor set up on the account: nothing more to do; `au=repair`
    # wins over `hsc==409` (SideStore/isideload), even when Apple sends no
    # `noTrustedDevices` and lists no trusted number.
    if au == "repair":
        log("gsa: no second factor on this Apple ID (repair)")
        return ("logged_in", spd)
    if au is not None:
        log("gsa: unknown extra step %s; continuing" % au)
    if status.get("hsc") == 409:
        log("gsa: Apple sent a code to the trusted devices (hsc 409)")
        return ("devices", spd, True)
    return ("logged_in", spd)


def _second_factor_headers(gs, spd, as_json):
    a = _other(gs.headers)
    h = gs.base_headers(as_json)
    h.update(dict(a.pairs()))
    s = lambda k: spd.get(k) if isinstance(spd.get(k), str) else ""
    h["X-Apple-Identity-Token"] = base64.b64encode(("%s:%s" % (s("adsid"), s("GsIdmsToken"))).encode()).decode()
    h["X-Apple-I-MD-RINFO"] = a.routing_info
    return h


# Where a second-factor code goes: ("devices",) or ("phone", id, call).
DEVICES = ("devices",)


class Ways:
    """The account's ways to get a code, from GET /auth: its trusted numbers
    [(id, how it shows, calls only)], and whether Apple says it has no
    trusted devices."""

    def __init__(self, numbers=(), no_devices=False):
        self.numbers, self.no_devices = list(numbers), no_devices


def ways_of(reply):
    numbers = []
    listed = reply.get("trustedPhoneNumbers") if isinstance(reply, dict) else None
    for n in listed if isinstance(listed, list) else []:
        if isinstance(n, dict) and isinstance(n.get("id"), int) and n["id"] >= 0:
            shown = n.get("numberWithDialCode") if isinstance(n.get("numberWithDialCode"), str) else \
                "your trusted number"
            numbers.append((n["id"], shown, n.get("pushMode") == "voice"))
    no_devices = isinstance(reply, dict) and reply.get("noTrustedDevices") is True
    return Ways(numbers, no_devices)


def _auth_status(response):
    if response.status == 429:
        raise Stop("Apple حدّت طلبات التحقق. انتظر قبل المحاولة مرة ثانية.")
    if 500 <= response.status < 600:
        raise SignInNetworkError("خدمة التحقق gsa.apple.com أعادت HTTP %d" % response.status)


def _json(resp):
    _auth_status(resp)
    try:
        value = json.loads(resp.read() or b"null")
        return value if isinstance(value, dict) else {}
    except ValueError:
        return {}
    except http.HttpError as error:
        raise SignInNetworkError("قراءة رد التحقق من gsa.apple.com: %s" % error) from error


def account_ways(gs, spd):
    try:
        r = gs.http.get("https://gsa.apple.com/auth", headers=_second_factor_headers(gs, spd, True))
    except http.HttpError as e:
        raise SignInNetworkError("قراءة طرق التحقق من gsa.apple.com: %s" % e) from e
    reply = _json(r)
    ways = ways_of(reply)
    log("gsa: the account's ways (%d): %d trusted number(s), trusted devices %s, type %s" % (
        r.status, len(ways.numbers), "none" if ways.no_devices else "maybe", reply.get("authenticationType", "?")))
    return ways


def service_error(reply):
    """Apple's first `serviceErrors` entry of a JSON answer: (code, words)."""
    errors = reply.get("serviceErrors") if isinstance(reply, dict) else None
    if not isinstance(errors, list) or not errors or not isinstance(errors[0], dict):
        return None
    e = errors[0]
    text = lambda k: e.get(k) if isinstance(e.get(k), str) else ""
    return str(e["code"]) if type(e.get("code")) is int else text("code"), ": ".join(t for t in (text("title"), text("message")) if t)


RECENT_CODE = object()


def send_code(gs, spd, way):
    """Asks Apple to send a code `way`: (None, way) when one is on its way
    (or the last one still holds), else (why Apple would not, way). The
    devices' request may be turned away (a bare 403) with a code pushed all
    the same. A number: PUT /auth/verify/phone, "sms" or "voice" (a call
    reads the code out); a 412 names the number Apple has when ours is not
    it (its id is not always 1, xtool #424); -22979/-22981 (codes sent
    recently) leave the last one valid; a bare 403 (Apple refusing the old
    Mac's client since October 2026) or e.g. -28248 is a refusal."""
    try:
        if way == DEVICES:
            r = gs.http.get(gs.url("trustedDeviceSecondaryAuth"), headers=_second_factor_headers(gs, spd, False))
            _auth_status(r)
            r.read()
            log("gsa: code to the trusted devices requested (%d)" % r.status)
            return None, way
        _, number, call = way
        mode = "voice" if call else "sms"
        for retried in (False, True):
            r = gs.http.put("https://gsa.apple.com/auth/verify/phone", headers=_second_factor_headers(gs, spd, True),
                            json={"phoneNumber": {"id": number}, "mode": mode})
            reply = _json(r)
            error = service_error(reply)
            log("gsa: code by %s to number %d requested (%d)%s" % (mode, number, r.status,
                                                                  ": %s %s" % error if error else ""))
            way = ("phone", number, call)
            if error and error[0] in ("-22979", "-22981"):
                return RECENT_CODE, way
            if 200 <= r.status < 300 and not error:
                return None, way
            if r.status == 412:
                listed = ways_of(reply).numbers
                theirs = listed[0][0] if listed else None
                if theirs is not None and theirs != number and not retried:
                    number = theirs
                    continue
                return None, way
            return ("%s %s" % error if error else "HTTP %d" % r.status), way
        return None, way
    except (http.HttpError, RuntimeError) as e:
        raise SignInNetworkError("طلب رمز التحقق من gsa.apple.com: %s" % e) from e


def check_code(gs, spd, way, code):
    """Whether Apple takes `code` for `way` (False: a wrong code)."""
    try:
        if way == DEVICES:
            h = _second_factor_headers(gs, spd, False)
            h["security-code"] = code
            r = gs.http.get(gs.url("validateCode"), headers=h)
            _auth_status(r)
            reply = bare_plist(r.read())
            # Apple can send ec/em at the top level or under Status.
            envelope = reply.get("Response", reply) if reply is not None else None
            status = envelope.get("Status", envelope) if isinstance(envelope, dict) else None
            if isinstance(status, dict) and isinstance(status.get("ec"), str):
                value = status["ec"]
                if value.removeprefix("-").isascii() and value.removeprefix("-").isdigit() and len(value) <= 10:
                    status = dict(status, ec=int(value))
            if not isinstance(status, dict) or type(status.get("ec")) is not int:
                raise Other("رد رمز التحقق من Apple غير صالح (HTTP %d)" % r.status)
            try:
                check({"Status": status})
                if not r.ok:
                    raise Other("خدمة التحقق من Apple أعادت HTTP %d" % r.status)
                return True
            except Other as e:
                if "-21669" in str(e):
                    return False
                raise
        _, number, call = way
        r = gs.http.post("https://gsa.apple.com/auth/verify/phone/securitycode",
                         headers=_second_factor_headers(gs, spd, True),
                         json={"securityCode": {"code": code}, "phoneNumber": {"id": number},
                               "mode": "voice" if call else "sms"})
        _auth_status(r)
        body = r.read().strip()
        try:
            reply = json.loads(body) if body else {}
        except ValueError:
            reply = None
        if not isinstance(reply, dict):
            raise Other("رد التحقق الهاتفي غير صالح (HTTP %d)" % r.status)
        error = service_error(reply)
        if 200 <= r.status < 300 and not error and not reply.get("serviceErrors"):
            return True
        if error and error[0] != "-21669":
            raise Other("Apple refused the code: %s %s" % error)
        return False
    except (http.HttpError, RuntimeError) as e:
        raise SignInNetworkError("إرسال رمز التحقق إلى gsa.apple.com: %s" % e) from e


class CodePrompt:
    """What the user is asked: where the code went, and the other ways
    [(answer, label)]: a trusted number texted ("text:<id>") or called
    ("call:<id>"), the trusted devices ("devices"), the same way again
    ("again")."""

    def __init__(self, message, options):
        self.message, self.options = message, options


def prompt(way, ways, hint=None):
    def shown(number):
        return next((s for i, s, _ in ways.numbers if i == number), "your trusted number")

    if way == DEVICES:
        sent = "Enter the code Apple sent to your Apple devices."
    elif way[2]:
        sent = "Apple is calling %s: enter the code it reads out." % shown(way[1])
    else:
        sent = "Enter the code Apple texted to %s." % shown(way[1])
    options = []
    for number, label, calls_only in ways.numbers:
        if not calls_only:
            options.append(("text:%d" % number, "Text %s" % label))
        options.append(("call:%d" % number, "Call %s" % label))
    if not ways.no_devices:
        options.append(("devices", "Send it to my Apple devices"))
    options.append(("again", "Send the code again"))
    return CodePrompt("%s %s" % (hint, sent) if hint else sent, options)


def answer_of(text):
    """("code", digits), ("way", way) or ("again",)."""
    text = text.strip()
    kind, _, rest = text.partition(":")
    if kind in ("text", "call") and rest.isdigit():
        return ("way", ("phone", int(rest), kind == "call"))
    if text == "devices":
        return ("way", DEVICES)
    if text == "again":
        return ("again",)
    return ("code", "".join(str(int(ch)) for ch in text if ch.isdecimal()))


def second_factor(gs, spd, by_phone, sent, ask):
    """The second factor: a code from the trusted devices or a trusted number,
    with the other ways on offer (each number texted or called, the devices,
    the same again), as SideStore and siboot offer them. Apple refusing to
    send the code the way it asked for, or an account with nowhere to send
    one (no trusted number or device: an Apple ID made without a phone), is
    NoCode at once. Do not change route during verification."""
    gs.verification_started = True
    ways = account_ways(gs, spd)
    if not ways.numbers and ways.no_devices:
        raise NoCode("this Apple ID has no trusted phone number or Apple device")
    if by_phone:
        # `secondaryAuth` names no number: the first that takes texts (Apple's id 1 when /auth lists none).
        first = next((n for n in ways.numbers if not n[2]), ways.numbers[0] if ways.numbers else None)
        way = ("phone", first[0], first[2]) if first else ("phone", 1, False)
    else:
        way = DEVICES
    send, chosen, hint = not sent, False, None
    limited = False
    for _ in range(8):
        if send:
            why, way = send_code(gs, spd, way)
            if why is RECENT_CODE:
                limited = True
            elif why is not None:
                if not chosen:
                    raise NoCode(why)
                hint = "Apple did not send it that way (%s): choose another." % why
            send = False
        if limited:
            answer = ask(CodePrompt("Apple ما أرسلت رمز جديد بسبب كثرة الطلبات. أدخل آخر رمز وصلك أو انتظر.", []))
        else:
            answer = ask(prompt(way, ways, hint))
        hint = None
        if answer is None:
            raise Cancelled()
        a = answer_of(answer)
        if limited and a[0] != "code":
            raise Stop("Apple حدّت طلبات التحقق. انتظر قبل طلب رمز جديد.")
        if a[0] == "way":
            way, send, chosen = a[1], True, True
        elif a[0] == "again":
            send, chosen = True, True
        elif len(a[1]) == 6:
            if check_code(gs, spd, way, a[1]):
                return
            hint = "That code was wrong. Try again."
        else:
            hint = "The code has 6 digits."
    raise Other("too many tries for the verification code")


def app_token(gs, account):
    app = "com.apple.gs.xcode.auth"
    headers = _other(gs.headers)
    checksum = hmac.new(account.session_key, b"apptokens" + account.adsid.encode() + app.encode(),
                        hashlib.sha256).digest()
    request = {"app": [app], "c": account.c, "checksum": checksum, "cpd": headers.cpd(), "o": "apptokens",
               "u": account.adsid, "t": account.idms_token}
    endpoint = _other(gs.url, "gsService")
    reserve = getattr(getattr(gs, "check_attempt", None), "reserve_token", None)
    if reserve:
        reserve()
    reply = _post(gs, endpoint, request_body(request))
    check(reply)
    sealed = reply.get("et")
    if not isinstance(sealed, bytes):
        raise InvalidAppleReply("no encrypted token")
    if len(sealed) < 35 or sealed[:3] != b"XYZ":
        raise InvalidAppleReply("unknown app token format")
    try:
        opened = crypto.aes_gcm_open(account.session_key, sealed[3:19], sealed[19:], sealed[:3])
    except ValueError:
        raise InvalidAppleReply("cannot decrypt the app token")
    token = bare_plist(opened)
    if token is None:
        raise InvalidAppleReply("the app token is not a plist")
    status = _integer(token.get("status-code"))
    if status is None or not 100 <= status <= 599:
        raise InvalidAppleReply("invalid token status")
    if status != 200:
        if status == 429:
            error = Stop("Apple is limiting signing requests")
        elif status >= 500:
            error = SignInNetworkError("Apple signing service unavailable")
        else:
            error = Other("app token refused")
        error.token_status = status
        raise error
    entry = (token.get("t") or {}).get(app) if isinstance(token.get("t"), dict) else None
    if not isinstance(entry, dict):
        raise InvalidAppleReply("no xcode token")
    candidate = entry.get("token")
    expiry = _integer(entry.get("expiry"))
    if not isinstance(candidate, str) or not candidate.strip() or not candidate.isascii() or not candidate.isprintable():
        raise InvalidAppleReply("invalid signing token")
    if expiry is None or expiry > 253402300799999 or expiry <= (time.time() + 600) * 1000:
        raise InvalidAppleReply("invalid or short token lifetime")
    account.xcode_token, account.xcode_expiry_ms = candidate, expiry


def login_on(gs, email, password, ask, status=lambda _: None):
    """Full sign-in on one anisette server."""
    stage = srp_login(gs, email, password)
    if stage[0] != "logged_in":
        status("جارٍ طلب التحقق من Apple")
        if stage[0] == "devices":
            second_factor(gs, stage[1], False, stage[2], ask)
        else:
            second_factor(gs, stage[1], True, False, ask)
        stage = srp_login(gs, email, password)
    if stage[0] != "logged_in":
        raise Other("Apple kept asking for a second factor")
    spd = stage[1]
    s = lambda k: spd.get(k) if isinstance(spd.get(k), str) else ""
    b = lambda k: bytes(spd.get(k)) if isinstance(spd.get(k), bytes) else b""
    account = Account(email, s("adsid"), s("GsIdmsToken"), b("sk"), b("c"), s("fn"), s("ln"))
    status("جارٍ طلب رمز التوقيع من Apple")
    try:
        app_token(gs, account)
    except (ResumeTimeout, SignInTimeout, Stop, Cancelled, ServiceRefused, IdentityRefused, SignInNetworkError):
        raise
    except LoginError as error:
        raise TokenUnavailable("Apple ما أصدرت رمز التوقيع بعد تسجيل الدخول.") from error
    return account


def _route_claim(server, saved):
    # A saved client profile belongs only to its original provider.
    return saved[1] if saved and saved[0] == server else anisette.ADVERTISED


def _save_route(server, claim):
    try:
        state.write_private(state.path("anisette-server"), "%s\n%s" % (server, claim))
    except OSError:
        pass


def saved_route():
    """(server, claim) that signed in last, or None."""
    lines = [l.strip() for l in state.read_text("anisette-server").splitlines()]
    if not lines or not lines[0]:
        return None
    claim = lines[1] if len(lines) > 1 and lines[1] in anisette.CLAIMS else anisette.ADVERTISED
    return lines[0], claim


def candidate_servers(client):
    """Only explicit selection or built-ins, never a dynamic server list."""
    chosen = anisette.chosen()
    if chosen:
        return [chosen]
    saved = saved_route()
    first = [saved[0]] if saved and saved[0] in anisette.SERVERS else []
    return first + [url for url in anisette.SERVERS if url not in first]


def login(email, password, ask, status, store_client, *, save_route=True,
          check_cancel=None, verify=None, timeout=60):
    """Run network work with a shared budget, pausing it for user input."""
    events = queue.Queue()
    abandoned = threading.Event()
    deadline = time.monotonic() + timeout

    def guard():
        if abandoned.is_set():
            raise Cancelled()
        if time.monotonic() >= deadline:
            raise SignInTimeout("انتهت مهلة الاتصال أثناء تسجيل دخول Apple.")

    def report(message):
        guard()
        events.put(("progress", message))

    def request_code(prompt):
        guard()
        reply = queue.Queue(maxsize=1)
        events.put(("code", (prompt, reply)))
        while not abandoned.is_set():
            try:
                return reply.get(timeout=0.25)
            except queue.Empty:
                continue
        raise Cancelled()

    def work():
        try:
            value = _login(email, password, request_code, report, store_client, guard)
            if verify:
                report("جارٍ التحقق من جلسة التوقيع وفريق Apple")
                verify(*value)
            guard()
        except Exception as error:
            events.put(("error", error))
        else:
            events.put(("done", value))

    threading.Thread(target=work, daemon=True, name="apple-full-signin").start()
    stage = "جارٍ فتح اتصال تسجيل الدخول"
    previous_status = None
    try:
        while True:
            if check_cancel:
                check_cancel()
            guard()
            seconds = max(1, int(deadline - time.monotonic() + 0.999))
            line = "%s · باقي %d ثانية" % (stage, seconds)
            if previous_status != line:
                status(line)
                previous_status = line
            try:
                event, value = events.get(timeout=min(0.25, max(0, deadline - time.monotonic())))
            except queue.Empty:
                continue
            if event == "progress":
                stage = value
            elif event == "code":
                prompt, reply = value
                start = time.monotonic()
                answer = ask(prompt)
                deadline += time.monotonic() - start
                reply.put(answer)
            elif event == "error":
                raise value
            else:
                if check_cancel:
                    check_cancel()
                gs, account = value
                break
    except SignInTimeout as error:
        raise SignInTimeout("%s آخر خطوة: %s" % (error, stage)) from error
    finally:
        abandoned.set()

    _accept_attempt(gs)
    if save_route:
        _save_route(gs.anisette.server, gs.claim)
    return gs, account


def _is_transport_error(error):
    while error is not None:
        if isinstance(error, (http.HttpError, anisette.Unavailable)):
            return True
        error = error.__cause__
    return False


def _login(email, password, ask, status, store_client, guard):
    """Select using public metadata only. One Apple transaction per user action."""
    saved = saved_route()
    last = None
    for server in candidate_servers(store_client):
        guard()
        status("فحص توافق Anisette · " + urlsplit(server).hostname)
        try:
            info = anisette.advertised(http_client(), server)
        except RuntimeError as error:
            if "HTTP 429" in str(error):
                raise Stop("Anisette HTTP 429 · انتظر قبل المحاولة مرة ثانية") from error
            last = error
            continue
        claim = _route_claim(server, saved)
        try:
            gs = GrandSlam(server, info, claim, check_attempt=guard)
        except RuntimeError as error:
            last = error
            continue
        guard()
        gs.route_locked = True
        status("تسجيل الدخول إلى Apple · " + urlsplit(server).hostname)
        account = login_on(gs, email.strip().lower(), password, ask, status)
        guard()
        if not account.xcode_token or not account.token_fresh():
            raise Other("Apple ما أصدرت رمز توقيع صالح")
        return gs, account
    raise SignInNetworkError("ما حصلنا خادم Anisette V3 متوافق") from last


# A timed-out HTTP call may still be in the OS. Keep the lock in its
# worker until it actually exits, even after the caller has given up.
_resume_lock = threading.Lock()


def _session_revision():
    def revision(name):
        try:
            entry = os.stat(state.path(name))
        except FileNotFoundError:
            return None
        return entry.st_dev, entry.st_ino, entry.st_mtime_ns, entry.st_size
    return tuple(revision(name) for name in ("account.plist", "anisette-server", "anisette-choice", "team"))


def resume(*, timeout=None, check_cancel=None, on_wait=None, persist=True, progress=None, diagnostic_server=None,
           recovery_route=None, verify_team=None):
    """Load, prepare one route, optionally mint, then accept on the caller.

    The worker never publishes credentials. A diagnostic caller can request
    a provisional session with persist=False and must also disable persistence
    in any Portal it creates.
    """
    # An explicit caller timeout is always a hard cap. Normally allow
    # 20 s for setup and reserve up to 16 s once for the token exchange.
    # Only verified recovery may need a final listTeams request.
    if (recovery_route is None) != (verify_team is None):
        raise ValueError("Recovery needs a pinned route and a team check")
    if recovery_route is not None and (not persist or diagnostic_server or recovery_route[0] not in anisette.SERVERS):
        raise ValueError("Recovery requires a built-in saved route")
    deadline = time.monotonic() + (20 if timeout is None else timeout)
    ready, released = threading.Event(), threading.Event()
    result = {}

    def check_attempt():
        if released.is_set() or time.monotonic() >= deadline:
            error = ResumeTimeout("انتهت مهلة استعادة جلسة Apple أثناء %s" % check_attempt.stage)
            error.stage = check_attempt.stage
            raise error

    def mark(stage):
        check_attempt()
        check_attempt.stage = stage
        if progress:
            progress(stage)

    def budget(limit):
        check_attempt()
        return min(limit, max(0.01, deadline - time.monotonic() - 0.25))

    def reserve_token():
        nonlocal deadline
        check_attempt()
        check_attempt.reserve_token = None
        if timeout is None:
            deadline = max(deadline, time.monotonic() + 16)
        mark("Apple GSA apptokens")

    check_attempt.reserve_token = reserve_token
    check_attempt.recovery_route = recovery_route
    if diagnostic_server is not None:
        if persist or diagnostic_server not in anisette.SERVERS:
            raise ValueError("Expected built-in diagnostic server and persist=False")
        check_attempt.diagnostic_server = diagnostic_server
    check_attempt.mark = mark
    check_attempt.budget = budget
    check_attempt.stage = "session lock"

    def work():
        nonlocal deadline
        with _resume_lock:
            try:
                check_attempt()
                mark("saved account")
                result["revision"] = _session_revision()
                result["value"] = _resume_saved(check_attempt)
                if verify_team is not None:
                    check_attempt()
                    gs, account, _ = result["value"]
                    gs.route_locked = True
                    gs.http.attempt = check_attempt
                    if timeout is None:
                        deadline = time.monotonic() + 12
                    mark("Apple Developer listTeams")
                    verify_team(gs, account)
                    check_attempt()
            except Exception as error:
                result["error"] = error
            finally:
                ready.set()
            released.wait()

    if check_cancel:
        check_cancel()
    check_attempt()
    threading.Thread(target=work, name="saved-apple-signin", daemon=True).start()
    try:
        remaining_display = None
        while not ready.is_set():
            check_attempt()
            seconds = max(1, int(deadline - time.monotonic() + 0.999))
            if on_wait and seconds != remaining_display:
                on_wait(seconds)
                remaining_display = seconds
            ready.wait(min(0.2, max(0, deadline - time.monotonic())))
            if check_cancel:
                check_cancel()
        check_attempt()
        if "error" in result:
            raise result["error"]
        gs, account, minted = result["value"]
        if check_cancel:
            check_cancel()
        if result["revision"] != _session_revision():
            raise Cancelled()
        check_attempt()
        if persist:
            if minted:
                # Account.save uses a private adjacent file and os.replace.
                # A failed save must not publish a different route.
                try:
                    account.save()
                except OSError as error:
                    raise SignInNetworkError("تعذّر حفظ الجلسة الجديدة على الجهاز. احتفظنا بالجلسة السابقة.") from error
                _save_route(gs.anisette.server, gs.claim)
            _accept_attempt(gs)
        else:
            gs.check_attempt = lambda: None
            gs.http.attempt = None
        return gs, account
    finally:
        released.set()


def _accept_attempt(gs):
    gs.route_locked = False
    gs.provisional = False
    gs.check_attempt = lambda: None
    gs.http.attempt = None
    gs.http.timeout = 60
    gs.anisette.persist = True
    if gs.anisette.adi_pb:
        gs.anisette._save()


def _available_routes(servers, guard):
    """Overlap only public client_info reads. Keep signing requests serial."""
    pending = {}
    def read(server, answer):
        try:
            answer.put((anisette.advertised(http_client(), server), None))
        except Exception as exc:
            answer.put((None, exc))

    for server in servers:
        guard()
        answer = pending[server] = queue.Queue()
        threading.Thread(target=read, args=(server, answer), daemon=True).start()
    deadline = time.monotonic() + 8.5
    for server in servers:
        guard()
        try:
            info, failure = pending[server].get(timeout=max(0, deadline - time.monotonic()))
        except queue.Empty:
            info, failure = None, anisette.Unavailable("client_info timeout")
        yield server, info, failure


def _resume_saved(check_attempt):
    """Only preflight may fall back. A token request has exactly one owner."""
    check_attempt()
    account = Account.load()
    if account is None:
        raise RuntimeError("not signed in")
    saved = saved_route()
    chosen = getattr(check_attempt, "diagnostic_server", None) or anisette.chosen()
    pinned = getattr(check_attempt, "recovery_route", None)
    if pinned is not None:
        if saved != pinned or (chosen and chosen != pinned[0]):
            raise Cancelled()
        chosen = pinned[0]
    if chosen:
        try:
            url = urlsplit(chosen)
            valid = url.scheme == "https" and url.hostname and url.username is None and not url.query and not url.fragment
            valid = valid and (url.port is None or url.port > 0)
        except ValueError:
            valid = False
        if not valid:
            raise SignInNetworkError("عنوان خادم Anisette المختار يحتاج HTTPS صالح")
        servers = [chosen]
    else:
        servers = list(anisette.SERVERS)
        if saved and saved[0] in servers:
            servers.remove(saved[0])
            servers.insert(0, saved[0])
    if hasattr(check_attempt, "mark"):
        check_attempt.mark("Anisette client_info")
    last = None
    for server, adv, failure in _available_routes(servers[:5], check_attempt):
        check_attempt()
        try:
            if failure:
                raise failure
            claim = _route_claim(server, saved)
            gs = GrandSlam(server, adv, claim, check_attempt=check_attempt)
        except (http.HttpError, RuntimeError) as error:
            if "HTTP 429" in str(error) or "limiting" in str(error):
                raise Stop("Anisette HTTP 429. Wait before trying again.") from error
            last = error
            continue
        break
    else:
        raise SignInNetworkError("تعذّر إعداد هوية Anisette V3 للجلسة المحفوظة") from last

    check_attempt()
    if pinned is not None and not gs.anisette.adi_pb:
        check_attempt.mark("missing saved provisioning for this client profile")
        raise Cancelled()
    if saved == (server, claim) and account.xcode_token and account.token_fresh():
        return gs, account, False

    if hasattr(check_attempt, "mark"):
        check_attempt.mark("signing token")
        gs.http.attempt = check_attempt
    try:
        app_token(gs, account)
    except (Stop, ResumeTimeout, Cancelled, SignInNetworkError, WrongPassword, IdentityRefused):
        raise
    except (LoginError, http.HttpError, RuntimeError) as error:
        if "HTTP 429" in str(error) or "limiting" in str(error):
            raise Stop("HTTP 429. Wait before trying again.") from error
        if _is_transport_error(error) or isinstance(error, (ServiceRefused, SignInTimeout)):
            raise SignInNetworkError("تعذّر الاتصال أثناء طلب رمز التوقيع") from error
        raise
    check_attempt()
    if not account.xcode_token or not account.token_fresh():
        raise SignInNetworkError("ما وصل رمز توقيع صالح من Apple. احتفظنا بالجلسة السابقة.")
    return gs, account, True


def probe(server, claim):
    """Whether Apple takes `claim` through `server` right now, asked with a
    made-up account (Options › Run checks): -20970 means Apple read the
    request and looked the account up; HTTP 503 or -8004x mean it refused the
    client or identity. No real account or password is involved."""
    try:
        gs = GrandSlam(server, anisette.advertised(http_client(), server), claim)
    except RuntimeError as e:
        return str(e)
    email = "siboot.probe%s@icloud.com" % os.urandom(4).hex()
    try:
        login_on(gs, email, "not-a-password", lambda prompt: None)
        return "signed in?"
    except WrongPassword as e:
        return "Apple accepts it" if e.args[0].startswith("-20970") else "%s(%s)" % (type(e).__name__, e.args[0])
    except ServiceRefused as e:
        return "Apple refuses it (%s)" % e.args[0]
    except LoginError as e:
        return "%s(%s)" % (type(e).__name__, e.args[0] if e.args else "")
