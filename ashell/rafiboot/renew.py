"""RafiBoot 2.6.4: `rafiboot renew` — the renewal, in the engine.

The guest inside RafiSign holds only an Xcode token, and when it dies
the guest needs a whole sign-in again — the one that hangs. The
engine holds the GrandSlam session itself, so it mints a fresh token
with no password and no second factor (apple.gsa.resume), and its
refresh already renews every app it installed (siboot.app.App.refresh:
a new profile, or signed again from the kept IPA). This command is
that refresh without the page — one Arabic line per app, a summary,
an exit code a Shortcut can read — plus the two things the page's
refresh doesn't do:

* apps the engine didn't install (the guest installed them, say) are
  renewed too, but only when a profile on the iPhone proves they are
  signed with the very certificate the engine signs with, under this
  team, for exactly their bundle id. Those get the quick refresh
  only (a new profile, install.refresh_profile): no IPA is kept for
  them, so nothing is ever re-signed here, and an app signed with
  another certificate is skipped with a line, never touched. They
  are not written into the registry either — the scan finds them
  again on every run, and a registry entry without an IPA would
  only fail louder later.
* after RafiSign itself renews, a fresh sign-in seed is planted in
  its container again (rafiboot.handover.place_seed, the install
  run's own path), with a token minted for the occasion when resume
  didn't just mint one — so the guest stays signed in without ever
  signing in itself. A seed that can't be planted (the app gone,
  house_arrest refusing) is a warning line, never a failed renewal:
  the renewal already happened.

The boundaries, honestly: no new sign-in ever happens here. The
token comes from the saved GrandSlam session only; when that session
is dead the command stops with one Arabic line asking for one
sign-in on the rafiboot page, and when Apple is limiting sign-ins
(429) it stops at once and says wait — the saved session is resumed
exactly once per run, and a failure is remembered, never retried.
Nothing here waits for the keyboard either: a Shortcut runs it
(Set VPN, wait, Execute Command), so every question the flow could
ask is declined and reported instead. And a-Shell must be in front
while it runs, as with everything: iOS stops it in the background.
"""

import os
import shlex
import time

from siboot import app as app_mod, install
from siboot.apple import gsa, portal
from siboot.device import services, session as session_mod
from siboot.log import line as log
from siboot.pairing import flow
from siboot.sign import bundle

from rafiboot import handover, payload

VPN_LINE = "شغّل LocalDevVPN وارجع جرّب التجديد"
NO_PAIRING_LINE = "ما عندنا اقتران محفوظ على هذا الآيفون — افتح rafiboot وسوّي الإعداد أول مرة"
NO_ROUTE_LINE = "ما وصلنا للآيفون — تأكد إنك على الواي فاي وإن LocalDevVPN مشتغل، وجرّب مرة ثانية"
DEAD_LINE = "تسجيل الدخول المحفوظ ما اشتغل — افتح rafiboot ← الإعدادات ← تحديث جلسة Apple، وبعدين جرّب التجديد"
THROTTLED_LINE = "أبل محدّدة تسجيل الدخول هسه — انتظر شوية وجرّب بعدين، وكل محاولة تطوّل الانتظار"
TEAM_LINE = "ما كدرنا نختار فريق التوقيع من هنا — افتح rafiboot مرة وحدة واختاره، وبعدين جدّد من هنا"
FAILED_LINE = "ما صار تجديد — السبب: %s"
NO_SEED_LINE = "تنبيه: ما انزرعت بذرة دخول جديدة هالمرة — جلسة SideStore تبقى على التوكن القديم"
NOTHING_LINE = "ما لقينا تطبيقات تتجدد على هذا الآيفون"
EMPTY_REGISTRY_LINE = "ما عندنا تطبيقات مسجلة بسجل rafiboot — نفحص الباقي على الآيفون"
SCAN_WARNING_LINE = "تحذير: ما كدرنا نفحص بقية التطبيقات على الآيفون هالمرة"
SEED_OK_LINE = "أرسلنا ملف الدخول إلى RafiSign — افتح SideStore للتأكد من استيراده"
SEED_WARNING_LINE = "تحذير: التجديد نجح، بس ما كدرنا نحدّث تسجيل دخول رافي ساين من الداخل هالمرة"
SEED_SKIPPED_LINE = "رافي ساين نفسه ما تجدد هالمرة، فما حدّثنا تسجيل دخوله من الداخل"


class _Dead(Exception):
    """The saved GrandSlam session didn't resume: one sign-in on the
    page is the road, never a password here."""


class _Network(_Dead):
    """A transport failure does not prove the account expired."""


class _SessionCheckFailed(Exception):
    """An unexpected local failure says nothing about credential validity."""

    def __str__(self):
        return "تعذّر فحص الجلسة داخل RafiBoot. لا تسجّل خروج. " + self.args[0]


class _Throttled(Exception):
    """Apple is limiting sign-ins (429): stop at once, wait, no retry."""


class RenewApp(app_mod.App):
    """The engine's app with a terminal for a page and a saved session
    for a sign-in: every popup is declined (a Shortcut can't answer
    one), the status and progress lines go to the log, and apple()
    resumes the saved GrandSlam session exactly once — a failure is
    remembered and re-raised, so nothing in the run asks Apple twice.
    """

    def __init__(self):
        super().__init__()
        self.automated = False
        self._apple_error = None
        self.minted = False     # resume minted a fresh token this run

    def ask(self, kind, title, message="", options=(), steps=(), notes=(), button="", email="", explain=None):
        log("renew: the %s popup belongs to the rafiboot page; declining" % kind)
        return None

    def status(self, text):
        log("renew: %s" % text)

    def progress(self, text, pct):
        log("renew: %s %d%%" % (text, pct))

    def portal(self, apple):
        service = super().portal(apple)
        if self.automated:
            # A later 1100 or failed service call cannot clear the on-disk token.
            service.persist = False
        return service

    def _daily_session(self, saved):
        route, team = gsa.saved_route(), app_mod.saved_team()
        if not route or not team:
            raise app_mod.Cancelled()

        # resume passes only the session and account. Compare against the
        # original snapshot so a replacement must pass listTeams before save.
        original = saved.xcode_token, saved.xcode_expiry_ms
        fresh = bool(saved.xcode_token and saved.token_fresh())

        def verify(gs, account):
            if account.adsid != saved.adsid or app_mod.saved_team() != team:
                raise gsa.Cancelled()
            if not fresh or (account.xcode_token, account.xcode_expiry_ms) != original:
                teams = portal.Portal(gs, account, persist=False, allow_refresh=False).teams()
                if not any(t.id == team[0] for t in teams):
                    raise gsa.Cancelled()

        pair = gsa.resume(recovery_route=route, verify_team=verify)
        pair[0].route_locked = True
        return pair

    def apple(self):
        with self.apple_lock:
            if self.apple_pair is not None:
                return self.apple_pair
            if self._apple_error is not None:
                raise self._apple_error
            saved = gsa.Account.load()
            if saved is None:
                self._apple_error = _Dead()
                raise self._apple_error
            try:
                pair = self._daily_session(saved) if self.automated else gsa.resume()
            except (gsa.Cancelled, app_mod.Cancelled):
                self._apple_error = app_mod.Cancelled()
                raise self._apple_error
            except Exception as e:
                log("renew: the saved sign-in didn't resume (%s)" % type(e).__name__)
                if not isinstance(e, (gsa.LoginError, portal.SignInRequired)) and not gsa._is_transport_error(e):
                    if not isinstance(e, RuntimeError) or self.automated:
                        self._apple_error = _SessionCheckFailed(type(e).__name__)
                        raise self._apple_error from e
                if isinstance(e, gsa.ActionUnavailable):
                    self._apple_error = e
                    raise
                self._apple_error = _Throttled() if isinstance(e, gsa.Stop) or "limiting" in str(e) else _Dead()
                if isinstance(e, (gsa.ResumeTimeout, gsa.SignInNetworkError)) or gsa._is_transport_error(e):
                    if not isinstance(self._apple_error, _Throttled):
                        self._apple_error = _Network()
                raise self._apple_error
            self.minted = pair[1].xcode_expiry_ms != saved.xcode_expiry_ms
            self.apple_pair = pair
            with self.lock:
                self.i["account"]["email"] = pair[1].email
            return pair


def _text(d, k):
    v = d.get(k) if isinstance(d, dict) else None
    return v if isinstance(v, str) else ""


def _same_certificate(entry, profiles, team, sh):
    """Whether a profile on the iPhone proves this app is signed with
    the certificate the engine signs with, under this team, for
    exactly its bundle id (no wildcard): the only apps the extension
    may renew. Anything less certain is skipped, never guessed."""
    bid = _text(entry, "CFBundleIdentifier")
    wanted = "%s.%s" % (team.id, bid)
    if _text(entry.get("Entitlements"), "application-identifier") != wanted:
        return False
    for p in profiles:
        if _text(p.get("Entitlements"), "application-identifier") != wanted:
            continue
        teams = p.get("TeamIdentifier")
        ours = team.id in teams if isinstance(teams, list) else teams == team.id
        if not ours:
            continue
        if any(c == sh.cert.der for c in p.get("DeveloperCertificates") or []):
            return True
    return False


def _profile_problem(live, profiles, team, sh):
    """Profile-only refresh eligibility. A profile lists allowed certs,
    not necessarily a singleton or the actual signer of the executable.
    Never break a tie between conflicting current profiles by list order.
    """
    bid = _text(live, "CFBundleIdentifier")
    wanted = team.id + "." + bid
    if (not bid or "*" in bid or live.get("ProfileValidated") is not True
            or live.get("SignerIdentity") == "Apple iPhone OS Application Signing"
            or _text(live.get("Entitlements"), "application-identifier") != wanted):
        return "توقيع التطبيق على الآيفون أو فريقه ما يطابق الحساب."
    matches = [p for p in profiles if _text(p.get("Entitlements"), "application-identifier") == wanted]
    if not matches:
        return "ما لقينا ملف توقيع لنفس معرّف التطبيق والفريق على الآيفون."
    now = time.time()
    current = []
    for p in matches:
        expiry = install._unix(p.get("ExpirationDate"))
        if not expiry:
            return "تعذّر قراءة تاريخ انتهاء أحد ملفات التوقيع."
        if expiry > now:
            current.append(p)
    # When all have expired, only unanimous matching history can be used.
    candidates = current or matches
    compatible = 0
    for p in candidates:
        certs = p.get("DeveloperCertificates")
        if (not isinstance(certs, list) or not certs
                or not all(isinstance(c, bytes) and c for c in certs)):
            return "قائمة شهادات ملف التوقيع ناقصة."
        if _same_certificate(live, [p], team, sh):
            compatible += 1
    if compatible != len(candidates):
        kind = "سارية" if current else "منتهية"
        return "ملفات توقيع %s متطابقة مع الفريق والشهادة %d من %d. ما غيّرنا التطبيق." % (
            kind, compatible, len(candidates))
    return None


def _profiles(session):
    for blob in services.profiles(session):
        try:
            yield bundle.profile_plist(blob)
        except bundle.BundleError:
            log("renew: skipped unreadable profile")


def _ensure_id(ctx, sh, team, bid, name):
    """Only after matching the device profile, app entitlement, team and certificate."""
    if any(a.identifier == bid for a in sh.app_ids):
        return
    if not bid or "*" in bid:
        raise install.InstallError("معرّف التطبيق غير محدد")
    if team.free and len(sh.app_ids) >= portal.FREE_APP_IDS:
        raise install.InstallError("وصلت حد معرّفات Apple الأسبوعي")
    restored = ctx.portal.add_app_id(team.id, bid, name)
    if restored.identifier != bid:
        raise install.InstallError("المعرّف المستلم مختلف، توقفنا")
    sh.app_ids.append(restored)


def _unregistered(session, ctx, sh, team, registered, report, repair_missing=False, prepare=None):
    """Renews the sideloaded apps the registry doesn't know, when a
    profile proves they carry this certificate (see _same_certificate):
    the quick refresh only, no re-signing without an IPA. False when
    the iPhone's apps couldn't even be listed."""
    try:
        apps = services.installed_apps(session)
    except Exception as e:
        log("renew: the iPhone's apps couldn't be listed (%s)" % e)
        return False
    try:
        profiles = list(_profiles(session))
    except Exception as e:
        log("renew: no profiles to check against (%s)" % e)
        return False
    for entry in apps:
        if entry.get("ProfileValidated") is not True:
            continue
        if _text(entry, "SignerIdentity") == "Apple iPhone OS Application Signing":
            continue
        bid = _text(entry, "CFBundleIdentifier")
        if not bid or bid in registered:
            continue
        name = app_mod.display_name(entry)
        if not _same_certificate(entry, profiles, team, sh):
            report(name, bid, None, "another-certificate")
            continue
        if repair_missing:
            problem = _profile_problem(entry, profiles, team, sh)
            if problem:
                report(name, bid, False, problem)
                continue
        synthetic = install.Installed(bundle_id=bid, name=name, team=team.id, cert_serial=sh.cert.serial)
        try:
            # Explicit daily mode only. The exact ID, team and certificate
            # have been checked against a profile from this phone above.
            if prepare:
                expiry = prepare(ctx, sh, entry, profiles, name)
                if expiry:
                    report(name, bid, True, expiry)
                    continue
            elif repair_missing:
                _ensure_id(ctx, sh, team, bid, name)
            report(name, bid, True, install.refresh_profile(ctx, session, sh, synthetic))
        except install.RefreshNeedsSigning as error:
            report(name, bid, False, "%s. جرّب rafiboot repair-id %s" % (error, shlex.quote(name)))
        except Exception as e:
            report(name, bid, False, str(e))
    return True


def _seed(app, session, apple, team, sh, results, say, *, automated=False):
    """Plants a fresh sign-in seed in RafiSign again, when RafiSign
    itself renewed this run (so the certificate in the seed is the
    one it is signed with). The token is minted for the occasion
    when resume didn't just mint one. A miss is a warning line: the
    renewal stands either way."""
    host_ids = (payload.BUNDLE_ID, install.new_identifier(payload.BUNDLE_ID, team.id))
    rafisign = next((bid for _name, bid, ok, _detail in results
                     if ok is True and bid in host_ids), None)
    if automated and rafisign is None:
        say(SEED_SKIPPED_LINE)
        return False
    if rafisign is None:
        # With no successful installation this run, require proof
        # that the installed host uses our team and certificate.
        try:
            profiles = list(_profiles(session))
            hosts = [e["CFBundleIdentifier"] for e in services.installed_apps(session)
                     if _text(e, "CFBundleIdentifier") in host_ids
                     and _same_certificate(e, profiles, team, sh)]
            if len(hosts) == 1:
                rafisign = hosts[0]
        except Exception as e:
            log("renew: RafiSign lookup for seeding failed (%s)" % e)
    if rafisign is None:
        say(SEED_SKIPPED_LINE)
        return False
    gs, account = apple
    try:
        if not app.minted and not automated:
            try:
                gsa.app_token(gs, account)
            except Exception as e:
                # Apple can refuse the extra mint (-22411) while the
                # saved token is still valid: plant with that token.
                # But NEVER plant an expired saved token as if fresh
                # (2026-12-17: planted all day, guest -1 all day).
                if not account.token_fresh():
                    log("renew: token mint failed (%s) and the saved token is EXPIRED; not planting" % e)
                    say("تنبيه: التوكن المحفوظ منتهي وما كدرنا نصكّ واحد جديد — ما زرعنا بذرة")
                    return False
                log("renew: the fresh token wasn't minted (%s); saved token still fresh, planting with it" % e)
            else:
                try:
                    account.save()
                except OSError:
                    pass
        if not account.xcode_token or not account.token_fresh():
            say("تنبيه: التوكن منتهي — ما زرعنا بذرة دخول")
            return False
        with gs.anisette_lock:
            server = gs.anisette.server
        with app.lock:
            udid = app.i["device"]["udid"]
        args = (session, rafisign, account, team, sh.cert, udid, server)
        if automated:
            handover.place_seed(*args, preserve_preferences=True)
        else:
            handover.place_seed(*args)
    except Exception as e:
        log("renew: the fresh seed wasn't planted (%s)" % e)
        say(SEED_WARNING_LINE)
        return False
    say(SEED_OK_LINE)
    return True


def _repair_id(name, session, ctx, sh, say):
    """Opt-in only. Never guess a bundle ID or switch signing certificates."""
    from siboot.apple import portal
    apps = [e for e in services.installed_apps(session)
            if app_mod.display_name(e).casefold() == name.casefold()]
    if len(apps) != 1:
        say("ما لقينا تطبيق واحد بهذا الاسم بالضبط")
        return 1
    entry = apps[0]
    bid = _text(entry, "CFBundleIdentifier")
    old = list(_profiles(session))
    if (not bid or "*" in bid or entry.get("ProfileValidated") is not True
            or not _same_certificate(entry, old, ctx.team, sh)):
        say("ما تأكدنا من الفريق والشهادة، ما غيّرنا شي")
        return 1
    team = ctx.team.id
    ids = ctx.portal.app_ids(team)
    app = next((a for a in ids if a.identifier == bid), None)
    if app is None:
        if ctx.team.free and len(ids) >= portal.FREE_APP_IDS:
            say("وصلت حد معرّفات Apple الأسبوعي، انتظر توفر معرّف")
            return 1
        try:
            app = ctx.portal.add_app_id(team, bid, app_mod.display_name(entry))
        except portal.PortalError as error:
            say("Apple رفضت تسجيل المعرّف (رمز %s)" % error.code)
            return 1
        if app.identifier != bid:
            say("المعرّف المستلم مختلف، توقفنا")
            return 1
        say("سجّلنا نفس معرّف التطبيق عند Apple")
    raw = ctx.portal.profile(team, app)
    profile = bundle.profile_plist(raw)
    expires = install._unix(profile.get("ExpirationDate"))
    if not _same_certificate(entry, [profile], ctx.team, sh) or expires <= time.time():
        say("ملف التوقيع الجديد غير مطابق أو منتهي، ما ثبّتناه")
        return 1
    services.install_profile(session, raw)
    # A successful install request alone does not prove the iPhone kept the profile.
    try:
        confirmed = any(_same_certificate(entry, [p], ctx.team, sh)
                        and install._unix(p.get("ExpirationDate")) == expires
                        and (not profile.get("UUID") or p.get("UUID") == profile["UUID"])
                        for p in _profiles(session))
    except Exception as error:
        log("repair-id: profile readback failed (%s)" % type(error).__name__)
        confirmed = False
    if not confirmed:
        say("ما تأكدنا من ملف التوقيع الجديد على الآيفون، افحص الاتصال وجرّب مرة ثانية")
        return 1
    for saved in install.installed():
        if saved.bundle_id == bid and saved.team == team and saved.cert_serial == sh.cert.serial:
            saved.expires = expires
            install.remember(saved)
    say("✓ تجدد %s — صالح لين %s" % (name, install.date(expires)))
    return 0


def renew(say, style, red, outcome=None, sync_only=False, repair=None, repair_missing=False, *, smart=False):
    """`rafiboot renew`: every registered app, every other app signed
    with the same certificate, a fresh seed for RafiSign, one Arabic
    line per app and a summary. The exit code: 0 when everything
    that could renew did, 1 on incomplete renewal or synchronization."""
    sync_only = sync_only or bool(repair)
    smart = smart and not sync_only
    repair_missing = repair_missing or smart
    if outcome is not None:
        outcome["apps"] = []
    checkpoint = getattr(say, "checkpoint", None) or (lambda *args: None)
    checkpoint("device")
    if flow.load_record() is None:
        say(NO_PAIRING_LINE)
        return 1
    why = session_mod.route()
    if why:
        # Only retry the local route while the Shortcut VPN comes up.
        time.sleep(2)
        why = session_mod.route()
    if why == session_mod.NO_VPN:
        say(VPN_LINE)
        return 1
    if why:
        log("renew: no route (%s)" % why)
        say(NO_ROUTE_LINE)
        return 1

    app = RenewApp()
    app.automated = repair_missing
    results = []
    shared_state = None
    current = set()
    near_expiry = {}
    setup_error = None

    def prepare(ctx, sh, live, profiles, name):
        # Called only after validating live entitlement, team, and all active
        # matching certificates. A cached registry date is never sufficient.
        nonlocal setup_error
        bid = live["CFBundleIdentifier"]
        expiry = max((install._unix(p.get("ExpirationDate")) for p in profiles
                      if _same_certificate(live, [p], ctx.team, sh)), default=0)
        if expiry > time.time() + 5 * 86400:
            current.add(bid)
            return expiry
        if setup_error:
            raise install.InstallError(setup_error)
        if sh.app_ids is None:
            try:
                ctx.portal.ensure_device(ctx.team.id, ctx.udid, ctx.device_name)
                sh.app_ids = ctx.portal.app_ids(ctx.team.id)
            except Exception as exc:
                setup_error = "تعذّر تجهيز الجهاز ومعرّفات Apple للتجديد (%s)" % type(exc).__name__
                raise install.InstallError(setup_error) from exc
        _ensure_id(ctx, sh, ctx.team, bid, name)
        return None

    def shared_for_run(ctx):
        nonlocal shared_state
        if shared_state is None:
            if repair_missing:
                cert = ctx.portal.own_certificate(ctx.team.id)
                if cert is None:
                    raise install.InstallError("ما لقينا شهادة التوقيع الحالية. ما غيّرنا أي شهادة.")
                if smart:
                    shared_state = install.Shared(cert, None)
                else:
                    ctx.portal.ensure_device(ctx.team.id, ctx.udid, ctx.device_name)
                    shared_state = install.Shared(cert, ctx.portal.app_ids(ctx.team.id))
            else:
                shared_state = install.shared(ctx)
        return shared_state

    def registered_profile(ctx, device, sh, entry, live):
        # A stale registry serial or missing IPA cannot establish who signed
        # the installed app. In daily mode require live evidence for every app.
        bid = entry.bundle_id
        if not repair_missing and entry.cert_serial == sh.cert.serial:
            return install.refresh_profile(ctx, device, sh, entry)
        if not repair_missing and entry.ipa:
            if os.path.isfile(entry.ipa):
                raise install.RefreshNeedsSigning("certificate changed")
        profiles = list(_profiles(device))
        problem = _profile_problem(live, profiles, ctx.team, sh)
        if problem:
            raise install.InstallError(problem)
        if smart:
            expiry = prepare(ctx, sh, live, profiles, entry.name)
            if expiry:
                return expiry
        elif repair_missing:
            _ensure_id(ctx, sh, ctx.team, bid, entry.name)
        candidate = install.Installed(bundle_id=bid, name=entry.name, team=ctx.team.id,
                                      cert_serial=sh.cert.serial)
        return install.refresh_profile(ctx, device, sh, candidate)

    def report(name, bundle_id, ok, detail):
        results.append((name, bundle_id, ok, detail))
        checkpoint(phase, len(results), "pending" if ok is True else
                   "failed" if ok is False else "skipped")
        if ok is True:
            return  # Confirm the profile on the phone before reporting success.
        elif ok is False:
            say(style(red, "✗") + " ما تجدد %s" % name)
            if detail:
                say("  %s" % detail)
        elif repair_missing:
            return
        elif detail == "gone":
            say("%s ما موجود على الآيفون — شلناه من السجل" % name)
        else:
            say("تخطّينا %s: موقّع بشهادة ثانية" % name)

    def summary():
        done = [r for r in results if r[2] is True]
        failed = [r for r in results if r[2] is False]
        skipped = sum(r[2] is None for r in results)
        if skipped and repair_missing:
            say("تخطّينا %d من التطبيقات المحذوفة أو الموقّعة بشهادة ثانية" % skipped)
        if outcome is not None:
            outcome.update(verified=len(done), total=len(done) + len(failed),
                           current=sum(r[1] in current for r in done), skipped=skipped)
            for name, bid, ok, detail in results:
                if ok is None:
                    continue
                if ok:
                    status = "current" if bid in current else "verified"
                else:
                    status = "near_expiry" if bid in near_expiry else "failed"
                outcome["apps"].append(dict(name=name, status=status,
                                            expires=int(detail if ok else near_expiry.get(bid, 0))))
            if done:
                outcome["earliest"] = min(item[3] for item in done)
        if not done and not failed:
            say(NOTHING_LINE)
            return 1
        if smart:
            say("تأكدنا من صلاحية %d من %d" % (len(done), len(done) + len(failed)))
        else:
            say("خلص التجديد: نجح %d من %d" % (len(done), len(done) + len(failed)))
        return 0 if not failed else 1

    try:
        try:
            try:
                session = app.device()
            except session_mod.NoRoute:
                # The Shortcut can start before the tunnel accepts requests.
                time.sleep(2)
                app.drop_session()
                session = app.device()
        except Exception as e:
            log("renew: no device session (%s)" % app_mod.words(e))
            say(NO_ROUTE_LINE)
            return 1

        # 1 · The registry, by the engine's own refresh.
        phase = "registered"
        checkpoint(phase)
        entries = install.installed()
        if entries and not sync_only:
            try:
                app.refresh(report=report, shared_for_run=shared_for_run, profile_refresh=registered_profile)
            except _Network:
                say("تعذّر الاتصال لاستعادة جلسة Apple. شغّل rafiboot doctor وجرّب شبكة ثانية قبل إعادة الدخول.")
                return 1
            except (_Dead, portal.SignInRequired):
                say(DEAD_LINE)
                return 1
            except (gsa.ActionUnavailable, _SessionCheckFailed) as error:
                say(str(error))
                return 1
            except _Throttled:
                say(THROTTLED_LINE)
                return 1
            except app_mod.Cancelled:
                say(TEAM_LINE)
                return 1
            except Exception as e:
                # The refresh's own summary failure: the per-app lines
                # already said it. Nothing reported at all means it
                # stopped before the first app (the certificate, the
                # portal) — that is the run's failure, said plainly.
                log("renew: the registered refresh stopped (%s)" % app_mod.words(e))
                if not results:
                    say(FAILED_LINE % app_mod.words(e))
                    return 1
        elif not sync_only:
            say(EMPTY_REGISTRY_LINE)

        # 2 · The rest of the iPhone, and the seed: both need the
        # session, the team and the certificate the refresh used.
        checkpoint("account")
        try:
            apple = app.apple()
            team = app.team(apple)
            ctx = app.context(apple, team)
            if sync_only:
                cert = ctx.portal.own_certificate(team.id)
                if cert is None:
                    say("ما لقينا شهادة التوقيع الحالية، ما غيّرنا أي شهادة")
                    return 1
                sh = install.Shared(cert, [])
            else:
                sh = shared_for_run(ctx)
        except _Network:
            say("تعذّر الاتصال لاستعادة جلسة Apple. شغّل rafiboot doctor وجرّب شبكة ثانية قبل إعادة الدخول.")
            return 1
        except (_Dead, portal.SignInRequired):
            say(DEAD_LINE)
            return 1
        except (gsa.ActionUnavailable, _SessionCheckFailed) as error:
            say(str(error))
            return 1
        except _Throttled:
            say(THROTTLED_LINE)
            return 1
        except app_mod.Cancelled:
            say(TEAM_LINE)
            return 1
        except Exception as e:
            log("renew: no certificate to renew the rest with (%s)" % app_mod.words(e))
            if not results:
                say(FAILED_LINE % app_mod.words(e))
                return 1
            say(SCAN_WARNING_LINE)
            say(NO_SEED_LINE)
            # No device readback yet. Never count provisional installs as verified.
            say("ما كدرنا نتحقق من ملفات التجديد على الآيفون")
            return 1

        if repair:
            return _repair_id(repair, session, ctx, sh, say)
        if sync_only:
            return 0 if _seed(app, session, apple, team, sh, [], say) else 1
        phase = "scan"
        checkpoint(phase)
        scanned = _unregistered(session, ctx, sh, team, {e.bundle_id for e in entries},
                                report, repair_missing, prepare if smart else None)
        if not scanned:
            say(SCAN_WARNING_LINE)
        checkpoint("verify")
        host_absent = False
        if any(item[2] is True for item in results):
            try:
                profiles = list(_profiles(session))
                # The unregistered scan captured apps before installing their
                # profiles. Read the phone again to verify after installation.
                inventory = list(services.installed_apps(session))
                observed = {_text(a, "CFBundleIdentifier"): a for a in inventory
                            if a.get("ProfileValidated") is True
                            and a.get("SignerIdentity") != "Apple iPhone OS Application Signing"}
                ids = {_text(a, "CFBundleIdentifier") for a in inventory}
                host_absent = bool(ids) and all(ids) and ids.isdisjoint(
                    (payload.BUNDLE_ID, install.new_identifier(payload.BUNDLE_ID, team.id)))
            except Exception:
                profiles = []
                observed = {}
            for index, (name, bid, ok, expiry) in enumerate(results):
                if ok is not True:
                    continue
                live = observed.get(bid, {})
                problem = _profile_problem(live, profiles, team, sh) if repair_missing else None
                if problem or not any(_same_certificate(live, [p], team, sh)
                                      and install._unix(p.get("ExpirationDate")) == expiry
                                      and expiry > time.time() for p in profiles):
                    checkpoint("verify", index + 1, "unverified")
                    say("✗ ما تأكدنا من صلاحية %s على الآيفون" % name)
                    if problem:
                        say(problem)
                    results[index] = (name, bid, False, "unverified")
                else:
                    if any(e.bundle_id == bid for e in entries):
                        for entry in install.installed():
                            if entry.bundle_id == bid:
                                entry.expires = expiry
                                entry.cert_serial = sh.cert.serial
                                install.remember(entry)
                                break
                    if expiry - time.time() >= 2 * 86400:
                        checkpoint("verify", index + 1, "verified", expiry)
                        prefix = "✓ ما يحتاج تجديد" if bid in current else "✓ تجدد"
                        say("%s %s — صالح لين %s" % (prefix, name, install.date(expiry)))
                    else:
                        checkpoint("verify", index + 1, "near_expiry", expiry)
                        say("تنبيه: باقي أقل من يومين على %s، افحص تاريخ التوقيع اليوم" % name)
                        near_expiry[bid] = expiry
                        results[index] = (name, bid, False, "near expiry")
        if outcome is not None:
            outcome["near_expiry"] = sum(ok is False and detail == "near expiry"
                                         for _, _, ok, detail in results)
        if smart and all(ok is None or (ok and bid in current) for _, bid, ok, _ in results):
            code = summary()
            return code if scanned else 1
        if host_absent and scanned and any(ok is True for _, _, ok, _ in results):
            say("RafiSign مو مثبت، تخطّينا تسليم الجلسة.")
            return summary()
        checkpoint("handover")
        seeded = _seed(app, session, apple, team, sh, results, say, automated=repair_missing)
        if outcome is not None:
            outcome["seeded"] = bool(seeded)
        if not seeded:
            say(NO_SEED_LINE)
        code = summary()
        return code if seeded and scanned else 1
    finally:
        app.drop_session()
