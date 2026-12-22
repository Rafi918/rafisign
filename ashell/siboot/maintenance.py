"""Noninteractive commands for Shortcuts. Never prompt or replace a running build."""
import os
import queue
import threading
import time
from urllib.parse import urlsplit

from . import VERSION, http, install, state, update
from .apple import anisette, gsa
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
        say("%s — %s (آخر تاريخ محفوظ)" % (entry.name, install.date(entry.expires) if entry.expires else "الصلاحية مجهولة"))
        if entry.expires and entry.expires - time.time() < 172800:
            say("⚠ انتهت الصلاحية المحفوظة أو باقي أقل من يومين. افحص التجديد اليوم.")
    marker = state.read_text("renew-start.txt").strip()
    if marker:
        say(marker + " — بدأ التجديد وما وصلنا لنهاية التشغيل. ماكو نتيجة مؤكدة لهالمحاولة.")
    else:
        say(state.read_text("last-renew.txt").strip() or "ماكو تقرير تجديد بعد")
    for kind, label in (("success", "آخر نجاح"), ("failure", "آخر فشل")):
        stamp = state.read_text("renew-" + kind + ".txt").strip()
        if stamp:
            say(label + " · " + stamp)
    if not doctor:
        return 0
    path = update.current()
    valid = bool(path and os.path.isfile(path) and
                 os.path.basename(path) == "siboot-%s.zip" % update.sha256_of(path)[:16])
    say("بصمة الحزمة مطابقة لاسمها" if valid else "تعذر تأكيد حزمة المحرك")
    route = session.route()
    say("اتصال الجهاز متاح" if not route else "افحص LocalDevVPN واتصال الجهاز")
    online = signing_network(say)
    return 0 if paired and account and valid and not route and online else 1


def signing_network(say, *, timeout=8):
    """Check public endpoints using the phone's route and no account data."""
    saved = gsa.saved_route()
    server = anisette.chosen() or (saved[0] if saved else anisette.SERVERS[0])
    backups = [address for address in anisette.SERVERS if address != server][:3]
    targets = (
        ("دليل الدخول", gsa.URL_BAG),
        ("خدمات المطوّرين", "https://developerservices2.apple.com/"),
        ("Anisette الحالي", server + "/v3/client_info"),
    ) + tuple(("Anisette البديل", backup + "/v3/client_info") for backup in backups)
    answers = queue.Queue()
    headers = {"X-Mme-Client-Info": anisette.CURRENT_MAC_CLIENT_INFO,
               "User-Agent": anisette.CURRENT_MAC_USER_AGENT}
    deadline = time.monotonic() + timeout

    def probe(index, url):
        ready = False
        try:
            client = http.Client(timeout=timeout, fresh=True)
            response = client.get(url, headers=headers if url == gsa.URL_BAG else None, follow=False)
            auth_required = index == 1 and response.status in (401, 403)
            ready = response.ok or auth_required
            detail = "HTTP %d%s" % (response.status, " (وصل للخادم ويطلب مصادقة)" if auth_required else "")
            response.close(False)
            if index == 0 and ready:
                detail += " (فحص الدليل فقط، تسجيل الدخول يحتاج طلب منفصل)"
        except http.HttpError as error:
            if isinstance(error.__cause__, ConnectionResetError):
                detail = "انقطع الاتصال (connection reset)"
            elif error.timeout:
                detail = "انتهت المهلة"
            else:
                detail = "تعذّر الوصول"
        except (OSError, ValueError):
            detail = "تعذّر الوصول"
        answers.put((index, ready, detail))

    for index, (_, url) in enumerate(targets):
        threading.Thread(target=probe, args=(index, url), daemon=True).start()

    results = {}
    while len(results) < len(targets):
        try:
            index, ready, detail = answers.get(timeout=max(0, deadline - time.monotonic()))
        except queue.Empty:
            break
        results[index] = (ready, detail)

    for index, (label, url) in enumerate(targets):
        ready, detail = results.get(index, (False, "انتهت المهلة"))
        say("%s · %s · %s" % (label, urlsplit(url).hostname, detail))
    return (results.get(0, (False, ""))[0] and results.get(1, (False, ""))[0]
            and any(results.get(index, (False, ""))[0] for index in ([2] if anisette.chosen() else range(2, len(targets)))))


def shortcut(action, outcome, say):
    """Only the lock owner may dispatch cleanup. No app names or logs in URLs."""
    from urllib.parse import quote
    from . import ashell

    def finish(code):
        message = "اكتمل التجديد" if code == 0 else "التجديد غير مكتمل، راجع rafiboot status"
        if outcome.get("total"):
            message += " · تأكدنا من %d من %d" % (outcome["verified"], outcome["total"])
        if outcome.get("near_expiry"):
            message += " · تنبيه: باقي أقل من يومين على %d تطبيق" % outcome["near_expiry"]
        message += " · " + time.strftime("%Y-%m-%d %H:%M")
        url = "shortcuts://run-shortcut?name=RafiDone&input=text&text=" + quote(message, safe="")
        if ashell._run(["openurl", url]) != 0:
            warning = "تعذّر فتح RafiDone. افصل LocalDevVPN يدوياً بعد انتهاء التجديد."
            say(warning)
            if not state.read_text("renew-start.txt"):
                report = state.read_text("last-renew.txt")
                if report:
                    state.write_private(state.path("last-renew.txt"),
                                        report + "\n" + warning + "\nshortcut_exit=1")
            return False
        return True

    return run("renew", action, say, finish=finish)


def run(command, action, say, *, finish=None):
    import fcntl
    with open(state.path("maintenance.lock"), "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            say("أكو عملية ثانية شغالة، جرّب بعدين")
            return 1
        code = 1
        try:
            code = _run_locked(command, action, say)
        finally:
            if finish and finish(code) is False:
                code = 1
        return code


def _run_locked(command, action, say):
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

    if command == "renew":
        state.write_private(state.path("renew-start.txt"), lines[0])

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
    if command == "renew":
        kind = "success" if code == 0 else "failure"
        state.write_private(state.path("renew-" + kind + ".txt"), lines[0])
        state.write_private(state.path("renew-start.txt"), "")
    return code
