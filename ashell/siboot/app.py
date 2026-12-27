"""siboot while it runs: SideInstaller's app, served as a page. The state the
page shows, the install run with SideInstaller's eight steps, the one tool
task at a time, the popups it asks through, and the device and Apple
sessions it keeps between them (BariStore's app is the model).

Each install or tool task runs on a thread of its own. Python can't stop a
thread from outside, so Cancel ends the run on the page at once and the
thread stops at its next step, question or download piece."""

import base64
import json
import os
import threading
import time
import traceback

from . import VERSION, ashell, catalog, handoff, held, install, sources, state
from .apple import anisette, gsa, portal as portal_mod
from .device import jit, services, session as session_mod, tcp, tls_psk, xpc
from .log import line as log
from .pairing import flow
from .sign import bundle, p12

# SideInstaller's eight steps, as its Install tab names them.
STEPS = ("network", "pair", "connect", "signin", "download", "sign", "install", "finish")
PENDING, ACTIVE, WAITING, DONE, FAILED = "pending", "active", "waiting", "done", "failed"

DEVMODE_OFF = "Developer Mode is off."
NO_DEVICE = "This iPhone isn't paired yet. Pair it in Tools › Pairing."
BUSY = "siboot is busy. Try again when it’s done."


class Failure(Exception):
    """A task's end, in words for the page, with SideInstaller's guide for it
    when there's one ({title, steps, action: [label, what] or None})."""

    def __init__(self, message, guide=None):
        super().__init__(message)
        self.guide = guide


class Cancelled(Failure):
    pass


class NotPairedYet(Exception):
    pass


def _bounded(f, secs, why):
    """f() on a thread of its own, at most `secs` seconds: after a-Shell was
    in the background, a tunnel iOS took away may never answer."""
    out = {}

    def run():
        try:
            out["value"] = f()
        except BaseException as e:
            out["error"] = e

    t = threading.Thread(target=run, daemon=True)
    t.start()
    t.join(secs)
    if t.is_alive():
        raise session_mod.NoRoute(why)
    if "error" in out:
        raise out["error"]
    return out.get("value")


def words(e):
    """An exception in words for the page; one siboot didn't expect is
    logged with where it happened."""
    known = (Failure, NotPairedYet, gsa.LoginError, portal_mod.PortalError, install.InstallError,
             catalog.CatalogError, session_mod.OpenError, bundle.BundleError, p12.P12Error, jit.JitError,
             services.ServiceError, tcp.TcpError, xpc.XpcError, tls_psk.TlsError, RuntimeError, ValueError, OSError,
             TimeoutError)
    if isinstance(e, known):
        return str(e) or type(e).__name__
    log("crashed:\n%s" % "".join(traceback.format_exception(type(e), e, e.__traceback__)))
    return "siboot failed: %s: %s" % (type(e).__name__, e)


BOOT = os.urandom(6).hex()


def boot_id():
    """This run's id: the page reloads when it changes (a new siboot)."""
    return BOOT


def _text(d, k):
    v = d.get(k) if isinstance(d, dict) else None
    return v if isinstance(v, str) else ""


def display_name(d):
    """An installed app's name as its Home Screen shows it."""
    return _text(d, "CFBundleDisplayName") or _text(d, "CFBundleName") or _text(d, "CFBundleIdentifier")


def steps_for(build):
    name = catalog.SHORT[build]
    titles = {"network": "Connect the VPN", "pair": "Get pairing file", "connect": "Open the device link",
              "signin": "Sign in to Apple ID", "download": "Use your imported IPA" if build == catalog.CUSTOM
              else "Download %s" % name, "sign": "Sign the app",
              "install": "Install it" if build == catalog.CUSTOM else "Install %s" % name, "finish": "Finish setup"}
    return [{"key": k, "title": titles[k], "state": PENDING} for k in STEPS]


def sign_failure(e):
    """A signing failure, with SideInstaller's guide for it when there's one."""
    m = str(e).lower()
    if "app id" in m and ("all 10" in m or "no app id left" in m):
        guide = {"title": "Out of App IDs", "action": None, "steps": [
            "A free Apple ID gets 10 App IDs a week, one per app.", "Wait for one to expire, or use another Apple ID."]}
    elif "apple code 1100" in m:
        guide = {"title": "جلسة توقيع Apple منتهية", "action": None, "steps": [
            "إذا ظهر تسجيل الدخول، استخدم نفس حساب Apple وأكمل التحقق. إذا تكرر الرفض بعد تسجيل الدخول، توقف وجرب لاحقاً."]}
    elif "1102" in m:
        guide = {"title": "Apple won't sign for this Apple ID", "action": None, "steps": [
            "Apple's developer services aren't available to this Apple ID.", "Use another Apple ID."]}
    elif "2160" in m:
        guide = {"title": "Verify the Apple ID's email", "action": None, "steps": [
            "Verify your email at account.apple.com.", "Then install again."]}
    elif "anisette" in m or ".ani." in m or "did not answer in time" in m:
        guide = {"title": "خادم التوقيع تأخر بالرد", "action": None, "steps": [
            "تأكد من اتصال الإنترنت وخلي LocalDevVPN شغّال.",
            "إذا محدد خادم Anisette بالإعدادات، اختار Auto وجرّب التثبيت مرة ثانية."]}
    elif "register this iphone" in m or "8220" in m:
        guide = {"title": "تعذّر تسجيل الآيفون للتوقيع", "action": None, "steps": [
            "راجع سبب الخطأ الظاهر وجرب مرة ثانية بعد ما تتأكد من اتصال الإنترنت."]}
    else:
        guide = None
    return Failure(str(e), guide)


# ------------------------------------------------------------ explanation cards
# RafiBoot 2.5.1 (rafiboot-cards-design.md): Arabic explanation cards on both
# surfaces. The state lives in one file, `cards`, in the state home:
# {"v": 1, "mode": "on"|"off", "seen": [card ids]}. Missing or corrupt reads
# as the defaults — mode on, nothing seen — so a first-ever run always
# teaches. Every function here is fail-open: a card failure never blocks,
# delays, or alters a step. Cards are a passenger, never a driver.

def load_cards():
    try:
        data = json.loads(state.read_text("cards") or "")
        if not isinstance(data, dict):
            raise ValueError("cards")
        seen = data.get("seen")
        return {"v": 1, "mode": data.get("mode") if data.get("mode") in ("on", "off") else "on",
                "seen": [s for s in seen if isinstance(s, str)] if isinstance(seen, list) else []}
    except Exception:
        return {"v": 1, "mode": "on", "seen": []}


def save_cards(cards):
    try:
        state.write_private(state.path("cards"), json.dumps(cards))
    except Exception:
        pass


# Type B page cards (design §4.2), raised by App.explain before their step.
# {name} is the build's short name. Chips count the page's eight steps.
PAGE_CARDS = {
    "before": {"chip": None, "title": "قبل ما نبدأ", "what": [
        "راح نثبّت {name} على آيفونك بخمس مراحل كبار:",
        "اقتران، تسجيل دخول، تنزيل، توقيع، تثبيت.",
        "كل مرحلة نشرحها لك قبل ما تبدأ."], "do": [
        "١. خلي a-Shell مفتوح — إذا طلعت منه، الآيفون يوقّف الشغل.",
        "٢. خلي الآيفون متصل بالواي فاي والشاحن إذا عندك.",
        "٣. إذا طلبنا منك تروح للإعدادات أو لبرنامج ثاني، روح وارجع — الشغل ينتظرك."],
        "time": "⏱ التثبيت كله تقريباً ٥ إلى ١٠ دقايق.", "error": [
        "الآيفون يمكن يعيد تشغيل نفسه مرة وحدة أثناء الشغل — هذا طبيعي، لا تخاف."]},
    "connect": {"chip": "خطوة ٣ من ٨", "title": "فتح رابط الجهاز", "what": [
        "هسه نحجي ويا الآيفون نفسه من خلال الاقتران والـ VPN،",
        "حتى نتأكد إنه جاهز للتثبيت."], "do": [
        "ولا شي — بس انتظر."],
        "time": "⏱ ثواني، وأحياناً دقيقة.", "error": [
        "إذا الاقتران المحفوظ قديم، المثبّت يصلّحه وحده ويقترن من جديد —",
        "إذا شفت الاقتران يبدأ مرة ثانية، هذا التصليح، مو عطل."]},
    "download": {"chip": "خطوة ٥ من ٨", "title": "تنزيل {name}", "what": [
        "ننزّل ملف التطبيق. حجمه تقريباً ٢٤ ميغا.",
        "التنزيل يبقى محفوظ عندنا — إذا احتجته مرة ثانية ما ينزّل من جديد."], "do": [
        "ولا شي — بس لا تقفل a-Shell ولا تطفي النت."],
        "time": "⏱ من دقيقة إلى خمس دقايق، حسب النت.", "error": [
        "إذا النت انقطع، التنزيل يوقف ونكلك السبب. صلّح النت وجرّب مرة ثانية."]},
    "sign": {"chip": "خطوة ٦ من ٨", "title": "توقيع التطبيق", "what": [
        "نوقّع التطبيق بحسابك، حتى الآيفون يسمح له يشتغل.",
        "التوقيع اسمه «شهادة»، وتبقى صالحة ٧ أيام.",
        "بعدين {name} يجددها وحده — ما تحتاج تسوي شي."], "do": [
        "ولا شي."],
        "time": "⏱ تقريباً دقيقة.", "error": [
        "حساب أبل المجاني يسمح بعدد محدود من التوقيعات كل أسبوع.",
        "إذا خلص العدد، نكلك وين المشكلة وشنو الحل."]},
    "install": {"chip": "خطوة ٧ من ٨", "title": "تثبيت التطبيق على الآيفون", "what": [
        "نرسل التطبيق الموقّع للآيفون ونثبّته.",
        "إذا أكو نسخة قديمة، الجديدة تجي فوقها — بياناتك ما تنمسح."], "do": [
        "ولا شي — النسبة اللي تشوفها هي تقدم الإرسال."],
        "time": "⏱ تقريباً دقيقة.", "error": None},
    "finish": {"chip": "خطوة ٨ من ٨", "title": "التسليم والإعداد الأخير", "what": [
        "آخر خطوة: نسلّم التطبيق ملف الاقتران وتسجيل دخولك،",
        "حتى يشتغل ويجدّد شهادته وحده بدون ما يطلب منك شي كل مرة.",
        "وبعدها يمكن يطلب منك الآيفون «توثيق» — نشرحه لك بالشاشة الجاية."], "do": [
        "ولا شي هسه — الشاشة الجاية بيها شغل بسيط."],
        "time": "⏱ ثواني.", "error": None},
}

# Type A merged blocks (design §4.3): an ivory explanation block at the top
# of a popup the flow already raises — never a second popup in a row.
A_VPN_LINES = [
    "ليش نحتاج هذا الـ VPN؟",
    "LocalDevVPN",
    "هذا البرنامج يسوي طريقاً خاصاً بين المثبّت والآيفون نفسه،",
    "حتى يكدر يثبّت التطبيق بدون كمبيوتر.",
    "هو مو VPN للإنترنت — ما يغيّر نتّك ولا يطلع برا الآيفون.",
    "شغّله وارجع، والشغل يكمل من وين وقف."]
A_VPN_EARLY_LINE = "التطبيق نزّلناه أثناء ما تشغّل الـ VPN — حتى ما نضيّع وقتك."
A_PAIR_LINES = [
    "شنو هو الاقتران؟",
    "الآيفون ما يثق بأي برنامج يثبّت عليه تطبيقات.",
    "الاقتران هو التعريف الرسمي بين آيفونك والمثبّت — يصير مرة وحدة بس،",
    "وبعدها المثبّت يشتغل بدون ما يطلبه منك مرة ثانية.",
    "",
    "من تدوس زر البدء، يطلع لك رمز من ٦ أرقام.",
    "الرمز يبقى ظاهراً بنافذة صغيرة فوق الإعدادات، حتى تشوفه وانت هناك.",
    "إذا الآيفون أعاد تشغيل نفسه أو طلب رمز القفل، هذا طبيعي."]
A_SIGNIN_TEXT = ("سجّل دخولك بحساب أبل مرة وحدة. كلمة السر تروح لأبل بس، وما تنحفظ عندنا أبداً. "
                 "تسجيل الدخول ينحفظ بعدها، والتجديد والتحديث يصيرون بدون ما نطلبه منك مرة ثانية. "
                 "يمكن أبل تطلب رمز تحقق يوصل لجهازك أو برسالة — هذا طبيعي. "
                 "وإذا حسابك مقفل أو أبل رفضت الدخول، نوقف ونكلك — ما نحاول مرة بعد مرة، حتى ما ينقفل حسابك أكثر.")
A_TEAM_LINES = [
    "هذا السؤال يطلع بس إذا حسابك بيه أكثر من فريق توقيع.",
    "إذا ما تعرف تختار، اختار المجاني:",
    "Free",
    "التطبيقات الموقعة بيه تبقى ٧ أيام وتتجدد."]
A_APPID_LINES = ["«معرّف التطبيق» هذا مو حسابك — هو حصة توقيع وحدة من حصص الأسبوع."]
A_DEVMODE_LINES = [
    "ليش وضع المطوّر؟",
    "الآيفون ما يسمح بتثبيت التطبيقات من برا المتجر إلا إذا وضع المطوّر مشتغل.",
    "تشغيله آمن وما يمسح شي، بس الآيفون يعيد تشغيل نفسه مرة وحدة من تشغّله."]
A_TRUST_LINES = [
    "آخر شغل بسيط: التوثيق",
    "الآيفون يريد يتأكد إنك تثق بحسابك كمطوّر للتطبيق.",
    "سوّيها مرة وحدة بس — بعدها التطبيق يفتح عادي كل مرة."]

# Plain-language error cards (design §4.5, IMP-2): (all-of patterns, any-of
# patterns, block), matched in order against the failure text plus its
# guide's title, the way sign_failure matches. E14 is A-devmode's job.
_ERROR_CARDS = [
    (("couldn't be given the pairing file",), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: التطبيق تثبّت، بس ملف الاقتران ما وصل له.",
        "شنو تسوي: من صفحة الأدوات، اكتب الاقتران له:",
        "Tools › Pairing"]}),
    (("out of app ids",), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: حصص توقيع حسابك لهذا الأسبوع خلصت (١٠ بالكثير للحساب المجاني).",
        "شنو تسوي: انتظر وحدة تنتهي، أو استخدم حساب أبل ثاني."]}),
    (("-20209", "account locked", "account is locked"), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: أبل قفلت تسجيل الدخول مؤقتاً من كثر المحاولات.",
        "شنو تسوي: وقّف المحاولات اليوم. باجر جرّب مرة وحدة بهدوء."]}),
    (("503",), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: خادم أبل المؤقت مشغول أو ما يرد — مو غلطك ولا غلط حسابك.",
        "شنو تسوي: انتظر دقايق وجرّب مرة ثانية. لا تعيد المحاولة بسرعة."]}),
    (("local network",), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: إذن الشبكة المحلية مطفي، فالآيفون ما سمع المثبّت.",
        "شنو تسوي: شغّله من الإعدادات:",
        "Settings › Privacy & Security › Local Network"]}),
    (("settings did not connect within 10 minutes",), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: الإعدادات ما اتصلت بالمثبّت بعشر دقايق.",
        "شنو تسوي: ابدأ الاقتران من جديد، وروح للإعدادات مباشرة بدون ما تفتح برنامج ثاني بنص الطريق."]}),
    (("localdevvpn is not connected",), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: الـ VPN مطفي، فما وصلنا للآيفون.",
        "شنو تسوي: شغّل LocalDevVPN وارجع جرّب."]}),
    (("couldn't reach this iphone", "no connection to the device"), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: الطريق للآيفون انقطع — الـ VPN طفى أو الآيفون نام.",
        "شنو تسوي: افتح الآيفون، تأكد إن الـ VPN مشتغل، وجرّب مرة ثانية."]}),
    (("password",), ("wrong", "incorrect", "invalid", "refused"), {"head": "شنو صار؟", "lines": [
        "شنو صار: أبل ما قبلت تسجيل الدخول.",
        "شنو تسوي: تأكد من الإيميل وكلمة السر. إذا متأكد منهن، انتظر شوية وجرّب مرة وحدة — المحاولات السريعة تقفل الحساب."]}),
    (("couldn't download", "download failed", "timed out", "no internet"), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: التنزيل ما كمل — النت انقطع أو الخادم ما رد.",
        "شنو تسوي: قرّب من الراوتر وجرّب مرة ثانية. التنزيل المحفوظ ما ينعاد من الصفر."]}),
    (("is busy",), (), {"head": "شنو صار؟", "lines": [
        "شنو صار: المثبّت مشغول بمهمة ثانية.",
        "شنو تسوي: انتظر المهمة تخلص وجرّب."]}),
]


def error_explain(error, guide):
    """The plain-language block for a failure, or None: learning mode off,
    the guide already carries an explanation, or nothing matches."""
    try:
        if load_cards()["mode"] != "on":
            return None
        if guide is not None and guide.get("explain"):
            return None
        text = "%s %s" % (error or "", guide.get("title", "") if guide else "")
        text = text.lower()
        for all_of, any_of, block in _ERROR_CARDS:
            if all(p in text for p in all_of) and (not any_of or any(p in text for p in any_of)):
                return {"head": block["head"], "lines": list(block["lines"])}
    except Exception:
        pass
    return None


def day(unix):
    return time.strftime("%Y-%m-%d", time.gmtime(unix))


def saved_team():
    """The team saved for the signed-in Apple ID: (id, name, free or None)."""
    lines = [l.strip() for l in state.read_text("team").splitlines()]
    if not lines or not lines[0]:
        return None
    kind = lines[2] if len(lines) > 2 else ""
    return lines[0], lines[1] if len(lines) > 1 else "", True if kind == "free" else False if kind == "paid" else None


def sources_updates(listed, entries):
    """Updates the sources offer for apps siboot installed."""
    out = []
    for e in entries:
        app = next((a for a in listed if a["bundle_id"] == e.original_id), None)
        newest = next((v for v in app["versions"] if not v["channel"]), None) if app else None
        if newest is None:
            continue
        have, offered = catalog.version_numbers(e.version), catalog.version_numbers(newest["version"])
        if offered and offered > have:
            out.append({"bundle_id": e.bundle_id, "key": app["key"], "name": app["name"],
                        "version": newest["version"]})
    return out


def percent_encode(text):
    safe = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    return "".join(chr(b) if chr(b) in safe else "%%%02X" % b for b in text.encode())


def livecontainer_certificate_url(data, password):
    """LiveContainer's certificate import (its `livecontainer://certificate`
    link, SideStore's export callback): the .p12 and its password, which it
    keeps for its JIT-less mode."""
    return "livecontainer://certificate?cert=%s&password=%s" % (percent_encode(base64.b64encode(data).decode()),
                                                                percent_encode(password))


class App:
    def __init__(self):
        self.lock = threading.RLock()
        from . import renew_history
        self.renewal = renew_history.snapshot()
        self.busy_lock = threading.Lock()
        self.session_lock = threading.Lock()
        self.apple_lock = threading.Lock()
        self.session = None
        self.apple_pair = None      # (GrandSlam, Account)
        self.answers = {}           # question id -> [Event, answer]
        self.job = 0                # which install or task runs: a cancelled one ends without a word
        self.current = None         # its Cancel (an Event), which its thread also has in `local`
        self.local = threading.local()
        self.hidden_at = 0.0        # when the page last went hidden (wall time): another app came in front
        self.on_updated = None      # set by main: siboot starts again into a new build
        self.page_attached = False  # set by main.serve once the page is served: cards are a page feature
        self.i = {
            "device": {"paired": False, "name": "", "udid": "", "model": "", "ios": "", "devmode": None,
                       "vpn": None},
            "account": {"email": "", "team": "", "team_name": "", "free": None},
            "choice": None, "custom": None, "run": self._run(catalog.LIVECONTAINER), "task": None,
            "question": None, "next_id": 0, "pairing": None, "versions": None, "madeira_stable": None,
            "apps": None, "certs": None, "targets": None, "app_ids": None, "jit_apps": None,
            "catalog": sources.cached_catalog(), "sources": sources.sources(), "refreshing": False,
            "slots": None,
        }
        record = flow.load_record()
        if record is not None:
            self.i["device"].update(paired=True, udid=record.peer.udid, name=record.peer.name,
                                    model=record.peer.model)
        account = gsa.Account.load()
        if account is not None:
            self.i["account"]["email"] = account.email
        team = saved_team()
        if team:
            self.i["account"].update(team=team[0], team_name=team[1], free=team[2])
        try:
            os.remove(install.signed_path())
        except OSError:
            pass

    @staticmethod
    def _run(build):
        return {"build": "", "name": "", "running": False, "steps": steps_for(build), "status": "",
                "progress": None, "error": "", "guide": None, "done": None, "warning": ""}

    # ------------------------------------------------------------ the page

    def snapshot(self):
        entries = install.installed()
        needed = {os.path.basename(e.ipa) for e in entries if e.ipa}
        downloads = [{"file": os.path.basename(p), "name": k.get("name") or catalog.NAMES[k["build"]],
                      "channel": k.get("channel"),
                      "version": k.get("version"), "size": k.get("size"),
                      "needed": os.path.basename(p) in needed} for p, k in catalog.all_kept()]
        from . import renew_history
        renewal = renew_history.snapshot()
        with self.lock:
            i = self.i
            choice = i["choice"] or {"build": catalog.LIVECONTAINER, "channel": catalog.STABLE, "version": None}
            builds = [{"key": b, "name": catalog.NAMES[b], "short": catalog.SHORT[b],
                       "channels": catalog.channels(b, i["madeira_stable"] is True)} for b in catalog.ALL]
            versions = None
            if i["versions"] is not None:
                key, listed = i["versions"]
                versions = {"key": key, "list": [r.json() for r in listed]} if isinstance(listed, list) else \
                    {"key": key, "error": listed}
            return {
                "version": VERSION, "boot": boot_id(), "device": dict(i["device"]), "account": dict(i["account"]),
                "choice": dict(choice, version=choice["version"].json() if choice["version"] else None),
                "builds": builds, "custom": i["custom"], "run": i["run"], "task": i["task"],
                "question": i["question"], "pairing": i["pairing"], "versions": versions, "apps": i["apps"],
                "certs": i["certs"], "targets": i["targets"], "app_ids": i["app_ids"], "jit_apps": i["jit_apps"],
                "sources": i["sources"], "suggested": sources.suggested(i["sources"]), "catalog": i["catalog"],
                "refreshing": i["refreshing"], "updates": sources_updates(i["catalog"], entries),
                "installed": [e.json() for e in entries], "downloads": downloads,
                "downloads_size": catalog.kept_total_size(),
                "slots": i.get("slots"),
                "anisette": anisette.chosen() or "", "anisette_servers": anisette.SERVERS,
                "cards": {"mode": load_cards()["mode"]}, "renewal": renewal,
            }

    # ------------------------------------------------------------ popups

    def ask(self, kind, title, message="", options=(), steps=(), notes=(), button="", email="", explain=None):
        """Shows a popup and waits for its answer (None: closed or cancelled).
        `explain` is an optional explanation block ({head, lines} for a merged
        Type A card, or the full card payload for the `explain` kind)."""
        event = threading.Event()
        with self.lock:
            if self.stopped():
                return None
            self.i["next_id"] += 1
            qid = self.i["next_id"]
            self.answers[qid] = [event, None]
            self.i["question"] = {"id": qid, "kind": kind, "title": title, "message": message,
                                  "options": list(options), "steps": list(steps), "notes": list(notes),
                                  "button": button, "email": email, "explain": explain}
        event.wait()
        with self.lock:
            answer = self.answers.pop(qid, [None, None])[1]
            if self.i["question"] and self.i["question"]["id"] == qid:
                self.i["question"] = None
        return answer

    def answer(self, qid, value):
        with self.lock:
            slot = self.answers.get(qid)
            if slot is None:
                return False
            slot[1] = value
            slot[0].set()
            return True

    def _close_questions(self):
        """Every waiting popup answered with None (a cancel)."""
        with self.lock:
            for slot in self.answers.values():
                slot[1] = None
                slot[0].set()
            self.i["question"] = None

    def choose(self, title, message, options, explain=None):
        v = self.ask("choice", title, message, options, explain=explain)
        return v if isinstance(v, str) else None

    def confirm(self, title, message, button, explain=None):
        return self.ask("confirm", title, message, button=button, explain=explain) is True

    def guide(self, title, steps, notes, button, explain=None):
        return self.ask("guide", title, steps=steps, notes=notes, button=button, explain=explain) is True

    # ------------------------------------------------------------ cards

    def _cards_on(self):
        """Learning mode, read fail-safe: any trouble reads as off, so the
        popups fall back to their original form."""
        try:
            return load_cards()["mode"] == "on"
        except Exception:
            return False

    def cards_on(self):
        """The Settings way back: explanations on again, seen cards stay seen."""
        cards = load_cards()
        cards["mode"] = "on"
        save_cards(cards)

    def cards_reset(self):
        """The Settings way back: explanations on, every card teaches again."""
        cards = load_cards()
        cards["mode"] = "on"
        cards["seen"] = []
        save_cards(cards)

    def explain(self, card_id, name="", extra_what=()):
        """A Type B card before its step: shown once, blocks until answered.
        Returns at once when learning mode is off, the card was seen, this is
        a terminal update run (its own cards live there), or no page is
        attached. Answering «تخطي الشرح كاملاً» ("skip") turns learning mode
        off and the step proceeds; closing the card cancels the run, the same
        contract as every other popup. Fail-open throughout."""
        try:
            if getattr(self, "update_run", False) or not getattr(self, "page_attached", False):
                return
            cards = load_cards()
            if cards["mode"] != "on" or card_id in cards["seen"]:
                return
            template = PAGE_CARDS.get(card_id)
            if template is None:
                return
            shown = name or "التطبيق"
            card = {"chip": template["chip"], "title": template["title"].replace("{name}", shown),
                    "what": [line.replace("{name}", shown) for line in template["what"]] + list(extra_what),
                    "do": list(template["do"]), "time": template["time"],
                    "error": list(template["error"]) if template["error"] else None}
        except Exception:
            return
        try:
            answer = self.ask("explain", card["title"], explain=card)
        except Exception:
            return
        if answer is None:
            raise Cancelled("Install cancelled.")
        try:
            cards = load_cards()
            if answer == "skip":
                cards["mode"] = "off"
            elif card_id not in cards["seen"]:
                cards["seen"].append(card_id)
            save_cards(cards)
        except Exception:
            pass

    # ------------------------------------------------------------ tasks

    def busy(self):
        if self.busy_lock.acquire(blocking=False):
            self.busy_lock.release()
            return False
        return True

    def note_failure(self, tool, title, error):
        """A tool's failure that came without a task to show it in (SideStore's
        answer while siboot was busy): shown unless a task is running."""
        log("%s: %s" % (tool, error))
        with self.lock:
            if not (self.i["task"] and self.i["task"]["running"]):
                self.i["task"] = {"tool": tool, "title": title, "status": "", "progress": None, "running": False,
                                  "error": error, "result": ""}

    def stopped(self):
        """Whether the install or task of this thread was cancelled."""
        cancel = getattr(self.local, "cancel", None)
        return cancel is not None and cancel.is_set()

    def check_cancel(self):
        if self.stopped():
            raise Cancelled("Cancelled.")

    def show(self, text):
        """The run's or task's status line, whatever happened to it."""
        with self.lock:
            if self.i["run"]["running"]:
                self.i["run"].update(status=text, progress=None)
            elif self.i["task"] is not None:
                self.i["task"].update(status=text, progress=None)

    def status(self, text):
        """The status line; a cancelled run's or task's thread stops here."""
        self.check_cancel()
        self.show(text)

    def progress(self, text, pct):
        self.check_cancel()
        with self.lock:
            if self.i["run"]["running"]:
                self.i["run"].update(status=text, progress=min(int(pct), 100))
            elif self.i["task"] is not None:
                self.i["task"].update(status=text, progress=min(int(pct), 100))

    def _start(self):
        """Takes the busy lock for a new install or task: (its number, its
        Cancel), or None while another runs."""
        if not self.busy_lock.acquire(blocking=False):
            return None
        with self.lock:
            self.job += 1
            self.current = threading.Event()
            return self.job, self.current

    def spawn_task(self, tool, title, job):
        """Runs `job(app)` as the one tool task; its message or error ends it.
        False when siboot is busy."""
        started_job = self._start()
        if started_job is None:
            return False
        number, cancel = started_job
        with self.lock:
            self.i["task"] = {"tool": tool, "title": title, "status": "", "progress": None, "running": True,
                              "error": "", "result": ""}

        def run():
            started = time.time()
            self.local.cancel = cancel
            try:
                log("task: %s" % title)
                result, error = self._call(job)
                hold = held.last()
                if error and hold and hold.at > started:
                    error = "%s iOS stopped a-Shell for %d s meanwhile. %s" % (error, hold.secs, held.WHY)
                with self.lock:
                    if self.job != number or cancel.is_set():
                        log("task: ended after its cancel: %s" % title)
                        return
                    t = self.i["task"] or {}
                    t.update(running=False, progress=None)
                    if error is None:
                        log("task: done: %s" % (result or ""))
                        t["result"] = result or ""
                    else:
                        log("task: failed: %s" % error)
                        t["error"] = error
                    self.i["task"] = t
            finally:
                self.busy_lock.release()

        threading.Thread(target=run, daemon=True, name="task").start()
        return True

    def _call(self, job):
        """(result, None) or (None, error in words)."""
        try:
            return job(self), None
        except Exception as e:
            return None, words(e)

    def cancel_task(self):
        """Stops the tool task that runs (a pairing waiting for Settings, JIT
        serving an app, a download), as Cancel stops an install."""
        with self.lock:
            t = self.i["task"]
            if t and t["running"]:
                log("task: cancelled: %s" % t["title"])
                t.update(running=False, progress=None, error="Cancelled.")
                if self.current is not None:
                    self.current.set()
            if not self.i["run"]["running"]:
                self.i["pairing"] = None
        if not self.i["run"]["running"]:
            self._close_questions()

    def dismiss(self):
        with self.lock:
            if self.i["task"] and not self.i["task"]["running"]:
                self.i["task"] = None
            r = self.i["run"]
            if not r["running"] and (r["done"] or r["error"]):
                self.i["run"] = self._run(catalog.from_key(r["build"]) or catalog.LIVECONTAINER)

    # ------------------------------------------------------------ the device

    def check_network(self):
        """The header's tunnel dot: Wi-Fi and LocalDevVPN checked in the
        background, unless an install or a task is using them."""
        if self.busy():
            return

        def check():
            why = session_mod.route()
            with self.lock:
                self.i["device"]["vpn"] = why is None

        threading.Thread(target=check, daemon=True, name="route").start()

    def check_route(self):
        why = session_mod.route()
        with self.lock:
            self.i["device"]["vpn"] = why is None
        if why:
            raise session_mod.NoRoute(why)

    def device(self):
        """A live session (reused while it answers), or why there's none."""
        with self.session_lock:
            s = self.session
            if s is not None:
                try:
                    dm = _bounded(lambda: services.developer_mode(s), 10, session_mod.NO_ROUTE)
                    with self.lock:
                        self.i["device"]["devmode"] = dm
                    return s
                except Exception:
                    log("device: the kept tunnel doesn't answer; opening a new one")
                    s.close()
                    self.session = None
            self.check_route()
            record = flow.load_record()
            if record is None:
                raise NotPairedYet(NO_DEVICE)
            s = _bounded(lambda: session_mod.Session(record), 45, session_mod.NO_ROUTE)
            try:
                values = services.device_values(s)
            except Exception:
                values = {}
            try:
                dm = services.developer_mode(s)
            except Exception:
                dm = None

            def field(k, rsd):
                for v in (values.get(k), s.properties.get(rsd)):
                    if isinstance(v, str) and v:
                        return v
                return ""

            with self.lock:
                d = self.i["device"]
                d.update(devmode=dm, paired=True, udid=field("UniqueDeviceID", "UniqueDeviceID") or s.udid,
                         name=field("DeviceName", "DeviceName") or record.peer.name,
                         model=field("ProductType", "ProductType") or record.peer.model,
                         ios=field("ProductVersion", "OSVersion"))
            self.session = s
            return s

    def drop_session(self):
        with self.session_lock:
            if self.session is not None:
                self.session.close()
            self.session = None

    def device_for_tool(self):
        """The device for a tool: a pairing is needed already."""
        try:
            return self.device()
        except session_mod.NotPaired:
            raise Failure(NO_DEVICE)

    def pair_now(self):
        """A new pairing: announced to Settings, the code shown when it asks
        (on the page, and in the Picture in Picture that keeps a-Shell
        running behind Settings)."""
        go = self.ask("pairing", "Pair this iPhone", button="Start pairing",
                      explain={"lines": list(A_PAIR_LINES)} if self._cards_on() else None, steps=[
            "Tap Start pairing, then open Settings › Privacy & Security › Developer Mode.",
            "Tap Pair with siboot at the bottom.",
            "Enter your passcode, then siboot's code.",
            "Come back to a-Shell."], notes=[
            "No Developer Mode in Settings? It appears once pairing starts.",
            "A Picture in Picture keeps siboot running while you're in Settings, and shows the code."]) is True
        if not go:
            raise Cancelled("Pairing cancelled.")

        def on_event(kind, value):
            # Called from the announcer's threads: shown, never raised from.
            if kind == "waiting":
                with self.lock:
                    self.i["pairing"] = {"code": None}
                self.show("Waiting for Settings")
            elif kind == "code":
                code, attempt = value
                with self.lock:
                    self.i["pairing"] = {"code": code}
                self.show("Enter the new code in Settings" if attempt > 1 else "Enter the code in Settings")
            elif kind == "wrong":
                with self.lock:
                    self.i["pairing"] = {"code": None}
                self.show("Wrong code. Tap Pair with siboot again for a new one (%d tries left)." % value)
            elif kind == "paired":
                self.show("Paired with %s" % value)

        try:
            record = flow.run(on_event, getattr(self.local, "cancel", None))
        except flow.Failed as e:
            raise Cancelled(str(e)) if str(e) == flow.CANCELLED else Failure(str(e))
        finally:
            with self.lock:
                self.i["pairing"] = None
        self.drop_session()
        with self.lock:
            self.i["device"].update(paired=True, udid=record.peer.udid, name=record.peer.name,
                                    model=record.peer.model)
            self.i["targets"] = None
        return record

    # ------------------------------------------------------------ Apple

    def apple(self):
        """The signed-in Apple ID: kept while its token lasts, the saved one
        renewed without a password, else a sign-in popup."""
        with self.apple_lock:
            if self.apple_pair and self.apple_pair[1].token_fresh():
                return self.apple_pair
            saved = gsa.Account.load()
            if saved is not None:
                self.status("جارٍ فحص جلسة Apple المحفوظة")
                try:
                    self.apple_pair = gsa.resume(
                        check_cancel=self.check_cancel,
                        on_wait=lambda seconds: self.status("استعادة جلسة Apple المحفوظة — باقي %d ثانية" % seconds),
                    )
                    return self.apple_pair
                except (gsa.Stop, gsa.Cancelled):
                    raise
                except (gsa.ResumeTimeout, gsa.SignInNetworkError, gsa.SignInTimeout,
                        gsa.ServiceRefused, anisette.Unavailable) as error:
                    log("apple: saved sign-in interrupted (%s)" % type(error).__name__)
                    raise Failure("تعذّر فحص جلسة Apple مؤقتاً. احتفظنا بالحساب، جرّب لاحقاً. %s" % error) from error
                except (gsa.LoginError, RuntimeError) as error:
                    log("apple: saved sign-in unavailable (%s)" % type(error).__name__)
                    return self._sign_in(saved, recovering=True)
            return self._sign_in(None)

    def _sign_in(self, saved, expected_team=None, recovering=False):
        """Prompt and validate before replacing the saved account."""
        if recovering and (getattr(self, "update_run", False) or not self.page_attached):
            raise portal_mod.SignInRequired()
        title = "جدّد تسجيل الدخول بحساب Apple" if recovering else "Sign in with your Apple ID"
        message = ("تعذرت استعادة جلسة التوقيع. ادخل بنفس حساب Apple حتى نكمّل العملية."
                   if recovering else A_SIGNIN_TEXT if self._cards_on()
                   else "Your password goes only to Apple and is never saved.")
        answer = self.ask("signin", title, message, email=saved.email if saved else "")
        if not isinstance(answer, dict):
            raise Cancelled("Sign-in cancelled.")
        email = str(answer.get("email") or "").strip().lower()
        password = str(answer.get("password") or "")
        if not email or not password:
            raise Cancelled("Sign-in cancelled.")
        if recovering and email != saved.email.strip().lower():
            raise Failure("استخدم نفس حساب Apple حتى يبقى التطبيق مربوط بنفس فريق التوقيع.")

        def ask_code(prompt):
            value = self.ask("code", "Verification code", prompt.message,
                             ["%s\t%s" % (value, label) for value, label in prompt.options])
            return value if isinstance(value, str) else None

        def verify_session(gs, account):
            if recovering and account.adsid != saved.adsid:
                raise Failure("حساب Apple المستلم يختلف عن الحساب المحفوظ.")
            teams = portal_mod.Portal(gs, account, persist=False).teams()
            previous = saved_team() if recovering else None
            team_id = expected_team.id if expected_team else previous[0] if previous else None
            if not teams:
                raise Failure("Apple ما رجّعت أي فريق توقيع لهذا الحساب.")
            if team_id and not any(team.id == team_id for team in teams):
                raise Failure("فريق التوقيع السابق ما ظهر بنفس الحساب. ما كملنا التثبيت.")
            if recovering:
                account.link_id = saved.link_id

        try:
            gs, account = gsa.login(email, password, ask_code, self.status, sources.client(),
                                    save_route=not recovering, check_cancel=self.check_cancel,
                                    verify=verify_session)
        except gsa.Cancelled:
            raise Cancelled("Sign-in cancelled.")
        except (gsa.SignInNetworkError, gsa.SignInTimeout) as error:
            raise Failure(str(error), {"title": "تعذّر الوصول لخدمة تسجيل الدخول", "action": None, "steps": [
                "افحص الوصول من نفس الآيفون بالأمر rafiboot doctor.",
                "إذا ما جاوب نطاق Apple، جرّب اتصال واي فاي ثاني قبل إعادة إدخال الحساب."]}) from error
        self.check_cancel()
        try:
            account.save()
        except OSError as error:
            raise Failure("Signed in, but the sign-in couldn't be kept: %s" % error) from error
        if recovering:
            gsa._save_route(gs.anisette.server, gs.claim)
        with self.lock:
            self.i["account"]["email"] = account.email
        self.apple_pair = gs, account
        return self.apple_pair

    def reconnect(self):
        """Refresh credentials without pairing, installing or replacing any apps."""
        with self.apple_lock:
            saved = gsa.Account.load()
            self._sign_in(saved, recovering=saved is not None)
        return "تأكدنا من جلسة Apple وفريق التوقيع. اكتب quit بالترمنال وبعدين شغّل rafiboot3 renew."

    def _recover_sign_in(self, apple, expected_team=None):
        with self.apple_lock:
            return self._sign_in(apple[1], expected_team, recovering=True)

    def portal(self, apple):
        return portal_mod.Portal(apple[0], apple[1])

    def team(self, apple):
        """The team that signs: saved, or asked once when Apple lists several."""
        saved = saved_team()
        if saved and saved[2] is not None:
            return portal_mod.Team(saved[0], saved[1], "", saved[2])
        self.status("Reading your developer teams")
        teams = self.portal(apple).teams()
        if not teams:
            raise Failure("This Apple ID has no developer team.")
        team = teams[0]
        if len(teams) > 1:
            labels = ["%s · %s (%s)" % ("Free" if t.free else "Paid", t.name, t.id) for t in teams]
            pick = self.choose("Which team signs?", "Free teams' apps last 7 days, paid teams' a year.", labels,
                               explain={"lines": list(A_TEAM_LINES)} if self._cards_on() else None)
            if pick not in labels:
                raise Cancelled("Cancelled.")
            team = teams[labels.index(pick)]
        try:
            state.write_private(state.path("team"), "%s\n%s\n%s" % (team.id, team.name, "free" if team.free else "paid"))
        except OSError:
            pass
        with self.lock:
            self.i["account"].update(team=team.id, team_name=team.name, free=team.free)
        return team

    def sign_in_handoff(self, apple, team, cert):
        """What SideStore and Madeira take over with a sign-in."""
        gs, account = apple
        with gs.anisette_lock:
            a = gs.anisette
            identifier, adi_pb, server = a.keychain_id, a.adi_pb, a.server
        if not adi_pb:
            return None
        servers = [server] + [s for s in anisette.SERVERS if s != server and "win." not in s]
        try:
            data = p12.pkcs12(cert.der, cert.key, cert.machine_id, "siboot")
        except Exception as e:
            log("handoff: no .p12 for the sign-in: %s" % e)
            return None
        return handoff.SignIn(account.email, account.adsid, team.id, account.xcode_token,
                              account.xcode_expiry_ms // 1000, data, cert.machine_id, identifier, adi_pb, servers)

    def context(self, apple, team):
        with self.lock:
            udid, name = self.i["device"]["udid"], self.i["device"]["name"] or "iPhone"
        return install.Context(self.portal(apple), team, udid, name, self.choose, self.status, self.progress)

    # ------------------------------------------------------------ Install

    def choose_build(self, build, channel):
        with self.lock:
            offered = catalog.channels(build, self.i["madeira_stable"] is True)
            channel = channel if channel in offered else offered[0]
            self.i["choice"] = {"build": build, "channel": channel, "version": None}
            self.i["versions"] = None
            if not self.i["run"]["running"]:
                self.i["run"] = self._run(build)
        if build == catalog.MADEIRA:
            def ask_github():
                released = catalog.madeira_stable_released()
                with self.lock:
                    self.i["madeira_stable"] = released
            threading.Thread(target=ask_github, daemon=True).start()

    def choose_version(self, index):
        with self.lock:
            picked = None
            if index is not None and self.i["versions"] and isinstance(self.i["versions"][1], list):
                listed = self.i["versions"][1]
                picked = listed[index] if 0 <= index < len(listed) else None
            if self.i["choice"]:
                self.i["choice"]["version"] = picked

    def _choice(self):
        with self.lock:
            return dict(self.i["choice"] or {"build": catalog.LIVECONTAINER, "channel": catalog.STABLE,
                                             "version": None})

    def load_versions(self):
        c = self._choice()
        with self.lock:
            ios = self.i["device"]["ios"] or "27.0"
            self.i["versions"] = None
        key = "%s|%s" % (c["build"], c["channel"])

        def load():
            try:
                listed = catalog.versions(c["build"], c["channel"], ios)
            except catalog.CatalogError as e:
                listed = str(e)
            with self.lock:
                self.i["versions"] = (key, listed)

        threading.Thread(target=load, daemon=True, name="versions").start()

    def set_custom(self, path, destination=None):
        """Keeps an IPA the page sent (downloads/Custom.ipa) as Custom."""
        peek = bundle.peek(path)
        names = bundle.names(path)
        sidestore_inside = any("/Frameworks/SideStoreApp.framework/" in n or "/Frameworks/SideStore.framework/" in n
                               for n in names)
        custom = {"path": path, "name": peek.name, "bundle_id": peek.id, "version": peek.version,
                  "extensions": peek.extensions, "size": os.path.getsize(path), "recognized": catalog.recognize(peek.id, sidestore_inside)}
        with self.lock:
            if destination is not None:
                os.replace(path, destination)
                custom["path"] = destination
            self.i["custom"] = custom
            self.i["choice"] = {"build": catalog.CUSTOM, "channel": catalog.STABLE, "version": None}
        return custom

    def _downloaded_custom(self, url, sha256=""):
        """`url` downloaded as downloads/Custom.ipa, checked to be an IPA (and
        against `sha256` when given), and kept as Custom."""
        d = catalog.downloads_dir()
        os.makedirs(d, exist_ok=True)
        dest = os.path.join(d, "Custom.ipa")
        part = os.path.join(d, "Custom.part")
        try:
            catalog.require_space(d, 1)
        except catalog.CatalogError as error:
            raise Failure(str(error))
        try:
            _, sha = catalog.fetch(url, part, lambda done, total: self.progress(
                "Downloading %d of %d MB" % (done // 1000000, total // 1000000), done * 100 // max(total, 1)))
        except catalog.CatalogError as error:
            raise Failure(str(error))
        if sha256 and sha256.lower() != sha:
            os.remove(part)
            raise Failure("The download doesn't match its source's checksum.")
        if not catalog.is_zip(part):
            os.remove(part)
            raise Failure("That link isn't an IPA.")
        try:
            return self.set_custom(part, dest)
        finally:
            if os.path.isfile(part):
                os.remove(part)

    def custom_from_link(self, url):
        if not url.startswith(("https://", "http://")):
            raise Failure("Paste the IPA's full https:// link.")
        problem = catalog.custom_link_problem(url)
        if problem:
            raise Failure(problem)
        custom = self._downloaded_custom(url)
        return "%s is ready to install." % (custom["name"] or "The IPA")

    def keep_custom(self, prepared):
        """A custom IPA once installed, kept under a name of its own: the next
        one picked would take downloads/Custom.ipa's place, and a refresh that
        signs the app again needs this one. Listed with the other downloads."""
        with self.lock:
            src = self.i["custom"]["path"] if self.i["custom"] else ""
        dest = os.path.join(catalog.downloads_dir(), "Custom (%s).ipa" % prepared.original_id.replace("/", "-"))
        if not src or not os.path.isfile(src):
            return src
        if os.path.abspath(src) != os.path.abspath(dest):
            try:
                os.replace(src, dest)
            except OSError as e:
                log("install: %s stays at %s (%s)" % (prepared.name, src, e))
                return src
            with self.lock:
                if self.i["custom"] and self.i["custom"]["path"] == src:
                    self.i["custom"]["path"] = dest
        try:
            catalog.keep_info(dest, {"build": catalog.CUSTOM, "channel": catalog.STABLE, "version": prepared.version,
                                     "key": "", "size": os.path.getsize(dest), "sha256": "", "name": prepared.name})
        except OSError as error:
            log("install: could not save IPA metadata (%s)" % type(error).__name__)
        return dest

    def set_step(self, key, st):
        with self.lock:
            for s in self.i["run"]["steps"]:
                if s["key"] == key:
                    s["state"] = st

    def start_install(self):
        with self.lock:
            c = self._choice()
            custom = self.i["custom"]
            if c["build"] == catalog.CUSTOM and custom is None:
                raise Failure("Choose an IPA first.")
            started_job = self._start()
        if started_job is None:
            raise Failure(BUSY)
        number, cancel = started_job
        name = custom["name"] if c["build"] == catalog.CUSTOM else catalog.SHORT[c["build"]]
        with self.lock:
            self.i["run"] = dict(self._run(c["build"]), build=c["build"], name=name, running=True)
            self.i["task"] = None

        def run():
            self.local.cancel = cancel
            try:
                try:
                    done, error, guide = self.install_run(c, custom), None, None
                except Failure as e:
                    done, error, guide = None, str(e), e.guide
                except Exception as e:
                    done, error, guide = None, words(e), None
                explain_block = error_explain(error, guide) if error is not None else None
                if explain_block is not None and guide is not None:
                    guide = dict(guide, explain=explain_block)
                    explain_block = None
                with self.lock:
                    if self.job != number or cancel.is_set():
                        log("install: ended after its cancel")
                        return
                    r = self.i["run"]
                    r.update(running=False, progress=None)
                    if error is None:
                        log("install: done: %s" % done["title"])
                        r["done"] = done
                    else:
                        log("install: stopped: %s" % error)
                        if explain_block is not None:
                            r["explain"] = explain_block
                        # A cancel (a popup closed) isn't a failure: the step is left undone.
                        st = PENDING if error.endswith("cancelled.") else FAILED
                        for s in r["steps"]:
                            if s["state"] in (ACTIVE, WAITING):
                                s["state"] = st
                                break
                        r["error"], r["guide"] = error, guide
                    self.i["question"], self.i["pairing"] = None, None
            finally:
                self.busy_lock.release()

        threading.Thread(target=run, daemon=True, name="install").start()

    def cancel_install(self):
        with self.lock:
            r = self.i["run"]
            if r["running"]:
                r.update(running=False, progress=None, error="Install cancelled.")
                for s in r["steps"]:
                    if s["state"] in (ACTIVE, WAITING):
                        s["state"] = PENDING
                if self.current is not None:
                    self.current.set()
            self.i["pairing"] = None
        self._close_questions()
        log("install: cancelled")

    def get_build(self, build, c, ios):
        """The IPA of one of SideInstaller's builds: the newest (or the version
        picked under Advanced), downloaded unless it's kept already. When the
        newest can't be asked for (GitHub blocked, or no internet), the copy
        kept from an earlier install is installed. (path, Release or None)"""
        ios = ios or "27.0"
        self.status("Finding the newest %s" % catalog.NAMES[build])
        release = c["version"]
        if release is None:
            try:
                release = catalog.latest(build, c["channel"], ios)
            except catalog.CatalogError as e:
                kept = catalog.kept_path(build, c["channel"])
                k = catalog.kept(kept)
                if k:
                    log("install: %s; installing the kept %s %s" % (e, catalog.NAMES[build], k.get("version")))
                    return kept, None
                raise Failure("%s Where GitHub is blocked: turn LocalDevVPN off, connect the VPN that reaches "
                              "GitHub, and tap Install. siboot gets %s first, then asks for LocalDevVPN."
                              % (e, catalog.SHORT[build]))
        dest = catalog.kept_path(build, c["channel"], c["version"].version if c["version"] else None)
        name = catalog.SHORT[build]
        path = catalog.download(build, c["channel"], release, dest, lambda done, total: self.progress(
            "Downloading %s · %d of %d MB" % (name, done // 1000000, total // 1000000), done * 100 // max(total, 1)))
        return path, release

    def _prepare_install(self, apple, team, ipa, build, custom, record):
        ctx = self.context(apple, team)
        sh = install.shared(ctx)
        known = (custom or {}).get("recognized") if build == catalog.CUSTOM else build
        if build == catalog.CUSTOM:
            cost = install.app_id_cost(sh, custom["bundle_id"], team)
            if cost:
                new, left, nxt = cost
                self.set_step("sign", WAITING)
                when = " Another frees up on %s." % day(nxt) if nxt else ""
                if not self.confirm("Use an App ID?", "%s uses %d of your %d App IDs left this week.%s" % (
                        custom["name"], new, left, when), "Install",
                        explain={"lines": list(A_APPID_LINES)} if self._cards_on() else None):
                    raise Cancelled("Install cancelled.")
                self.set_step("sign", ACTIVE)
        return install.sign(ctx, sh, ipa, known, record), sh.cert

    def _signed_slots(self, apps, team_id):
        signed = set()
        for app in apps:
            bid = _text(app, "CFBundleIdentifier")
            entitlements = app.get("Entitlements")
            if (bid and app.get("ProfileValidated") is True and isinstance(entitlements, dict)
                    and entitlements.get("get-task-allow") is True
                    and entitlements.get("application-identifier") == "%s.%s" % (team_id, bid)):
                signed.add(bid)
        return signed

    def _remember_slots(self, used, warning=""):
        with self.lock:
            self.i["slots"] = {"used": int(used), "max": 3}
            if warning and self.i["run"].get("running"):
                self.i["run"]["warning"] = warning

    def check_install_slot(self, session, team, ipa):
        if not team.free:
            return
        try:
            apps = services.installed_apps(session)
        except (OSError, services.ServiceError) as error:
            log("install: skip slot preflight (%s)" % type(error).__name__)
            warning = ("تعذّر قراءة التطبيقات المثبتة، لذلك تخطينا فحص حد التطبيقات الثلاثة. "
                       "إذا فشل التثبيت بسبب الحد، احذف تطبيقاً من Tools › Sideloaded apps ثم أعد المحاولة.")
            with self.lock:
                if self.i["run"].get("running"):
                    self.i["run"]["warning"] = warning
            return
        ids = {_text(app, "CFBundleIdentifier") for app in apps}
        signed = self._signed_slots(apps, team.id)
        self._remember_slots(len(signed))
        if len(signed) >= 3:
            target = install.new_identifier(bundle.peek(ipa).id, team.id)
            if target in ids:
                return  # An in-place update does not need another slot.
            raise Failure("الحساب المجاني عنده ٣ تطبيقات مثبتة. من Tools › Sideloaded apps "
                          "احذف التطبيق اللي تريد تستبدله، وبعدها جرّب التثبيت من جديد.")

    def install_run(self, c, custom):
        build = c["build"]

        # Before anything: the one card that carries the whole journey's
        # warnings (2.5.1). On a resumed run it says so (IMP-4a).
        extra = ()
        try:
            if flow.load_record() is not None and gsa.Account.load() is not None:
                extra = ("نكمل من جديد — الاقتران وتسجيل الدخول المحفوظة ما تنعاد.",)
        except Exception:
            extra = ()
        self.explain("before", name=catalog.SHORT[build], extra_what=extra)

        # 1 · Connect the VPN. Where GitHub is blocked it's reached only
        # through another VPN, and iOS runs one VPN at a time: while
        # LocalDevVPN isn't on, the IPA is got first (step 5, early), then
        # LocalDevVPN is asked for.
        self.set_step("network", ACTIVE)
        self.status("Checking Wi-Fi and LocalDevVPN")
        asked, early = False, None
        while True:
            why = session_mod.route()
            with self.lock:
                self.i["device"]["vpn"] = why is None
            if why is None:
                break
            if why == session_mod.NO_VPN and not asked:
                asked = True
                if build != catalog.CUSTOM:
                    self.set_step("download", ACTIVE)
                    with self.lock:
                        ios = self.i["device"]["ios"]
                    try:
                        early = self.get_build(build, c, ios)
                        self.set_step("download", DONE)
                    except Cancelled:
                        raise
                    except Exception as e:
                        # Tried again at step 5, once LocalDevVPN is on.
                        log("install: no download before LocalDevVPN: %s" % words(e))
                        self.set_step("download", PENDING)
                self.set_step("network", WAITING)
                vpn_block = None
                if self._cards_on():
                    vpn_lines = list(A_VPN_LINES)
                    if early is not None:
                        vpn_lines.append(A_VPN_EARLY_LINE)
                    vpn_block = {"lines": vpn_lines}
                if not self.guide("Connect LocalDevVPN", ["Open LocalDevVPN and tap Connect.",
                                                          "Come back and tap Continue."], [], "Continue",
                                  explain=vpn_block):
                    raise Cancelled("Install cancelled.")
                self.set_step("network", ACTIVE)
                continue
            route_guide = {"title": "Connect LocalDevVPN", "action": None, "steps": [
                "Join Wi-Fi.", "Open LocalDevVPN and tap Connect.", "Tap Install again."]}
            if self._cards_on():
                route_guide["explain"] = {"lines": list(A_VPN_LINES)}
            raise Failure(why, route_guide)
        self.set_step("network", DONE)

        # 2 · Get pairing file, 3 · Open the device link.
        paired_now = False
        had_record = flow.load_record() is not None
        repaired = False
        while True:
            if flow.load_record() is None:
                self.set_step("pair", WAITING)
                self.pair_now()
                paired_now = True
            self.set_step("pair", DONE)
            self.explain("connect", name=catalog.SHORT[build])
            self.set_step("connect", ACTIVE)
            self.status("Opening the device link")
            # An iPhone paired just now starts its pairing service then: looked for again a few times.
            last = None
            for attempt in range(3 if paired_now else 1):
                if attempt:
                    time.sleep(3)
                    self.check_cancel()
                try:
                    s = self.device()
                    last = None
                    break
                except (session_mod.OpenError, NotPairedYet) as e:
                    last = e
            if last is None:
                session = s
                break
            if isinstance(last, session_mod.NotPaired) and not paired_now:
                log("install: the iPhone no longer takes the saved pairing; pairing again")
                try:
                    os.remove(flow.record_path())
                except OSError:
                    pass
                self.set_step("connect", PENDING)
                continue
            if isinstance(last, session_mod.NoRoute):
                # RafiBoot 2.1: with a saved pairing the iPhone's pairing
                # service may never have started (it starts when the iPhone
                # pairs), so no route answers however long the ports are
                # knocked on. Pair fresh, in this same run, once — the
                # repair the NotPaired branch above already makes.
                if had_record and not repaired:
                    repaired = True
                    log("install: no route to the iPhone with the saved pairing; pairing again")
                    try:
                        os.remove(flow.record_path())
                    except OSError:
                        pass
                    self.set_step("connect", PENDING)
                    continue
                raise Failure(str(last))
            raise Failure("Couldn't reach this iPhone (%s). Check LocalDevVPN and try again." % last)
        with self.lock:
            devmode, ios = self.i["device"]["devmode"], self.i["device"]["ios"]
        if devmode is False:
            devmode_guide = {"title": "Turn on Developer Mode", "action": [
                "Show Developer Mode in Settings", "devmode_show"], "steps": [
                "Turn on Settings › Privacy & Security › Developer Mode.",
                "The iPhone restarts. Unlock it and tap Turn On.",
                "Type siboot in a-Shell and install again."]}
            if self._cards_on():
                devmode_guide["explain"] = {"lines": list(A_DEVMODE_LINES)}
            raise Failure(DEVMODE_OFF, devmode_guide)
        need = catalog.minimum_ios(build)
        have = catalog.version_numbers(ios)
        if need and have and have[0] < need:
            raise Failure("%s needs iOS %d or later." % (catalog.NAMES[build], need))
        self.set_step("connect", DONE)

        # 4 · Sign in to Apple ID.
        self.set_step("signin", ACTIVE)
        recovered = False
        try:
            apple = self.apple()
            try:
                team = self.team(apple)
            except portal_mod.SignInRequired:
                self.set_step("signin", WAITING)
                apple = self._recover_sign_in(apple)
                recovered = True
                self.set_step("signin", ACTIVE)
                team = self.team(apple)
        except portal_mod.PortalError as error:
            raise sign_failure(error) from error
        self.set_step("signin", DONE)

        # 5 · Download (done already when it came before LocalDevVPN). The
        # card shows only when a fetch is really about to happen — not for
        # the early download, and not for a copy kept from an earlier run.
        if build != catalog.CUSTOM and early is None:
            fetch = True
            try:
                kept = catalog.kept_path(build, c["channel"],
                                         c["version"].version if c["version"] else None)
                fetch = catalog.kept(kept) is None
            except Exception:
                fetch = True
            if fetch:
                self.explain("download", name=catalog.SHORT[build])
        self.set_step("download", ACTIVE)
        if build == catalog.CUSTOM:
            ipa, release = custom["path"], None
        elif early is not None:
            ipa, release = early
        else:
            ipa, release = self.get_build(build, c, ios)
        self.set_step("download", DONE)

        # Check the device before asking Apple for another App ID.
        try:
            self.check_install_slot(session, team, ipa)
        except bundle.BundleError as error:
            raise sign_failure(error)

        # 6 · Sign the app.
        self.explain("sign", name=catalog.SHORT[build])
        self.set_step("sign", ACTIVE)
        record = flow.load_record()
        try:
            try:
                prepared, certificate = self._prepare_install(apple, team, ipa, build, custom, record)
            except portal_mod.SignInRequired:
                if recovered:
                    raise
                self.set_step("sign", WAITING)
                apple = self._recover_sign_in(apple, team)
                self.set_step("sign", ACTIVE)
                prepared, certificate = self._prepare_install(apple, team, ipa, build, custom, record)
        except (install.InstallError, portal_mod.PortalError, bundle.BundleError, p12.P12Error) as error:
            raise sign_failure(error) from error
        self.set_step("sign", DONE)

        # 7 · Install.
        self.explain("install", name=catalog.SHORT[build])
        self.set_step("install", ACTIVE)
        self.check_cancel()
        try:
            install.install(session, prepared, lambda stage, pct: self.progress(
                "%s %d%%" % ("Uploading" if stage == "Uploading" else "Installing", pct), pct))
        except install.InstallError as e:
            raise Failure(str(e))
        self.set_step("install", DONE)

        if build == catalog.CUSTOM:
            try:
                ipa = self.keep_custom(prepared) or ipa
            except OSError as error:
                log("install: could not save IPA metadata (%s)" % type(error).__name__)
        first = all(e.team != team.id for e in install.installed())
        install.remember(install.Installed(
            bundle_id=prepared.bundle_id, original_id=prepared.original_id, name=prepared.name,
            version=prepared.version, build=prepared.build or "", channel=c["channel"], ipa=ipa, team=team.id,
            cert_serial=prepared.cert_serial, expires=prepared.expires, installed_at=install.now()))
        with self.lock:
            self.i["apps"] = self.i["targets"] = self.i["jit_apps"] = None

        # 8 · Finish setup.
        self.explain("finish", name=catalog.SHORT[build])
        self.set_step("finish", ACTIVE)
        self.status("Handing over the pairing")
        notes = []
        if prepared.build and record is not None:
            sign_in = self.sign_in_handoff(apple, team, certificate) if prepared.build in (
                catalog.SIDESTORE, catalog.LIVECONTAINER, catalog.MADEIRA) else None
            signed = handoff.Signed(prepared.info, prepared.source,
                                    prepared.sidestore_executable or prepared.executable)
            try:
                notes += handoff.hand_over(session, prepared.build, prepared.bundle_id, record, signed,
                                           sign_in).notes
            except Exception as e:
                log("install: pairing handover failed after installation (%s)" % type(e).__name__)
                notes.append("%s is installed. To retry the pairing handover, open Tools › Pairing." % prepared.name)
        # RafiBoot 2.0's one addition to this step: RafiSign's single-sign-in
        # seed (rafiboot.handover, format v1), written with the install it
        # belongs to. A miss doesn't fail the install: RafiSign then asks
        # for the one sign-in at its first launch instead.
        if prepared.build == catalog.LIVECONTAINER and record is not None:
            try:
                from rafiboot import handover as rafi_handover
                gs, account = apple
                with gs.anisette_lock:
                    seed_server = gs.anisette.server
                rafi_handover.place_seed(session, prepared.bundle_id, account, team, certificate,
                                         self.i["device"]["udid"], seed_server)
            except Exception as e:
                log("install: RafiSign's sign-in seed wasn't written (%s)" % e)
                notes.append("RafiSign is installed. Sign in once when you first open it.")
        self.set_step("finish", DONE)
        if release is not None:
            log("install: %s %s installed as %s" % (catalog.NAMES[build], release.version, prepared.bundle_id))
        lc_certificate = None
        if prepared.build == catalog.LIVECONTAINER or prepared.original_id == "com.kdt.livecontainer":
            try:
                lc_certificate = livecontainer_certificate_url(
                    p12.pkcs12(certificate.der, certificate.key, certificate.machine_id, "siboot"), certificate.machine_id)
            except Exception as e:
                log("install: no certificate link for LiveContainer: %s" % e)
        done = {"title": "%s is installed" % prepared.name, "notes": notes, "trust": first,
                "open": catalog.URL_SCHEMES.get(prepared.build) if prepared.build else None,
                "lc_certificate": lc_certificate,
                # IMP-3: the done popup's final summary (design §4.4) reads
                # these; the trust block heads the popup when trust is due.
                "version": prepared.version, "expires": prepared.expires,
                "explain": {"lines": list(A_TRUST_LINES)} if first and self._cards_on() else None}
        if build == catalog.CUSTOM:
            done["increased_memory"] = getattr(prepared, "increased_memory", None)
        return done

    # ------------------------------------------------------------ Tools

    def load_apps(self):
        """Tools › Sideloaded apps: apps installed with a profile, each with the
        profile that expires last. My apps shows the ones siboot installed
        (`by_siboot`), which can all be refreshed: a new profile needs no IPA,
        and signing again uses the one siboot kept."""
        s = self.device_for_tool()
        self.status("Reading the iPhone's apps and profiles")
        apps = services.installed_apps(s)
        try:
            profiles = [bundle.profile_plist(p) for p in services.profiles(s)]
        except Exception as e:
            log("apps: no profiles (%s)" % e)
            profiles = []
        kept = install.installed()
        listed = []
        for a in apps:
            if a.get("ProfileValidated") is not True or _text(a, "SignerIdentity") == \
                    "Apple iPhone OS Application Signing":
                continue
            bid = _text(a, "CFBundleIdentifier")
            app_id = _text(a.get("Entitlements"), "application-identifier")
            expires = 0
            for p in profiles:
                pid = _text(p.get("Entitlements"), "application-identifier")
                if pid and (pid == app_id or pid.endswith("." + bid) or (pid.endswith("*") and
                                                                         app_id.startswith(pid[:-1]))):
                    expires = max(expires, install._unix(p.get("ExpirationDate")))
            record = next((e for e in kept if e.bundle_id == bid), None)
            listed.append({"bundle_id": bid, "name": display_name(a), "version": _text(a, "CFBundleShortVersionString"),
                           "app_id": app_id, "expires": expires, "refreshable": record is not None,
                           "by_siboot": record is not None, "build": record.build if record else "",
                           "original_id": record.original_id if record else ""})
        listed.sort(key=lambda a: (a["expires"], a["name"]))
        team = saved_team()
        if team:
            self._remember_slots(len(self._signed_slots(apps, team[0])))
        with self.lock:
            self.i["apps"] = listed
        return ""

    def refresh(self, only=None, report=None, shared_for_run=None, profile_refresh=None):
        """Refreshes apps siboot installed: a new profile when it's signed with
        the certificate siboot signs with, else signed and installed again
        from the IPA it was installed from. `report(name, bundle_id, ok,
        detail)`, when given, hears each app's end as it happens — True
        with the new expiry, False with the error's words, None with
        "gone" for an app no longer on the iPhone (`rafiboot renew`
        prints a line per app from it; the page passes none and sees
        exactly what it saw before)."""
        entries = [e for e in install.installed() if only is None or e.bundle_id == only]
        if not entries:
            raise Failure("siboot didn't install this app, so it has no IPA to sign it again from.")
        session = self.device_for_tool()
        try:
            on_device = {_text(a, "CFBundleIdentifier"): a for a in services.installed_apps(session)}
        except Exception as error:
            raise Failure("تعذر قراءة قائمة التطبيقات. سجلات التثبيت محفوظة، جرّب بعد ما يتصل LocalDevVPN.") from error
        gone = [entry for entry in entries if entry.bundle_id not in on_device]
        if gone:
            gone_ids = {entry.bundle_id for entry in gone}
            install.save([entry for entry in install.installed() if entry.bundle_id not in gone_ids])
            for entry in gone:
                if report is not None:
                    report(entry.name, entry.bundle_id, None, "gone")
        entries = [entry for entry in entries if entry.bundle_id in on_device]
        if not entries:
            self.load_apps()
            return "Refreshed nothing."
        apple = self.apple()
        team = self.team(apple)
        ctx = self.context(apple, team)
        sh = (shared_for_run or install.shared)(ctx)
        done, failed = [], []
        record = flow.load_record()
        for entry in entries:
            self.status("Refreshing %s" % entry.name)
            try:
                if entry.team and entry.team != team.id:
                    raise Failure("التطبيق مرتبط بفريق توقيع ثاني.")
                try:
                    if profile_refresh:
                        expires = profile_refresh(ctx, session, sh, entry, on_device[entry.bundle_id])
                    else:
                        expires = install.refresh_profile(ctx, session, sh, entry)
                except install.RefreshNeedsSigning as why:
                    log("refresh: %s needs signing again: %s" % (entry.name, why))
                    if not os.path.isfile(entry.ipa):
                        raise Failure("%s: its IPA is gone; install it again from the Install tab" % entry.name)
                    prepared = install.sign(ctx, sh, entry.ipa, catalog.from_key(entry.build), record)
                    if prepared.bundle_id != entry.bundle_id:
                        os.remove(prepared.ipa)
                        raise Failure("معرّف التوقيع تغيّر، توقف التجديد حتى ما ينثبت تطبيق ثاني.")
                    install.install(session, prepared, lambda stage, pct: self.progress("%s %d%%" % (stage, pct), pct))
                    entry.cert_serial = prepared.cert_serial
                    expires = prepared.expires
                entry.expires = expires
                done.append(entry.name)
                if not profile_refresh:  # CLI commits after on-device profile readback.
                    install.remember(entry)
                if report is not None:
                    report(entry.name, entry.bundle_id, True, expires)
            except Cancelled:
                raise
            except Exception as e:
                failed.append("%s: %s" % (entry.name, e))
                if report is not None:
                    report(entry.name, entry.bundle_id, False, str(e))
        # The command has no page and scans the device itself.
        if report is None:
            try:
                self.load_apps()
            except Exception:
                with self.lock:
                    self.i["apps"] = None
        if not failed:
            return "Refreshed %s." % (", ".join(done) if done else "nothing")
        raise Failure("Refreshed %d of %d. %s" % (len(done), len(done) + len(failed), " ".join(failed)))

    def delete_app(self, bundle_id):
        protected = ("me.dev-rafi.rafisign", "com.kdt.livecontainer")
        if any(bundle_id == root or bundle_id.startswith(root + ".") for root in protected):
            raise Failure("حذف RafiSign يشيل بيانات التطبيقات اللي بداخله. إذا تقصد حذفه، استخدم إعدادات iOS.")
        s = self.device_for_tool()
        target = next((a for a in services.installed_apps(s)
                       if bundle_id and _text(a, "CFBundleIdentifier") == bundle_id), None)
        if target is not None:
            if (target.get("ProfileValidated") is not True or
                    _text(target, "SignerIdentity") == "Apple iPhone OS Application Signing"):
                raise Failure("الحذف من هالقائمة مخصص للتطبيقات المثبتة بالتوقيع الجانبي.")
            self.status("Deleting the app")
            services.uninstall(s, bundle_id)
        install.save([e for e in install.installed() if e.bundle_id != bundle_id])
        with self.lock:
            self.i["apps"] = self.i["targets"] = self.i["jit_apps"] = None
        try:
            self.load_apps()
        except Exception as error:
            log("apps: refresh after deletion failed (%s)" % type(error).__name__)
        return "انحذف التطبيق وتحدّث سجله." if target is not None else "التطبيق ممسوح أصلاً. نظّفنا سجله."

    def load_certs(self):
        """Tools › Certificates."""
        apple = self.apple()
        team = self.team(apple)
        self.status("Reading the certificates")
        listed = [c.json() for c in self.portal(apple).certificate_list(team.id)]
        with self.lock:
            self.i["certs"] = listed
        return ""

    def use_certificate(self, data, password):
        """Tools › Certificates › Use SideStore's certificate: SideStore's
        answer (the .p12 it keeps) checked against the team's certificates,
        then signed with from now on once the user says yes, so on a free
        Apple ID siboot and SideStore stop revoking each other's."""
        _, key = p12.open_p12(data, password)
        apple = self.apple()
        team = self.team(apple)
        self.status("Checking the certificate")
        cert = self.portal(apple).certificate_with_key(team.id, key)
        if cert is None:
            raise Failure("That certificate isn't on this Apple ID. It may be revoked, or SideStore may use another "
                          "Apple ID.")
        if portal_mod.signs_with(key):
            return "siboot already uses “%s”." % cert.name
        if not self.confirm("Use SideStore's certificate?", "siboot will sign with “%s” (…%s). Nothing is revoked."
                            % (cert.name, cert.serial[-6:]), "Use it"):
            raise Failure("Nothing changed.")
        portal_mod.use_key(key)
        log("certs: signing with %s (%s) from now on" % (cert.name, cert.serial))
        try:
            self.load_certs()
        except Exception:
            pass
        return "siboot now signs with “%s”." % cert.name

    def revoke(self, serial):
        apple = self.apple()
        team = self.team(apple)
        self.status("Revoking")
        self.portal(apple).revoke(team.id, serial)
        self.load_certs()
        return "Revoked."

    def export_certificate(self, password):
        """The certificate siboot signs with, as a .p12 for another signer."""
        apple = self.apple()
        team = self.team(apple)
        cert = self.portal(apple).own_certificate(team.id)
        if cert is None:
            raise Failure("siboot has no certificate on this Apple ID yet: install an app first, which makes it.")
        data = p12.pkcs12(cert.der, cert.key, password, "siboot")
        return {"name": "siboot %s.p12" % team.id, "data": base64.b64encode(data).decode(),
                "type": "application/x-pkcs12"}

    def load_targets(self):
        """Tools › Pairing: the installed apps that read a pairing file."""
        s = self.device_for_tool()
        self.status("Scanning the apps")
        listed = [{"target": t.name, "bundle_id": bid, "name": shown}
                  for t, bid, shown in handoff.match_targets(services.installed_apps(s))]
        with self.lock:
            self.i["targets"] = listed
        return ""

    def write_pairing(self, only=None):
        s = self.device_for_tool()
        record = flow.load_record()
        if record is None:
            raise Failure(NO_DEVICE)
        written = []
        for target, bid, shown in handoff.match_targets(services.installed_apps(s)):
            if only is not None and bid != only:
                continue
            self.status("Writing the pairing into %s" % shown)
            try:
                handoff.write_into(s, target, bid, record)
            except Exception as e:
                raise Failure("%s: %s" % (shown, words(e)))
            written.append(shown)
        if not written:
            raise Failure("None of your apps uses a pairing file.")
        return "Written to %s. Reopen it to use it." % ", ".join(written)

    def export_pairing(self):
        record = flow.load_record()
        if record is None:
            raise Failure(NO_DEVICE)
        return {"name": "rp_pairing_file.plist", "type": "application/x-plist",
                "data": base64.b64encode(record.remote_only_xml()).decode()}

    def pair_again(self):
        self.check_route()
        record = self.pair_now()
        return "Paired with %s." % record.peer.name

    def load_app_ids(self):
        """Tools › Entitlements: the team's App IDs."""
        apple = self.apple()
        team = self.team(apple)
        self.status("Reading the App IDs")
        listed = [{"id": a.id, "identifier": a.identifier, "name": a.name, "expires": a.expires}
                  for a in self.portal(apple).app_ids(team.id)]
        with self.lock:
            self.i["app_ids"] = listed
        return ""

    def add_capabilities(self, app_id, capabilities):
        apple = self.apple()
        team = self.team(apple)
        p = self.portal(apple)
        app = next((a for a in p.app_ids(team.id) if a.id == app_id), None)
        if app is None:
            raise Failure("That App ID is gone.")
        ok, refused = [], []
        for cap in capabilities:
            self.status("Asking Apple for %s" % cap)
            try:
                p.add_capability(team.id, app, cap)
                ok.append(cap)
            except portal_mod.PortalError as e:
                refused.append(str(e))
        msg = "" if not ok else ("%s on for %s. The app gets it once it's signed and installed again (My apps › "
                                 "Refresh, or install it again)." % (", ".join(ok), app.identifier))
        if refused:
            msg = (msg + " " + " ".join(refused)).strip()
        if not ok:
            raise Failure(msg)
        return msg

    def load_jit_apps(self):
        """Tools › JIT: the apps that can be debugged (get-task-allow)."""
        s = self.device_for_tool()
        self.status("Reading the apps")
        listed = sorted(({"bundle_id": _text(a, "CFBundleIdentifier"), "name": display_name(a)}
                         for a in services.installed_apps(s)
                         if isinstance(a.get("Entitlements"), dict) and a["Entitlements"].get("get-task-allow") is True),
                        key=lambda a: a["name"])
        with self.lock:
            self.i["jit_apps"] = listed
        return ""

    def enable_jit(self, bundle_id, name):
        s = self.device_for_tool()
        if not jit.ddi_installed(s) and not os.path.isfile(os.path.join(state.path("ddi"), "BuildManifest.plist")):
            try:
                size = jit.ddi_download_size(sources.client())
            except Exception:
                size = 0
            mb = " (%d MB)" % (size // 1000000) if size > 0 else ""
            if not self.confirm("Download the Developer Disk Image?", "JIT needs it on this iPhone. siboot downloads "
                                "it once%s." % mb, "Download"):
                raise Cancelled("JIT cancelled.")
        if jit.ensure_ddi(s, sources.client(), self.status):
            # debugserver appears with the image: RSD is asked again.
            self.drop_session()
            s = self.device_for_tool()
        return jit.enable(s, bundle_id, name, self.status)

    def refresh_catalog(self):
        with self.lock:
            if self.i["refreshing"]:
                return
            self.i["refreshing"] = True

        def fetch():
            try:
                listed, kept = sources.refresh()
            except Exception as e:
                log("sources: the refresh failed: %s" % e)
                listed, kept = self.i["catalog"], sources.sources()
            with self.lock:
                self.i["catalog"], self.i["sources"], self.i["refreshing"] = listed, kept, False

        threading.Thread(target=fetch, daemon=True, name="sources").start()

    def add_source(self, url):
        url = url.strip().rstrip("/")
        if not url.startswith(("https://", "http://")):
            raise Failure("Paste the source's full https:// link.")
        listed = sources.sources()
        if any(s["url"] == url for s in listed):
            raise Failure("You already have that source.")
        listed.append({"url": url, "name": catalog.host_of(url), "error": ""})
        sources.save_sources(listed)
        with self.lock:
            self.i["sources"] = sources.sources()
        self.refresh_catalog()

    def remove_source(self, url):
        sources.save_sources([s for s in sources.sources() if s["url"] != url])
        with self.lock:
            self.i["sources"] = sources.sources()
        self.refresh_catalog()

    def kept_needed_for_renewal(self, name):
        """Whether a currently installed app still points at this kept IPA."""
        if "/" in name or not name.endswith(".ipa"):
            return False
        path = os.path.abspath(os.path.join(catalog.downloads_dir(), name))
        for entry in install.installed():
            if entry.ipa and (os.path.basename(entry.ipa) == name
                              or os.path.abspath(entry.ipa) == path):
                return True
        return False

    def source_download(self, key, index):
        """Downloads a source's version, then sets it up as Custom for the
        Install tab, as SideInstaller installs a source's app."""
        with self.lock:
            app = next((a for a in self.i["catalog"] if a["key"] == key), None)
            if app is None:
                raise Failure("That app is no longer listed.")
            if not 0 <= index < len(app["versions"]):
                raise Failure("That version is no longer listed.")
            v = dict(app["versions"][index])
        self._downloaded_custom(v["url"], v.get("sha256") or "")
        return "%s %s is ready to install." % (app["name"], v["version"])

    # ------------------------------------------------------------ Settings

    def sign_out(self):
        if not self.busy_lock.acquire(blocking=False):
            raise Failure("انتظر انتهاء العملية الحالية قبل تسجيل الخروج")
        try:
            self._unlink_account()
        finally:
            self.busy_lock.release()

    def _unlink_account(self):
        saved = gsa.Account.load()
        self.apple_pair = None
        for f in ("account.plist", "team", "anisette-server"):
            try:
                os.remove(state.path(f))
            except FileNotFoundError:
                pass
            except OSError as exc:
                raise Failure("تعذر إكمال تسجيل الخروج") from exc
        if saved and self.session is not None:
            try:
                from rafiboot.handover import cancel_pending
                cancel_pending(self.session, saved)
            except Exception as exc:
                log("sign-out: pending handover cleanup unavailable (%s)" % type(exc).__name__)
        with self.lock:
            self.i["account"] = {"email": "", "team": "", "team_name": "", "free": None}
            self.i["certs"] = self.i["app_ids"] = None

    def forget_team(self):
        try:
            os.remove(state.path("team"))
        except OSError:
            pass
        with self.lock:
            self.i["account"].update(team="", team_name="", free=None)

    def forget_pairing(self):
        self.drop_session()
        for f in (flow.record_path(), state.path("device-port")):
            try:
                os.remove(f)
            except OSError:
                pass
        with self.lock:
            self.i["device"] = {"paired": False, "name": "", "udid": "", "model": "", "ios": "", "devmode": None,
                                "vpn": None}
            self.i["targets"] = self.i["apps"] = self.i["jit_apps"] = None

    def developer_mode(self, turn_on):
        s = self.device_for_tool()
        if services.developer_mode(s) is True:
            return "Developer Mode is already on."
        try:
            services.developer_mode_request(s, services.TURN_ON_DEVELOPER_MODE if turn_on
                                            else services.SHOW_DEVELOPER_MODE)
        except services.ServiceError as e:
            if turn_on:
                raise Failure("iOS only allows this without a passcode (%s). Show it in Settings instead." % e)
            raise
        if turn_on:
            return "The iPhone is restarting. Unlock it and tap Turn On."
        return "Developer Mode is now in Settings › Privacy & Security."

    def update_siboot(self):
        """About › Check for updates: the published build in place of this
        one, then siboot starts again into it at the same address (the page
        reloads by itself)."""
        from . import update
        version = update.run(self.status)
        if version is None:
            return "siboot %s is the newest." % VERSION

        def restart():
            time.sleep(1.5)     # time for the page to see the task's end
            log("update: %s is in place; starting it" % version)
            if self.on_updated:
                self.on_updated()

        threading.Thread(target=restart, daemon=True).start()
        return "Updated to %s. siboot starts again; this page reloads by itself." % version

    def open_app(self, url):
        """Hands an app's URL to iOS (a-Shell's `openurl`): whether it opened."""
        opened = ashell.open_url(url, lambda: self.hidden_at)
        log("open: %s %s" % (url.split("?")[0], "opened" if opened else "not opened"))
        return opened
