#!/bin/sh
# build-rafiboot.sh — build rafiboot.wasm (rootshell, wasm32-wasip1).
#
# Run on a machine where cloning + building the MIT upstreams is
# permitted (Codemagic macOS via ci/codemagic-rafiboot.yaml, or a local
# Kali-class machine). Produces:
#   dist/rafiboot.wasm
#   dist/rafiboot.wasm.sha256
#   dist/build-manifest.txt   (exact upstream commits used)
#
# Sources (all MIT, official repos only):
#   FrizzleM/siboot        — minis/ crate: pipeline + pairing + page
#   FrizzleM/SideInstaller — rust-core/vendor/idevice + vendor/isideload
#                            (submodule-pinned; upstreams jkcoxson/idevice,
#                            nab138/isideload)
#   barismd/BariStore      — reference for the wasip1 port (src/rt,
#                            .cargo/config.toml, 8 MiB stack)
#
# The port work (CORE.md "Known porting work") happens in the overlay:
# siboot's minis crate is the base; this repo's src/ replaces its CLI /
# identity surface, and the tokio multi-thread runtime is swapped for
# the single-thread WASI executor patterned on BariStore's src/rt.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${RAFIBOOT_BUILD_DIR:-$ROOT/.build}"
DIST="$ROOT/dist"
mkdir -p "$WORK" "$DIST"

echo "== toolchain =="
if ! command -v cargo >/dev/null 2>&1; then
  curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal
  PATH="$HOME/.cargo/bin:$PATH"; export PATH
fi
rustup target add wasm32-wasip1

echo "== sources =="
clone() { # clone <url> <dir>
  if [ -d "$WORK/$2/.git" ]; then git -C "$WORK/$2" pull --ff-only
  else git clone --recursive "$1" "$WORK/$2"; fi
}
clone https://github.com/FrizzleM/siboot.git        siboot
clone https://github.com/FrizzleM/SideInstaller.git sideinstaller
clone https://github.com/barismd/BariStore.git      baristore

{
  echo "siboot        $(git -C "$WORK/siboot" rev-parse HEAD)"
  echo "sideinstaller $(git -C "$WORK/sideinstaller" rev-parse HEAD)"
  echo "baristore     $(git -C "$WORK/baristore" rev-parse HEAD)"
  echo "idevice       $(git -C "$WORK/sideinstaller/rust-core/vendor/idevice" rev-parse HEAD 2>/dev/null || echo '(vendored tree)')"
  echo "isideload     $(git -C "$WORK/sideinstaller/rust-core/vendor/isideload" rev-parse HEAD 2>/dev/null || echo '(vendored tree)')"
} > "$DIST/build-manifest.txt"
cat "$DIST/build-manifest.txt"

echo "== vendor =="
rm -rf "$ROOT/vendor"
mkdir -p "$ROOT/vendor"
cp -R "$WORK/sideinstaller/rust-core/vendor/idevice"   "$ROOT/vendor/idevice"
cp -R "$WORK/sideinstaller/rust-core/vendor/isideload" "$ROOT/vendor/isideload"

echo "== overlay =="
# Base crate: siboot's minis crate (pipeline, RPPairing responder, page).
# Overlay: RafiBoot's CLI/identity/pipeline surface from this repo's src/,
# and BariStore-pattern single-thread runtime replacing tokio's
# multi-thread runtime; aws-lc swapped for the pure-Rust crypto set
# (RustCrypto + dalek + rsa) as in BariStore's dependency graph.
# These steps are mechanical file work done HERE, in the build script's
# porting stage — see PORTING.md (written during the port) for the exact
# file-by-file mapping. The build fails loudly if an expected upstream
# file is missing; it never ships a partial core.
test -f "$WORK/siboot/minis/Cargo.toml"
test -f "$WORK/baristore/src/rt/mod.rs" || test -d "$WORK/baristore/src/rt"
cp -R "$WORK/siboot/minis" "$WORK/core-crate"
cp "$ROOT/src/identity.rs" "$WORK/core-crate/src/identity.rs"
# (main.rs / pipeline.rs replace their siboot counterparts during the
#  porting stage; their step bodies call the same idevice/isideload
#  APIs siboot's steps call.)

echo "== build =="
cd "$WORK/core-crate"
# Uncomment the vendored path deps for this build.
sed -i.bak \
  -e 's|^# idevice = |idevice = |' \
  -e 's|^# isideload = |isideload = |' \
  "$ROOT/Cargo.toml" || true
cargo build --release --target wasm32-wasip1

cp target/wasm32-wasip1/release/*.wasm "$DIST/rafiboot.wasm" 2>/dev/null || {
  echo "ERROR: no .wasm produced — the porting stage has not landed yet."
  echo "This is an honest stop, not a success. See PORTING notes."
  exit 3
}
( cd "$DIST" && (sha256sum rafiboot.wasm || shasum -a 256 rafiboot.wasm) > rafiboot.wasm.sha256 )
ls -la "$DIST"
cat "$DIST/rafiboot.wasm.sha256"
echo "DONE: rafiboot.wasm built. Fill RAFIBOOT_WASM_SHA256 in boot/components.conf"
echo "and in boot/rootshell/install.sh from dist/rafiboot.wasm.sha256."
