"""Step 7's own writes, on the engine handover's shapes
(siboot.handoff: the app's container over house_arrest, a write read
back and compared before it's believed):

* `RafiBootHandover.json` — the single-sign-in seed (design:
  single-signin-handover.md §2.3, format version 1), placed in the
  guest's own Documents (`Documents/SideStore/Documents/` inside
  RafiSign's container, the same vend the pairing placement uses).
  The session token Apple returned, the team, and the very
  certificate RafiSign was signed with — and, by design, NO password
  and NO anisette adi.pb (the guest fetches its own anisette per
  session). RafiSign's import hook consumes it once and deletes it.
  The stock `Account.sideconf` channel is deliberately NOT used
  (design §2.4: its consumer prompts, and it carries no session).

* The anisette identity, re-asserted in the handed-over SideStore
  preferences after the engine's handover wrote them, so the values
  RafiSign pre-applies (payload.ANISETTE_*) are the ones in place
  whichever writer runs last — with one exception: a client info
  the engine already fixed (a Mac on 10.13 or later, spelled
  "Mac OS X": handoff.keeps_client_info) is left exactly as the
  engine left it. Until 2.6.4 this layer wrote a 10.12.6 identity
  over the engine's current-Mac fix, and the guest's sign-in hung
  on the identity Apple refuses; now payload pins the same current
  Mac the engine reports, and a kept identity is never overwritten.
"""

import base64
import json
import time
import uuid

from siboot import handoff, state
from siboot.device import services
from siboot.log import line as log
from siboot.sign import p12

from . import payload

SEED_NAME = "RafiBootHandover.json"
# Where the seed goes, guest-home relative (design §2.2): the guest's
# Documents inside the host container.
SEED_DIR = "Documents/SideStore/Documents/"


def seed_json(account, team, cert, udid, server):
    """The seed as a JSON string (format version 1, design §2.3).
    `account` is the engine's saved sign-in (apple.gsa.Account),
    `team` the portal team that signed, `cert` the certificate
    RafiSign was signed with. Field names and types are the design's;
    values are per-run and never logged."""
    data = p12.pkcs12(cert.der, cert.key, cert.machine_id, "rafiboot")
    doc = {
        "version": "1",
        "runId": uuid.uuid4().hex,
        "linkID": getattr(account, "link_id", "legacy"),
        "createdAt": int(time.time()),
        "email": (account.email or "").lower(),
        "adsid": account.adsid,
        "xcodeToken": account.xcode_token,
        "tokenExpires": int(account.xcode_expiry_ms // 1000) if account.xcode_expiry_ms else 0,
        "team": {"identifier": team.id, "name": team.name,
                 "type": "free" if team.free else "paid"},
        "certificate": {"p12Base64": base64.b64encode(data).decode(),
                        "p12Password": cert.machine_id,
                        "serial": cert.serial,
                        "expiresAt": int(getattr(cert, "expires", 0) or 0)},
        "anisetteServer": server,
        "deviceUDID": udid,
    }
    return json.dumps(doc, separators=(",", ":"))


def _assert_phase8(prefs):
    """The anisette values, in SideStore's preferences (cf. the engine's
    handoff.sidestore_anisette, with RafiSign's pinned client info).
    A client info the engine already fixed is kept, not overwritten:
    only an identity Apple refuses (older than 10.13, or spelled
    "macOS") is replaced, with payload's current Mac."""
    prefs["useOnDeviceAnisette"] = payload.ON_DEVICE_ANISETTE
    prefs["disableAnisetteRotation"] = not payload.ANISETTE_ROTATION
    prefs["menuAnisetteURL"] = payload.ANISETTE_SERVER
    saved = prefs.get("customAnisetteClientInfo")
    if not (isinstance(saved, str) and handoff.keeps_client_info(saved)):
        prefs["customAnisetteClientInfo"] = payload.ANISETTE_CLIENT_INFO
        prefs["customAnisetteUserAgent"] = payload.ANISETTE_USER_AGENT
    prefs["isPairingReset"] = False
    prefs["activePairingProtocol"] = "rppairing"


def place_seed(session, bundle_id, account, team, cert, udid, server, *, preserve_preferences=False):
    """Writes the seed into the just-installed app's container and
    re-asserts the anisette preferences. Raises on failure: the seed
    is the sign-in, and a silent miss would surface as a second
    sign-in on first launch."""
    afc, whole = handoff._container(session, bundle_id)
    try:
        path = handoff.vended(SEED_DIR + SEED_NAME, whole)
        if path is None:
            raise services.ServiceError("RafiSign's Documents can't be reached")
        body = seed_json(account, team, cert, udid, server)
        # Invalidate the previous receipt before transfer. A failed or interrupted
        # write must not leave an older import looking current.
        state.write_private(state.path("handover-run"), json.loads(body)["runId"])
        handoff.write_checked(afc, path, body.encode())
        log("handover: the sign-in seed is in place (%s)" % path)
        if preserve_preferences:
            return
        prefs = handoff.vended(
            "Documents/SideStore/Library/Preferences/com.SideStore.SideStore.plist", whole)
        if prefs:
            try:
                handoff.update_plist(afc, prefs, _assert_phase8)
            except Exception as e:
                # The seed is already written and is the sign-in;
                # a preferences miss must not cancel it.
                log("handover: the anisette preferences weren't set (%s); the seed stands" % e)
            else:
                log("handover: the anisette identity is set")
    finally:
        afc.close()


def cancel_pending(session, account):
    """Only cancel an unconsumed handover from this sign-in."""
    for entry in services.installed_apps(session):
        bid = entry.get("CFBundleIdentifier") or ""
        if bid != payload.BUNDLE_ID and not bid.startswith(payload.BUNDLE_ID + "."):
            continue
        afc, whole = handoff._container(session, bid)
        try:
            path = handoff.vended(SEED_DIR + SEED_NAME, whole)
            if not path:
                continue
            pending = json.loads(afc.read_file(path, 65536))
            if (pending.get("linkID", "legacy") == account.link_id
                    and pending.get("adsid") == account.adsid
                    and pending.get("email") == account.email.lower()):
                afc.remove(path)
        finally:
            afc.close()


def import_status(session, bundle_id):
    """Read guest evidence only. A receipt proves a past import, never
    a current Apple session. Match the latest local delivery when known.
    """
    from contextlib import closing
    import math
    import plistlib

    from siboot.app import saved_team
    from siboot.apple.gsa import Account

    unknown = "ما نكدر نأكد استيراد SideStore."
    try:
        stage = "فتح حاوية RafiSign"
        afc, whole = handoff._container(session, bundle_id)
        with closing(afc):
            stage = "فحص وجود ملف التسليم"
            # Probe existence without copying token or certificate bytes.
            path = handoff.vended(SEED_DIR + SEED_NAME, whole)
            try:
                handle = afc._fopen(path, services.READ)
            except services.ServiceError as exc:
                # Only AFC_E_OBJECT_NOT_FOUND at FILE_OPEN means absence.
                if str(exc) != "AFC error 8 (operation 0x%X)" % services.OP_OPEN:
                    return unknown + " تعذّر فحص وجود ملف التسليم."
            else:
                afc._fclose(handle)
                return "ملف التسليم بعده موجود. افتح SideStore داخل RafiSign وتأكد من الحساب."
            path = handoff.vended("Documents/SideStore/Library/Preferences/com.SideStore.SideStore.plist", whole)
            stage = "قراءة تفضيلات SideStore"
            prefs = plistlib.loads(afc.read_file(path, 4 << 20))

        stage = "تحليل سجل الاستيراد"
        events = []
        for kind in ("Failed", "Skipped", "Imported"):
            key = "RafiBootHandover%s.v1" % kind
            if key not in prefs:
                continue
            event = prefs[key]
            timestamp = event.get("importedAt" if kind == "Imported" else "at")
            if (type(timestamp) not in (int, float) or not math.isfinite(timestamp)
                    or not 0 < timestamp <= time.time() + 300):
                return unknown + " وقت سجل الاستيراد غير صالح."
            events.append((timestamp, kind, event))
        if not events:
            return unknown + " ما لقينا سجل استيراد بالتفضيلات."
        when, kind, event = max(events, key=lambda item: item[0])
        if sum(item[0] == when for item in events) != 1:
            return unknown + " أكثر من نتيجة بنفس الوقت."
        if kind == "Failed":
            return "آخر سجل بـ SideStore يبيّن رفض الاستيراد."
        if kind == "Skipped":
            if event.get("reason") == "guest-signed-out":
                return "آخر سجل بـ SideStore يبيّن تخطّي الاستيراد بعد تسجيل الخروج."
            return "آخر سجل بـ SideStore يبيّن تخطّي الاستيراد."
        stage = "مطابقة الحساب والفريق"
        account, team = Account.load(), saved_team()
        if account and account.link_id in ("", "legacy"):
            # Legacy link IDs are shared. Only correlate a delivery, never
            # assert identity or treat this as a verified account.
            run = event.get("runId")
            if (account.link_id == "legacy" and event.get("linkID") == "legacy"
                    and team and team[0] and event.get("team") == team[0]
                    and isinstance(run, str) and len(run) == 32
                    and all(c in "0123456789abcdef" for c in run)
                    and state.read_text("handover-run").strip() == run):
                return ("إيصال استيراد SideStore يطابق آخر تسليم وفريق التوقيع. "
                        "الربط قديم، ما نكدر نأكد هوية الحساب أو صلاحية الجلسة.")
            return unknown + " الحساب محفوظ بدون معرّف ربط حديث وما ثبت تطابق آخر تسليم."
        if (not account or not team
                or event.get("linkID") != account.link_id or event.get("team") != team[0]
                or not isinstance(event.get("runId"), str) or not event["runId"].strip()):
            return unknown + " بيانات الربط أو الفريق أو رقم التسليم ناقصة أو ما تطابقت."
        stage = "مطابقة آخر تسليم"
        if state.read_text("handover-run").strip() == event["runId"]:
            return "✓ تأكد استيراد آخر تسليم بنفس الحساب والفريق. ما اختبرنا صلاحية الجلسة."
        return "أكو إيصال استيراد سابق لنفس الحساب والفريق. آخر تسليم وصلاحية الجلسة مو مؤكّدين."
    except Exception:
        # No raw AFC errors, plist contents or identifiers in diagnostics.
        return unknown + " تعذّر " + stage + "."
