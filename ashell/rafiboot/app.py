"""RafiBoot while it runs: the engine's App (siboot.app — the page's
state, the popups it asks through, the device and Apple sessions it
keeps, one task at a time), narrowed to one job: install RafiSign.

What changes here is the top half's own: the run is the 7 Arabic
steps (rafiboot.flow), the pairing and sign-in popups speak Arabic,
the snapshot is RafiSign-shaped, and updates are rafiboot's. The
machinery — questions, tasks, sessions, the pairing flow itself —
is the engine's, inherited untouched.
"""

import threading
import time

from siboot import app as app_mod
from siboot import catalog, install
from siboot.apple import gsa
from siboot.log import line as log
from siboot.pairing import flow as pairing_flow

from . import VERSION, flow, payload

Failure = app_mod.Failure
Cancelled = app_mod.Cancelled


class RafiApp(app_mod.App):
    def __init__(self):
        self.ipa_path = None
        super().__init__()

    @staticmethod
    def _run(build=None):
        return {"build": "rafisign", "name": "RafiSign", "running": False,
                "steps": [{"key": k, "title": t, "state": app_mod.PENDING} for k, t in flow.STEP_TITLES],
                "status": "", "progress": None, "error": "", "guide": None, "done": None}

    # ------------------------------------------------------------ the page

    def snapshot(self):
        entries = install.installed()
        with self.lock:
            i = self.i
            return {
                "version": VERSION, "boot": app_mod.boot_id(), "device": dict(i["device"]),
                "account": dict(i["account"]), "run": i["run"], "task": i["task"],
                "question": i["question"], "pairing": i["pairing"],
                "payload": {"name": "RafiSign", "version": "1.0.0"},
                "installed": [e.json() for e in entries
                              if e.build == catalog.LIVECONTAINER or e.original_id == payload.BUNDLE_ID],
            }

    def refresh_catalog(self):
        """No sources, no catalog: rafiboot has one payload."""
        return

    # ------------------------------------------------------------ pairing

    def pair_now(self):
        """A new pairing, in Arabic. The Settings row itself reads
        “Pair with siboot” — the engine's advertised name (pairing/
        flow.py's DISPLAY_NAME, the vendored engine's own) — so the
        instructions quote it as it appears."""
        go = self.ask("pairing", "إقران هذا الآيفون", button="بدء الإقران", steps=[
            "اضغط بدء الإقران، ثم افتح الإعدادات › الخصوصية والأمان › وضع المطوّر.",
            "اضغط Pair with siboot في الأسفل.",
            "أدخل رمز قفل الجهاز، ثم رمز RafiBoot.",
            "ارجع إلى a-Shell."], notes=[
            "لا يظهر وضع المطوّر في الإعدادات؟ يظهر ما إن يبدأ الإقران.",
            "صورة داخل صورة تُبقي RafiBoot شغّالاً أثناء وجودك في الإعدادات، وتُظهر الرمز."]) is True
        if not go:
            raise Cancelled("أُلغي الإقران.")

        def on_event(kind, value):
            # Called from the announcer's threads: shown, never raised from.
            if kind == "waiting":
                with self.lock:
                    self.i["pairing"] = {"code": None}
                self.show("بانتظار الإعدادات")
            elif kind == "code":
                code, attempt = value
                with self.lock:
                    self.i["pairing"] = {"code": code}
                self.show("أدخل الرمز الجديد في الإعدادات" if attempt > 1 else "أدخل الرمز في الإعدادات")
            elif kind == "wrong":
                with self.lock:
                    self.i["pairing"] = {"code": None}
                self.show("رمز خاطئ. اضغط Pair with siboot من جديد لرمز جديد (بقيت %d محاولات)." % value)
            elif kind == "paired":
                self.show("تم الإقران مع %s" % value)

        try:
            record = pairing_flow.run(on_event, getattr(self.local, "cancel", None))
        except pairing_flow.Failed as e:
            raise Cancelled(str(e)) if str(e) == pairing_flow.CANCELLED else Failure(str(e))
        finally:
            with self.lock:
                self.i["pairing"] = None
        self.drop_session()
        with self.lock:
            self.i["device"].update(paired=True, udid=record.peer.udid, name=record.peer.name,
                                    model=record.peer.model)
            self.i["targets"] = None
        return record

    # ------------------------------------------------------------ Apple

    def apple(self):
        """The signed-in Apple ID, in Arabic: kept while its token
        lasts, the saved one renewed without a password, else the
        sign-in popup (the engine's gsa does the signing in)."""
        with self.apple_lock:
            if self.apple_pair and self.apple_pair[1].token_fresh():
                return self.apple_pair
            saved = gsa.Account.load()
            if saved is not None:
                self.status("تسجيل الدخول بالحساب المحفوظ")
                try:
                    self.apple_pair = gsa.resume()
                    return self.apple_pair
                except Exception as e:
                    log("apple: the saved sign-in didn't work (%s); asking for the password" % e)
            answer = self.ask("signin", "تسجيل الدخول بحساب Apple",
                              "كلمة السر تذهب إلى Apple فقط ولا تُحفظ أبداً.",
                              email=saved.email if saved else "")
            if not isinstance(answer, dict):
                raise Cancelled("أُلغي تسجيل الدخول.")
            email = str(answer.get("email") or "").strip().lower()
            password = str(answer.get("password") or "")
            if not email or not password:
                raise Cancelled("أُلغي تسجيل الدخول.")

            def ask_code(prompt):
                v = self.ask("code", "رمز التحقق", prompt.message,
                             ["%s\t%s" % (value, label) for value, label in prompt.options])
                return v if isinstance(v, str) else None

            from siboot import sources
            try:
                gs, account = gsa.login(email, password, ask_code, self.status, sources.client())
            except gsa.Cancelled:
                raise Cancelled("أُلغي تسجيل الدخول.")
            try:
                account.save()
            except OSError as e:
                raise Failure("تم تسجيل الدخول، لكن تعذّر حفظه: %s" % e)
            with self.lock:
                self.i["account"]["email"] = account.email
            self.apple_pair = (gs, account)
            return self.apple_pair

    def team(self, apple):
        """The team that signs: saved, or asked once (in Arabic) when
        Apple lists several."""
        saved = app_mod.saved_team()
        if saved and saved[2] is not None:
            from siboot.apple import portal as portal_mod
            return portal_mod.Team(saved[0], saved[1], "", saved[2])
        self.status("قراءة فرق المطوّر")
        from siboot import state as engine_state
        from siboot.apple import portal as portal_mod
        teams = self.portal(apple).teams()
        if not teams:
            raise Failure("حساب Apple هذا بلا فريق مطوّر.")
        team = teams[0]
        if len(teams) > 1:
            labels = ["%s · %s (%s)" % ("مجاني" if t.free else "مدفوع", t.name, t.id) for t in teams]
            pick = self.choose("أي فريق يوقّع؟", "تطبيقات الفريق المجاني تدوم ٧ أيام، والمدفوع سنة.", labels)
            if pick not in labels:
                raise Cancelled("أُلغي.")
            team = teams[labels.index(pick)]
        try:
            engine_state.write_private(engine_state.path("team"),
                                       "%s\n%s\n%s" % (team.id, team.name, "free" if team.free else "paid"))
        except OSError:
            pass
        with self.lock:
            self.i["account"].update(team=team.id, team_name=team.name, free=team.free)
        return team

    # ------------------------------------------------------------ the run

    def start_install(self):
        """The 7 steps on a thread of their own (the engine's task
        discipline: Cancel ends the run on the page at once, and the
        thread stops at its next step, question or download piece)."""
        started_job = self._start()
        if started_job is None:
            raise Failure(app_mod.BUSY)
        number, cancel = started_job
        with self.lock:
            self.i["run"] = dict(self._run(), running=True)
            self.i["task"] = None

        def run():
            self.local.cancel = cancel
            try:
                done, error, guide, cancelled = None, None, None, False
                try:
                    done = flow.run_steps(self)
                except Cancelled as e:
                    error, cancelled = str(e), True
                except Failure as e:
                    error, guide = str(e), e.guide
                except Exception as e:
                    error = app_mod.words(e)
                with self.lock:
                    if self.job != number or cancel.is_set():
                        log("install: ended after its cancel")
                        return
                    r = self.i["run"]
                    r.update(running=False, progress=None)
                    if error is None:
                        log("install: done: %s" % done["title"])
                        r["done"] = done
                    else:
                        log("install: stopped: %s" % error)
                        st = app_mod.PENDING if cancelled else app_mod.FAILED
                        for s in r["steps"]:
                            if s["state"] in (app_mod.ACTIVE, app_mod.WAITING):
                                s["state"] = st
                                break
                        r["error"], r["guide"] = error, guide
                    self.i["question"], self.i["pairing"] = None, None
            finally:
                self.busy_lock.release()

        threading.Thread(target=run, daemon=True, name="install").start()

    def cancel_install(self):
        with self.lock:
            r = self.i["run"]
            if r["running"]:
                r.update(running=False, progress=None, error="أُلغي التثبيت.")
                for s in r["steps"]:
                    if s["state"] in (app_mod.ACTIVE, app_mod.WAITING):
                        s["state"] = app_mod.PENDING
                if self.current is not None:
                    self.current.set()
            self.i["pairing"] = None
        self._close_questions()
        log("install: cancelled")

    def dismiss(self):
        with self.lock:
            if self.i["task"] and not self.i["task"]["running"]:
                self.i["task"] = None
            r = self.i["run"]
            if not r["running"] and (r["done"] or r["error"]):
                self.i["run"] = self._run()

    # ------------------------------------------------------------ update

    def update_rafiboot(self):
        """The page's Check for updates: the published build in place
        of this one, then rafiboot starts again into it at the same
        address (the page reloads by itself)."""
        from . import update
        version = update.run(self.status)
        if version is None:
            return "rafiboot %s هو الأحدث." % VERSION

        def restart():
            time.sleep(1.5)     # time for the page to see the task's end
            log("update: %s is in place; starting it" % version)
            if self.on_updated:
                self.on_updated()

        threading.Thread(target=restart, daemon=True).start()
        return "تم التحديث إلى %s. RafiBoot يبدأ من جديد؛ الصفحة تُعاد وحدها." % version
