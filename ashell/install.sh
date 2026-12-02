#!/bin/sh
# RafiBoot for a-Shell (App Store). Paste into a-Shell and press Return:
#   curl -fsSL https://raw.githubusercontent.com/Rafi918/rafisign/main/ashell/install.sh | sh
# It installs RafiBoot and opens it; RafiBoot installs RafiSign.
# BRANCH below is where it downloads from.
#
# Puts the build (ashell/bin/rafiboot.zip, checked against SHA256
# below) in Documents/.rafiboot/app and the rafiboot command in
# Documents/bin, where a-Shell looks for commands. Run it again to
# update; `rafiboot update` and the page's Check for updates do the
# same from RafiBoot.
#
# a-Shell's sh without -c is dash, so a piped script runs as it is.
# No exit (it could close a-Shell's window), no cd (the terminal
# would stay where it went), no python3 -c (a-Shell joins and splits
# a command's arguments again). RafiBoot is started on the last line,
# once dash has read the whole script: its input is this pipe's end
# then (or the terminal), and it needs none (its page does
# everything). Where raw.githubusercontent.com is blocked, the same
# file comes from jsDelivr; every copy is checked against SHA256 by
# the Python below, before anything in it runs.
# RAFIBOOT_NO_START=1 installs without starting it.
SHA256=57b7cc50f57891462056a84fa48cc4f939da1869ee2ec752b425286255cbbb6d
VERSION=1.0.1
BRANCH=main
FILE=ashell/bin/rafiboot.zip
BASES="${RAFIBOOT_BASE:-https://raw.githubusercontent.com/Rafi918/rafisign/$BRANCH https://cdn.jsdelivr.net/gh/Rafi918/rafisign@$BRANCH https://fastly.jsdelivr.net/gh/Rafi918/rafisign@$BRANCH https://gcore.jsdelivr.net/gh/Rafi918/rafisign@$BRANCH}"

DOCS="$HOME/Documents"
WORK="$DOCS/.rafiboot/install"
ok=1
installed=0
rm -rf "$WORK"
if ! mkdir -p "$WORK" "$DOCS/bin" 2>/dev/null; then
  echo "RafiBoot can't write in $DOCS."
  ok=0
fi
if [ "$ok" = 1 ]; then
  # check.py: the SHA-256 checked in Python (hashlib — no shell sha
  # tool is relied on), then the build put in place (rafiboot's and
  # the engine's modules an earlier run left loaded in a-Shell's
  # Python let go first). Written with dash's own printf, one line
  # per argument: a heredoc fed to cat, an a-Shell command, read the
  # terminal instead, and the line hung on a real iPhone (upstream's
  # finding, 2026-12-01).
  printf '%s\n' \
    'import hashlib' \
    'import sys' \
    '' \
    'path, want, done, base = sys.argv[1:5]' \
    'host = base.split("://")[-1].split("/")[0]' \
    'try:' \
    '    with open(path, "rb") as f:' \
    '        data = f.read()' \
    'except OSError:' \
    '    data = b""' \
    'if not data:' \
    '    print("No answer from %s; trying the next." % host)' \
    'elif hashlib.sha256(data).hexdigest() != want:' \
    '    print("The copy from %s is not the build this install line carries." % host)' \
    'else:' \
    '    for name in [m for m in sys.modules if m.split(".")[0] in ("rafiboot", "siboot")]:' \
    '        del sys.modules[name]' \
    '    sys.path.insert(0, path)' \
    '    from rafiboot import update' \
    '    version = update.place(path, want)' \
    '    with open(done, "w") as f:' \
    '        f.write(version)' \
    '    print("rafiboot %s is installed." % version)' \
    > "$WORK/check.py"
  echo "Downloading rafiboot $VERSION..."
  # Each copy is checked, and the next host tried, by what check.py
  # leaves (the done file), not by exit statuses.
  for base in $BASES; do
    if [ ! -f "$WORK/done" ]; then
      rm -f "$WORK/rafiboot.zip"
      curl -fsSL --connect-timeout 20 -o "$WORK/rafiboot.zip" "$base/$FILE"
      python3 "$WORK/check.py" "$WORK/rafiboot.zip" "$SHA256" "$WORK/done" "$base"
    fi
  done
  if [ -f "$WORK/done" ]; then
    installed=1
    echo "Next time, just type rafiboot."
    echo ""
  else
    echo "Couldn't download rafiboot. Check the internet"
    echo "connection, wait a few minutes after an"
    echo "update, and paste the line again."
  fi
fi
rm -rf "$WORK"
if [ "$installed" = 1 ] && [ -z "$RAFIBOOT_NO_START" ]; then
  python3 "$DOCS/bin/rafiboot"
fi
