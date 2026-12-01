#!/bin/sh
# RafiBoot for rootshell — the loader.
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
# The pins below are a copy of boot/components.conf — keep them in sync.
set -eu

# --- pins (copy of boot/components.conf) -----------------------------------
RAFIBOOT_WASM_URL="https://github.com/Rafi918/rafisign/releases/download/rafiboot-v0.1.0/rafiboot.wasm"
RAFIBOOT_WASM_SHA256="bc9cba055e64e149702338c1b473fd0c695e65e249d2644268fe1b4764a16b0f"
RAFISIGN_IPA_URL="https://github.com/Rafi918/rafisign/releases/download/v1.0.0/LiveContainer+SideStore.ipa"
# ---------------------------------------------------------------------------

say()  { printf '%s\n' "$1"; }
ok()   { printf '✓ %s\n' "$1"; }
fail() { printf '✗ %s\n' "$1" >&2; exit 1; }

say "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
say "  RafiBoot — مثبّت RafiSign"
say "  رافي رعد · DEV RAFI · dev-rafi.me"
say "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# The Wasm core (rafiboot.wasm) is built (stage 19; CircleCI pipeline
# #8) for release rafiboot-v0.1.0, pinned above. This guard stays as a
# fail-closed check:
# if the pin were ever empty, the loader stops instead of running an
# unverified file with your Apple ID.
if [ -z "$RAFIBOOT_WASM_SHA256" ]; then
  fail "بصمة تحقق محرك RafiBoot فارغة بهذا المحمّل — ما نشغّل أي ملف بدون بصمة تحقق. نزّل المحمّل من مستودع Rafi918/rafisign الرسمي بس."
fi

cd "$HOME" || fail "ما قدرت أوصل لمجلد البيت."
[ -d bin ] || mkdir bin
[ -d .rafiboot ] || mkdir .rafiboot

sha_of() {
  # Print the SHA-256 of file $1, using whatever tool this shell has.
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d ' ' -f 1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d ' ' -f 1
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 "$1" | sed 's/^.*= //'
  else
    return 1
  fi
}

BIN="$HOME/bin/rafiboot.wasm"
if [ -f "$BIN" ] && [ "$(sha_of "$BIN")" = "$RAFIBOOT_WASM_SHA256" ]; then
  ok "محرك RafiBoot موجود وحديث."
else
  say "دا أنزّل محرك RafiBoot…"
  curl -fsSL -o "$BIN.new" "$RAFIBOOT_WASM_URL" \
    || fail "فشل تنزيل المحرك. تأكد من الإنترنت وارجع شغّل نفس السطر."
  got="$(sha_of "$BIN.new")" \
    || fail "ما لقيت أداة لحساب بصمة التحقق (sha256) بهذا الشل — ما أقدر أتحقق من الملف، فما راح أشغّله."
  if [ "$got" != "$RAFIBOOT_WASM_SHA256" ]; then
    rm -f "$BIN.new"
    fail "الملف اللي نزل ما طابق بصمة التحقق الرسمية. ما انشغّل شي. إذا تكررت، لا تحاول من أي رابط ثاني — البصمة الصح تنشر بس بمستودع Rafi918/rafisign."
  fi
  mv -f "$BIN.new" "$BIN"
  chmod 755 "$BIN" 2>/dev/null || true
  ok "المحرك نزل وطابق بصمة التحقق."
fi

# A `rafiboot` command for later runs (refresh / re-run), like BariStore's.
RC="$HOME/.rootshellrc"
if [ -f "$RC" ] && grep -q 'rafiboot()' "$RC"; then
  :
else
  {
    printf '%s\n' '# RafiBoot'
    printf '%s\n' 'rafiboot() { "$HOME/bin/rafiboot.wasm" "$@"; }'
  } >> "$RC"
fi

# Atelier's installer reads the Wi-Fi address from ifconfig.txt; our core
# accepts the same file and falls back to asking when it is missing.
ifconfig > ifconfig.txt 2>/dev/null || true

say "دا أشغّل المحرك — من هنا هو يكمل وياك خطوة خطوة."
exec "$BIN" --ipa "$RAFISIGN_IPA_URL"
