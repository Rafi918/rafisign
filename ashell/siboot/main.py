"""The `siboot` command in a-Shell.

    siboot             open siboot
    siboot update      update siboot
    siboot renew       renew the apps, no page (rafiboot.renew)
    siboot log         print the log
    siboot --version

siboot runs in the a-Shell window it was started in and shows its page in
that window's own browser (`internalbrowser`): a-Shell keeps running only
while it's in front, or while a Picture in Picture it plays is shown
(pairing), and Safari would leave it in the background with nothing playing.
Typed in that window while it runs: `quit` quits, `log` prints the log; an
empty line does nothing. `siboot` typed in another window finds the running
one and shows its page there. As BariStore does, siboot makes its page's
listener again when iOS took it (web.py), and starts again into a new build
after an update, at the same address (the page reloads by itself)."""

import os
import queue
import socket
import sys
import textwrap
import threading

from . import VERSION, ashell, held, state
from .log import line as log

UPDATED = 75        # main()'s answer when siboot is to start again into a new build

USAGE = """rafiboot          open rafiboot
rafiboot update   update RafiBoot and paired RafiSign
rafiboot update-engine   update RafiBoot only
rafiboot shortcut daily renewal then run RafiDone in Shortcuts
rafiboot daily    renew and restore missing IDs for matching apps (uses Apple ID quota)
rafiboot renew    renew the apps (no page)
rafiboot fix-all  repair everything, one command
rafiboot repair-id NAME  استعادة معرّف تطبيق واحد وتجديد ملفه
rafiboot status   حالة الحساب والتطبيقات وآخر تجديد
rafiboot doctor   فحص محلي والاتصال بدون تجديد
rafiboot sync     إرسال الجلسة إلى SideStore بدون تجديد التطبيقات
rafiboot rollback استرجاع المحرك السابق
rafiboot log      عرض السجل
rafiboot --version"""

BOLD, DIM, GREEN, RED, CYAN = "1", "2", "32", "31", "36"
# Terminal lines are 34 columns at most: the smallest iPhone upright.
COLUMNS = 34


def say(text=""):
    """A line for the terminal; never fails (a closed window)."""
    try:
        print(text, flush=True)
    except (OSError, ValueError):
        pass


def style(code, text):
    return "\x1b[%sm%s\x1b[0m" % (code, text)


def lines(text, how=None):
    for line in textwrap.wrap(text, COLUMNS) or [""]:
        say(style(how, line) if how else line)


# The first start's welcome card (2.5.1, rafiboot-cards-design.md T0): the
# old English checklist, rewritten as the Arabic card the design fixes —
# same safety facts, in the user's words. Lines of 34 columns at most.
T0_LINES = [
    "أهلاً بيك برافي بوت",
    "هذا المثبّت يثبّت لك رافي ساين على آيفونك، بدون كمبيوتر.",
    "",
    "قبل ما نبدأ، جهّز هذني:",
    "",
    "١. وضع المطوّر: شغّله من الإعدادات",
    "Settings › Privacy & Security",
    "› Developer Mode",
    "إذا ما لقيته هسه، لا تخاف: يظهر وحده لمن نبدأ الاقتران.",
    "",
    "٢. برنامج الـ VPN هذا لازم يكون مشتغل ومتصل:",
    "LocalDevVPN",
    "",
    "٣. إذا الآيفون سألك عن إذن الشبكة المحلية لـ a-Shell، دوس:",
    "Allow",
    "",
    "٤. خلي a-Shell مفتوح طول ما المثبّت يشتغل.",
    "إذا طلعت منه، الآيفون يوقّفه.",
    "",
    "⏱ التثبيت كله ياخذ تقريباً ٥ إلى ١٠ دقايق.",
]

# T1: the Local Network card (design §4.1), printed before the existing
# prompt when the permission is missing.
T1_LINES = [
    "شنو هاي الخطوة:",
    "الاقتران يحتاج الآيفون يسمع المثبّت على شبكة البيت.",
    "هذا الإذن يخليه يسمعه.",
    "",
    "شنو تسوي انت:",
    "إذا طلع لك سؤال من الآيفون هسه، دوس:",
    "Allow",
    "إذا ما طلع، كمّل وادوس إدخال.",
    "",
    "إذا صار خطأ:",
    "إذا رفضت الإذن، الاقتران ما يشتغل.",
    "تصلّحه من:",
    "Settings › Privacy & Security",
    "› Local Network",
    "وشغّله يم اسم:",
    "a-Shell",
]

# U0e: the engine-only update note (design §4.1) — informational, no wait.
U0E_LINES = [
    "هذا التحديث للمثبّت بس.",
    "ما عندنا اقتران محفوظ على هذا الآيفون، فما نحدّث تطبيقاً من هنا.",
    "تحديث رافي ساين يصير بعد ما تثبّته أول مرة من صفحته.",
]


def _cards():
    """The explanation cards' state (siboot.app owns the file); the
    defaults when anything at all goes wrong — cards never block."""
    try:
        from . import app as app_mod
        return app_mod.load_cards()
    except Exception:
        return {"v": 1, "mode": "on", "seen": []}


def _save_cards(cards):
    try:
        from . import app as app_mod
        app_mod.save_cards(cards)
    except Exception:
        pass


def read_line():
    """A line typed in the window, None at the input's end."""
    try:
        line = sys.stdin.readline()
    except (OSError, ValueError, KeyboardInterrupt):
        return None
    return line if line else None


def first_start():
    """The welcome card (T0), the first time siboot starts, until Return.
    It shows on the first start regardless of the cards file — it is the
    checklist, safety information, not an explanation card. The waited
    line is read: typing «تخطي» (or skip) turns the explanations off."""
    seen = state.path("welcomed")
    if os.path.exists(seen):
        return
    for i, line in enumerate(T0_LINES):
        lines(line, BOLD + ";" + CYAN if i == 0 else None)
    say()
    cards = _cards()
    if cards.get("mode") == "on":
        say("لإيقاف الشرح نهائياً:")
        say("اكتب «تخطي» وادوس إدخال")
    say(style(BOLD, "Press Return to open rafiboot."))
    typed = read_line()
    if typed is not None and typed.strip() in ("تخطي", "skip"):
        cards["mode"] = "off"
        _save_cards(cards)
    try:
        state.write_private(seen, b"")
    except OSError:
        pass
    say()


def local_network_first():
    """Before the first pairing: pairing announces siboot on the local
    network, which iOS lets a-Shell do only once the user allowed it, and
    asks that only while a-Shell is in front. So, unpaired and on Wi-Fi, one
    mDNS question to this iPhone's own Wi-Fi address makes iOS ask now;
    refused, the window says where to allow it and waits for Return
    (BariStore's way)."""
    from .pairing import flow, netinfo
    if flow.load_record() is not None:
        return
    wifi = (netinfo.discover().get("wifi") or {}).get("addr")
    if not wifi:
        return
    if _ask_local_network(wifi):
        return
    if _cards().get("mode") == "on":
        say(style(BOLD + ";" + CYAN, "إذن الشبكة المحلية"))
        for line in T1_LINES:
            lines(line)
        say()
    say(style(BOLD + ";" + CYAN, "Local Network"))
    lines("Pairing needs it: tap Allow, or turn it on in Settings › Privacy & Security › Local Network.")
    say()
    say(style(BOLD, "Then press Return."))
    read_line()
    if _ask_local_network(wifi):
        log("pair: Local Network allowed")
    else:
        say(style(RED, "! Still off: pairing can't work."))
    say()


def _ask_local_network(addr):
    from .pairing import mdns
    question = mdns.header(0, flags=0, questions=1) + mdns.name("_remotepairing._tcp.local") + b"\x00\x0c\x00\x01"
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.sendto(question, (addr, mdns.PORT))
        return True
    except OSError as e:
        log("pair: no Local Network access yet (%s)" % e)
        return False
    finally:
        s.close()


class Running:
    """Where siboot answers: "<port> <key>" in ~/Documents/.siboot/running,
    kept from one run to the next (while the port is free), so a page left
    open, or restored by a-Shell after iOS ended it, finds the next run."""

    def __init__(self, port, key):
        self.port, self.key = port, key

    @classmethod
    def load(cls):
        parts = state.read_text("running").split()
        try:
            return cls(int(parts[0]), parts[1]) if len(parts) == 2 and len(parts[1]) == 32 else None
        except ValueError:
            return None

    def save(self):
        try:
            state.write_private(state.path("running"), "%d %s" % (self.port, self.key))
        except OSError:
            pass

    def url(self):
        return "http://127.0.0.1:%d/%s/" % (self.port, self.key)

    def answers(self):
        """Whether a siboot answers here (one running in another window)."""
        from . import http
        try:
            r = http.Client(timeout=4, fresh=True).get(self.url() + "api/ping")
            return r.ok and (r.json() or {}).get("siboot") is True
        except Exception:
            return False


def free_port(saved):
    """A port nothing on the iPhone listens on: the last one while it's free,
    so a page left open finds siboot again."""
    def taken(p):
        # Bound as the page's server binds (SO_REUSEADDR): the last run's
        # closed connections on that port don't make it taken.
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            s.bind(("127.0.0.1", p))
            return False
        except OSError:
            return True
        finally:
            s.close()

    if saved and not taken(saved):
        return saved
    while True:
        p = 49200 + int.from_bytes(os.urandom(2), "big") % 12000
        if p != 62078 and not taken(p):
            return p


def show_page(url):
    if not ashell.show_page(url):
        say("Open this address in a browser:")
        say(url)


def leave_group_folder():
    """A command a Shortcut runs starts in a-Shell's shared App Group folder:
    the window then stays there after siboot. Documents instead, where the
    terminal starts."""
    try:
        if "/Shared/AppGroup/" in os.getcwd():
            os.chdir(os.path.dirname(state.home()))
    except OSError:
        pass


def main(argv, restarted=False, kept=None):
    os.makedirs(state.home(), exist_ok=True)
    leave_group_folder()
    command = argv[0] if argv else None
    if command in ("--version", "-V"):
        say("rafiboot %s" % VERSION)
        return 0
    repair = command == "repair-id" and len(argv) == 2 and argv[1].strip()
    if not repair and (command in ("-h", "--help", "help") or (command not in (None, "update", "update-engine", "renew", "daily", "shortcut", "fix-all", "log", "sync", "rollback", "status", "doctor")) or len(argv) > 1):
        say(USAGE)
        return 0 if command in ("-h", "--help", "help") else 2
    if command == "log":
        text = state.read_text("siboot.log").rstrip()
        from .log import redact
        say(redact(text) or "siboot hasn't run yet.")
        return 0
    from . import maintenance
    if command in ("status", "doctor"):
        return maintenance.inspect(say, command == "doctor")
    running = Running.load()
    there = running if running and running.answers() else None
    if command == "fix-all":
        if there:
            say(style(BOLD, "rafiboot مشتغل — وقّفه أول مرة"))
            say(style(BOLD, "وبعدين صلّح."))
            show_page(there.url())
            return 1
        return maintenance.run(command, fix_all, say)
    if command in ("daily", "renew", "shortcut"):
        outcome = {}
        def run_renewal(report):
            if there:
                report("واجهة rafiboot مفتوحة. اكتب quit بالترمنال حتى تتفرغ للتجديد.")
                return 1
            if command in ("daily", "shortcut"):
                from rafiboot import renew as engine
                report("rafiboot " + command)
                return engine.renew(report, style, RED, repair_missing=True, outcome=outcome, smart=command == "shortcut")
            return renew(report, False, outcome)
        if command == "shortcut" and not there:
            return maintenance.shortcut(run_renewal, outcome, say)
        return maintenance.run("renew", run_renewal, say, outcome=outcome)
    if repair or command in ("sync", "rollback"):
        if there:
            # The page holds the device and the sign-in; renewing
            # beside it would race both. Close it first (its page is
            # shown so the way is one tap), and say so in the exit
            # code too: nothing was renewed.
            say(style(BOLD, "rafiboot مشتغل — وقّفه أول مرة"))
            say(style(BOLD, "وبعدين جدّد."))
            show_page(there.url())
            return 1
        if repair:
            from rafiboot import renew as engine
            return maintenance.run(command, lambda report: engine.renew(report, style, RED, repair=repair), say)
        return maintenance.run(command, lambda report: renew(report, command == "sync"), say)
    if command in ("update", "update-engine"):
        if there:
            say(style(BOLD, "rafiboot is running: update it"))
            say(style(BOLD, "from About › Check for updates."))
            show_page(there.url())
            return 1
        return maintenance.run(command, update_engine if command == "update-engine" else update, say)
    if there and not restarted:
        say(style(BOLD, "rafiboot is running already."))
        show_page(there.url())
        return 0
    return maintenance.run("serve", lambda: serve(running, restarted, {} if kept is None else kept), say)


def update():
    # RafiBoot 2.5: with a pairing record saved (RafiSign was installed
    # through this engine), `rafiboot update` is the whole update —
    # the engine first, then RafiSign itself, in five Arabic stages
    # (rafiboot.appupdate). Without a record it keeps its engine-only
    # meaning below, word for word — and so does an engine-only build
    # (upstream's distribution shape), which carries no rafiboot
    # package beside the engine at all: the import misses, and the
    # body below runs exactly as it did before 2.5. A miss anywhere
    # else (the package present, a module inside it broken) is a
    # broken build, not this shape, and stays loud.
    try:
        from rafiboot import appupdate
    except ModuleNotFoundError as e:
        if e.name != "rafiboot":
            raise
        appupdate = None
    if appupdate is not None:
        code = appupdate.update(say, style, RED)
        if code is not None:
            return code
    # The engine-only shape (no pairing record, or an engine-only build):
    # the U0e note first, when explanations are on — it says why this run
    # updates the installer only. Fail-open, informational, no wait.
    try:
        if _cards().get("mode") == "on":
            for line in U0E_LINES:
                say(line)
            say()
    except Exception:
        pass
    return update_engine()


def update_engine():
    from . import update as updater
    try:
        version = updater.run(lambda step: say(step))
    except RuntimeError as e:
        say(style(RED, "! %s" % e))
        try:
            if _cards().get("mode") == "on" and "couldn't update" in str(e).lower():
                say("شنو صار: خوادم تحميل المثبّت ما جاوبت، أو نسخها ما اتفقت.")
                say("شنو تسوي: انتظر دقايق وجرّب مرة ثانية.")
        except Exception:
            pass
        return 1
    if version is None:
        say("rafiboot %s is the newest." % VERSION)
    else:
        say(style(GREEN, "✓") + " " + style(BOLD, "Updated to %s." % version))
        say("Type rafiboot to open it.")
    return 0


def renew(report=say, sync=False, outcome=None):
    # RafiBoot 2.6.4: `rafiboot renew` renews every app from the
    # saved sign-in, without the page (rafiboot.renew) — the command
    # a Shortcut runs. An engine-only build carries no rafiboot
    # package beside the engine, so it has no renew to run; say so
    # plainly rather than opening the page a Shortcut can't use. A
    # miss anywhere else is a broken build and stays loud, as in
    # update() above.
    try:
        from rafiboot import renew as renew_mod
    except ModuleNotFoundError as e:
        if e.name != "rafiboot":
            raise
        say(style(RED, "! rafiboot renew isn't in this build."))
        return 1
    # Keep Shortcuts on the installed build until an explicit update.
    return renew_mod.renew(report, style, RED, sync_only=sync, outcome=outcome)


def fix_all():
    # RafiBoot 2.6.8: `rafiboot fix-all` (rafiboot.fixall) — renew +
    # seed, guest-state read-back, quota-ledger cleanup against the
    # device's own app list, automation checklist, Arabic report.
    try:
        from rafiboot import fixall as fixall_mod
    except ModuleNotFoundError as e:
        if e.name != "rafiboot":
            raise
        say(style(RED, "! rafiboot fix-all isn't in this build."))
        return 1
    return fixall_mod.fix_all(say, style, RED)


def read_lines(typed):
    """The window's lines into `typed`, then None at the input's end."""
    while True:
        line = read_line()
        typed.put(line)
        if line is None:
            return


def serve(saved, restarted, kept):
    """siboot: serves its page until it's quit (Settings › Quit siboot, quit
    or Ctrl-C in its window) or updated (then main() answers UPDATED). The
    window's lines come from one reader kept across builds (launcher.py): a
    reader of the build before would take a Return meant for this one."""
    from . import app as app_mod
    from . import web
    if not restarted:
        say(style(BOLD, "RAFI %s" % VERSION))
        say(style(DIM, "RAFI · dev-rafi.me"))
        say()
        first_start()
        local_network_first()
    port = free_port(saved.port if saved else None)
    running = Running(port, saved.key if saved else os.urandom(16).hex())
    held.start()
    app = app_mod.App()
    events = queue.Queue()
    app.on_updated = lambda: events.put("updated")
    server = web.Web(app, port, running.key, lambda: events.put("quit"))
    try:
        server.start()
    except OSError as e:
        say("siboot can't serve its page on port %d: %s" % (port, e))
        return 1
    running.save()
    app.page_attached = True
    threading.Thread(target=server.watch, daemon=True, name="watch").start()
    log("siboot %s %s on port %d" % (VERSION, "started again" if restarted else "starting", port))
    if not restarted:
        show_page(running.url())
        say(style(GREEN, "▶") + " " + style(BOLD, "rafiboot runs in this window."))
        say(style(DIM, "Type quit to close it, log for"))
        say(style(DIM, "its log."))
    app.refresh_catalog()

    typed = kept.get("lines")
    if typed is None:
        typed = kept["lines"] = queue.Queue()
        threading.Thread(target=read_lines, args=(typed,), daemon=True, name="stdin").start()
    try:
        while True:
            try:
                event = events.get(timeout=0.3)
                break
            except queue.Empty:
                pass
            try:
                line = typed.get_nowait()
            except queue.Empty:
                continue
            # "quit" quits, "log" prints the log, other words get a hint; an
            # empty line and the input's end do nothing (a Shortcut's Execute
            # Command can send one: BariStore 1.2.4-alpha.1).
            if line is None or not line.strip():
                continue
            word = line.strip()
            if word in ("q", "quit", "exit"):
                event = "quit"
                break
            if word in ("log", "siboot log"):
                say(state.read_text("siboot.log").rstrip())
            else:
                lines("siboot runs here: quit closes it, log prints its log.")
    except KeyboardInterrupt:
        event = "quit"
    server.stop()
    app.drop_session()
    held.stop()
    if event == "updated":
        say(style(GREEN, "✓") + " siboot updated; starting it.")
        return UPDATED
    log("quit")
    say("rafiboot closed. Type rafiboot to open it again.")
    return 0
