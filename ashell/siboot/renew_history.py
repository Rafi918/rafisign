"""Local-only daily dashboard. Keep app labels out of callback URLs and the journal."""
import json
import time

from . import state
from .log import redact

FILE = "renew-history.json"
LABEL = {"verified": "تجدد", "current": "صالح", "failed": "ما تأكد", "near_expiry": "قريب الانتهاء"}


def rows():
    try:
        items = json.loads(state.read_text(FILE))
    except (ValueError, TypeError):
        return []
    if not isinstance(items, list):
        return []
    return [item for item in items if isinstance(item, dict)
            and isinstance(item.get("run"), str)
            and all(type(item.get(k)) is int for k in ("verified", "total", "exit"))][:30]


def save(journal, outcome):
    row = {k: journal.get(k, 0) for k in ("run", "verified", "total", "exit", "cleanup")}
    if journal["phase"] != "complete":
        row["exit"] = 1
        row["interrupted"] = True
    apps = []
    for app in outcome.get("apps", []):
        if not isinstance(app, dict) or app.get("status") not in LABEL:
            continue
        name = " ".join(redact(str(app.get("name", ""))).split())[:80]
        expiry = app.get("expires")
        if type(expiry) is not int or not 0 < expiry < 253402300800:
            expiry = 0
        apps.append(dict(name=name, status=app["status"], expires=expiry))
    row["apps"] = apps
    history = [row] + [r for r in rows() if r["run"] != row["run"]][:29]
    state.write_private(state.path(FILE), json.dumps(history, ensure_ascii=False))


def snapshot():
    history = rows()
    latest = history[0] if history else {}
    return dict(running=bool(state.read_text("renew-start.txt").strip()), latest=latest,
                success=state.read_text("renew-success.txt")[:16], failure=state.read_text("renew-failure.txt")[:16])


def show(say, history=False):
    items = rows()
    if state.read_text("renew-start.txt").strip():
        say("آخر عملية بعدها ما اكتملت. النتائج أدناه تخص المحاولات السابقة.")
    if not items:
        say("ماكو سجل بعد. شغّل الاختصار أول مرة.")
        return 1
    for item in items if history else items[:1]:
        title = "انقطع" if item.get("interrupted") else "غير مكتمل" if item["exit"] else "مكتمل"
        if item.get("cleanup") in ("pending", "failed"):
            title += " · افحص فصل VPN"
        say("%s · %s · %d/%d" % (item["run"][:19], title, item["verified"], item["total"]))
        for app in item.get("apps", []):
            expiry = app["expires"]
            detail = LABEL[app["status"]]
            if expiry:
                left = int(expiry - time.time())
                detail += " · " + time.strftime("%Y-%m-%d %H:%M", time.localtime(expiry))
                detail += " · منتهي" if left <= 0 else " · %d يوم و%d ساعة" % (left // 86400, left // 3600 % 24)
                if left <= 172800:
                    detail += " ⚠"
            say("  " + app["name"] + " · " + detail)
    return 0
