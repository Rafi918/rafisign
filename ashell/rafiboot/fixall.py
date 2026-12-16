"""RafiBoot 2.6.7: `rafiboot fix-all` — one command that repairs
everything repairable from the engine side, in order, and reports
in plain Arabic what was fixed and what still needs the user:

1. Session + seed + renewal (rafiboot.renew, unchanged): resumes the
   saved sign-in once, renews every app, plants a fresh seed.
2. Guest state read-back: the handover receipt/tombstone/skipped
   markers in the guest preferences, so a seed that was skipped
   (an old session remnant) is said out loud instead of failing
   silently every night. Markers only — never the seed itself.
3. Quota ledger cleanup: RafiSign's standalone ledger (its own
   preferences plist in its container) pruned against the apps
   actually installed on the iPhone (the device's own list, the
   one truth the app itself cannot query). Entries for apps that
   are gone, and self-identity entries, are removed; the counter
   is then recomputed and reported.
4. Automation: the nightly Shortcut automations live in iOS
   Shortcuts, which the engine cannot read — the report says so
   and names the two times to confirm, instead of claiming a
   check it did not do.

No password, no new sign-in, one resume per run (renew's own
boundary). Exit 0 when renewal succeeded and the ledger was
cleaned (or already clean); 1 otherwise.
"""

import plistlib
import time

from siboot import handoff
from siboot.device import services
from siboot.log import line as log

from rafiboot import payload, renew as renew_mod

LEDGER_KEY = "RafiSignStandaloneLedger"
SELF_IDS = {"com.kdt.livecontainer", "com.SideStore.SideStore"}
GUEST_PREFS = "Documents/SideStore/Library/Preferences/com.SideStore.SideStore.plist"
MARKERS = ("RafiBootHandoverImported.v1", "RafiBootHandoverFailed.v1",
           "RafiBootHandoverSkipped.v1")


def _rafisign_id(apps):
    for entry in apps:
        bid = entry.get("CFBundleIdentifier") or ""
        if bid == payload.BUNDLE_ID or bid.startswith(payload.BUNDLE_ID + "."):
            return bid
    return None


def _read_plist(afc, path):
    try:
        raw = afc.read_file(path, 4 << 20)
    except services.ServiceError:
        return {}
    try:
        d = plistlib.loads(raw) if raw else {}
    except Exception:
        return {}
    return d if isinstance(d, dict) else {}


def prune_ledger(entries, installed_ids):
    """(kept, removed_names): an entry survives only when its app is
    actually installed and it is not RafiSign itself or a built-in
    component (the counter's +1 is the host's own slot)."""
    kept, removed = [], []
    for e in entries:
        if not isinstance(e, dict):
            continue
        bid = e.get("bundleID") or ""
        if bid in installed_ids and bid not in SELF_IDS \
                and not bid.startswith(payload.BUNDLE_ID):
            kept.append(e)
        else:
            removed.append(e.get("name") or bid)
    return kept, removed


def reconcile_ledger(entries, apps, host_bid):
    """(kept, removed_names, added_names): prune as above, then add
    back every standalone app actually installed under our team
    (bundle id carrying the team's suffix, the host excluded) that
    the ledger lost — an old entry under a pre-suffix id prunes
    away, and without this the counter would promise a slot the
    installed app already holds."""
    installed_ids = {a.get("CFBundleIdentifier") for a in apps}
    kept, removed = prune_ledger(entries, installed_ids)
    suffix = host_bid[len(payload.BUNDLE_ID) + 1:] \
        if host_bid.startswith(payload.BUNDLE_ID + ".") else ""
    added = []
    if suffix:
        have = {e.get("bundleID") for e in kept}
        for a in apps:
            bid = a.get("CFBundleIdentifier") or ""
            if bid == host_bid or bid in have or not bid.endswith("." + suffix):
                continue
            name = a.get("CFBundleDisplayName") or a.get("CFBundleName") or bid
            kept.append({"bundleID": bid, "name": name,
                         "installedAt": time.time(), "state": "confirmed"})
            added.append(name)
    return kept, removed, added


def _quota(session, say):
    apps = services.installed_apps(session)
    installed_ids = {a.get("CFBundleIdentifier") for a in apps}
    bid = _rafisign_id(apps)
    if bid is None:
        say("الحصّة: ما لقينا رافي ساين على الآيفون")
        return False
    afc, whole = handoff._container(session, bid)
    try:
        path = handoff.vended("Library/Preferences/%s.plist" % bid, whole)
        if path is None:
            say("الحصّة: ما كدرنا نوصل لسجل رافي ساين")
            return False
        prefs = _read_plist(afc, path)
        entries = prefs.get(LEDGER_KEY)
        entries = entries if isinstance(entries, list) else []
        kept, removed, added = reconcile_ledger(entries, apps, bid)
        if added:
            say("الحصّة: رجّعنا للسجل (%s)" % "، ".join(added))
        if removed or added:
            def edit(d):
                d[LEDGER_KEY] = kept
            handoff.update_plist(afc, path, edit)
            say("الحصّة: شلنا %d من السجل (%s)"
                % (len(removed), "، ".join(removed)))
        used = 1 + len(kept)
        say("الحصّة هسه: مستعمل %d من 3 — باقي %d" % (used, max(0, 3 - used)))
        return True
    finally:
        afc.close()


def _guest_state(session, say):
    apps = services.installed_apps(session)
    bid = _rafisign_id(apps)
    if bid is None:
        return
    afc, whole = handoff._container(session, bid)
    try:
        path = handoff.vended(GUEST_PREFS, whole)
        prefs = _read_plist(afc, path) if path else {}
    finally:
        afc.close()
    receipt = prefs.get(MARKERS[0])
    tomb = prefs.get(MARKERS[1])
    skipped = prefs.get(MARKERS[2])
    def at(m, key):
        v = m.get(key) if isinstance(m, dict) else None
        return v if isinstance(v, (int, float)) else -1
    if isinstance(skipped, dict) and at(skipped, "at") >= at(receipt, "importedAt"):
        say("تنبيه: بذرة الدخول انرفضت (%s) — أكو بقايا جلسة قديمة"
            % (skipped.get("reason") or "؟"))
        say("افتح رافي ساين واضغط «صلّح كلشي» من الإصلاح، أو سجّل دخول SideStore مرة وحدة")
    elif isinstance(tomb, dict) and at(tomb, "at") > at(receipt, "importedAt"):
        say("تنبيه: زرع الدخول ما اكتمل (%s)" % (tomb.get("reason") or "؟"))
    elif isinstance(receipt, dict):
        say("دخول الضيف: مزروع ومستورد ✓")
    else:
        say("دخول الضيف: البذرة مزروعة — افتح رافي ساين مرة حتى تنستورد")


def fix_all(say, style, red):
    say("صلّح كلشي — نبدي")
    say("١) الجلسة والبذرة والتجديد:")
    code = renew_mod.renew(say, style, red)
    ok = code == 0
    app = renew_mod.RenewApp()
    try:
        session = app.device()
    except Exception as e:
        log("fix-all: no device session (%s)" % e)
        say("ما وصلنا للآيفون حتى نكمل الفحص — تأكد من LocalDevVPN")
        return 1
    try:
        say("٢) حالة دخول الضيف:")
        try:
            _guest_state(session, say)
        except Exception as e:
            log("fix-all: guest state unread (%s)" % e)
            say("ما كدرنا نقرأ حالة الضيف هالمرة")
        say("٣) تنظيف سجل الحصّة:")
        try:
            ok = _quota(session, say) and ok
        except Exception as e:
            log("fix-all: quota cleanup failed (%s)" % e)
            say("تنظيف الحصّة ما كمل هالمرة")
            ok = False
    finally:
        app.drop_session()
    say("٤) الأتمتة الليلية:")
    say("ما نكدر نقراها من هنا — تأكد من الاختصارات:")
    say("تجديد 03:30 وقطع VPN 03:35 مشغّلات")
    say("خلص الإصلاح" if ok else "خلص الإصلاح مع ملاحظات فوق")
    return 0 if ok else 1
