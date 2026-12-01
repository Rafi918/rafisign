# RafiBoot for a-Shell

RafiBoot installs **RafiSign** onto the iPhone it runs on, signed with
the student's own Apple Account, with no computer. It is Rafi's own
top half (the `rafiboot` package: the Arabic-first 7-step flow, the
page, the single-sign-in handover) on BariStore's a-Shell engine,
vendored as the `siboot` package (FrizzleM/siboot 2.0.0's vendoring of
BariStore 1.2.4-alpha.6, MIT — see `THIRD_PARTY_NOTICES.md`). The
engine is vendored **verbatim** and never edited here; on an upstream
bump it is re-vendored whole and the `cryptography` 3.4.8 API audit
re-run (a-Shell ships `cryptography` 3.4.8, built without Rust — only
what that version has may be used).

رافي رعد — DEV RAFI · dev-rafi.me

## Install (students)

In a-Shell, paste:

```
curl -fsSL https://raw.githubusercontent.com/Rafi918/rafisign/main/ashell/install.sh | sh
```

Then `rafiboot` opens it again. Prerequisites: iOS 27+, Wi-Fi,
a-Shell (full) + LocalDevVPN from the App Store, Developer Mode on,
LocalDevVPN connected, Local Network allowed for a-Shell.

## Layout

| Path | What |
|---|---|
| `rafiboot/` | RafiBoot's package (top half): command, launcher, main, app, flow, web + web.html, update, handover, payload, state |
| `siboot/` | The vendored engine package, verbatim (incl. its own top-half machinery the flow drives) |
| `install.sh` | The install line's script: mirrors + the SHA-256 pin, checked in Python |
| `build.py` | Builds `bin/rafiboot.zip` deterministically and stamps its SHA-256 + version into `install.sh` |
| `bin/rafiboot.zip` | The built build (what install.sh downloads) |
| `tests/` | The engine's vendored test suites (upstream's) |
| `tests_rafiboot/` | RafiBoot's own tests (payload, flow, seed, update, zip, the install line end to end) |

## Release

1. Bump `VERSION` in `rafiboot/__init__.py`.
2. `python3 build.py` (a Python with `cryptography` 3.4.8 for the
   import check) — rebuilds the zip, stamps `install.sh`.
3. Run the tests (engine suites + `tests_rafiboot/`, `cryptography`
   pinned to 3.4.8).
4. Commit + push `ashell/` (one push).
5. Purge the jsDelivr copies (raw caches ~5 min, jsDelivr ~12 h):
   `https://purge.jsdelivr.net/gh/Rafi918/rafisign@main/ashell/bin/rafiboot.zip`
   and `https://purge.jsdelivr.net/gh/Rafi918/rafisign@main/ashell/install.sh`.
