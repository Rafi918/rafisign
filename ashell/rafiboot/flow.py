"""The 7 steps, in order — the same pipeline the rootshell core ran
(CORE.md is the authority for what each step does), titled in Arabic
for RafiSign's students, each calling the engine's real entry points
(the vendored `siboot` package: pairing, device, apple, install,
handoff). The steps drive the App (rafiboot.app.RafiApp), which
provides the page's questions, the status/progress lines and the
kept device/Apple sessions — the engine App's machinery, as
upstream's own install run drives it.

Failure rule, unchanged from CORE.md: a failure is a failure with a
named step — never silent, never a fake success.
"""

import os
import time

from siboot import catalog, handoff, install
from siboot.apple import portal as portal_mod
from siboot.device import services, session as session_mod
from siboot.log import line as log
from siboot.pairing import flow as pairing_flow
from siboot.sign import bundle, p12

from . import handover, payload

# (key, Arabic title) — the page's step list, CORE.md's order.
STEP_TITLES = [
    ("preflight", "فحص الاتصال وتنزيل RafiSign"),
    ("pair", "إقران الآيفون"),
    ("connect", "الاتصال عبر LocalDevVPN"),
    ("signin", "تسجيل الدخول بحساب Apple"),
    ("sign", "توقيع RafiSign"),
    ("install", "التثبيت"),
    ("finish", "تسليم الإقران والشهادة"),
]

DEVMODE_OFF = "وضع المطوّر مطفأ."


def _download_payload(app):
    """The payload on this iPhone, checked against its pin: the kept
    copy when it's already the pinned build, else a fresh download.
    Engine: siboot.catalog.fetch (which returns the SHA-256 it got)."""
    if app.ipa_path and os.path.isfile(app.ipa_path):
        return app.ipa_path
    dest = os.path.join(catalog.downloads_dir(), payload.KEPT_NAME)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    if os.path.isfile(dest) and catalog.hash_file(dest) == payload.IPA_SHA256:
        log("flow: the kept RafiSign is the pinned build")
        app.ipa_path = dest
        return dest
    part = dest + ".part"
    app.status("تنزيل RafiSign")
    try:
        _, sha = catalog.fetch(payload.IPA_URL, part, lambda done, total: app.progress(
            "تنزيل RafiSign · %d من %d MB" % (done // 1000000, total // 1000000),
            done * 100 // max(total, 1)))
    except catalog.CatalogError as e:
        raise app_failure("تعذّر تنزيل RafiSign (%s)." % e)
    if sha != payload.IPA_SHA256:
        try:
            os.remove(part)
        except OSError:
            pass
        raise app_failure("التنزيل لا يطابق بصمة RafiSign المنشورة. أعد المحاولة بعد قليل.")
    os.replace(part, dest)
    app.ipa_path = dest
    return dest


def app_failure(message, guide=None):
    from siboot import app as app_mod
    return app_mod.Failure(message, guide)


def step1_preflight_and_download(app):
    """1 · فحص الاتصال وتنزيل RafiSign — internet, LocalDevVPN, this
    iPhone; the IPA downloaded (or the kept copy reused) and verified
    against payload.IPA_SHA256 before anything signs. Where
    LocalDevVPN isn't connected yet, the download comes first (iOS
    runs one VPN at a time), then the guide asks for it — upstream's
    order."""
    from siboot import app as app_mod
    app.set_step("preflight", app_mod.ACTIVE)
    app.status("فحص الاتصال وتنزيل RafiSign")
    why = session_mod.route()
    with app.lock:
        app.i["device"]["vpn"] = why is None
    if why == session_mod.NO_VPN:
        _download_payload(app)
        app.set_step("preflight", app_mod.WAITING)
        if not app.guide("فعّل LocalDevVPN", ["افتح LocalDevVPN واضغط Connect.",
                                              "ارجع واضغط متابعة."], [], "متابعة"):
            raise app_mod.Cancelled("أُلغي التثبيت.")
        app.set_step("preflight", app_mod.ACTIVE)
        why = session_mod.route()
        with app.lock:
            app.i["device"]["vpn"] = why is None
    if why is not None:
        raise app_failure(why, {"title": "فعّل LocalDevVPN", "action": None, "steps": [
            "اتصل بالواي فاي.", "افتح LocalDevVPN واضغط Connect.", "اضغط تثبيت من جديد."]})
    _download_payload(app)
    app.set_step("preflight", app_mod.DONE)


def step2_pairing(app):
    """2 · إقران الآيفون — the RPPairing pairable host (the engine's
    advertised name is its own: Settings shows “Pair with siboot”),
    announced as unicast UDP to port 5353 of the phone's own
    addresses, re-sent every second while waiting. A saved pairing
    is verified and reused. True when this run paired just now."""
    from siboot import app as app_mod
    if pairing_flow.load_record() is not None:
        app.set_step("pair", app_mod.DONE)
        return False
    app.set_step("pair", app_mod.WAITING)
    app.pair_now()
    app.set_step("pair", app_mod.DONE)
    return True


def step3_tunnel(app, paired_now):
    """3 · الاتصال عبر LocalDevVPN — the CoreDevice tunnel up and
    verified; Developer Mode checked on the device."""
    from siboot import app as app_mod
    app.set_step("connect", app_mod.ACTIVE)
    app.status("فتح الاتصال بالجهاز")
    session, last = None, None
    # An iPhone paired just now starts its pairing service then:
    # looked for again a few times (upstream's run does the same).
    # A saved pairing earns the same patience for a NoRoute: the
    # tunnel can drop the first knocks while a-Shell comes back to
    # the foreground (the engine's own route check retries for
    # exactly this), and one silent scan is not a verdict.
    for attempt in range(3):
        if attempt:
            time.sleep(4)
            app.check_cancel()
            app.status("إعادة محاولة الاتصال بالجهاز")
        try:
            session = app.device()
            last = None
            break
        except (session_mod.OpenError, app_mod.NotPairedYet) as e:
            last = e
            if not paired_now and not isinstance(e, session_mod.NoRoute):
                break
    if last is not None:
        if isinstance(last, session_mod.NotPaired) and not paired_now:
            # The saved pairing is refused: forget it and pair again.
            log("flow: the iPhone no longer takes the saved pairing; pairing again")
            try:
                os.remove(pairing_flow.record_path())
            except OSError:
                pass
            app.set_step("connect", app_mod.PENDING)
            return step3_tunnel(app, step2_pairing(app))
        if isinstance(last, session_mod.NoRoute):
            raise app_failure(str(last))
        raise app_failure("تعذّر الوصول إلى هذا الآيفون (%s). تأكد من LocalDevVPN وحاول مجدداً." % last)
    with app.lock:
        devmode = app.i["device"]["devmode"]
    if devmode is False:
        raise app_failure(DEVMODE_OFF, {"title": "فعّل وضع المطوّر", "action": [
            "إظهار وضع المطوّر في الإعدادات", "devmode_show"], "steps": [
            "فعّل الإعدادات › الخصوصية والأمان › وضع المطوّر.",
            "الآيفون يعيد التشغيل. افتح قفله واضغط تفعيل.",
            "اكتب rafiboot في a-Shell وثبّت من جديد."]})
    app.set_step("connect", app_mod.DONE)
    return session


def step4_sign_in(app):
    """4 · تسجيل الدخول بحساب Apple — GrandSlam + 2FA through the
    engine, with the anisette server rafiboot pinned at start
    (payload.ANISETTE_SERVER). The session Apple returns is kept —
    never the password. The team is asked only if Apple lists more
    than one."""
    from siboot import app as app_mod
    app.set_step("signin", app_mod.ACTIVE)
    apple = app.apple()
    team = app.team(apple)
    app.set_step("signin", app_mod.DONE)
    return apple, team


def step5_sign(app, apple, team):
    """5 · توقيع RafiSign — the device and App IDs registered on the
    team, the combined IPA signed as the engine signs LiveContainer
    + SideStore (app group preserved, Increased Memory Limit off —
    the engine's own rule for this build)."""
    from siboot import app as app_mod
    app.set_step("sign", app_mod.ACTIVE)
    record = pairing_flow.load_record()
    ctx = app.context(apple, team)
    try:
        sh = install.shared(ctx)
        prepared = install.sign(ctx, sh, app.ipa_path, catalog.LIVECONTAINER, record)
    except (install.InstallError, portal_mod.PortalError, bundle.BundleError, p12.P12Error) as e:
        raise app_mod.sign_failure(e)
    app.set_step("sign", app_mod.DONE)
    return sh, prepared


def step6_install(app, session, prepared):
    """6 · التثبيت — AFC /PublicStaging upload + installation_proxy
    install, over the tunnel."""
    from siboot import app as app_mod
    app.set_step("install", app_mod.ACTIVE)
    app.check_cancel()
    try:
        install.install(session, prepared, lambda stage, pct: app.progress(
            "%s %d%%" % ("الرفع" if stage == "Uploading" else "التثبيت", pct), pct))
    except install.InstallError as e:
        raise app_failure(str(e))
    app.set_step("install", app_mod.DONE)


def step7_handover(app, session, apple, team, sh, prepared):
    """7 · تسليم الإقران والشهادة — the pairing + anisette settings
    into RafiSign's container (the engine's handover, pairing only:
    the stock Account.sideconf is not placed — design §2.4), then
    RafiSign's own sign-in seed (rafiboot.handover: the session, the
    team, the very certificate it was signed with; no password),
    then the install verified in the device's apps lookup."""
    from siboot import app as app_mod
    app.set_step("finish", app_mod.ACTIVE)
    app.status("تسليم الإقران والشهادة وتسجيل الدخول")
    notes = []
    record = pairing_flow.load_record()
    signed = handoff.Signed(prepared.info, prepared.source,
                            prepared.sidestore_executable or prepared.executable)
    try:
        handed = handoff.hand_over(session, catalog.LIVECONTAINER, prepared.bundle_id,
                                   record, signed, None)
        notes += handed.notes
    except Exception as e:
        raise app_failure("RafiSign ثُبّت، لكن تعذّر تسليم ملف الإقران (%s). ثبّت من جديد ليتم التسليم." % e)
    gs, account = apple
    with gs.anisette_lock:
        server = gs.anisette.server
    with app.lock:
        udid = app.i["device"]["udid"]
    try:
        handover.place_seed(session, prepared.bundle_id, account, team, sh.cert, udid, server)
    except Exception as e:
        raise app_failure("RafiSign ثُبّت وتم تسليم الإقران، لكن تعذّر تسليم تسجيل الدخول (%s). "
                          "عند أول فتح سجّل دخولك مرة واحدة." % e)
    try:
        on_device = [a.get("CFBundleIdentifier") for a in services.installed_apps(session)]
    except Exception:
        on_device = []
    if prepared.bundle_id not in on_device:
        raise app_failure("RafiSign ثُبّت لكنه لا يظهر في قائمة تطبيقات الجهاز.")
    first = all(e.team != team.id for e in install.installed())
    install.remember(install.Installed(
        bundle_id=prepared.bundle_id, original_id=prepared.original_id, name=prepared.name,
        version=prepared.version, build=catalog.LIVECONTAINER, channel=catalog.STABLE,
        ipa=app.ipa_path, team=team.id, cert_serial=prepared.cert_serial,
        expires=prepared.expires, installed_at=install.now()))
    app.set_step("finish", app_mod.DONE)
    lc_certificate = None
    try:
        lc_certificate = app_mod.livecontainer_certificate_url(
            p12.pkcs12(sh.cert.der, sh.cert.key, sh.cert.machine_id, "rafiboot"), sh.cert.machine_id)
    except Exception as e:
        log("flow: no certificate link for LiveContainer: %s" % e)
    return {"title": "RafiSign ثُبّت", "notes": notes, "trust": first,
            "open": "livecontainer://", "lc_certificate": lc_certificate}


def run_steps(app):
    """All 7 steps in order; a Failure stops the run named (the App
    shows which step it stopped at)."""
    step1_preflight_and_download(app)
    paired_now = step2_pairing(app)
    session = step3_tunnel(app, paired_now)
    apple, team = step4_sign_in(app)
    sh, prepared = step5_sign(app, apple, team)
    step6_install(app, session, prepared)
    return step7_handover(app, session, apple, team, sh, prepared)
