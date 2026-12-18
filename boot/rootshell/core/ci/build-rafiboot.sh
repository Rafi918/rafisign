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
# Port round 4 (stage 7) adds the report-only == graph diagnosis ==
# step after the final manifest: build #5 proved the patches PASS on
# every reachable manifest, yet aws-lc-sys / aws-lc-rs / ring and the
# forbidden tokio features still enter the resolved graph through
# crates.io transitive dependencies. The step prints full inverted +
# feature trees (build log + dist/build-manifest.txt) so the
# [patch.crates-io] surgery round is designed from the actual parent
# chains, not guesses. It never fails the build.
# Port round 5 (stage 8) is that surgery, designed from build #6's
# diagnosis trees (build 6b0e4687ae3def2365e76e17, commit e9f18ff):
# the patcher now scrubs provider feature NAMES on any dep
# (tokio-rustls/aws-lc-rs was the leak in idevice's "aws-lc" feature)
# and forces tokio-tungstenite's spec to default-features = false
# minus "connect"; the generated manifest requests idevice and
# isideload with defaults OFF; and a new == graph surgery == step
# copies the resolved reqwest + hyper-util registry sources into the
# build tree, patches the copies with the same patcher, and wires
# them into both graphs via [patch.crates-io]. The diagnosis step
# now runs AFTER the surgery and is its proof: provider inverted
# trees must come back empty and tokio's feature tree must show
# only the wasm five.
# Port round 5.1 (stage 9) fixes the one fail-closed stop build #7
# hit: siboot's core-crate manifest ships its OWN upstream
# [patch.crates-io] section, and stage 8 refused any foreign
# section outright (exit 5) before graph B was touched. The
# surgery now MERGES into a pre-existing section: it prints the
# section for the record, preserves every upstream entry verbatim,
# and adds reqwest + hyper-util alongside. Exit 5 remains only for
# a genuine key conflict — upstream already patching one of those
# two crates to a DIFFERENT target — with both targets printed.
# The marker comment marks merged sections too, so re-runs stay
# no-ops.
# Port round 6 (stage 10) prepares the socket2 frontier. Build #8
# (6b0e4bcbae3def2365e76fa2, commit b388b4d): the surgery cleared
# BOTH graphs' provider trees and tokio v1.53.1 COMPILED — the
# wall from builds #2-#7 is down — and compilation stopped at
# socket2 v0.6.5, whose sys module does not exist for
# wasm32-wasip1. Three changes, no blind socket2 fix: (1) the
# diagnosis now prints socket2's inverted + feature trees in both
# graphs, so the next round designs from its actual parent chain;
# (2) the patcher gained a rewrite spec rule that unifies graph
# A's idevice (build #8 still resolved a second, registry idevice
# 0.1.68 through the vendored isideload's own version spec — see
# ci/patch_wasm_port.py round 5); (3) the surgery offender list is
# now THE single list (SURGERY_OFFENDERS below): adding a crate
# name there is the only change needed to copy + patch + wire it
# the same way, per graph, at its lock-resolved version.
# Port round 7 (stage 11) cuts socket2 inside the patched
# hyper-util copy. Build #9 (6b0ea12ba22642e9eb59038d, commit
# c9883b8) proved stage 10 in full (graph A: exactly one idevice,
# provider trees empty) and named socket2's parent exactly:
# hyper-util ALONE (0.1.21 in graph A, 0.1.20 in graph B — both
# already surgery copies) enables socket2 "all" via client-legacy.
# During == graph surgery ==, right after the manifest patcher
# runs on the hyper-util copy, ci/patch_hyper_util_socket2.py
# target-gates the copy's socket2 dep to non-WASI targets and
# cfg-gates every socket2 use site in its legacy HttpConnector
# (the socket2-built socket becomes a Tokio-TcpSocket constructor
# on WASI; socket2-only socket options are skipped there). The
# diagnosis now proves it with the TARGETED tree:
# `cargo tree --target wasm32-wasip1 -i socket2` must be empty;
# the all-targets tree keeps listing socket2 via hyper-util on
# purpose — the dep remains for every non-WASI target.
# Port round 8 (stage 12) lands the three pieces build #10's
# result called for. Build #10 (6b0eaa8ca22642e9eb59080d, commit
# e6cf931) proved stage 11 in CI (targeted socket2 trees empty in
# both graphs, tokio compiled) and stopped at exactly two errors
# in the patched hyper-util copy: tokio::net::{TcpSocket,
# TcpStream} unresolved on wasip1 (tokio's "net" feature does
# not exist there) plus its set_nodelay cascade. (1) TRANSPORT
# SEAM: a new patcher, ci/patch_hyper_util_transport.py, runs in
# io_surgery right after the socket2 patcher and binds the
# TcpSocket / TcpStream NAMES in the copy's legacy HttpConnector
# to a new wasi_host module's HostSocket / HostStream on WASI
# (real AsyncRead/AsyncWrite types over a rootshell host-socket
# handle); DNS moves through the seam too. The rootshell host-ABI
# FFI binding is deliberately DEFERRED behind named seam errors
# (its exact signatures are unverified) — compilation is
# complete; a connection attempt fails loudly at runtime, never
# silently. Local gate: `cargo check -p hyper-util --target
# wasm32-wasip1` CLEAN for both 0.1.20 and 0.1.21, native check
# clean in a consumer graph. (2) EXECUTOR: prep lane B's
# ci/patch_executor.py + ci/rafiboot_rt.rs are committed and
# wired as their own step after == port patches == (core-crate
# only, per the lane's INTEGRATION.md): multi-thread runtime
# construction becomes the current-thread executor; unhandled
# shapes (block_in_place, the spawn_blocking method form,
# multi-line #[tokio::main]) stop the build at that step with
# the sites named, and zero replacements prints as the red flag
# the lane prescribes — printed evidence, not a silent pass.
# (3) IDEVICE WASM-CRYPTO: idevice's own backend-selection
# feature (wasm-crypto = ["rustls", "dep:rustls-rustcrypto"]) is
# enabled in the two GENERATOR fix sites — the heredoc below and
# IDEVICE_DESIGN_FEATURES in ci/patch_wasm_port.py (the nine
# design features become ten) — so isideload's rewritten spec
# and the generated manifest both select it, and idevice's
# start_session installs the pure-Rust provider instead of
# hitting its no-backend compile_error!. The TLS prep patcher
# itself (prep lane C's patch_tls_prep.py) is NOT wired in this
# stage: its --allow-missing-seam flag does not separate its
# manifest-audit/A2 role from its source rules (B1 provider
# inserts into both mains; B2 the WebSocket helper referencing
# the not-yet-existing rafiboot_net seam module inside
# isideload), so it lands whole in stage 13, where its audits
# will find the wasm-crypto fix sites already in place.
# Port round 9 (stage 13) lands the two pieces build #11's
# result called for. Build #11 (commit d86b7eb) proved the
# executor patcher on the real siboot core-crate (15
# replacements, rafiboot_rt.rs injected, 32 worklist items) and
# stopped at exactly two UNHANDLED sites, both
# tokio::task::block_in_place in core-crate src/account.rs
# (:979 multi-line block closure; :1272 inline `|| 7` inside a
# runtime.block_on self-check). (1) EXECUTOR E6:
# ci/patch_executor.py gains the block_in_place hand-port —
# on a current-thread runtime there is no blocking pool, so a
# provable call is rewritten to run its closure body inline
# (`|| { BODY }` -> `{ BODY }` with the body byte-preserved,
# `|| EXPR` -> `(EXPR)`), brace/paren-depth aware over a
# comment/string-stripped code view with splices taken from
# the original text; move closures, parameters, explicit
# return types, the method form and unprovable closings still
# refuse with the site named, and a bare call is ported only
# when the file imports the name from tokio::task (the import
# itself is then removed — it names a function this graph
# does not have; a `pub use` re-export refuses). Verified on
# fabricated replicas of both real shapes: patched fixtures
# compile for wasm32-wasip1 and run under wasmtime printing
# the closure's exact value; negative fixtures refuse.
# (2) TLS PREP: prep lane C's ci/patch_tls_prep.py is
# committed and wired below as its own step after == graph
# diagnosis == (i.e. after the executor step, per the lane's
# sequencing). Scope, from the stage-12 deferral analysis:
# the A-series manifest rules run in FULL everywhere (A2
# strips the "aws-lc" local feature from siboot's idevice
# spec — patch_wasm_port's provider scrubbing does not cover
# that name — and A2b adds the core-crate's rustls +
# rustls-rustcrypto deps; A1/A3/A4 audit the wasm-crypto fix
# sites stage 12 landed). The B-series SOURCE rules run in
# full ONLY on the siboot core-crate (B1's provider install —
# safe there because A2b adds the deps it names in the same
# run, and its code is the lane's wasmtime-proven provider
# snippet). B1 on the generated surface crate and B2 (the
# WebSocket helper) are DEFERRED to the seam stage via the
# patcher's --defer-source-rules mode: B1's inserted code
# calls rustls_rustcrypto::provider() but no patcher rule
# adds that dep to the generated manifest (the dep belongs
# to this script's generator heredoc — a generator fix
# site), and B2's helper references the rafiboot_net.rs seam
# module, which does not exist yet; the lane's
# --allow-missing-seam flag does NOT leave isideload
# compilable in that state (the helper still references the
# missing module), so deferral is the only honest mode.
# Deferred files are verified to be in their exact expected
# pre-state and reported DEFERRED; the seam stage drops the
# flag and the same rules apply in full. The patcher also
# learned to skip .build/ trees: $WORK lives under the
# surface crate, and FrizzleM/siboot's rootshell crate is
# ALSO named "siboot" — it must never be mistaken for the
# core-crate.
# Port round 10 (stage 15) fixes the one Linux-only stop
# CircleCI pipeline #3 (commit 62bd493) hit. The executor
# phase completed there for the first time (41 replacements,
# audit CLEAN), port patches + graph surgery ran — and the
# surgery's cargo fetch for core-crate died with:
#   error: failed to load manifest for dependency `idevice`
#     failed to read `.../.build/SideInstaller/rust-core/
#       vendor/idevice/Cargo.toml`
#     No such file or directory (os error 2)
# Root cause, proven from the upstream sources: siboot's
# minis/Cargo.toml reaches its vendored deps as
# "../SideInstaller/rust-core/vendor/..." (THREE entries:
# the idevice + isideload path deps and the [patch.crates-io]
# apple-codesign-quick) — FrizzleM's own checkout has a
# capital-case SideInstaller sibling beside minis (the siboot
# repo itself carries one). This build clones FrizzleM/
# SideInstaller into "$WORK/sideinstaller" (lowercase), so on
# a case-sensitive filesystem those entries name a directory
# that does not exist. macOS's case-insensitive APFS resolved
# them anyway, which is why Codemagic builds #5-#12 passed
# this fetch and only the Linux lane exposed it. The fix is
# in == overlay == below: right after minis is copied to
# $WORK/core-crate, the "../SideInstaller/" prefix is
# rewritten to the clone's real name in every manifest the
# copy carries (the upstream checkout is never touched), and
# the step refuses to continue if a capital-case remnant
# survives. Sibling audit (stage 15): the build script's own
# clone references are all lowercase and match the dirs it
# creates; the SideInstaller rust-core tree's internal path
# refs are all lowercase "vendor/..." and match its on-disk
# dirs; idevice/isideload carry no path deps at all and
# idevice-ffi's one sibling ref ("../idevice") is correct-
# case; the ci/*.py patchers name SideInstaller/BariStore
# only in comments; the "SideInstaller" strings in minis's
# .rs sources are doc comments plus a GitHub release URL and
# the downloaded IPA's own filename — none is a path into a
# cloned tree.
# Port round 11 (stage 17) ports the surgery's reqwest copy
# the way stage 12 ported hyper-util. CircleCI pipeline #5
# (commit 6035ffc) passed every patcher step and compiled
# ~180 crates for wasip1 — hyper-util through the stage-12
# seam CLEAN — and stopped in reqwest 0.13.4 with exactly 6
# errors: the rustls_tls_conn module's `use tokio::net::
# TcpStream` (E0432), four TlsInfoFactory impls keyed on
# tokio::net::TcpStream (E0425), and the fallback provider
# helper naming rustls::crypto::aws_lc_rs (E0433 — the
# surgery scrubbed that provider out of the graph while
# reqwest's __rustls-aws-lc-rs cfg stayed on). All six were
# reproduced verbatim in a local consumer graph before the
# patcher was written. reqwest's own TcpStream references
# in the compiled feature set are type-level only (its
# connector IS hyper-util's HttpConnector; the bodies read
# the TLS session or call .connected() on the wrapped
# stack, never the stream type), so ci/
# patch_reqwest_transport.py cfg-splits each such impl to
# non-WASI and adds a generic WASI twin over the stream
# type — on WASI hyper-util's output instantiates it with
# the seam's HostStream, types agreeing by construction,
# the seam itself unforked. The provider swap rewrites the
# ONE helper (default_rustls_crypto_provider) to
# rustls_rustcrypto::provider() — idevice's wasm-crypto
# provider expression — and adds that dep to the copy's
# manifest under the same feature. mod socks is real
# tokio::net construction and stays a named frontier (the
# patcher's audit prints it; socks is off in both graphs).
# Local gates: the 6 errors reproduced, then `cargo check
# -p reqwest --target wasm32-wasip1` CLEAN for both the
# 0.13.4 and 0.13.5 copies, native check clean, fixture
# suite green. The patcher runs below in io_surgery,
# immediately after patch_io_crate (whose patch_wasm_port
# pass its manifest anchors require), mirroring the
# hyper-util patchers' fail-loud exit-5 semantics.
# Port round 12 (stage 18) ports the two VENDORED crates,
# idevice 0.1.63 + isideload 0.2.22. CircleCI pipeline #6
# (commit d9130f1) passed every patcher step, compiled
# reqwest through the stage-17 seam, and stopped in the
# vendor trees with exactly 4 errors each: idevice's
# wasmtimer re-exports (E0433 x2 — the dep is optional and
# enabled only by the browser-oriented `wasm` feature this
# graph never enables, while lib.rs routes `time` to
# wasmtimer on every wasm32 target) and provider.rs's
# tokio::net::TcpStream (E0432 + E0433); isideload's
# rcgen::KeyPair (E0432 — gated behind rcgen's `crypto`
# feature, which is a hard compile_error! without one of
# the ring / aws_lc_rs provider features, both C providers
# scrubbed from every graph, so NO rcgen provider feature
# can run on wasip1) and tokio::fs::write (E0433). Local
# reproduction enumerated isideload's wave in full: 5
# errors (the KeyPair import, three tokio::fs sites, and
# the deferred B2 connect_async). ci/patch_vendor_wasi.py
# fixes the vendor trees in place: a wasip1-only wasmtimer
# target table in idevice's manifest; provider.rs's
# TcpStream cfg-split over a new crate-internal wasi_host
# seam module (stage 12's seam discipline — every host op
# returns the named seam error until the rootshell ABI
# binding stage); cert_identity's CSR signed through
# rcgen's UNGATED SigningKey trait by the pure-Rust rsa
# crate (same key, same DN, same CSR shape; isideload's
# rsa spec gains its "sha2" feature for rsa::sha2::Sha256);
# the three tokio::fs sites moved to std::fs; and the
# rafiboot_net.rs seam module that patch_tls_prep.py's B2
# rule requires — so the tls prep step below now runs B2
# IN FULL on both vendor trees (their --defer-source-rules
# flags are gone; the $ROOT invocation keeps deferring
# B1-surface, whose dep belongs to the generator heredoc).
# idevice's usbmuxd tokio::net sites stay a named frontier
# (feature-gated off in both graphs; the patcher's audit
# allowlists exactly those hits and asserts the gate).
# Local gates: both waves reproduced verbatim, then
# `cargo check --target wasm32-wasip1` CLEAN for idevice +
# isideload in a consumer graph mirroring CI's feature
# selection, native check clean, fixture suite 16/16, and
# the patcher's output on a fresh tree byte-identical to
# the gate tree. The patcher runs as its own step
# immediately before == tls prep patches == (its anchors
# are the post-port-patch shapes, and rafiboot_net.rs must
# exist before B2 runs); set -e stops the build on any
# failure, like the tls prep step it precedes.
#
# Stage 19 (this commit): the siboot CORE CRATE itself.
# Pipeline #7 (8e5ed30) proved stage 18 in full — idevice +
# isideload compiled clean — then stopped at exactly one
# error inside the core crate: main.rs's
# `mod apple_session;` resolves through a #[path] spelling
# `SideInstaller` with a capital S; the clone directory is
# lowercase. Step 1 (in == overlay ==, right after the
# stage-15 manifest normalization): ci/patch_case_paths.py
# normalizes case-mismatched relative path literals in the
# copied core-crate SOURCES (#[path] + include! family),
# segment-exactly, with an existence proof for every
# rewritten literal, an audit that no capital-case
# directory segment survives, and a fixture suite
# (ci/test_patch_case_paths.py, 17/17 locally). It found
# exactly 2 literals in the real crate (apple_session +
# error_text). Step 2 (== core wasi patches ==, its own
# step immediately before == build ==, after every earlier
# patcher so its anchors are the final shapes):
# ci/patch_core_wasi.py ports the crate's own WASI surface —
# a rafiboot_net seam module (HostStream/HostListener,
# named seam errors, no FFI), import cfg-splits under the
# original names, ctrl_c helper twins, read_pairing_file
# twins over idevice's ungated from_bytes, a bridge-call
# WASI twin with the named host-seam error, web.rs's unix
# split (saved.rs's own shape), and a WASI twin of ui.rs's
# term module whose answers are the native module's
# no-settings answers. Its audit scans the whole src/ tree
# in code view: no tokio::net/process/signal/fs or
# std::os::unix may survive outside a cfg span that guards
# it out of the WASI build. Local gates: the 37-error wave
# reproduced verbatim from a pristine run of this script,
# then `cargo check --target wasm32-wasip1` AND
# `--all-targets` CLEAN on the hand-built gate tree, native
# check clean (gate-only manifest deltas, mirroring stage
# 18), fixture suites for both new patchers, and the
# patchers' output on a fresh tree byte-identical to the
# gate tree. Pipeline #8's proof: the log passes
# == case paths == (2 literals), == core wasi patches ==,
# and == build == compiles siboot v0.22.1 itself.
#
# Stage 21 (this commit): the rootshell read cap. Device proof
# (stage 20's first run) + VERIFY_READ_DIAGNOSIS.md: rootshell's
# WASI host returns FS read replies as base64 JSON through a
# 64 KiB SharedArrayBuffer slot, so any single fd_read over
# ~49,100 bytes is EINVAL (os error 28). Modern std sizes a
# one-shot fs::read from fstat — stage 20's run_verify asked
# for all 8,962,286 bytes at once and died on device.
# patch_verify_cmd.py's run_verify now streams in 32 KiB
# chunks, and the new ci/patch_chunked_io.py streams the
# audit's other reachable sites (core install.rs AFC upload
# loop; isideload bundle.rs Info.plist).
#
# Stage 21b (this commit): the upstream clones are PINNED.
# Pipeline #14 (stage 21, commit 652845d7) died 7 s into
# == build ==, right after == overlay ==, with exit 1 and
# NO error text: BariStore's default branch had moved to
# its 1.3.0 a-Shell rewrite, which deletes the Rust src/
# tree outright (src/rt/mod.rs was deleted upstream in
# 0037508, 2026-11-30), so the overlay's existence guard
#   test -f "$WORK/baristore/src/rt/mod.rs" || test -d "$WORK/baristore/src/rt"
# failed — and test prints nothing, so set -eu stopped the
# script in silence before any stage-21 step ran. Every
# earlier pipeline and every local gate had cloned a
# BariStore that still carried src/rt (the gates still
# do — their trees are the old pins). Siboot's HEAD had
# drifted too (8e13dd2e -> c1a963ea) without breaking
# anything yet: the same unpinned-HEAD hazard. The pins
# in == sources == below are the exact commits the gates
# and every successful pipeline built against — stage
# 19's CI build-manifest.txt records all three — so the
# build is reproducible and upstream drift can no longer
# move it. Bump a pin only together with a gate run
# against the new tree.
#
# Stage 22 (this commit): std paths-API panics on
# wasm32-wasip1 (rustc 1.100). Device proof (stage 21's
# first full run): download + verify pass, the core
# launches, then traps before step 1 —
# std::env::split_paths is a panic stub in 1.100's std
# (sys/paths/unsupported.rs) and web::available() calls
# it on every full run wherever PATH is set (main, and
# again in preflight). The same audit found
# std::env::temp_dir() — an unconditional panic stub on
# wasip1 (sys/paths/wasi.rs) — on the signing path
# (isideload Application::new, reached with the IPA
# file), and sign_app's tokio::task::spawn_blocking,
# which can only fail there (no thread spawn on
# wasip1). The new ci/patch_wasi_paths.py replaces all
# three (local PATH splitter with std's exact unix
# semantics; "/tmp" on wasi as upstream spells it;
# inline extraction, the rafiboot_rt shim's port).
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
# Stage 21b: pinned clones (see the stage-21b header note).
# The pins are the gate-proven, CI-proven commits; a fresh
# clone is checked out at its pin and an existing checkout
# is fetched and moved to its pin, so == sources == always
# leaves the three trees at exactly these commits (which
# is also what the build-manifest below then records).
SIBOOT_PIN=8e13dd2e13ad888de45bb866d65c200538d106d1
SIDEINSTALLER_PIN=9427f131969551ce4a0d7b127be500e3567805a1
BARISTORE_PIN=25f161c10df1f84af4bd06cad6ae1ff9b06fbf4f
clone() { # clone <url> <dir> <pinned-commit>
  if [ -d "$WORK/$2/.git" ]; then git -C "$WORK/$2" fetch --quiet origin
  else git clone --recursive "$1" "$WORK/$2"; fi
  git -C "$WORK/$2" checkout --quiet "$3"
  git -C "$WORK/$2" submodule update --init --recursive
}
clone https://github.com/FrizzleM/siboot.git        siboot        "$SIBOOT_PIN"
clone https://github.com/FrizzleM/SideInstaller.git sideinstaller "$SIDEINSTALLER_PIN"
clone https://github.com/barismd/BariStore.git      baristore     "$BARISTORE_PIN"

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
# Stage 15: normalize the copied core-crate's sibling paths to
# the clone's real (lowercase) name — upstream minis/Cargo.toml
# says "../SideInstaller/..." (see the stage-15 header note);
# on a case-sensitive filesystem that directory does not exist
# and the graph surgery's cargo fetch dies loading the idevice
# manifest. Only the COPY is rewritten; the upstream checkout
# is never touched. sed's attached-suffix -i form is the
# portable one (GNU + BSD). Fail loudly if a remnant survives.
find "$WORK/core-crate" -name Cargo.toml -type f | while IFS= read -r _mf; do
  sed -i.rafiboot-bak 's|\.\./SideInstaller/|../sideinstaller/|g' "$_mf"
  rm -f "$_mf.rafiboot-bak"
done
if grep -rq '\.\./SideInstaller/' "$WORK/core-crate" --include='Cargo.toml'; then
  echo "ERROR: capital-case ../SideInstaller/ path remnant in the" >&2
  echo "       copied core-crate manifests — the surgery's cargo" >&2
  echo "       fetch cannot resolve it on a case-sensitive" >&2
  echo "       filesystem (stage 15)." >&2
  exit 5
fi
echo "stage 15: core-crate sibling paths normalized to ../sideinstaller/"
grep -rn 'path = "\.\./sideinstaller/' "$WORK/core-crate" --include='Cargo.toml' | sed 's/^/   /' || true
# Stage 19 step 1: the same case mismatch lives in the copied
# core-crate's SOURCES — main.rs's `mod apple_session;` (and
# error_text.rs) resolve through #[path] literals spelling
# ../../SideInstaller/... with a capital S; pipeline #7
# stopped at exactly that error after stage 18 was proven.
# ci/patch_case_paths.py normalizes the directory segments
# of relative path literals (#[path] + include! family),
# proves every rewritten literal's target exists, and fails
# loudly on any surviving capital-case segment or unknown
# case shape. Runs here, inside == overlay ==, so every
# later step sees the final source paths.
echo "== overlay: source case paths (stage 19 step 1) =="
test -f "$ROOT/ci/patch_case_paths.py"
python3 "$ROOT/ci/patch_case_paths.py" "$WORK/core-crate"
cp "$ROOT/src/identity.rs" "$WORK/core-crate/src/identity.rs"
# (main.rs / pipeline.rs replace their siboot counterparts during the
#  porting stage; their step bodies call the same idevice/isideload
#  APIs siboot's steps call.)

echo "== port patches (rounds 1-4: tokio features + aws-lc out, graph-aware, all crates, forced spec rules) =="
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

echo "== executor patches (single-thread WASI executor swap) =="
# Stage 12, per prep lane B's INTEGRATION.md — the lane's files
# (ci/patch_executor.py + ci/rafiboot_rt.rs) are committed
# alongside this script. Placement is the lane's prescription:
# after == port patches == (the manifest layer defines the graph
# this source patch is written against), before == port scan ==
# (so the scan shows the post-patch tree). Core-crate only for
# v1 — the vendored idevice/isideload are libraries and do not
# construct the process runtime. Under set -eu the patcher's
# exit 2 (an unhandled site, named in its output) stops the
# build HERE, not at a downstream rustc wall; its printed
# summary is the proof (INTEGRATION.md proof list) — 0
# replacements is a red flag to report, not a silent pass.
test -f "$ROOT/ci/patch_executor.py"
test -f "$ROOT/ci/rafiboot_rt.rs"
python3 "$ROOT/ci/patch_executor.py" "$WORK/core-crate"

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
# Stage 8 (graph surgery round 1): defaults OFF for both vendored
# deps. idevice's default set contains its "aws-lc" feature, which
# forwards rustls/aws_lc_rs + tokio-rustls/aws-lc-rs (build #6's
# diagnosis) — with defaults on, the provider enters graph A through
# OUR OWN spec even after the vendored manifest is patched. Exactly
# the ten CORE.md design features are requested instead.
idevice = { path = "vendor/idevice", default-features = false, features = [
    "remote_pairing", "tunnel_tcp_stack", "rsd", "xpc", "tcp",
    "afc", "installation_proxy", "house_arrest", "amfi",
    # Stage 12: "wasm-crypto" is idevice's OWN backend-selection
    # feature (it pulls rustls + rustls-rustcrypto) — with it,
    # start_session installs the pure-Rust rustls provider on
    # wasm32; without it, that code path is a compile_error! (no
    # backend selected). Kept in sync with IDEVICE_DESIGN_FEATURES
    # in ci/patch_wasm_port.py — the TLS prep lane's audit (A4)
    # requires exactly this set in this manifest.
    "wasm-crypto",
] }
# isideload: defaults OFF, only the features CORE.md's pipeline
# provably needs — "install" (sign_app + on-device install, pipeline
# steps 5-6) and "fs-storage" (session state as files under
# ~/.rafiboot/, CORE.md's state design). "keyring-storage" is
# dropped on purpose: rootshell / WASI has no OS keyring for it to
# talk to. If a later round proves another default feature
# load-bearing, it comes back named, not by re-enabling defaults.
isideload = { path = "vendor/isideload", default-features = false,
              features = ["install", "fs-storage"] }

[profile.release]
opt-level = 2
lto = false
MANIFEST_EOF
echo "final manifest written: $ROOT/Cargo.toml"

echo "== graph surgery (rounds 5-6: [patch.crates-io] for the offender list) =="
# Stage 8 — designed from build #6's == graph diagnosis == trees
# (build 6b0e4687ae3def2365e76e17, commit e9f18ff). The vendored
# manifests are clean, but two crates.io crates still poison both
# graphs from inside their own registry manifests:
#   * reqwest — its "rustls" feature pulls the internal
#     __rustls-aws-lc-rs feature, which forwards rustls/aws_lc_rs +
#     hyper-rustls/aws-lc-rs + tokio-rustls/aws-lc-rs; its own tokio
#     spec also names net / rt-multi-thread.
#   * hyper-util — its client / client-legacy features forward
#     tokio/net, and reqwest enables them; patching reqwest alone
#     cannot cut a forward that lives in hyper-util's own manifest.
# File patching cannot reach registry manifests, so for each graph:
# resolve the crate's version from its Cargo.lock, copy the pristine
# registry source into $WORK/patch-crates/<crate>-<version>/, run
# the SAME patcher over the copy (it constrains the copy's tokio
# spec, scrubs its [features] forwards by feature NAME, strips
# provider features and rustls defaults), and point the graph at the
# copy with a [patch.crates-io] entry — cargo's official source
# replacement. The copy keeps the resolved version, so every version
# requirement in the graph is still satisfied; no registry checksum
# applies to a path package (the copy's .cargo-checksum.json is
# removed). LOUD: a crate that cannot be resolved, found or patched
# stops the build (exit 5) — never a silent skip.
# Stage 9 (build #7's stop): siboot's core-crate manifest ships its
# own upstream [patch.crates-io] section, which the stage-8 step
# refused outright (exit 5) before graph B was ever touched. The
# surgery now merges into a pre-existing section instead: the
# section is printed for the record, every upstream entry is
# preserved verbatim, and reqwest + hyper-util are added alongside
# (the marker comment marks merged sections too, so re-runs stay
# no-ops). Exit 5 remains for a genuine key conflict only —
# upstream already patching reqwest or hyper-util to a DIFFERENT
# target — with both targets printed.
# Stage 10: SURGERY_OFFENDERS is THE offender list — the single
# place a crates.io crate is named for surgery. Adding a name here
# is the ONLY change needed: for each graph the step resolves the
# crate's version(s) from that graph's Cargo.lock, copies the
# pristine registry source, runs the patcher over the copy, and
# wires it in via [patch.crates-io] (merge-aware, stage 9). The
# list is deliberately NOT extended blind: a crate joins it only
# once a diagnosis names its parent chain and the fix shape
# (feature cut, version pin, or source stub) is known. socket2
# never joined it: build #9 named hyper-util as its only parent,
# so its fix is the source patch inside the hyper-util copy
# (stage 11, in the loop below), not a copy of its own. If a graph
# ever resolves SEVERAL versions of one offender, [patch.crates-io]
# can name the crate only once — the highest version is wired and
# the rest are printed as a warning and stay registry copies for
# that build; the same build's diagnosis shows whether they still
# feed the graph.
SURGERY_OFFENDERS="reqwest hyper-util"
PATCHDIR="$WORK/patch-crates"
mkdir -p "$PATCHDIR"

lock_versions() { # lock_versions <lockfile> <crate>
  # Every version of <crate> resolved in the lockfile, in lock
  # order (cargo writes [[package]] entries name- then
  # version-sorted, so the LAST line is the highest version).
  awk -v want="$2" '
    /^\[\[package\]\]/ { name="" }
    /^name = /    { gsub(/"/, "", $3); name=$3 }
    /^version = / { gsub(/"/, "", $3); if (name == want) print $3 }
  ' "$1"
}

patch_io_crate() { # patch_io_crate <crate> <version>
  # Copy + patch the registry source of <crate>-<version> into
  # $PATCHDIR (once per name+version; the patcher is idempotent)
  # and print the copy's directory on stdout. All diagnostics go
  # to stderr so the command substitution stays clean.
  _crate="$1"; _ver="$2"; _dest="$PATCHDIR/$_crate-$_ver"
  if [ ! -f "$_dest/Cargo.toml" ]; then
    _reg="${CARGO_HOME:-$HOME/.cargo}/registry/src"
    _src="$(find "$_reg" -maxdepth 2 -type d -name "$_crate-$_ver" 2>/dev/null | head -1)"
    if [ -z "$_src" ] || [ ! -f "$_src/Cargo.toml" ]; then
      echo "ERROR: registry source for $_crate-$_ver not found under $_reg" >&2
      echo "       (cargo fetch must run before the surgery — see io_surgery)" >&2
      exit 5
    fi
    rm -rf "$_dest"
    cp -R "$_src" "$_dest"
    chmod -R u+w "$_dest"
    rm -f "$_dest/.cargo-checksum.json"
    python3 "$ROOT/ci/patch_wasm_port.py" "$_dest" >&2
  fi
  echo "$_dest"
}

print_patch_section() { # print_patch_section <manifest>
  # Print the manifest's full [patch.crates-io] section — the bare
  # header, any inline entries, any [patch.crates-io.<crate>]
  # sub-tables and their bodies — up to the next unrelated table
  # header. Used by the stage-9 merge to put a pre-existing foreign
  # section on the record before touching it.
  awk '
    /^\[patch\.crates-io\]/        { insec=1; print; next }
    /^\[patch\.crates-io\.[^]]*\]/ { insec=1; print; next }
    /^\[/                          { if (insec) exit }
    insec                          { print }
  ' "$1"
}

patch_entry_target() { # patch_entry_target <manifest> <crate>
  # Print how <crate> is targeted by the manifest's EXISTING
  # [patch.crates-io] section: "path <value>" when its entry —
  # inline (`crate = { path = "..." }`) or table form
  # ([patch.crates-io.<crate>] with a path line) — names that path,
  # "other" when the entry exists but targets something else (a
  # git source, a table without a path, ...), and nothing when the
  # crate is not patched there at all.
  awk -v crate="$2" '
    function close_entry() {
      if (insec && cur == crate && !found) { print "other"; found=1 }
    }
    found { next }
    /^\[patch\.crates-io\]/ {
      close_entry(); insec=1; cur=""; next
    }
    /^\[patch\.crates-io\.[^]]*\]/ {
      close_entry()
      name=$0; sub(/^\[patch\.crates-io\./, "", name); sub(/\].*$/, "", name)
      insec=1; cur=name; next
    }
    /^\[/ { close_entry(); insec=0; cur=""; next }
    insec && cur == crate && /^[[:space:]]*path[[:space:]]*=/ {
      v=$0; sub(/^[[:space:]]*path[[:space:]]*=[[:space:]]*"/, "", v)
      sub(/".*$/, "", v); print "path " v; found=1; exit
    }
    insec && cur == "" && $0 ~ ("^[[:space:]]*" crate "[[:space:]]*=") {
      v=$0
      if (v ~ /path[[:space:]]*=/) {
        sub(/.*path[[:space:]]*=[[:space:]]*"/, "", v); sub(/".*$/, "", v)
        print "path " v
      } else print "other"
      found=1; exit
    }
    END { close_entry() }
  ' "$1"
}

io_surgery() { # io_surgery <label> <graph-dir> <manifest> <path-style>
  # path-style "abs": patch entries use the absolute copy path
  #   (the generated $ROOT manifest — regenerated every run, so the
  #   entry is rewritten with it and re-runs stay idempotent);
  # path-style "rel": paths relative to the manifest's directory
  #   (core-crate sits in $WORK/core-crate, the copies in
  #   $WORK/patch-crates — "../patch-crates/..." reaches them).
  _label="$1"; _dir="$2"; _manifest="$3"; _style="$4"
  echo "-- surgery: $_label"
  if grep -q '# rafiboot-surgery (stage 8)' "$_manifest"; then
    echo "   [patch.crates-io] already written or merged by this step — skipped (idempotent)"
    return 0
  fi
  ( cd "$_dir" && cargo fetch --target wasm32-wasip1 >/dev/null 2>&1 ) || \
  ( cd "$_dir" && cargo fetch >/dev/null ) || {
    echo "ERROR: cargo fetch failed in $_dir — cannot resolve versions" >&2
    echo "       for the surgery." >&2
    exit 5
  }
  test -f "$_dir/Cargo.lock" || {
    echo "ERROR: no Cargo.lock in $_dir after cargo fetch." >&2
    exit 5
  }
  # The socket2 and transport patches are for hyper-util 0.1.21.
  # Resolve before copying sources, including when upstream ships a lock.
  if ! lock_versions "$_dir/Cargo.lock" hyper-util | grep -qx '0[.]1[.]21'; then
    ( cd "$_dir" && cargo update -p hyper-util --precise 0.1.21 &&
      cargo fetch --locked --target wasm32-wasip1 )
  fi
  # Stage 9: a pre-existing [patch.crates-io] NOT written by this
  # step is no longer refused (build #7 stopped there: siboot's
  # core-crate manifest ships its own upstream section). It is put
  # on the record here and MERGED into below: upstream entries are
  # preserved verbatim and ours are added alongside. The only
  # remaining refusal is a genuine key conflict — the same crate
  # already patched upstream to a different target — checked per
  # crate in the loop, BEFORE anything is written to the manifest.
  _foreign=0
  if grep -qE '^\[patch\.crates-io(\]|\.)' "$_manifest"; then
    _foreign=1
    echo "   pre-existing [patch.crates-io] in $_manifest (not written by this step) — merging:"
    print_patch_section "$_manifest" | sed 's/^/   | /'
    echo "   (end of pre-existing section — upstream entries are preserved verbatim)"
  fi
  _marker1="# rafiboot-surgery (stage 8): pristine crates.io copies, patched"
  _marker2="# by ci/patch_wasm_port.py — see == graph surgery == in the build log."
  _entries="$WORK/.surgery-entries.tmp"
  : > "$_entries"
  for _crate in $SURGERY_OFFENDERS; do
    _vers="$(lock_versions "$_dir/Cargo.lock" "$_crate")"
    if [ -z "$_vers" ]; then
      echo "ERROR: $_crate not found in $_dir/Cargo.lock — build #6's" >&2
      echo "       diagnosis says it must be in this graph; refusing" >&2
      echo "       to continue on a guess." >&2
      exit 5
    fi
    # One [patch.crates-io] entry per crate name: with several
    # resolved versions, wire the highest (last in lock order) and
    # put the rest on the record — they stay registry copies for
    # this build, and the diagnosis below shows whether they
    # still feed the graph.
    _ver="$(printf '%s\n' "$_vers" | tail -n 1)"
    _nvers="$(printf '%s\n' "$_vers" | grep -c '')"
    if [ "$_nvers" -gt 1 ]; then
      echo "   WARNING: $_crate resolves to $_nvers versions in this graph:"
      printf '%s\n' "$_vers" | sed 's/^/     - /'
      echo "     wiring the highest ($_ver) via [patch.crates-io];"
      echo "     the others stay registry copies for this build."
    fi
    _dest="$(patch_io_crate "$_crate" "$_ver")"
    if [ "$_crate" = "hyper-util" ]; then
      # Stage 11: the socket2 cut lives INSIDE this copy (build #9
      # named hyper-util as socket2's only parent). Runs after the
      # manifest patcher inside patch_io_crate, on the real copy
      # dir (before $_dest may be rewritten to the rel form). The
      # patcher is deterministic + idempotent and fails loudly
      # (named site) on any shape it does not recognize — a
      # failure here stops the surgery with exit 5, like every
      # other surgery failure.
      python3 "$ROOT/ci/patch_hyper_util_socket2.py" \
        "$PATCHDIR/$_crate-$_ver" || {
        echo "ERROR: socket2 source patch failed for" >&2
        echo "       $_crate-$_ver (named site above) — refusing" >&2
        echo "       to wire an unpatched hyper-util copy." >&2
        exit 5
      }
      # Stage 12: the transport seam lives INSIDE this copy too —
      # build #10's only errors were tokio::net::{TcpSocket,
      # TcpStream} unresolved on wasip1, in this copy's legacy
      # HttpConnector. Runs immediately after the socket2 patcher,
      # whose stage-11 state it requires and verifies. It binds
      # the TcpSocket / TcpStream names to the seam's HostSocket /
      # HostStream on WASI and routes DNS through the seam; the
      # host-ABI FFI binding is deferred behind named seam errors
      # by design (see the patcher's header). Same fail-loud
      # contract: a failure stops the surgery with exit 5.
      python3 "$ROOT/ci/patch_hyper_util_transport.py" \
        "$PATCHDIR/$_crate-$_ver" || {
        echo "ERROR: transport seam patch failed for" >&2
        echo "       $_crate-$_ver (named site above) — refusing" >&2
        echo "       to wire an unpatched hyper-util copy." >&2
        exit 5
      }
    fi
    if [ "$_crate" = "reqwest" ]; then
      # Stage 17: the transport seam + provider swap live
      # INSIDE this copy too — pipeline #5's only errors were
      # reqwest's own tokio::net::TcpStream typing (its
      # TlsInfoFactory / TLS-conn Connection impls, type-level
      # only) and its fallback provider naming the aws-lc-rs
      # provider the surgery removed from the graph. Runs
      # after the manifest patcher inside patch_io_crate, on
      # the real copy dir (before $_dest may be rewritten to
      # the rel form); its manifest anchors are the
      # POST-surgery shapes and it refuses a pristine manifest
      # rather than guessing. Same fail-loud contract: a
      # failure stops the surgery with exit 5.
      python3 "$ROOT/ci/patch_reqwest_transport.py" \
        "$PATCHDIR/$_crate-$_ver" || {
        echo "ERROR: reqwest transport patch failed for" >&2
        echo "       $_crate-$_ver (named site above) — refusing" >&2
        echo "       to wire an unpatched reqwest copy." >&2
        exit 5
      }
    fi
    if [ "$_style" = "rel" ]; then
      _dest="../patch-crates/$_crate-$_ver"
    fi
    _skip=0
    if [ "$_foreign" = 1 ]; then
      _up="$(patch_entry_target "$_manifest" "$_crate")"
      case "$_up" in
        "path $_dest")
          echo "   $_crate is already patched to the same target upstream — left as-is"
          _skip=1
          ;;
        "")
          : # not patched upstream — our entry is added below
          ;;
        *)
          echo "ERROR: $_manifest already patches $_crate to a" >&2
          echo "       different target — refusing to guess." >&2
          echo "       upstream section lines for $_crate:" >&2
          print_patch_section "$_manifest" | grep -F "$_crate" | sed 's/^/         /' >&2 || true
          echo "       upstream target parsed: $_up" >&2
          echo "       this step would add:    $_crate = { path = \"$_dest\" }" >&2
          exit 5
          ;;
      esac
    fi
    if [ "$_skip" = 0 ]; then
      echo "$_crate = { path = \"$_dest\" }" >> "$_entries"
    fi
    echo "   patched crates.io: $_crate $_ver -> $_dest"
  done
  if [ "$_foreign" = 1 ]; then
    # Merge: insert the marker + our entries into the existing
    # section — directly under the bare [patch.crates-io] header
    # when there is one; for a sub-tables-only section the parent
    # table must be defined BEFORE its sub-tables (TOML), so the
    # block carries its own header and goes in front of the first
    # sub-table. Upstream lines are never rewritten.
    _insert="$WORK/.surgery-insert.tmp"
    {
      echo "$_marker1"
      echo "$_marker2"
      if ! grep -q '^\[patch\.crates-io\]' "$_manifest"; then
        echo "[patch.crates-io]"
      fi
      cat "$_entries"
    } > "$_insert"
    awk -v entries="$_insert" '
      /^\[patch\.crates-io\]/ && !done {
        print
        while ((getline line < entries) > 0) print line
        close(entries); done=1; next
      }
      /^\[patch\.crates-io\.[^]]*\]/ && !done {
        while ((getline line < entries) > 0) print line
        close(entries); done=1
        print; next
      }
      { print }
    ' "$_manifest" > "$_manifest.surgery-tmp"
    mv "$_manifest.surgery-tmp" "$_manifest"
    rm -f "$_insert"
    echo "   merged: our entries added to the pre-existing [patch.crates-io]"
  else
    {
      echo ""
      echo "$_marker1"
      echo "$_marker2"
      echo "[patch.crates-io]"
      cat "$_entries"
    } >> "$_manifest"
  fi
  rm -f "$_entries"
}

io_surgery "rafiboot-core (generated final manifest)" "$ROOT" "$ROOT/Cargo.toml" abs
io_surgery "core-crate (siboot minis base)" "$WORK/core-crate" "$WORK/core-crate/Cargo.toml" rel

echo "== graph diagnosis (report only: post-surgery proof) =="
# Stage 7 — evidence for the [patch.crates-io] surgery round. Build #5
# (6b0df277ae3def2365e75050, commit 26f263a): == port patches == PASSED
# (tokio specs seen=10, aws-lc touches=2, files changed=6), the final
# manifest was written, compilation ran 38s — then failed with build
# #2's two errors again, and the log shows aws-lc-sys v0.43.0,
# aws-lc-rs v1.17.3 and ring v0.17.14 still being DOWNLOADED as part of
# the resolved graph. The vendored manifests are clean; the forbidden
# tokio features and crypto providers enter through crates.io
# transitive dependencies whose manifests live in the registry, beyond
# file patching's reach. This step resolves each graph and prints the
# exact parent chains: inverted trees for the three providers, feature
# trees for tokio / rustls / rcgen, and a depth-1 orientation tree.
# REPORT ONLY: every command is guarded; a diagnosis failure prints a
# warning and the build proceeds to its real result.
# Stage 8: this step now runs AFTER == graph surgery ==, so its trees
# are the surgery's PROOF — the inverted trees for aws-lc-sys /
# aws-lc-rs / ring must come back empty (cargo tree errors: package
# not in the graph) and the tokio feature tree must show only the
# wasm five (sync, macros, io-util, rt, time; tokio-internal
# feature plumbing such as bytes-via-io-util rides inside io-util
# and is expected, not a leak).
# Stage 10: socket2 joins both tree sets. Build #8 cleared the
# provider trees and compiled tokio, then stopped at socket2
# v0.6.5 (no sys module for wasm32-wasip1) — but nothing yet names
# socket2's parents or who enables its features. Its inverted tree
# + feature tree, in both graphs, are the input that decides the
# fix shape (a feature cut if a proxy / client-legacy path pulls
# it, a version pin, or a source stub) and whether it joins
# SURGERY_OFFENDERS above.
# Stage 11: build #9 named hyper-util as socket2's ONLY parent, and
# the cut shipped inside the hyper-util copy (see == graph surgery
# ==). The socket2 proof is now the TARGETED inverted tree in
# diag_graph below — the plain all-targets tree cannot show a
# target gate and is printed only for the record. socket2 stays in
# the feature-tree loop: it documents, across all targets, that
# hyper-util's client-legacy is still the only enabler.
DIAG_TMP="$WORK/graph-diagnosis.txt"
{
  echo "graph diagnosis (stage 7+, report only — post-surgery proof since stage 8)"
  echo "target: wasm32-wasip1"
  cargo --version 2>/dev/null || echo "cargo --version unavailable"
} > "$DIAG_TMP" 2>&1 || true

diag_graph() {
  # diag_graph <label> <dir> — fetch + trees for one package graph,
  # appended to $DIAG_TMP. Never fails the caller.
  _label="$1"; _dir="$2"
  {
    echo ""
    echo "================================================================"
    echo "graph: $_label"
    echo "dir:   $_dir"
    echo "================================================================"
  } >> "$DIAG_TMP"
  ( cd "$_dir" || exit 0
    echo "--- cargo fetch ---" >> "$DIAG_TMP"
    cargo fetch --target wasm32-wasip1 >> "$DIAG_TMP" 2>&1 || \
      cargo fetch >> "$DIAG_TMP" 2>&1 || \
      echo "(cargo fetch failed in $_dir — trees below may be partial)" >> "$DIAG_TMP"
    for _spec in aws-lc-sys aws-lc-rs ring; do
      echo "" >> "$DIAG_TMP"
      echo "--- cargo tree -i $_spec ---" >> "$DIAG_TMP"
      cargo tree -i "$_spec" >> "$DIAG_TMP" 2>&1 || \
        echo "(no '$_spec' in this graph, or tree failed — output above)" >> "$DIAG_TMP"
    done
    # Stage 11: socket2 is TARGET-GATED to non-WASI targets inside
    # the hyper-util copy, so only the targeted tree can prove the
    # cut — a plain `cargo tree -i socket2` defaults to all targets
    # and keeps listing it (by design: the dep remains for every
    # non-WASI target). The targeted tree below must come back
    # EMPTY ("nothing to print"); the all-targets tree after it is
    # printed for the record and is expected NON-empty.
    echo "" >> "$DIAG_TMP"
    echo "--- cargo tree --target wasm32-wasip1 -i socket2 (stage 11 proof: must be empty) ---" >> "$DIAG_TMP"
    cargo tree --target wasm32-wasip1 -i socket2 >> "$DIAG_TMP" 2>&1 || \
      echo "(no 'socket2' in this graph for wasm32-wasip1, or tree failed — output above)" >> "$DIAG_TMP"
    echo "" >> "$DIAG_TMP"
    echo "--- cargo tree -i socket2 (all targets — expected NON-empty: dep kept for non-WASI) ---" >> "$DIAG_TMP"
    cargo tree -i socket2 >> "$DIAG_TMP" 2>&1 || \
      echo "(no 'socket2' in this graph, or tree failed — output above)" >> "$DIAG_TMP"
    for _spec in tokio rustls rcgen socket2; do
      echo "" >> "$DIAG_TMP"
      echo "--- cargo tree -e features -i $_spec ---" >> "$DIAG_TMP"
      cargo tree -e features -i "$_spec" >> "$DIAG_TMP" 2>&1 || \
        echo "(no '$_spec' in this graph, or tree failed — output above)" >> "$DIAG_TMP"
    done
    echo "" >> "$DIAG_TMP"
    echo "--- cargo tree --depth 1 (root orientation) ---" >> "$DIAG_TMP"
    cargo tree --depth 1 >> "$DIAG_TMP" 2>&1 || \
      echo "(cargo tree --depth 1 failed — output above)" >> "$DIAG_TMP"
  ) || echo "WARNING: graph diagnosis failed for $_label; build continues." >&2
}

diag_graph "rafiboot-core (generated final manifest)" "$ROOT"
diag_graph "core-crate (siboot minis base — the crate == build == compiles)" "$WORK/core-crate"
cat "$DIAG_TMP" || true
{
  echo ""
  echo "== graph diagnosis (stage 7+, report only) =="
  cat "$DIAG_TMP"
} >> "$DIST/build-manifest.txt" || true

echo "== vendor wasi patches (stage 18: vendored idevice + isideload — wasmtimer wasip1 table, provider seam, rcgen SigningKey CSR signer, std::fs swaps, rafiboot_net seam module) =="
test -f "$ROOT/ci/patch_vendor_wasi.py"
python3 "$ROOT/ci/patch_vendor_wasi.py" "$WORK/sideinstaller/rust-core/vendor"
python3 "$ROOT/ci/patch_vendor_wasi.py" "$ROOT/vendor"

echo "== chunked io, vendor (stage 21: isideload Bundle::new streams Info.plist in 32 KiB chunks — a one-shot fs::read over ~49,100 bytes is EINVAL inside rootshell; see ci/patch_chunked_io.py) =="
test -f "$ROOT/ci/patch_chunked_io.py"
python3 "$ROOT/ci/patch_chunked_io.py" "$WORK/sideinstaller/rust-core/vendor/isideload"
python3 "$ROOT/ci/patch_chunked_io.py" "$ROOT/vendor/isideload"

echo "== wasi paths, vendor (stage 22: isideload Application::new temp_dir is a wasip1 panic stub and sign_app's spawn_blocking can only fail there — /tmp on wasi + inline extraction; see ci/patch_wasi_paths.py) =="
test -f "$ROOT/ci/patch_wasi_paths.py"
python3 "$ROOT/ci/patch_wasi_paths.py" "$WORK/sideinstaller/rust-core/vendor/isideload"
python3 "$ROOT/ci/patch_wasi_paths.py" "$ROOT/vendor/isideload"

echo "== tls prep patches (stage 13: A-series manifest rules in full; B1 full on core-crate only; B1-surface deferred; B2 in full on the vendor trees since stage 18) =="
test -f "$ROOT/ci/patch_tls_prep.py"
# Vendor trees: A1 (idevice own manifest) + A3 (isideload
# audits + dep lines) in full; B2 IN FULL since stage 18 —
# patch_vendor_wasi.py (step above) writes the rafiboot_net
# seam module B2 requires.
python3 "$ROOT/ci/patch_tls_prep.py" "$WORK/sideinstaller/rust-core/vendor"
# The vendored copies under the surface crate (rewritten by
# the manifest patcher earlier): same treatment, B2 in full.
python3 "$ROOT/ci/patch_tls_prep.py" "$ROOT/vendor"
# Siboot core-crate: A2 + A2b + B1 in FULL — A2b adds the
# rustls / rustls-rustcrypto deps in the same run that B1's
# inserted provider code names.
python3 "$ROOT/ci/patch_tls_prep.py" "$WORK/core-crate"
# Generated surface crate: A4 audits the heredoc's wasm-crypto
# fix site; B1 deferred — its rustls-rustcrypto dep belongs
# to the generator heredoc above, not to a patcher rule.
python3 "$ROOT/ci/patch_tls_prep.py" --defer-source-rules "$ROOT"

echo "== core wasi patches (stage 19 step 2: the siboot core crate itself — rafiboot_net seam module, import cfg-splits, ctrl_c + read_pairing_file + bridge twins, web unix split, ui term WASI twin; full src/ audit) =="
# Placement: immediately before == build ==, after every
# earlier patcher, so the anchors are the final shapes and
# no earlier step's input changes (pipeline #7's inputs up
# to this point stay byte-identical). Under set -eu the
# patcher's exit 2 stops the build HERE with the audit's
# named site, not at a downstream rustc wall.
test -f "$ROOT/ci/patch_core_wasi.py"
python3 "$ROOT/ci/patch_core_wasi.py" "$WORK/core-crate"

echo "== verify subcommand (stage 20: Command::Verify + parser arm + early dispatch in main; run_verify hashes with sha2/hex; pipeline + report matches by reference — the core verifies its own download because rootshell's shell has no sha256 tool) =="
# Placement: immediately after the stage-19 core patcher, before
# == build ==, so its anchors are the stage-19 shapes and every
# earlier step's inputs stay byte-identical. Under set -eu the
# patcher's exit 2 stops the build HERE with the audit's named
# site, not at a downstream rustc wall.
test -f "$ROOT/ci/patch_verify_cmd.py"
python3 "$ROOT/ci/patch_verify_cmd.py" "$WORK/core-crate"

echo "== chunked io, core (stage 21: the AFC upload loop streams each bundle file in 32 KiB chunks — the app executable is megabytes and a one-shot std::fs::read is EINVAL inside rootshell; see ci/patch_chunked_io.py) =="
# Placement: immediately after the verify patcher, before
# == build == — install.rs is untouched by every earlier
# patcher, so its anchors are the pristine shapes. Under
# set -eu the patcher's exit 2 stops the build HERE.
test -f "$ROOT/ci/patch_chunked_io.py"
python3 "$ROOT/ci/patch_chunked_io.py" "$WORK/core-crate"

echo "== wasi paths, core (stage 22: web::available split PATH with std::env::split_paths, a panic stub on wasip1 in rustc 1.100 — local splitter with std's exact unix semantics; see ci/patch_wasi_paths.py) =="
# Placement: immediately after the chunked-io core run,
# before == build == — web.rs is untouched by every
# earlier patcher, so its anchors are the pristine
# shapes. Under set -eu the patcher's exit 2 stops the
# build HERE.
test -f "$ROOT/ci/patch_wasi_paths.py"
python3 "$ROOT/ci/patch_wasi_paths.py" "$WORK/core-crate"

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
