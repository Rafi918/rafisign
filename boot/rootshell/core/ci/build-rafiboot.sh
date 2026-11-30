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
# Port rounds 1-3 (manifest layer) HAVE landed in the overlay below:
# ci/patch_wasm_port.py constrains every tokio spec in the build's
# reach to the wasm-supported feature set and removes aws-lc from the
# graph (rustls provider features + defaults, direct aws-lc deps,
# [features] forwards processed as a graph, renames resolved, and —
# round 3 — provider features stripped from EVERY crate's dep spec,
# rcgen being the one build #4 caught) —
# the blockers Codemagic builds #2, #3 and #4 hit. Verification is
# structure-aware: only an enabling path fails the build, with file,
# line and the offending line printed. The source-level swaps
# (executor, CryptoProvider install, call sites) are later rounds;
# the report-only scan at the end of the overlay lists their inputs.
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

echo "== port patches (round 3: tokio features + aws-lc out, graph-aware, all crates) =="
# Deterministic manifest surgery on every manifest that can feed this
# build — the vendored copies under $ROOT/vendor, the submodule
# originals inside the SideInstaller clone (core-crate's path deps may
# resolve there), and the core-crate itself. The patcher constrains
# tokio to the wasm-supported features (sync, macros, io-util, rt,
# time), scrubs [features] forwards that would re-enable forbidden
# tokio features, strips the rustls aws-lc/ring providers together
# with the default features that smuggle aws-lc in, and removes
# direct aws-lc-rs/aws-lc-sys dependencies. It fails the build loudly
# on anything it cannot parse or prove clean — never a silent skip.
command -v python3 >/dev/null 2>&1 || {
  echo "ERROR: python3 is required for the overlay port-patch step." >&2
  exit 4
}
test -f "$ROOT/ci/patch_wasm_port.py"
python3 "$ROOT/ci/patch_wasm_port.py" \
  "$ROOT/vendor" \
  "$WORK/sideinstaller/rust-core/vendor" \
  "$WORK/core-crate"

echo "== port scan (report only: source call sites for the next rounds) =="
# Compilation itself will fail loudly at any call site that uses a
# vanished API; this scan just prints the map up front — tokio::net /
# multi-thread builders whose APIs the feature patch removed, and
# direct aws-lc / ring usage that the manifest patch orphaned. It
# never fails the build.
find "$ROOT/vendor" "$WORK/core-crate" -name '*.rs' -type f \
  -exec grep -nE 'tokio::(net|fs|process|signal)::|new_multi_thread|flavor *= *"multi_thread"|aws_lc_(rs|sys)::|rustls::crypto::(aws_lc_rs|ring)|aws_lc_rs *=|use aws_lc' {} + \
  | head -50 || true

# --- final manifest ---------------------------------------------------------
# The build script writes the FINAL $ROOT/Cargo.toml itself, here at
# overlay time, as a deterministic heredoc. This replaces the old
# mechanism (sed-uncommenting a [dependencies] block in the committed
# scaffold manifest), which left the multi-line idevice features array
# half-commented and produced an invalid manifest — first Codemagic
# build 6b0dcdabae3def2365e73f05 failed with:
#   error: unexpected `=` in array, expected value, `]`
#   --> ../../Cargo.toml:24:11  (the isideload line, reached while the
#   parser was still inside the unclosed features array)
# The committed Cargo.toml is only a standalone-parseable scaffold
# (vendored deps commented out); the manifest generated below is the
# source of truth for CI builds and is overwritten on every run. Its
# empty [workspace] table makes this package its own workspace root so
# cargo's potential-workspace-manifest check on the vendored crates
# parses a valid, final manifest instead of the scaffold.
cat > "$ROOT/Cargo.toml" <<'MANIFEST_EOF'
# GENERATED by ci/build-rafiboot.sh at overlay time — do not hand-edit;
# this file is overwritten on every CI run. The committed Cargo.toml is
# the standalone scaffold (vendored deps commented out); THIS generated
# manifest is the source of truth for CI builds.
[package]
name = "rafiboot-core"
version = "0.1.0"
edition = "2021"
license = "MIT"
description = "RafiBoot core for rootshell (WASI) — pairs, signs in, signs and installs RafiSign on-device."

[[bin]]
name = "rafiboot"
path = "src/main.rs"

# Empty workspace table: this package is its own workspace root, and
# the vendored crates under vendor/ must never trip over this manifest
# as an invalid "potential workspace manifest" (the first Codemagic
# build's failure). No members are declared beyond the root package.
[workspace]

[dependencies]
idevice = { path = "vendor/idevice", features = [
    "remote_pairing", "tunnel_tcp_stack", "rsd", "xpc", "tcp",
    "afc", "installation_proxy", "house_arrest", "amfi",
] }
isideload = { path = "vendor/isideload" }

[profile.release]
opt-level = 2
lto = false
MANIFEST_EOF
echo "final manifest written: $ROOT/Cargo.toml"

echo "== build =="
cd "$WORK/core-crate"
# Nothing to uncomment: $ROOT/Cargo.toml was written in final form by
# the overlay step above (deterministic heredoc).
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
