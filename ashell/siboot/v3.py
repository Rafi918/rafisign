"""Side-by-side RafiBoot. Never update the stable launcher from this entry point."""
import http.client as wire
import queue
import threading
import time
from urllib.parse import urlsplit

from . import VERSION, http, maintenance
from .apple import anisette, gsa, portal


def reason(exc):
    """Only allowlisted labels, never server text or request fields."""
    while exc:
        if isinstance(exc, gsa.LoginError):
            code = getattr(exc, "apple_code", None)
            if type(code) is int and -99999 <= code <= 99999:
                return "Apple GSA · ec=%d" % code
            status = getattr(exc, "token_status", None)
            if type(status) is int and 100 <= status <= 599:
                return "Apple GSA · token status=%d" % status
            if isinstance(exc, gsa.InvalidAppleReply) and exc.stage in (
                    "invalid status", "invalid status code", "invalid plist", "no encrypted token",
                    "unknown app token format", "cannot decrypt the app token", "the app token is not a plist",
                    "invalid token status", "no xcode token", "invalid signing token", "invalid or short token lifetime"):
                return "Apple GSA · " + exc.stage
            if isinstance(exc, gsa.Cancelled):
                return "توقف الفحص أو تغيّرت الجلسة"
        if isinstance(exc, gsa.Stop):
            return "توقّف حسب طلب الخدمة. انتظر قبل إعادة المحاولة"
        if isinstance(exc, portal.SignInRequired):
            return "Apple طلبت تسجيل الدخول من جديد"
        if isinstance(exc, gsa.ResumeTimeout):
            return "انتهت مهلة استعادة الجلسة · " + getattr(exc, "stage", "unknown")
        if isinstance(exc, http.HttpError):
            phase = exc.phase or str(exc).split(":", 1)[0]
            if phase not in ("TCP", "DNS", "TLS", "proxy/TLS", "HTTP send", "HTTP response", "HTTP body"):
                phase = "HTTP"
            labels = [exc.service] if exc.service else []
            operation = getattr(exc, "operation", None)
            if operation in ("init", "complete", "apptokens"):
                labels.append(operation)
            labels.append(phase)
            cause = exc.__cause__
            if exc.timeout:
                labels.append("timeout")
            elif isinstance(cause, wire.RemoteDisconnected):
                labels.append("closed without reply")
            elif isinstance(cause, ConnectionResetError):
                labels.append("connection reset")
            elif isinstance(cause, BrokenPipeError):
                labels.append("broken pipe")
            elif isinstance(cause, wire.IncompleteRead):
                labels.append("incomplete body")
            else:
                labels.append("الاتصال أو الرد غير مكتمل")
            if exc.network:
                labels.append(exc.network)
            if exc.elapsed is not None:
                labels.append("%.1fs" % exc.elapsed)
            return " · ".join(labels)
        exc = exc.__cause__
    return "تعذّر التحقق"


def wifi(say, timeout=10, diagnostic_server=None):
    """Public, credential-free checks. Never provision an identity or select a new route."""
    selected = diagnostic_server or gsa.candidate_servers(None)[0]
    def directory():
        client = http.Client(timeout=timeout, fresh=True, same_origin=True)
        headers = {"X-Mme-Client-Info": anisette.CURRENT_MAC_CLIENT_INFO,
                   "User-Agent": anisette.CURRENT_MAC_USER_AGENT}
        response = client.get(gsa.URL_BAG, headers=headers, follow=False)
        bag = gsa.bare_plist(response.read()) if response.ok else None
        response.close(False)
        return bool(bag and gsa._complete_bag(bag.get("urls"))), "HTTP %d" % response.status

    def developer():
        client = http.Client(timeout=timeout, fresh=True)
        response = client.get("https://developerservices2.apple.com/", follow=False)
        response.close(False)
        return response.status in (401, 403) or response.ok, "HTTP %d" % response.status

    def metadata():
        anisette.advertised(gsa.http_client(), selected, timeout=timeout)
        return True, "client_info"

    probes = [("دليل Apple", directory), ("اتصال المطورين", developer),
              ("Anisette V3 · " + (urlsplit(selected).hostname if selected in anisette.SERVERS else "custom"), metadata)]
    replies = queue.Queue()
    start = time.monotonic()
    def probe(label, action):
        try:
            valid, note = action()
        except Exception as error:
            valid, note = False, reason(error)
        replies.put((label, valid, note, time.monotonic() - start))

    for label, action in probes:
        threading.Thread(target=probe, args=(label, action), daemon=True).start()
    pending = {label for label, _ in probes}
    ok = True
    while pending:
        try:
            label, valid, note, elapsed = replies.get(timeout=max(0, start + timeout - time.monotonic()))
        except queue.Empty:
            for label in sorted(pending):
                say(label + " · انتهت المهلة")
            return 1
        pending.remove(label)
        ok &= valid
        say("%s %s · %s · %.1fs" % ("✓" if valid else "✗", label, note, elapsed))
    say("هذا فحص اتصال فقط. ما اختبرنا جلسة الحساب أو التوقيع.")
    return 0 if ok else 1


def check_session(say, progress=None, diagnostic_server=None):
    """One explicit saved-session check with no account, route or team commits."""
    from .app import saved_team
    saved = gsa.Account.load()
    if saved is None:
        say("ماكو جلسة محفوظة. افتح rafiboot3 وسجّل دخولك من الإعدادات.")
        return 1
    route = gsa.saved_route()
    selected = diagnostic_server or anisette.chosen()
    if route and selected and route[0] != selected:
        say("الخادم المحدد يختلف عن مسار الجلسة المحفوظة")
    if not saved.xcode_token or not saved.token_fresh():
        say("رمز التوقيع مفقود أو منتهي أو باقي عليه أقل من 10 دقايق")
    team = saved_team()
    stage = "استعادة جلسة Apple"
    start = time.monotonic()
    try:
        say("1/2 · " + stage)
        options = {"progress": progress} if progress else {}
        if diagnostic_server:
            options["diagnostic_server"] = diagnostic_server
        gs, account = gsa.resume(persist=False, **options)
        gs.route_locked = True
        stage = "التحقق من فريق التوقيع"
        say("2/2 · " + stage)
        teams = portal.Portal(gs, account, persist=False).teams()
    except Exception as error:
        say("✗ %s · %s · المجموع %.1fs" % (stage, reason(error), time.monotonic() - start))
        return 1
    if not team or not any(t.id == team[0] for t in teams):
        say("تعذّر تأكيد الفريق المحفوظ. ما غيّرنا الفريق.")
        return 1
    say("✓ تأكدت الجلسة والفريق. ما حفظنا أي تغيير وما جددنا التطبيقات.")
    return 0


def check_import(say):
    from rafiboot import handover, payload
    from . import app, install
    from .device import services
    team = app.saved_team()
    if not team:
        say("ماكو فريق محفوظ.")
        return 1
    client = app.App()
    try:
        session = client.device()
        expected = (payload.BUNDLE_ID, install.new_identifier(payload.BUNDLE_ID, team[0]))
        hosts = [a.get("CFBundleIdentifier") for a in services.installed_apps(session)
                 if a.get("CFBundleIdentifier") in expected
                 and (a.get("Entitlements") or {}).get("application-identifier") ==
                 team[0] + "." + a["CFBundleIdentifier"]]
        if len(hosts) != 1:
            say("ما تأكدنا من تطبيق RafiSign وفريقه.")
            return 1
        message = handover.import_status(session, hosts[0])
        say(message)
        return 0 if message.startswith("✓") else 1
    except Exception:
        say("تعذّر فحص إيصال SideStore. تأكد من LocalDevVPN والاقتران.")
        return 1
    finally:
        client.drop_session()


def run(args, say=print):
    from . import launcher
    command = args[0] if args else None
    if command in ("update", "rollback") and len(args) == 1:
        from . import preview_update
        return maintenance.run("preview-" + command, lambda: preview_update.run(command, say), say)
    if command in ("dashboard", "history") and len(args) == 1:
        from . import renew_history
        return renew_history.show(say, history=command == "history")
    if args == ["receipt"]:
        return maintenance.run("receipt", lambda: check_import(say), say)
    if args == ["alert"]:
        # Shortcuts can branch on empty output. Never connect or renew here.
        lines = []
        if maintenance.today(lines.append):
            say(" ".join(lines))
        return 0
    if args == ["today"]:
        return maintenance.today(say)
    if args == ["recover"]:
        from .diagnostics import recover
        return maintenance.run("recover", lambda: recover(say), say)
    if args == ["routes"]:
        from .diagnostics import routes
        return routes(say)
    if command in ("report", "report-iloader") and len(args) == 1:
        from .diagnostics import report
        return report(say, "https://ani.iloader.app" if command == "report-iloader" else None)
    if command in ("wifi", "check-session", "doctor"):
        if len(args) != 1:
            return 2
        say("RafiBoot " + VERSION)
        def diagnose():
            if command == "check-session":
                return check_session(say)
            if command == "doctor":
                maintenance.inspect(say, False)
            return wifi(say)
        try:
            if command == "wifi":
                return wifi(say)
            return maintenance.run(command, diagnose, say)
        except (OSError, ValueError, RuntimeError) as exc:
            say(reason(exc))
            return 1
    if command in ("update", "update-engine", "rollback", "fix-all"):
        say("هذا أمر يغيّر النسخة المستقرة. استخدم rafiboot لإدارة 2.x.")
        return 2
    if command in ("help", "-h", "--help"):
        say("rafiboot3 [update | rollback | dashboard | history | receipt | alert | today | recover | routes | report | report-iloader | wifi | check-session | doctor | status | renew | daily | shortcut | sync | repair-id NAME | log]")
        return 0
    return launcher.run(args)
