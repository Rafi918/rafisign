#!/usr/bin/env python3
"""The `rafiboot` command. The install line and `rafiboot update` write
this file to ~/Documents/bin/rafiboot (a-Shell looks for commands in
~/Documents/bin and runs a file that starts with `#!` through the
interpreter it names); it runs the build ~/Documents/.rafiboot/app/current
names, a zip Python imports the `rafiboot` package from.

The engine (the vendored `siboot` package in the same zip) keeps its
state under $SIBOOT_HOME: pointed at ~/Documents/.rafiboot here, before
anything imports it, so the pairing, the saved sign-in and the log live
in rafiboot's folder, not a .siboot one."""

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


if not build():
    print("rafiboot isn't installed whole. Paste its install line again:")
    print("curl -fsSL https://raw.githubusercontent.com/Rafi918/rafisign/main/ashell/install.sh | sh")
    sys.exit(1)
sys.path.insert(0, build())
from rafiboot import launcher  # noqa: E402

sys.exit(launcher.run(sys.argv[1:], build))
