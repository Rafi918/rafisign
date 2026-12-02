#!/usr/bin/env python3
"""The `rafiboot` command. The install line and `rafiboot update` write
this file to ~/Documents/bin/rafiboot (a-Shell looks for commands in
~/Documents/bin and runs a file that starts with `#!` through the
interpreter it names); it runs the build ~/Documents/.rafiboot/app/current
names, a zip Python imports the `rafiboot` package from.

The engine (the vendored `siboot` package in the same zip) keeps its
state under $SIBOOT_HOME: pointed at ~/Documents/.rafiboot here, before
anything imports it, so the pairing, the saved sign-in and the log live
in rafiboot's folder, not a .siboot one.

One exception, made once at start: a pairing this iPhone already made
with upstream siboot (its record in the sibling ~/Documents/.siboot)
is imported — see import_upstream_pairing."""

import os
import sys

DOCS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.join(DOCS, ".rafiboot", "app")
os.environ.setdefault("RAFIBOOT_HOME", os.path.join(DOCS, ".rafiboot"))
os.environ.setdefault("SIBOOT_HOME", os.path.join(DOCS, ".rafiboot"))


def build():
    """The installed build's zip, or "" when there's none."""
    try:
        with open(os.path.join(APP, "current"), encoding="utf-8") as f:
            name = f.read().strip()
    except OSError:
        return ""
    path = os.path.join(APP, name)
    return path if name.startswith("rafiboot-") and os.path.isfile(path) else ""


def import_upstream_pairing():
    """The pairing record upstream siboot left in ~/Documents/.siboot,
    copied into rafiboot's home — when rafiboot has none of its own.

    iOS keeps the host identity it paired with and does not offer a
    fresh pairing for the same name (the engine's announcer says the
    same), so a student who ran siboot first would wait forever for a
    pairing Settings never offers. The phone already trusts the keys
    in that record — the upstream run proved them on this iPhone —
    the tunnel step still validates the record before anything relies
    on it, and a record the phone refuses is forgotten and paired
    fresh (rafiboot/flow.py). The copy is the record file only, byte
    for byte, written the engine's own way and checked with the
    engine's own load_record() before it is kept. A pairing of
    rafiboot's own is never overwritten; anything that goes wrong is
    logged and pairing simply goes on fresh. Never raises."""
    try:
        from siboot import state as engine_state
        from siboot.log import line as log
        from siboot.pairing import flow as pairing_flow
    except Exception:
        return
    try:
        ours = pairing_flow.record_path()
        if os.path.exists(ours):
            return
        theirs = os.path.join(DOCS, ".siboot", os.path.basename(ours))
        if not os.path.isfile(theirs):
            return
        with open(theirs, "rb") as f:
            data = f.read()
        engine_state.write_private(ours, data)
        if pairing_flow.load_record() is None:
            try:
                os.remove(ours)
            except OSError:
                pass
            log("pairing: the pairing saved by siboot doesn't parse; pairing fresh")
            return
        log("pairing: the pairing this iPhone made with siboot, imported "
            "(those are the keys it already trusts)")
    except Exception as e:
        try:
            log("pairing: importing siboot's pairing failed (%s); pairing fresh" % e)
        except Exception:
            pass


if not build():
    print("rafiboot isn't installed whole. Paste its install line again:")
    print("curl -fsSL https://raw.githubusercontent.com/Rafi918/rafisign/main/ashell/install.sh | sh")
    sys.exit(1)
sys.path.insert(0, build())
import_upstream_pairing()
from rafiboot import launcher  # noqa: E402

sys.exit(launcher.run(sys.argv[1:], build))
