#!/bin/sh
# RafiBoot for Open Minis — Rafi's route, and anyone who still has Minis.
#
# Run in Open Minis's Shell Terminal (Minis 1.16 or later), with
# LocalDevVPN connected:
#
#   wget -qO- https://raw.githubusercontent.com/Rafi918/rafisign/main/boot/minis/rafiboot.sh | sh
#
# Flow: this script checks the environment, downloads the official siboot
# engine (FrizzleM/siboot) and checks it against the pinned SHA-256 below,
# downloads the RafiSign IPA from our own release and checks it too, then
# runs siboot: it pairs this iPhone with itself, asks for YOUR Apple ID
# itself (this script never sees, asks for, or logs credentials), signs
# and installs SideInstaller. After that, RafiSign itself is installed
# through SideInstaller's Custom .ipa — the hand-off is marked SEAM below.
#
# The pins below are a copy of boot/components.conf — keep them in sync.
set -eu

# --- pins (copy of boot/components.conf) -----------------------------------
SIBOOT_VERSION="0.22.0"
SIBOOT_SIZE="12274664"
SIBOOT_SHA256="2d618601e6b54bd9c2d6ff24f31d2c14a79419e92eff4a33d9edcf31a77cfade"
SIBOOT_URLS="https://raw.githubusercontent.com/FrizzleM/siboot/main/minis/bin/siboot-aarch64
https://fastly.jsdelivr.net/gh/FrizzleM/siboot@main/minis/bin/siboot-aarch64
https://gcore.jsdelivr.net/gh/FrizzleM/siboot@main/minis/bin/siboot-aarch64
https://cdn.jsdelivr.net/gh/FrizzleM/siboot@main/minis/bin/siboot-aarch64"
RAFISIGN_IPA_URL="https://github.com/Rafi918/rafisign/releases/download/v1.0.0/LiveContainer+SideStore.ipa"
RAFISIGN_IPA_SHA256=""
# ---------------------------------------------------------------------------

GREEN='\033[1;32m'
CLAY='\033[1;31m'
RESET='\033[0m'

say()  { printf '%s\n' "$1"; }
ok()   { printf "${GREEN}✓${RESET} %s\n" "$1"; }
warn() { printf "${CLAY}▲${RESET} %s\n" "$1"; }
fail() { printf "${CLAY}✗${RESET} %s\n" "$1" >&2; exit 1; }

say "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
say "  RafiBoot — مثبّت RafiSign (طريق Minis)"
say "  رافي رعد · DEV RAFI · dev-rafi.me"
say "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# --- 1. Environment checks --------------------------------------------------
case "$(uname -m)" in
  aarch64 | arm64) ;;
  *) fail "RafiBoot يشتغل جوّا Open Minis على آيفون (aarch64). هذا الشل: $(uname -m)." ;;
esac

if [ -d /var/minis ]; then
  ok "Open Minis موجود."
else
  warn "ما لقيت /var/minis — تأكد إنك مشغّل السكربت من Shell Terminal مال Open Minis، مو من تطبيق ثاني."
fi

fetch() {
  # fetch <url> <dest> — one download, giving up on a silent source.
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 20 -y 30 -Y 1 "$1" -o "$2"
  else
    wget -q -T 30 -O "$2" "$1"
  fi
}

sha_of() { sha256sum "$1" | cut -d ' ' -f 1; }
host_of() { printf '%s\n' "$1" | cut -d / -f 3; }

WORK="$HOME/.rafiboot"
mkdir -p "$WORK/bin" "$WORK/downloads"

# --- 2. The siboot engine, pinned and verified ------------------------------
BIN="$WORK/bin/siboot"
if [ -f "$BIN" ] && [ "$(sha_of "$BIN")" = "$SIBOOT_SHA256" ]; then
  ok "محرك siboot $SIBOOT_VERSION موجود وحديث."
else
  got=
  for base in $SIBOOT_URLS; do
    say "دا أنزّل محرك siboot من $(host_of "$base")…"
    if fetch "$base" "$BIN.part" && [ "$(sha_of "$BIN.part")" = "$SIBOOT_SHA256" ]; then
      got=$base
      break
    fi
    rm -f "$BIN.part"
    warn "هذا المصدر ما نفع (تنزيل فاشل أو بصمة مختلفة) — أجرّب اللي بعده."
  done
  [ -n "$got" ] || fail "ما قدرت أنزّل محرك siboot مطابق للبصمة من أي مصدر رسمي. تأكد من الإنترنت وارجع شغّل نفس السطر. البصمة الرسمية تنشر بس بمستودع FrizzleM/siboot."
  chmod 755 "$BIN.part"
  mv "$BIN.part" "$BIN"
  ok "المحرك نزل وطابق بصمة التحقق ($SIBOOT_SIZE بايت)."
fi
ln -sf "$BIN" /usr/local/bin/siboot 2>/dev/null || true

# --- 3. The RafiSign IPA, pinned and verified -------------------------------
# SEAM (release): the v1.0.0 release of Rafi918/rafisign is not published
# yet, so RAFISIGN_IPA_SHA256 is empty on purpose and the script stops
# here instead of trusting an unverified IPA. Publish the release, fill
# the pin in components.conf and here, and this section runs.
if [ -z "$RAFISIGN_IPA_SHA256" ]; then
  fail "نسخة RafiSign الرسمية (إصدار GitHub) بعدها ما منشورة، فبصمة تحققها فارغة — أوقف هنا مقصوداً. من تُنشر النسخة وتنحط بصمتها، هذا السكربت يكمل وحده."
fi

IPA="$WORK/downloads/RafiSign.ipa"
if [ -f "$IPA" ] && [ "$(sha_of "$IPA")" = "$RAFISIGN_IPA_SHA256" ]; then
  ok "ملف RafiSign موجود وحديث."
else
  say "دا أنزّل RafiSign…"
  fetch "$RAFISIGN_IPA_URL" "$IPA.part" \
    || fail "فشل تنزيل RafiSign. تأكد من الإنترنت وارجع شغّل نفس السطر."
  if [ "$(sha_of "$IPA.part")" != "$RAFISIGN_IPA_SHA256" ]; then
    rm -f "$IPA.part"
    fail "ملف RafiSign اللي نزل ما طابق بصمة التحقق الرسمية. ما راح ينثبّت. لا تنزّله من أي مكان ثاني — النسخة الرسمية بس بمستودع Rafi918/rafisign."
  fi
  mv "$IPA.part" "$IPA"
  ok "RafiSign نزل وطابق بصمة التحقق."
fi

# --- 4. Pairing + sign-in + SideInstaller, by the siboot engine -------------
say ""
say "هسه المحرك يكمل: إقران الآيفون بنفسه (أول مرة)، بعدها يطلب حساب Apple"
say "منك هو — اكتبه عنده بس، وخلّي Minis مفتوح لحد ما يكول خلص."
say "إذا طلب LocalDevVPN، شغّله وارجع."
say ""

# Piped into sh, stdin is this script while siboot's prompts need the
# terminal — hand stdin over, the same trick the official installer uses.
if [ -t 0 ]; then
  "$BIN"
elif [ -r /dev/tty ] && (: < /dev/tty) 2>/dev/null; then
  "$BIN" < /dev/tty
else
  "$BIN"
fi

ok "SideInstaller انثبّت (أو كان مثبّت)."
say ""

# --- 5. SEAM: hand-off — install RafiSign inside SideInstaller --------------
# siboot's engine installs SideInstaller itself; it does not take a custom
# IPA. The remaining step uses SideInstaller's own Custom .ipa install.
# Its ask-first link (sideinstaller://install?url=…) is tried when an
# opener exists in this shell; whether Minis hands the link to
# SideInstaller is NOT verified on a device yet, so the manual steps are
# printed either way and are the source of truth.
ENCODED=$(printf '%s' "$RAFISIGN_IPA_URL" | sed 's/:/%3A/g; s|/|%2F|g')
LINK="sideinstaller://install?url=$ENCODED"
if command -v minis-open >/dev/null 2>&1; then
  minis-open "$LINK" 2>/dev/null || true
fi

say "باقي خطوة وحدة — تثبيت RafiSign نفسه من SideInstaller:"
say "  ١. افتح SideInstaller (وLocalDevVPN متصل)."
say "  ٢. روح لصفحة التثبيت واختار «Custom .ipa» وبعدها «من رابط»."
say "  ٣. الصق هذا الرابط:"
say "     $RAFISIGN_IPA_URL"
say "  ٤. هو يوقّعه بحسابك ويثبّته. إذا ظهرت نافذة تسألك عن الرابط، وافق."
say ""
say "من يخلص وتشوف RafiSign على الشاشة الرئيسية:"
say "  • افتح RafiSign وسجّل دخولك مرة وحدة — إعدادات الدخول مضبوطة منّا"
say "    مسبقاً جوّا التطبيق، ما تحتاج تعدّل أي شي."
say "  • خلّي LocalDevVPN متصل بأول تشغيل."
say "  • من هاللحظة التجديد يصير تلقائياً من RafiSign نفسه."
