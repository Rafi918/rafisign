"""RafiBoot 2.5: `rafiboot update`'s app half — RafiSign itself.

Before 2.5 the command updated only the installer and stopped; the
app still needed the full install line. Now, when a pairing record is
saved (RafiSign was installed through this engine), the one command
does the whole update:

1. the engine first, by its own mechanism (siboot.update), quietly —
   a new engine restarts the command into itself, and the new build
   runs the rest;
2. «فحص النسخة»: the installed RafiSign's version, read from the
   device (installation services, the same lookup Tools › Sideloaded
   apps uses), against the pin's version (siboot.catalog's
   RAFISIGN_VERSION). Equal or newer: «انت على أحدث نسخة», and
   nothing was downloaded and no portal was touched;
3. older: the existing install flow (siboot.app.App.install_run),
   RafiSign only, driven from the terminal by TerminalApp below and
   presented as the design's five Arabic stages. The flow's own
   steps stay the proven ones — saved pairing, saved sign-in,
   download only when the pin moved, sign, install-over (the data,
   the pairing and the sign-in all survive), handover.

The boundaries, honestly: the popups only the page can show stay the
page's. A fresh pairing (its code lives on the page and its Picture
in Picture) and a from-scratch sign-in are declined here — the run
stops with the failure lines and plain `rafiboot` (the page) is the
road, as it was before 2.5. The normal update — saved pairing, saved
sign-in — never meets them. On an update run the step-8 handover
miss is a note, not a failure (the seam in siboot/app.py): the app
is installed, and its container already holds both files.

Without a pairing record this module does not engage at all:
siboot.main's update() falls through to its engine-only meaning,
word for word.
"""

import sys

from siboot import catalog
from siboot import app as app_mod
from siboot.device import services, session as session_mod
from siboot.log import line as log
from siboot.pairing import flow

from rafiboot import payload

# The five stages, in the order the student sees them (design §5.1).
CHECK = "فحص النسخة"
DOWNLOAD = "تنزيل النسخة الجديدة"
SIGN = "توقيع النسخة الجديدة"
INSTALL = "تثبيت النسخة الجديدة"
VERIFY = "التأكد"
STAGES = (CHECK, DOWNLOAD, SIGN, INSTALL, VERIFY)

# Which of the flow's eight steps opens which stage. network/pair/
# connect open none (they are the tunnel opening, over in seconds);
# signin opens none either — the saved sign-in resuming is part of
# the signing stage's preparation, and the download step (5) still
# precedes the sign step (6), so the printed order is the design's.
_STEP_STAGE = {"download": DOWNLOAD, "sign": SIGN, "install": INSTALL, "finish": VERIFY}

VPN_LINE = "شغّل LocalDevVPN وارجع"
NEWEST_LINE = "انت على أحدث نسخة"
FAILED_LINE = "ما صار تحديث — نسختك القديمة باقية مثل ما هي"

# Explanation cards (2.5.1, rafiboot-cards-design.md §4.1): printed blocks
# in the terminal's own idiom. A blocking card waits for one line — Return
# is «فهمت، كمّل»; typing «تخطي» (or skip) turns every explanation off.
# The state file is siboot.app's `cards`; everything here is fail-open,
# and with learning mode off this module prints exactly what 2.5.0 did.
_AR_DIGITS = str.maketrans("0123456789", "٠١٢٣٤٥٦٧٨٩")

U0_LINES = [
    "شنو يسوي التحديث",
    "أول شي نحدّث المثبّت نفسه، وبعدين نحدّث رافي ساين.",
    "إذا نسختك أحدث وحدة، نكلك ونوقف — ما ينزّل شي.",
    "",
    "شنو تسوي انت:",
    "ولا شي — بس خلي الآيفون متصل بالنت، وادوس إدخال لمن نطلب منك.",
    "",
    "ملاحظة:",
    "زر «فحص التحديثات» داخل صفحة رافي بوت يحدّث المثبّت بس.",
    "تحديث رافي ساين نفسه يصير من هنا، بهذا الأمر.",
]
U_ENG_LINES = [
    "هسه نحدّث المثبّت…",
    "إذا نزّلت نسخة جديدة، يعيد تشغيل نفسه ويكمل من وين وقف.",
]
STAGE_CARDS = {
    CHECK: ("u-check", [
        "فحص النسخة — خطوة ١ من ٥",
        "شنو هاي الخطوة:",
        "نقرأ نسخة رافي ساين المثبتة على آيفونك، ونقارنها بأحدث نسخة.",
        "إذا ماكو فرق، نوقف هنا وما ينزّل شي.",
        "",
        "شنو تسوي انت:",
        "ولا شي — بس إذا طلبنا منك تشغّل الـ VPN، سوّيها وارجع.",
        "LocalDevVPN",
        "لازم يكون مشتغل حتى نوصل للآيفون.",
        "",
        "⏱ ثواني.",
    ]),
    DOWNLOAD: ("u-download", [
        "تنزيل النسخة الجديدة — خطوة ٢ من ٥",
        "شنو هاي الخطوة:",
        "ننزّل ملف رافي ساين الجديد. حجمه تقريباً ٢٤ ميغا.",
        "",
        "شنو تسوي انت:",
        "ولا شي — بس لا تقفل a-Shell ولا تطفي النت.",
        "",
        "⏱ يعتمد على سرعة النت: من دقيقة إلى خمس دقايق.",
        "",
        "إذا صار خطأ:",
        "إذا النت ضعيف، التنزيل يوقف ونكلك. قرّب من الراوتر وجرّب مرة ثانية.",
    ]),
    SIGN: ("u-sign", [
        "توقيع النسخة الجديدة — خطوة ٣ من ٥",
        "شنو هاي الخطوة:",
        "نوقّع النسخة الجديدة بحسابك المحفوظ، حتى يشتغل التطبيق على آيفونك.",
        "التوقيع يبقى صالح ٧ أيام، ورافي ساين يجدّده وحده من يشتغل.",
        "",
        "شنو تسوي انت:",
        "ولا شي. تسجيل دخولك محفوظ من أول مرة، ما نطلبه مرة ثانية.",
        "",
        "⏱ تقريباً دقيقة.",
        "",
        "إذا صار خطأ:",
        "إذا تسجيل الدخول انتهى، نوقف ونكلك.",
        "الحل: افتح صفحة رافي بوت وسجّل دخول مرة وحدة، وبعدين ارجع حدّث من هنا.",
    ]),
    INSTALL: ("u-install", [
        "تثبيت النسخة الجديدة — خطوة ٤ من ٥",
        "شنو هاي الخطوة:",
        "نثبّت النسخة الجديدة فوق القديمة.",
        "بياناتك واقترانك وتسجيل دخولك — كلها تبقى مثل ما هي.",
        "",
        "شنو تسوي انت:",
        "ولا شي — لا تقفل a-Shell.",
        "",
        "⏱ تقريباً دقيقة.",
    ]),
    VERIFY: ("u-verify", [
        "التأكد — خطوة ٥ من ٥",
        "شنو هاي الخطوة:",
        "نتأكد إن النسخة الجديدة تثبتت فعلاً، ونقرأ رقمها من الآيفون نفسه.",
        "",
        "شنو تسوي انت:",
        "ولا شي.",
        "",
        "⏱ ثواني.",
    ]),
}
# Per-stage failure hints (design §4.5): CHECK stops are the route (E1),
# DOWNLOAD stops are the network (E9), SIGN stops are the saved sign-in
# gone (E13). INSTALL/VERIFY stops carry no card.
STAGE_HINTS = {
    CHECK: ["شنو صار: الـ VPN مطفي، فما وصلنا للآيفون.",
            "شنو تسوي: شغّل LocalDevVPN وارجع جرّب."],
    DOWNLOAD: ["شنو صار: التنزيل ما كمل — النت انقطع أو الخادم ما رد.",
               "شنو تسوي: قرّب من الراوتر وجرّب مرة ثانية. التنزيل المحفوظ ما ينعاد من الصفر."],
    SIGN: ["شنو صار: تسجيل الدخول المحفوظ انتهى، والتحديث ما يكدر يوقّع.",
           "شنو تسوي: افتح صفحة رافي بوت وسجّل دخول مرة وحدة، وبعدين ارجع حدّث."],
}
RESTART_POINTER = "كمّلنا تحديث المثبّت — هسه نحدّث رافي ساين نفسه."


def _cards_on():
    try:
        return app_mod.load_cards()["mode"] == "on"
    except Exception:
        return False


def _card(say, card_id, lines):
    """A blocking terminal card: printed before its step, one line read.
    Seen cards never print again; «تخطي»/skip turns learning mode off and
    the step proceeds at once. Fail-open: any trouble, no card."""
    try:
        cards = app_mod.load_cards()
        if cards["mode"] != "on" or card_id in cards["seen"]:
            return
    except Exception:
        return
    for line in lines:
        say(line)
    typed = _read_line()
    try:
        cards = app_mod.load_cards()
        if typed is not None and typed.strip() in ("تخطي", "skip"):
            cards["mode"] = "off"
        elif card_id not in cards["seen"]:
            cards["seen"].append(card_id)
        app_mod.save_cards(cards)
    except Exception:
        pass


def _note(say, lines):
    """An informational card block: printed, never waits."""
    if not _cards_on():
        return
    for line in lines:
        say(line)


def _read_line():
    """A line typed in the window, None at the input's end (mirrors
    siboot.main.read_line)."""
    try:
        line = sys.stdin.readline()
    except (OSError, ValueError, KeyboardInterrupt):
        return None
    return line if line else None


class Stages:
    """The stage lines, each printed once, in the design's order: a
    trigger prints any stage before it that hasn't shown yet, so the
    order holds whichever internal step fires first. cards=False
    (fix-all) prints the stage lines only — nothing waits."""

    def __init__(self, say, cards=True):
        self._say = say
        self._cards = cards
        self.shown = []

    def show(self, stage):
        for s in STAGES[:STAGES.index(stage) + 1]:
            if s not in self.shown:
                card = STAGE_CARDS.get(s)
                if card is not None and self._cards:
                    _card(self._say, card[0], card[1])
                self.shown.append(s)
                self._say(s + self._suffix(s))

    def _suffix(self, stage):
        """IMP-1: «(خطوة N من ٥)» while learning mode is on; with it off
        the stage line is byte-identical to 2.5.0's."""
        if not (self._cards and _cards_on()):
            return ""
        return " (خطوة %s من ٥)" % str(STAGES.index(stage) + 1).translate(_AR_DIGITS)

    @property
    def current(self):
        return self.shown[-1] if self.shown else CHECK


class TerminalApp(app_mod.App):
    """The install flow with a terminal for a page: the questions the
    flow can ask on an update run are answered here, the step changes
    print the Arabic stages, and everything else (status, progress)
    stays the state-only writes it already was.

    ask() answers: the LocalDevVPN guide (print the line, wait for
    Return), choices and confirms (printed, answered from the
    keyboard, fail-closed). It declines — returns None, the flow's
    own cancel — the popups only the page can carry: a fresh pairing,
    a sign-in, a verification code."""

    def __init__(self, say, stages):
        super().__init__()
        self.update_run = True     # the step-8 handover seam (siboot/app.py)
        self._say = say
        self._stages = stages

    def set_step(self, key, st):
        super().set_step(key, st)
        if st == app_mod.ACTIVE and key in _STEP_STAGE:
            self._stages.show(_STEP_STAGE[key])

    def ask(self, kind, title, message="", options=(), steps=(), notes=(), button="", email="", explain=None):
        if kind == "guide":
            # The one guided interruption: LocalDevVPN is off. (The
            # flow asks this guide for nothing else.)
            self._say(VPN_LINE)
            return True if _read_line() is not None else None
        if kind == "choice":
            self._say(title)
            if message:
                self._say(message)
            for i, label in enumerate(options):
                self._say("%d. %s" % (i + 1, label))
            line = _read_line()
            try:
                pick = int((line or "").strip()) - 1
            except ValueError:
                return None
            return options[pick] if 0 <= pick < len(options) else None
        if kind == "confirm":
            self._say(title)
            if message:
                self._say(message)
            line = _read_line()
            return True if line is not None and not line.strip() else None
        log("update: the %s popup belongs to the rafiboot page; stopping" % kind)
        return None


def _failed(say, stages, error):
    """The design's failure outcome: the old app is intact (nothing
    before the install step changes the device, and iOS's staged
    install leaves the old app in place at it), then the stage that
    stopped. The error itself goes to the log."""
    log("update: stopped at %s: %s" % (stages.current, app_mod.words(error)))
    say(FAILED_LINE)
    say(stages.current)
    hint = STAGE_HINTS.get(stages.current)
    if hint:
        _note(say, hint)
    return 1


def _installed_version(app):
    """The installed RafiSign's own version, from the device: the
    entry whose bundle id is the payload's (with the team after it,
    as the signer derives it). None when RafiSign isn't installed."""
    session = app.device()
    for entry in services.installed_apps(session):
        bid = entry.get("CFBundleIdentifier")
        if bid == payload.BUNDLE_ID or (isinstance(bid, str) and bid.startswith(payload.BUNDLE_ID + ".")):
            version = entry.get("CFBundleShortVersionString")
            if isinstance(version, str) and version:
                return version
    return None


def update(say, style, red, skip_engine=False, cards=True):
    """`rafiboot update` with its app half. None when it doesn't
    engage (no pairing record — siboot.main keeps the command's
    engine-only meaning); else the command's exit code."""
    if flow.load_record() is None:
        return None

    # The update's own cards (2.5.1): U0 explains the whole command and
    # blocks for one Return; U-eng then notes the silent engine phase
    # without waiting — the phase is already starting.
    if cards:
        _card(say, "u-update", U0_LINES)
        _note(say, U_ENG_LINES)

    # 1 · The engine first, by its own mechanism, quietly: the
    # student sees the Arabic stages, not the installer's chatter.
    version = None
    if not skip_engine:
        from siboot import update as engine_update
        try:
            version = engine_update.run(lambda step: log("update: engine: %s" % step))
        except RuntimeError as e:
            say(style(red, "! %s" % e))
            return 1
    if version is not None:
        # A new engine is in place: start again into it (siboot.main
        # answers UPDATED and the launcher restarts this same
        # command), and let the NEW build run the app half. IMP-4b: one
        # pointer line first, so the restart doesn't read as a stop.
        _note(say, [RESTART_POINTER])
        from siboot import main as main_mod
        log("update: engine %s in place; restarting into it" % version)
        return main_mod.UPDATED

    # 2 · «فحص النسخة» — the version check, before any download or
    # portal work.
    stages = Stages(say, cards=cards)
    stages.show(CHECK)
    app = TerminalApp(say, stages)
    why = session_mod.route()
    if why == session_mod.NO_VPN:
        say(VPN_LINE)
        if _read_line() is None:
            return _failed(say, stages, app_mod.Failure("LocalDevVPN stayed off."))
        why = session_mod.route()
    if why:
        app.drop_session()
        return _failed(say, stages, app_mod.Failure(why))
    try:
        installed = _installed_version(app)
    except Exception as e:
        app.drop_session()
        return _failed(say, stages, e)
    if installed is None:
        app.drop_session()
        say("رافي ساين مو موجود على هذا الآيفون")
        return 1
    with app.lock:
        ios = app.i["device"]["ios"]
    pin = catalog.latest(catalog.LIVECONTAINER, catalog.STABLE, ios or "27.0")
    have, want = catalog.version_numbers(installed), catalog.version_numbers(pin.version)
    if not want:
        app.drop_session()
        return _failed(say, stages, app_mod.Failure("the pin carries no version"))
    if have and catalog.at_least(have, want):
        app.drop_session()
        say(NEWEST_LINE)
        return 0

    # 3 · The existing flow, RafiSign only, non-interactive — the
    # same bookkeeping start_install does, in this thread.
    started = app._start()
    if started is None:
        app.drop_session()
        return _failed(say, stages, app_mod.Failure(app_mod.BUSY))
    _number, cancel = started
    app.local.cancel = cancel
    with app.lock:
        app.i["run"] = dict(app._run(catalog.LIVECONTAINER), build=catalog.LIVECONTAINER,
                            name=catalog.SHORT[catalog.LIVECONTAINER], running=True)
        app.i["task"] = None
    choice = {"build": catalog.LIVECONTAINER, "channel": catalog.STABLE, "version": None}
    try:
        done = app.install_run(choice, None)
    except Exception as e:
        return _failed(say, stages, e)
    finally:
        with app.lock:
            app.i["run"]["running"] = False
        app.drop_session()
        app.busy_lock.release()
    for note in done.get("notes") or []:
        log("update: %s" % note)
    stages.show(VERIFY)
    say("تحدّث رافي ساين إلى %s" % pin.version)
    say("افتح رافي ساين من الشاشة الرئيسية")
    # U6: the summary card, informational — the run is over.
    if cards:
        _note(say, [
        "",
        "خلص التحديث ✓",
        "رافي ساين صار بنسخة %s." % pin.version,
        "افتحه من الشاشة الرئيسية.",
        "",
        "تذكير سريع:",
        "الشهادة تنتهي بعد ٧ أيام من التوقيع، ورافي ساين يجدّدها وحده من يشتغل.",
        "إذا فد يوم التطبيق ما انفتح: افتح رافي ساين وجدّد الشهادة،",
        "وإذا ما نفع، شغّل هذا الأمر مرة ثانية:",
        "rafiboot update",
        ])
    return 0
