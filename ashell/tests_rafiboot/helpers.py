"""What RafiBoot's tests share: the packages on the path (the ashell
folder, as the engine's tests do), and scratch homes for both state
folders — rafiboot's and the engine's, which the `rafiboot` command
points at the same place.

    /tmp/rb-venv/bin/python -I tests_rafiboot/test_top.py
(the venv pins cryptography 3.4.8, as a-Shell ships)."""

import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "tests"))     # the engine's helpers (identity, make_ipa)

HOME = tempfile.mkdtemp(prefix="rafiboot-test-home-")
os.environ["RAFIBOOT_HOME"] = HOME
os.environ["SIBOOT_HOME"] = HOME


def scratch(name="t"):
    return tempfile.mkdtemp(prefix="rafiboot-%s-" % name)
