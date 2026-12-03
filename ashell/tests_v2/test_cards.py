"""RafiBoot 2.5.1's explanation cards — the gating suite of
rafiboot-cards-design.md §6.3. The ten checks, in order:

1. defaults (missing/corrupt cards file), 2. a Type B card shows once,
3. skip-all persists (page + terminal), 4. skip never blocks — with
learning mode off the terminal output is byte-identical to 2.5.0's,
5. fail-open, 6. the cancel contract, 7. terminal cards, 8. the
Settings way back, 9. static page checks, 10. the diff audit with the
extended seam set.

    python3 -I tests_v2/test_cards.py
"""

import hashlib
import io
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tests"))

import helpers  # noqa: E402  (a scratch SIBOOT_HOME at import)

from siboot import VERSION, state  # noqa: E402
from siboot import app as app_mod  # noqa: E402
from siboot import main as main_mod  # noqa: E402
from siboot import update as update_mod  # noqa: E402
from siboot import web as web_mod  # noqa: E402
from rafiboot import appupdate  # noqa: E402

DEFAULTS = {"v": 1, "mode": "on", "seen": []}


class CardsCase(unittest.TestCase):
    """Each test gets a fresh state home: state.home() reads
    $SIBOOT_HOME on every call, so the cards file starts absent."""

    def setUp(self):
        self._home = os.environ.get("SIBOOT_HOME")
        os.environ["SIBOOT_HOME"] = tempfile.mkdtemp(prefix="siboot-cards-")

    def tearDown(self):
        if self._home is not None:
            os.environ["SIBOOT_HOME"] = self._home

    def seed_cards(self, mode="on", seen=()):
        state.write_private(state.path("cards"),
                            json.dumps({"v": 1, "mode": mode, "seen": list(seen)}))

    def page_app(self, answer=True):
        app = app_mod.App()
        app.page_attached = True
        asked = []

        def ask(kind, title, **kw):
            asked.append((kind, title, kw.get("explain")))
            return answer

        app.ask = ask
        return app, asked


# ------------------------------------------------------------------ 1

class Defaults(CardsCase):
    def test_no_file_is_mode_on_nothing_seen(self):
        self.assertEqual(app_mod.load_cards(), DEFAULTS)

    def test_corrupt_file_is_the_same_defaults(self):
        with open(state.path("cards"), "wb") as f:
            f.write(b"\xff\xfe not json {")
        self.assertEqual(app_mod.load_cards(), DEFAULTS)

    def test_wrong_shapes_fall_back_per_field(self):
        state.write_private(state.path("cards"),
                            json.dumps({"v": 1, "mode": "sideways", "seen": "download"}))
        cards = app_mod.load_cards()
        self.assertEqual(cards["mode"], "on")
        self.assertEqual(cards["seen"], [])


# ------------------------------------------------------------------ 2

class ShowOnce(CardsCase):
    def test_explain_asks_once_and_records_the_card(self):
        app, asked = self.page_app()
        app.explain("download", name="RafiSign")
        self.assertEqual(len(asked), 1)
        kind, title, card = asked[0]
        self.assertEqual(kind, "explain")
        self.assertEqual(card["chip"], "خطوة ٥ من ٨")
        self.assertIn("RafiSign", title)
        self.assertIn("download", app_mod.load_cards()["seen"])
        app.explain("download", name="RafiSign")
        self.assertEqual(len(asked), 1, "a seen card asks nothing again")

    def test_no_page_attached_no_card(self):
        app = app_mod.App()     # page_attached stays False (no serve())
        asked = []
        app.ask = lambda *a, **kw: asked.append(a) or True
        app.explain("download", name="RafiSign")
        self.assertEqual(asked, [])


# ------------------------------------------------------------------ 3

class SkipAllPersists(CardsCase):
    def test_page_skip_writes_mode_off_and_the_step_proceeds(self):
        app, asked = self.page_app(answer="skip")
        app.explain("sign", name="RafiSign")        # returns: no raise
        self.assertEqual(len(asked), 1)
        self.assertEqual(app_mod.load_cards()["mode"], "off")
        app.explain("install", name="RafiSign")     # off now: asks nothing
        self.assertEqual(len(asked), 1)

    def test_terminal_skip_writes_mode_off(self):
        said = []
        with mock.patch.object(sys, "stdin", io.StringIO("تخطي\n")):
            appupdate._card(said.append, "u-check", appupdate.STAGE_CARDS[appupdate.CHECK][1])
        self.assertTrue(said, "the card printed before the skip")
        self.assertEqual(app_mod.load_cards()["mode"], "off")


# ------------------------------------------------------------------ 4

class SkipNeverBlocks(CardsCase):
    def test_mode_off_explain_never_touches_ask(self):
        self.seed_cards(mode="off")
        app = app_mod.App()
        app.page_attached = True

        def forbidden(*a, **kw):
            raise AssertionError("ask() was touched with cards off")

        app.ask = forbidden
        app.explain("download", name="RafiSign")    # must simply return

    def test_mode_off_update_flow_is_byte_identical_to_2_5_0(self):
        self.seed_cards(mode="off")
        out = io.StringIO()
        saved = update_mod.run
        update_mod.run = lambda step: None
        try:
            with mock.patch.object(sys, "stdout", out):
                code = main_mod.update()
        finally:
            update_mod.run = saved
        self.assertEqual(code, 0)
        self.assertEqual(out.getvalue(), "rafiboot %s is the newest.\n" % VERSION)

    def test_mode_off_stage_lines_are_the_bare_2_5_0_names(self):
        self.seed_cards(mode="off")
        said = []
        stages = appupdate.Stages(said.append)
        for stage in appupdate.STAGES:
            stages.show(stage)
        self.assertEqual(said, list(appupdate.STAGES))


# ------------------------------------------------------------------ 5

class FailOpen(CardsCase):
    def test_a_state_read_that_raises_reads_as_defaults(self):
        saved = state.read_text

        def boom(*a, **kw):
            raise OSError("no state today")

        state.read_text = boom
        try:
            self.assertEqual(app_mod.load_cards(), DEFAULTS)
        finally:
            state.read_text = saved

    def test_an_ask_that_raises_leaves_the_step_proceeding(self):
        app = app_mod.App()
        app.page_attached = True

        def boom(*a, **kw):
            raise RuntimeError("the page is gone")

        app.ask = boom
        app.explain("download", name="RafiSign")    # must simply return


# ------------------------------------------------------------------ 6

class CancelContract(CardsCase):
    def test_closing_a_card_cancels(self):
        app, _ = self.page_app(answer=None)
        with self.assertRaises(app_mod.Cancelled):
            app.explain("download", name="RafiSign")

    def test_skip_does_not_cancel(self):
        app, _ = self.page_app(answer="skip")
        app.explain("download", name="RafiSign")    # no raise


# ------------------------------------------------------------------ 7

class TerminalCards(CardsCase):
    def test_u1_card_prints_before_its_stage_line_and_the_flow_goes_on(self):
        said = []
        stages = appupdate.Stages(said.append)
        with mock.patch.object(sys, "stdin", io.StringIO("\n" * 8)):
            stages.show(appupdate.VERIFY)
        self.assertEqual(said[0], "فحص النسخة — خطوة ١ من ٥")
        stage_line = "فحص النسخة (خطوة ١ من ٥)"
        self.assertIn(stage_line, said)
        self.assertLess(said.index("فحص النسخة — خطوة ١ من ٥"), said.index(stage_line))
        self.assertEqual(len([l for l in said if l.endswith("من ٥") and "—" in l]), 5,
                         "all five stage cards printed")

    def test_skip_on_the_first_card_silences_this_run_and_the_next(self):
        said = []
        stages = appupdate.Stages(said.append)
        with mock.patch.object(sys, "stdin", io.StringIO("تخطي\n" + "\n" * 8)):
            stages.show(appupdate.VERIFY)
        self.assertIn("فحص النسخة — خطوة ١ من ٥", said)
        self.assertNotIn("تنزيل النسخة الجديدة — خطوة ٢ من ٥", said)
        self.assertEqual(app_mod.load_cards()["mode"], "off")
        said2 = []
        stages2 = appupdate.Stages(said2.append)
        with mock.patch.object(sys, "stdin", io.StringIO("\n" * 8)):
            stages2.show(appupdate.CHECK)
        self.assertEqual(said2, [appupdate.CHECK], "the next run is silent and bare")


# ------------------------------------------------------------------ 8

class WayBack(CardsCase):
    def test_cards_on_keeps_seen_and_reset_clears_it(self):
        self.seed_cards(mode="off", seen=["download"])
        app = app_mod.App()
        app.cards_on()
        cards = app_mod.load_cards()
        self.assertEqual(cards["mode"], "on")
        self.assertEqual(cards["seen"], ["download"])
        self.assertEqual(app.snapshot()["cards"]["mode"], "on")
        app.cards_reset()
        cards = app_mod.load_cards()
        self.assertEqual(cards["mode"], "on")
        self.assertEqual(cards["seen"], [])

    def test_the_page_actions_dispatch(self):
        self.seed_cards(mode="off", seen=["sign"])
        app = app_mod.App()
        self.assertEqual(web_mod.action(app, {"action": "cards_on"}, None), {"ok": True})
        self.assertEqual(app_mod.load_cards()["mode"], "on")
        self.assertEqual(web_mod.action(app, {"action": "cards_reset"}, None), {"ok": True})
        self.assertEqual(app_mod.load_cards()["seen"], [])


# ------------------------------------------------------------------ 9

class StaticPageChecks(CardsCase):
    def html(self):
        here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        with open(os.path.join(here, "siboot", "web.html"), encoding="utf-8") as f:
            return f.read()

    def test_the_explain_branch_and_the_skip_label_exist(self):
        html = self.html()
        self.assertIn("q.kind === 'explain'", html)
        self.assertIn("تخطي الشرح كاملاً", html)
        self.assertIn("فهمت، كمّل", html)

    def test_the_card_css_carries_the_product_palette_and_no_navy_or_gold(self):
        html = self.html()
        start = html.index("/* Explanation cards")
        rules = html.index("*/", start) + 2          # the rules, not the comment
        block = html[rules:html.index("/*", rules)]
        for value in ("#0e4d2e", "#b5502a", "#fffaf0"):
            self.assertIn(value, block)
        for banned in ("navy", "gold", "#d4af37", "#ffd700", "#c0a062"):
            self.assertNotIn(banned, block.lower())

    def test_the_subtitles_cover_all_eight_steps(self):
        html = self.html()
        self.assertIn("SUBTITLES", html)
        for key in ("network", "pair", "connect", "signin", "download", "sign", "install", "finish"):
            self.assertIn("%s: [" % key, html)
        self.assertIn("class: 'sub'", html)


# ------------------------------------------------------------------ 10

class DiffAudit(CardsCase):
    def test_changed_files_stay_inside_the_extended_seams(self):
        upstream = os.environ.get("RAFIBOOT_UPSTREAM")
        if not upstream or not os.path.isdir(os.path.join(upstream, "siboot")):
            self.skipTest("the pinned upstream tree isn't beside this one (RAFIBOOT_UPSTREAM)")
        import test_v2
        self.assertIn("web.py", test_v2.SEAM_FILES)
        here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        mine, theirs = test_v2._tree(os.path.join(here, "siboot")), test_v2._tree(os.path.join(upstream, "siboot"))
        self.assertEqual(set(mine), set(theirs), "the package's file set changed")
        changed = {n for n in mine if mine[n] != theirs[n]}
        self.assertTrue(changed <= test_v2.SEAM_FILES,
                        "files changed outside the seams: %s" % (changed - test_v2.SEAM_FILES))
        self.assertEqual(changed, test_v2.SEAM_FILES, "a seam file didn't change (or one is missing)")


if __name__ == "__main__":
    unittest.main()
