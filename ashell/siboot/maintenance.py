"""Noninteractive commands for Shortcuts. Never prompt or replace a running build."""
import os
import time

from . import VERSION, install, state, update
from .apple import gsa
from .log import redact
from .pairing import flow


def inspect(say, doctor):
    from .device import session
    say("RafiBoot " + VERSION)
    account = gsa.Account.load()
    paired = flow.load_record() is not None
    say("الاقتران محفوظ" if paired else "ماكو اقتران محفوظ")
    say("ماكو حساب محفوظ" if account is None else
        "رمز الدخول المحفوظ بعده صالح حسب التاريخ" if account.token_fresh() else
        "رمز الدخول يحتاج تحديث")
    for entry in install.installed():
        say("%s — %s" % (entry.name, install.date(entry.expires) if entry.expires else "الصلاحية مجهولة"))
    say(state.read_text("last-renew.txt").strip() or "ماكو تقرير تجديد بعد")
    if not doctor:
        return 0
    path = update.current()
    valid = bool(path and os.path.isfile(path) and
                 os.path.basename(path) == "siboot-%s.zip" % update.sha256_of(path)[:16])
    say("بصمة الحزمة مطابقة لاسمها" if valid else "تعذر تأكيد حزمة المحرك")
    route = session.route()
    say("اتصال الجهاز متاح" if not route else "افحص LocalDevVPN واتصال الجهاز")
    return 0 if paired and account and valid and not route else 1


def run(command, action, say):
    import fcntl
    with open(state.path("maintenance.lock"), "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            say("أكو عملية ثانية شغالة، جرّب بعدين")
            return 1
        if command == "rollback":
            try:
                say("رجعنا للمحرك " + update.rollback())
                return 0
            except (OSError, RuntimeError) as exc:
                say(redact(str(exc)))
                return 1
        if command not in ("renew", "sync", "repair-id"):
            return action()
        lines = [time.strftime("%Y-%m-%d %H:%M:%S") + " " + command]

        def report(line):
            lines.append(redact(str(line)))
            say(line)

        try:
            code = action(report)
        except Exception as exc:
            report("تعذرت العملية (%s)" % type(exc).__name__)
            code = 1
        state.write_private(state.path("last-" + command + ".txt"),
                            "\n".join(lines + ["exit=%d" % code]))
        return code
