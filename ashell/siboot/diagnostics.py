"""Shareable diagnostics. Never export log lines, plist content, URLs or device identifiers."""
import json
import os
import sys
import threading
import time

from . import VERSION, http, maintenance, state, v3
from .apple import anisette, gsa
from .device import session
from .pairing import flow


def server_label(url):
    if not url:
        return "auto"
    return url.removeprefix("https://") if url in anisette.SERVERS else "custom"


def token_state(account):
    if not account:
        return "no readable account"
    if not account.xcode_token:
        return "missing"
    if account.xcode_expiry_ms <= 0:
        return "expiry unknown"
    if account.xcode_expiry_ms <= time.time() * 1000:
        return "expired"
    return "fresh by clock" if account.token_fresh() else "under 10 minutes"


def renewal_summary():
    if state.read_text("renew-start.txt").strip():
        return "interrupted or active"
    item = json.loads(state.read_text("renew-journal.json") or "{}")
    if item.get("phase") != "complete":
        return "no complete v3 journal"
    counts = [item.get(k) for k in ("verified", "total")]
    if not all(type(v) is int and 0 <= v <= 10000 for v in counts):
        return "unknown counts"
    return "%s, verified %d/%d" % ("success" if item.get("exit") == 0 else "failed", *counts)


def provisioning_probe(server, record):
    """Verify the public upgrade and greeting only. Do not answer identity requests."""
    if server not in anisette.SERVERS:
        raise ValueError("Built-in server required")
    try:
        ws = http.websocket("wss://" + server.removeprefix("https://") + "/v3/provisioning_session",
                            timeout=6, mark=record)
        try:
            message = json.loads(ws.next_text(3) or "{}")
            ready = isinstance(message, dict) and message.get("result") == "GiveIdentifier"
        finally:
            ws.close()
    except (ValueError, OSError, http.HttpError) as error:
        record("WebSocket probe: " + v3.reason(error))
        return False
    record("WebSocket greeting OK" if ready else "unexpected WebSocket greeting")
    return ready


def report(say, diagnostic_server=None):
    from .app import saved_team
    name = "RafiBoot-report.txt"
    path = os.path.join(os.path.dirname(state.home()), name)
    start = time.monotonic()
    lines = ["RafiBoot %s | Python %d.%d | %s UTC" %
             (VERSION, *sys.version_info[:2], time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime()))]
    lock = threading.Lock()
    closed = False

    def record(message):
        with lock:
            if not closed:
                lines.append("+%.2fs  %s" % (time.monotonic() - start, message))

    def field(label, read):
        try:
            value = read()
        except Exception:
            value = "unavailable"
        record("%s = %s" % (label, value))

    def check():
        field("pairing record", lambda: flow.load_record() is not None)
        field("device route", lambda: {None: "echo OK", session.NO_WIFI: "no Wi-Fi IPv4",
              session.NO_VPN: "no VPN echo"}.get(session.route(), "unknown"))
        field("signing token", lambda: token_state(gsa.Account.load()))
        field("team saved", lambda: bool(saved_team()))
        field("selected server", lambda: server_label(anisette.chosen()))
        field("saved server", lambda: server_label(gsa.saved_route()[0]) if gsa.saved_route() else "none")
        field("last renewal", renewal_summary)
        if diagnostic_server:
            record("temporary test only = " + server_label(diagnostic_server))
        say("فحص الاتصال العام…")
        public_ok = v3.wifi(record, diagnostic_server=diagnostic_server) == 0
        if diagnostic_server and not provisioning_probe(diagnostic_server, record):
            record("provisioning unavailable; session check skipped")
            return 1
        if not public_ok:
            record("public check incomplete; session check skipped")
            return 1
        say("فحص الجلسة والفريق بدون تثبيت…")
        return v3.check_session(record, progress=record, diagnostic_server=diagnostic_server)

    say("جاري تجهيز تقرير آمن. خلّي a-Shell مفتوح.")
    try:
        state.write_private(path, lines[0] + "\nINCOMPLETE\n")
        try:
            result = maintenance.run("report", check, record)
        except Exception:
            record("diagnostic stopped; no exception text exported")
            result = 1
        with lock:
            closed = True
            lines.append("session and team verified" if result == 0 else "session or team not verified")
            state.write_private(path, "\n".join(lines) + "\n")
    except OSError:
        say("تعذّر حفظ التقرير. لا ترسل ملف قديم.")
        return 1
    say("انحفظ التقرير داخل ملفات a-Shell باسم " + name)
    say("تأكدت الجلسة والفريق" if result == 0 else "ما تأكدت الجلسة والفريق. تفاصيل الفحص بالملف.")
    return result
