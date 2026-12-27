#!/bin/sh
# RafiBoot 3 preview. Installed next to the existing v2 command.
set -eu
SHA256=3530fee35bffa62202217b855bcfcecb4f46187d97c98bc4482a112e21f372bc
base="https://raw.githubusercontent.com/Rafi918/rafisign/rafiboot-v3/ashell"
dir="$HOME/Documents/.siboot/v3"
mkdir -p "$dir" "$HOME/Documents/bin"
work=$(mktemp -d "$dir/install.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
curl -fsSL --connect-timeout 15 --max-time 100 -o "$work/engine.zip" "$base/bin/siboot.zip"
cat >"$work/place.py" <<'PY'
import fcntl
import hashlib
import os
import sys
import zipfile
from pathlib import Path

source = Path(__file__).parent / "engine.zip"
digest = sys.argv[1]
if hashlib.sha256(source.read_bytes()).hexdigest() != digest:
    sys.exit("نسخة التحميل مختلفة، احتفظنا بالإصدار الحالي.")
with zipfile.ZipFile(source) as z:
    if z.testzip() or "siboot/v3.py" not in z.namelist():
        sys.exit("Incomplete RafiBoot 3 package")
store = source.parent.parent
lock_path = store.parent / "maintenance.lock"
lock_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
with lock_path.open("a") as lock:
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("أكو عملية ثانية شغالة. ما غيّرنا النسخة.")
    sys.path.insert(0, str(source))
    from siboot import v3
    from siboot.preview_update import prune_packages
    target = store / (digest + ".zip")
    source.chmod(0o600)
    os.replace(source, target)
    launcher = source.parent / "rafiboot3"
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
    os.replace(launcher, target.parents[2] / "bin" / "rafiboot3")
    prune_packages(store, digest)
    print("RafiBoot", v3.VERSION, "preview · rafiboot3")
PY
python3 "$work/place.py" "$SHA256"
if [ "${1:-}" = "recover" ]; then
  python3 "$HOME/Documents/bin/rafiboot3" recover
elif [ "${1:-}" = "routes" ]; then
  python3 "$HOME/Documents/bin/rafiboot3" routes
elif [ "${1:-}" = "report-iloader" ]; then
  python3 "$HOME/Documents/bin/rafiboot3" report-iloader
elif [ "${1:-}" = "report" ]; then
  python3 "$HOME/Documents/bin/rafiboot3" report
else
  python3 "$HOME/Documents/bin/rafiboot3" wifi
fi
