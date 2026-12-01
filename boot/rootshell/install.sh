#!/bin/sh
# RafiBoot for rootshell — the loader (stage 20 rewrite).
#
# Paste ONE line into a rootshell local shell (rootshell's sh runs a script
# given with -c; it does not run pipelines of programs):
#
#   sh -c "$(curl -fsSL https://raw.githubusercontent.com/Rafi918/rafisign/main/boot/rootshell/install.sh)"
#
# What this loader does: downloads our Wasm core (rafiboot.wasm) from our
# own GitHub release, checks it against the pinned SHA-256 below, saves it
# in ~/bin, adds a `rafiboot` command to ~/.rootshellrc, and runs the core
# with the RafiSign IPA address. The core does the pairing, the Apple ID
# sign-in (it asks for the credentials itself — this script never sees,
# asks for, or stores them), the signing and the install.
#
# Stage 20: rootshell's shell has NO sha256sum, no shasum, no openssl and
# no `command` builtin (proven on a real iPhone, 2026-12-01 — the stage-19
# loader died silently at exactly that step, its download complete on
# disk). So the check moved into the core itself, upstream siboot's own
# pattern: the downloaded file verifies ITSELF —
# `rafiboot.wasm verify FILE SHA256` — and this script only ever runs a
# file that passed. The script is written in the shapes rootshell's
# interpreter is proven to run (upstream's install.sh): no pipes, no
# loops, no &&, no command substitution around the check, no set -e/-u
# (a failing command under those died without a word — every failure
# below PRINTS its reason in Arabic before it exits).
#
# The pins below are a copy of boot/components.conf — keep them in sync.

# --- pins (copy of boot/components.conf) -----------------------------------
RAFIBOOT_WASM_URL="https://github.com/Rafi918/rafisign/releases/download/rafiboot-v0.1.0/rafiboot.wasm"
# 23a96db669cf4c2a2d5f911c492db128536cb038738391a341e85c6c033a37ee is a placeholder: fill it from the stage-20
# CircleCI rebuild's dist/rafiboot.wasm.sha256 (and in components.conf)
# before this loader is published — until then it fails closed, by design.
RAFIBOOT_WASM_SHA256="23a96db669cf4c2a2d5f911c492db128536cb038738391a341e85c6c033a37ee"
RAFISIGN_IPA_URL="https://github.com/Rafi918/rafisign/releases/download/v1.0.0/LiveContainer+SideStore.ipa"
# ---------------------------------------------------------------------------

say()  { printf '%s\n' "$1"; }
ok()   { printf '✓ %s\n' "$1"; }
fail() { printf '✗ %s\n' "$1" >&2; exit 1; }

say "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
say "  RafiBoot — مثبّت RafiSign"
say "  رافي رعد · DEV RAFI · dev-rafi.me"
say "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Fail closed on an empty pin: never run a file we cannot check.
if [ -z "$RAFIBOOT_WASM_SHA256" ]; then
  fail "بصمة تحقق محرك RafiBoot فارغة بهذا المحمّل — ما نشغّل أي ملف بدون بصمة تحقق. نزّل المحمّل من مستودع Rafi918/rafisign الرسمي بس."
fi

cd "$HOME" || fail "ما قدرت أوصل لمجلد البيت."
if [ ! -d bin ]; then
  mkdir bin
fi
if [ ! -d bin ]; then
  fail "ما قدرت أنشئ مجلد bin بمجلد البيت — ما أكدر أكمل."
fi
if [ ! -d .rafiboot ]; then
  mkdir .rafiboot
fi

BIN="bin/rafiboot.wasm"
NEW="bin/rafiboot-new.wasm"

# Already installed? The core verifies itself against the pin; a pass
# skips the download entirely.
have=""
if [ -f "$BIN" ]; then
  if "$BIN" verify "$BIN" "$RAFIBOOT_WASM_SHA256"; then
    have=yes
  fi
fi
if [ -n "$have" ]; then
  ok "محرك RafiBoot موجود وطابق بصمة التحقق."
fi

if [ -z "$have" ]; then
  say "دا أنزّل محرك RafiBoot…"
  got=""
  bad=""
  if curl -fsL --connect-timeout 20 -o "$NEW" "$RAFIBOOT_WASM_URL"; then
    if "$NEW" verify "$NEW" "$RAFIBOOT_WASM_SHA256"; then
      got=yes
    else
      bad=yes
    fi
  fi
  if [ -z "$got" ]; then
    say "المحاولة الأولى ما اكتملت — دا أعيد التنزيل…"
    if curl -fsL --connect-timeout 20 -o "$NEW" "$RAFIBOOT_WASM_URL"; then
      if "$NEW" verify "$NEW" "$RAFIBOOT_WASM_SHA256"; then
        got=yes
      else
        bad=yes
      fi
    fi
  fi
  if [ -z "$got" ]; then
    rm -f "$NEW"
    if [ -n "$bad" ]; then
      fail "الملف اللي نزل ما طابق بصمة التحقق الرسمية. ما انشغّل شي. إذا تكررت، لا تحاول من أي رابط ثاني — البصمة الصح تنشر بس بمستودع Rafi918/rafisign."
    fi
    fail "فشل تنزيل المحرك. تأكد من الإنترنت وارجع شغّل نفس السطر."
  fi
  mv -f "$NEW" "$BIN" || fail "المحرك نزل وطابق بصمة التحقق، بس ما قدرت أثبّته بمكانه. ارجع شغّل نفس السطر."
  ok "المحرك نزل وطابق بصمة التحقق."
fi

# A `rafiboot` command for later runs (refresh / re-run), like BariStore's.
RC="$HOME/.rootshellrc"
rcdone=""
if [ -f "$RC" ]; then
  if grep -q 'rafiboot()' "$RC"; then
    rcdone=yes
  fi
fi
if [ -z "$rcdone" ]; then
  printf '%s\n' '# RafiBoot' >> "$RC"
  printf '%s\n' 'rafiboot() { "$HOME/bin/rafiboot.wasm" "$@"; }' >> "$RC"
fi

# Atelier's installer reads the Wi-Fi address from ifconfig.txt; our core
# accepts the same file and falls back to asking when it is missing.
ifconfig > ifconfig.txt || true

say "دا أشغّل المحرك — من هنا هو يكمل وياك خطوة خطوة."
"$BIN" --ipa "$RAFISIGN_IPA_URL"
