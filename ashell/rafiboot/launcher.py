"""Runs `rafiboot`, and again into a new build after an update
(main.main answers UPDATED): the old modules are let go and the new
build's imported, in the same Python, as a-Shell runs one command per
window. `kept` goes from one build to the next (what reads the window's
lines: one reader, not one per build). `build()` names the installed
build's zip (command.py), None when rafiboot runs from its source
(tests, a computer). The engine's `siboot` modules are let go too: a
new build vendors its own engine."""

import sys


def run(argv, build=None):
    restarted, kept = False, {}
    while True:
        if build is not None:
            path = build()
            sys.path[:] = [p for p in sys.path
                           if not (p.endswith(".zip") and ("rafiboot-" in p or "siboot-" in p))]
            sys.path.insert(0, path)
        for name in [m for m in sys.modules
                     if m.split(".")[0] in ("rafiboot", "siboot")]:
            del sys.modules[name]
        from rafiboot import main
        code = main.main(argv, restarted, kept)
        if code != main.UPDATED:
            return code
        restarted = True
