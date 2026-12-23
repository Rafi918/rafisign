"""Noninteractive commands for Shortcuts. Never prompt or replace a running build."""
import json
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
        last = state.read_text("last-renew.txt").strip()
        say(last or "ماكو تقرير تجديد بعد")
        journal = _journal(last.partition("\n")[0])
        if journal and journal.get("cleanup") in ("pending", "failed"):
            say("افحص LocalDevVPN وافصله يدوياً إذا بعده متصل. ما تأكدنا من إرسال طلب الفصل.")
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
        message = "اكتمل التجديد" if code == 0 else "التجديد غير مكتمل، راجع rafiboot3 today"
        if not code and outcome.get("total") and outcome.get("current") == outcome["total"]:
            message = "التطبيقات صالحة وما احتاجت تجديد"
        if outcome.get("total"):
            message += " · تأكدنا من %d من %d" % (outcome["verified"], outcome["total"])
        if outcome.get("current"):
            message += " · %d ما يحتاج تجديد" % outcome["current"]
        if outcome.get("earliest"):
            message += " · أقرب انتهاء مؤكد " + install.date(outcome["earliest"])
        if outcome.get("near_expiry"):
            message += " · تنبيه: باقي أقل من يومين على %d تطبيق" % outcome["near_expiry"]
        message += " · " + time.strftime("%Y-%m-%d %H:%M")
        url = "shortcuts://run-shortcut?name=RafiDone&input=text&text=" + quote(message, safe="")
        if ashell._run(["openurl", url]) != 0:
            warning = "تعذّر فتح RafiDone. افصل LocalDevVPN يدوياً بعد انتهاء التجديد."
            say(warning)
            return False
        return True

    return run("renew", action, say, finish=finish, outcome=outcome)


class _Renewal:
    """A private, bounded journal. The v2 start marker is the commit barrier."""

    def __init__(self, say, cleanup):
        self.say = say
        self.stamp = time.strftime("%Y-%m-%d %H:%M:%S") + " renew " + os.urandom(8).hex()
        self.data = dict(schema=3, run=self.stamp, phase="start", started=int(time.time()),
                         apps={}, cleanup="pending" if cleanup else "none")

    def write(self):
        self.data["updated"] = int(time.time())
        state.write_private(state.path("renew-journal.json"), json.dumps(self.data, sort_keys=True))

    def begin(self):
        # Holding the cross-version flock proves the previous owner has stopped.
        # Never retry an old write or dispatch an old VPN callback. Re-scan the phone.
        previous = state.read_text("renew-start.txt").strip()
        if previous:
            journal = _journal(previous)
            if journal:
                journal["phase"] = "interrupted"
                state.write_private(state.path("renew-interrupted.json"), json.dumps(journal))
                from . import renew_history
                renew_history.save(journal, {})
            state.write_private(state.path("renew-failure.txt"), previous)
            self.say("التجديد السابق انقطع. راح نفحص التطبيقات من جديد.")
        state.write_private(state.path("renew-start.txt"), self.stamp)
        self.write()

    def checkpoint(self, phase, index=None, status=None, expires=None):
        # App numbers are local to this run. Do not persist credentials, names,
        # identifiers, service responses or exception strings in the journal.
        if phase not in ("device", "registered", "account", "scan", "verify", "handover"):
            raise ValueError("invalid phase")
        self.data["phase"] = phase
        if index is not None:
            if type(index) is not int or index < 1 or status not in (
                    "pending", "skipped", "failed", "unverified", "verified", "near_expiry"):
                raise ValueError("invalid app result")
            item = {"status": status}
            if status in ("verified", "near_expiry"):
                expiry = int(expires)
                if expiry <= time.time():
                    item["status"] = "unverified"
                elif expiry < time.time() + 172800:
                    item.update(status="near_expiry", expires=expiry)
                else:
                    item["expires"] = expiry
            self.data["apps"][str(index)] = item
        self.write()

    def validate(self, code):
        apps = self.data["apps"]
        now = time.time()
        for app in apps.values():
            if app["status"] == "verified" and app["expires"] <= now + 172800:
                app["status"] = "near_expiry" if app["expires"] > now else "unverified"
        count = sum(app["status"] == "verified" for app in apps.values())
        self.data["verified"] = count
        self.data["total"] = sum(app["status"] != "skipped" for app in apps.values())
        if apps and (not count or count != self.data["total"]):
            return 1
        return code

    def complete(self, code):
        self.data.update(phase="complete", exit=code, completed=int(time.time()))
        self.write()
        kind = "success" if code == 0 else "failure"
        state.write_private(state.path("renew-" + kind + ".txt"), self.stamp)
        state.write_private(state.path("renew-start.txt"), "")


def _journal(stamp):
    try:
        item = json.loads(state.read_text("renew-journal.json"))
    except ValueError:
        return None
    if isinstance(item, dict) and item.get("schema") == 3 and item.get("run") == stamp:
        return item
    return None


def run(command, action, say, *, finish=None, outcome=None):
    import fcntl
    os.makedirs(state.home(), exist_ok=True)
    # Same inode as v2, including for serve/update. Never unlink the lock.
    with open(state.path("maintenance.lock"), "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            say("أكو عملية ثانية شغالة، جرّب بعدين")
            return 1
        renewal = _Renewal(say, finish is not None) if command == "renew" else None
        code = 1
        try:
            if renewal:
                renewal.begin()
            code = _run_locked(command, action, say, renewal)
        finally:
            if finish:
                try:
                    dispatched = finish(code) is not False
                except Exception:
                    say("تعذّر طلب فصل LocalDevVPN. افصله يدوياً.")
                    dispatched = False
                if not dispatched:
                    code = 1
                if renewal and renewal.data["phase"] == "complete":
                    renewal.data["cleanup"] = "requested" if dispatched else "failed"
                    renewal.write()
                    if not dispatched:
                        report = state.read_text("last-renew.txt")
                        if report.partition("\n")[0] == renewal.stamp:
                            state.write_private(state.path("last-renew.txt"), report +
                                                "\nتعذّر إرسال طلب RafiDone\nshortcut_exit=1")
            if renewal and renewal.data["phase"] == "complete":
                from . import renew_history
                try:
                    renew_history.save(renewal.data, outcome or {})
                except (ValueError, TypeError, OSError):
                    say("تعذّر حفظ سجل التجديد الإضافي")
        return code


def _run_locked(command, action, say, renewal=None):
    if command == "renew" and renewal is None:
        renewal = _Renewal(say, False)
        renewal.begin()
    if command == "rollback":
        try:
            say("رجعنا للمحرك " + update.rollback())
            return 0
        except (OSError, RuntimeError) as exc:
            say(redact(str(exc)))
            return 1
    if command not in ("renew", "sync", "repair-id"):
        return action()
    lines = [renewal.stamp if renewal else time.strftime("%Y-%m-%d %H:%M:%S") + " " + command]

    def report(line):
        clean = redact(str(line)).replace("\r", " ").replace("\n", " ")
        lines.append(clean)
        say(clean)

    if renewal:
        report.checkpoint = renewal.checkpoint
    try:
        code = action(report)
    except Exception as exc:
        report("تعذرت العملية (%s)" % type(exc).__name__)
        code = 1
    if renewal:
        code = renewal.validate(code)
    state.write_private(state.path("last-" + command + ".txt"),
                        "\n".join(lines + ["exit=%d" % code]))
    if renewal:
        renewal.complete(code)
    return code


def today(say):
    """Local result for a second, independent Shortcuts notification."""
    if state.read_text("renew-start.txt").strip():
        say("تجديد غير مكتمل أو بعده يشتغل. افحص LocalDevVPN.")
        return 1
    stamp = state.read_text("last-renew.txt").partition("\n")[0]
    journal = _journal(stamp)
    if (not stamp.startswith(time.strftime("%Y-%m-%d ")) or not journal
            or journal.get("phase") != "complete" or state.read_text("renew-start.txt").strip()):
        say("ماكو نتيجة تجديد مؤكدة لليوم. افحص LocalDevVPN والتطبيقات.")
        return 1
    try:
        items = [item for item in journal["apps"].values() if item["status"] != "skipped"]
        expiries = [item["expires"] for item in items if item["status"] == "verified"
                    and type(item.get("expires")) is int and item["expires"] > time.time()]
    except (KeyError, TypeError, AttributeError):
        say("ما كدرنا نقرأ نتيجة اليوم.")
        return 1
    ok = bool(items and journal.get("exit") == 0 and len(items) == len(expiries)
              and len(items) == journal.get("total") == journal.get("verified"))
    message = ("%s · %s · تأكدنا من %d من %d" %
               ("اكتمل فحص اليوم" if ok else "التجديد غير مكتمل", stamp[11:16], len(expiries), len(items)))
    if expiries:
        message += " · أقرب انتهاء مؤكد " + install.date(min(expiries))
    if any(item["status"] == "near_expiry" for item in items) or (
            expiries and min(expiries) <= time.time() + 172800):
        message += " · تنبيه الصلاحية أقل من يومين"
        ok = False
    if journal.get("cleanup") in ("pending", "failed"):
        message += " · افحص فصل LocalDevVPN"
        ok = False
    say(message)
    return 0 if ok else 1
