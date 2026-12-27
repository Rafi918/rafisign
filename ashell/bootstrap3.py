"""Entry point of the self-contained a-Shell installer built by build.py."""
import fcntl
import hashlib
import os
from pathlib import Path
import sys
import tempfile
import zipfile


def main():
    args = sys.argv[1:]
    if args not in ([], ["recover"]):
        sys.exit("python3 boot3.pyz [recover]")
    with zipfile.ZipFile(sys.argv[0]) as bundle:
        engine = bundle.read("engine.zip")
        digest = bundle.read("sha256").decode("ascii")
    if hashlib.sha256(engine).hexdigest() != digest:
        sys.exit("التحميل ناقص أو تالف. ما غيّرنا النسخة الحالية.")
    base = Path.home() / "Documents"
    store = base / ".siboot" / "v3"
    store.mkdir(mode=0o700, parents=True, exist_ok=True)
    (base / "bin").mkdir(exist_ok=True)
    target = store / (digest + ".zip")
    with (store.parent / "maintenance.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("أكو عملية ثانية شغالة. ما غيّرنا النسخة.")
        v3 = install(base, store, target, engine, digest)
    print("RafiBoot", v3.VERSION, "preview · rafiboot3", flush=True)
    return v3.run(args) if args else 0


def install(base, store, target, engine, digest):
    with tempfile.TemporaryDirectory(dir=store) as tmp:
        staged = Path(tmp) / "engine.zip"
        staged.write_bytes(engine)
        staged.chmod(0o600)
        with zipfile.ZipFile(staged) as z:
            if z.testzip() or "siboot/v3.py" not in z.namelist():
                sys.exit("Incomplete package")
        os.replace(staged, target)
        sys.path.insert(0, str(target))
        from siboot import v3
        if not v3.__file__.startswith(str(target) + "/"):
            sys.exit("أغلق a-Shell وافتحه من جديد.")
        launcher = Path(tmp) / "rafiboot3"
        launcher.write_text("""#!/usr/bin/env python3
import hashlib, sys
from pathlib import Path
package = Path(__file__).resolve().parents[1] / '.siboot' / 'v3' / '%s.zip'
if hashlib.sha256(package.read_bytes()).hexdigest() != package.stem:
    sys.exit('RafiBoot 3 integrity check failed')
sys.path.insert(0, str(package))
from siboot.v3 import run
sys.exit(run(sys.argv[1:]))
""" % digest)
        launcher.chmod(0o755)
        os.replace(launcher, base / "bin" / "rafiboot3")
        from siboot.preview_update import prune_packages
        prune_packages(store, digest)
    return v3


if __name__ == "__main__":
    sys.exit(main())
