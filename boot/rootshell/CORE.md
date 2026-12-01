# rafiboot.wasm — the core seam (specification)

**Status: BUILT (stage 19, 2026-12-01).** The core was ported to
`wasm32-wasip1`, built locally and in CircleCI (pipeline #8, success),
and smoke-tested under wasmtime; its release is `rafiboot-v0.1.0`. The
loader's SHA-256 pin in `../components.conf` is filled with the CI
artifact's hash — the canonical build (the build is path-sensitive:
the same sources at the local path layout produce a different hash;
pipeline #8's addendum in the project log carries the byte-level
proof). Everything else in `boot/` is ready: the loader (`install.sh`),
the pins (`../components.conf`), the entry page (`index.html`), the
guide (`../README_AR.md`).

This document is the contract the core was built against, the exact
list of sources it is compiled from, and — in the pipeline section —
the steps the built core actually runs.

## Runtime contract (rootshell)

- rootshell runs **WASI Preview 1** programs: build target
  `wasm32-wasip1`. (BariStore's `.cargo/config.toml` is the reference:
  same target, plus `-C link-arg=-zstack-size=8388608` — signing, plists
  and pictures nest deeply, and wasm-ld's default stack is 1 MiB.)
- One thread only. Any async runtime must be a single-threaded executor
  over WASI I/O (BariStore's `src/rt` pattern), not tokio's multi-thread
  runtime.
- The program is executed directly (`./rafiboot.wasm …`), serves its own
  page for the tap-driven steps (rootshell shows no program page inside
  itself; the page opens in Safari — "Open Links from Programs" is on),
  and keeps running in its rootshell tab while the user is in Settings
  pairing (Location Diary Mode keeps rootshell alive).
- Inputs in the working directory: `ifconfig.txt` (the loader writes it,
  Atelier-style) for the Wi-Fi address; the core falls back to asking.
- State lives in `~/.rafiboot/` (saved pairing, saved account token) with
  user-only permissions. The Apple ID password is **never** stored,
  logged, or passed through any script — the core prompts for it itself,
  no-echo, exactly like siboot does.

## CLI contract (what the loader calls)

```
rafiboot.wasm --ipa <url-or-path>     full run: the 7 steps listed below, in order
rafiboot.wasm                          re-run: reuse saved pairing/token where possible
```

- Progress is printed as plain Arabic terminal lines *and* mirrored on
  the served page; every stop says what happened and what to do, in
  Arabic, with the raw error code kept (e.g. -80045) for support.
- Exit 0 only after the install is **verified** (the installed-apps
  lookup over the tunnel lists `me.dev-rafi.rafisign`). Any earlier exit
  is a failure with a named step — never a silent or fake success.

## The pipeline (the built core's actual steps)

An earlier draft of this spec described 8 phases. The built core —
siboot's crate, whose step order it inherits — runs **7 steps** and
prints them as `[N/7]` with the titles below, quoted verbatim from the
binary (the titles keep the upstream wording; they are what the user
sees). The built core is the authority:

1. **"Checking the internet, LocalDevVPN and this iPhone"** —
   preflight: connectivity, LocalDevVPN and device checks; the IPA is
   downloaded (or a local path is used) and checked against the
   release SHA-256.
2. **"Pairing this iPhone with siboot"** — RPPairing responder under
   the Bonjour name **RafiBoot** ("Pair with RafiBoot" in Settings ›
   Privacy & Security › Developer Mode), 6-digit code on the page in
   large digits; a saved pairing is verified and reused on later
   runs. The pairing is RPPairing-format only — lockdown files are
   dead on iOS 26.4+.
3. **"Connecting to this iPhone through LocalDevVPN"** — the
   CoreDevice tunnel comes up and is verified.
4. **"Signing in to your Apple Account"** — GrandSlam + 2FA through
   the vendored `apple_session.rs` logic, with the anisette identity
   from `../components.conf`: anisette server `ANISETTE_SERVER`,
   client info `ANISETTE_CLIENT_INFO`, on-device anisette off,
   rotation off — the same identity RafiSign pre-applies internally
   (phase 8), so Apple sees one consistent client for the account.
   (On a device that still needs it, this step first prints the
   variant title "Asking this iPhone for Developer Mode".)
5. **"Signing SideInstaller for this iPhone"** — the personal team
   is picked (asked only if Apple lists more than one), the device
   and the App IDs are registered, and the LiveContainer+SideStore
   IPA is signed with `isideload`'s `sign_app` equivalent: app group
   preserved, Increased Memory Limit **off** (the combined build
   must not request it), ExtensionKit extensions signed too.
6. **"Installing it"** — over the tunnel: AFC /PublicStaging upload
   + installation_proxy install.
7. **"Handing SideInstaller the pairing"** — the pairing file and
   the certificate are placed into the installed app's container
   (house_arrest), so RafiSign's first launch is silent: no pairing
   prompt, cert ready to import. The run then verifies the install
   (the installed-apps lookup over the tunnel lists
   `me.dev-rafi.rafisign`) and prints/opens the success page: "open
   RafiSign, keep LocalDevVPN connected, sign in once — the settings
   are already set inside."

## Sources it is compiled from (exact)

1. **FrizzleM/siboot, `minis/` crate** (the crate declares `license =
   "MIT"`) — the pipeline, the pairing responder flow, the page UI and
   the step order. It targets `aarch64-unknown-linux-musl` today; the
   port to wasip1 is a runtime port, not a recompile flag.
2. **FrizzleM/SideInstaller, `rust-core/vendor/idevice` and
   `rust-core/vendor/isideload`** — the exact vendored copies siboot
   builds against (submodule-pinned), including the OPACK and client-info
   fixes. Upstreams: **jkcoxson/idevice** (MIT) with features
   `remote_pairing`, `tunnel_tcp_stack`, `rsd`, `xpc`, `tcp`, `afc`,
   `installation_proxy`, `house_arrest`, `amfi`; **nab138/isideload**
   (MIT) for GrandSlam sign-in and `sign_app`, with the
   `apple-codesign-quick` patch both workspaces carry.
3. **barismd/BariStore** (MIT) — the reference for making this class of
   code live on rootshell: its single-thread WASI runtime (`src/rt`),
   its `.cargo/config.toml`, its rootshell test harness
   (`scripts/rootshell.mjs`). BariStore proves the runtime can carry
   pairing + anisette + signing + install end-to-end; it does **not**
   give us a reusable installer binary — its core is a full store, and
   RafiBoot's core is a separate, single-purpose build.
4. **atelierstore/atelier-install** (v0.4.x) — behavioural reference
   only (single-purpose installer shape: `--ipa <url>`, pairing
   broadcast, `ifconfig.txt`); not a source dependency (its licence was
   not verified).

## Known porting work (why this is a build task, not a config change)

- tokio multi-thread → single-thread executor over WASI (BariStore's rt
  is the pattern); `aws-lc` → a wasm-compatible crypto backend
  (BariStore's dependency list shows the pure-Rust set that works:
  RustCrypto + dalek + rsa).
- reqwest/HTTPS → rootshell's WASI sockets + the in-process software TCP
  stack for the tunnel (`tunnel_tcp_stack` in idevice).
- Bonjour advertisement of the pairing host from inside Wasm
  (rootshell provides the broadcast; FrizzleM's siboot-pair proves a
  Wasm pairing host works in this runtime — terminal-only there, ours
  drives it from the same core).

## On-device checks owed now that the first build exists

- `sha256sum` (or `shasum`/`openssl`) actually present in rootshell's
  shell — ANSWERED on a real iPhone, 2026-12-01: none of them is.
  rootshell's shell has no hash tool at all and no `command` builtin
  (each name answers "command not found"), and the stage-19 loader
  stopped silently at exactly this step with its download complete
  on disk. Verification is therefore the core's own work, upstream
  siboot's pattern: the stage-20 core carries a `verify FILE SHA256`
  subcommand, the downloaded wasm checks itself against the loader's
  pin before anything runs it, and the loader fails closed — with
  the reason printed — on a mismatch or an unreadable file.
- Direct execution of `~/bin/rafiboot.wasm` and the `rafiboot` command
  registered in `~/.rootshellrc`.
- "Pair with RafiBoot" appears in Settings; pairing survives the
  Safari ↔ Settings trips (Location Diary Mode on).
- House-arrest placement lands the pairing + cert where the combined
  build reads them; first launch of RafiSign shows no pairing prompt.
