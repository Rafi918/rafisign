# Vendored upstream — WebDriverAgent

- **Project:** WebDriverAgent (Appium) — WebDriver server for iOS
- **Repo:** https://github.com/appium/WebDriverAgent
- **Pinned version:** **v16.15.3** (latest GitHub release as of 2026-12-05)
- **Vendored on:** 2026-12-05, from the official source tarball
  `https://codeload.github.com/appium/WebDriverAgent/tar.gz/refs/tags/v16.15.3`
- **License:** BSD (Facebook) — see `LICENSE` in this folder.

## What was copied (verbatim, unmodified)

| Staging path | Upstream path |
|---|---|
| `Sources/WebDriverAgentLib/Categories/` | `WebDriverAgentLib/Categories/` |
| `Sources/WebDriverAgentLib/Commands/` | `WebDriverAgentLib/Commands/` |
| `Sources/WebDriverAgentLib/Routing/` | `WebDriverAgentLib/Routing/` |
| `Sources/WebDriverAgentLib/Utilities/` | `WebDriverAgentLib/Utilities/` |
| `Sources/WebDriverAgentLib/FBAlert.{h,m}` | `WebDriverAgentLib/FBAlert.{h,m}` |
| `Sources/WebDriverAgentLib/PrivateHeaders/` | `PrivateHeaders/` |

Dropped while copying: `WebDriverAgentLib/Info.plist` (framework plist,
meaningless inside an app-embedded package).

## What is NOT upstream

- `Package.swift` — hand-written scaffold. **Upstream ships no
  Package.swift** (verified against the repo root at v16.15.3 and master,
  2026-12-05); distribution is the Xcode project + the npm package
  `appium-webdriveragent`.
- `Sources/WebDriverAgentLib/include/` — module-forming folder for SPM:
  - `FBWebServer.h`, `FBConfiguration.h` — verbatim copies of the upstream
    headers (from `Routing/` and `Utilities/` respectively), duplicated so
    SPM can expose them as the module's public headers.
  - `WebDriverAgentLib.h` — minimal hand-written umbrella (the upstream
    umbrella is excluded via Package.swift; it imports `CDStructures.h`,
    which is absent from the source release).
  - `module.modulemap` — hand-written.

## Why v16.15.3

- Appium XCUITest driver system requirements: iOS ≥ 27.0 needs
  **WDA ≥ 14.1.1**; v16.15.3 is the newest release and includes the iOS 27
  work (Xcode 27 CI since 16.2.2; iOS 27 lock-screen fix in 15.1.5).
- v14.0 raised WDA's own deployment target to iOS 15 — below the panel's
  iOS 16 floor, so no conflict.
- Modern WDA (16.x) has **zero external dependencies**: the old
  RoutingHTTPServer/CocoaHTTPServer vendor tree is gone; the HTTP server
  is its own `FBHTTPServer`/`FBTCPSocket` inside `Routing/`. That is what
  makes vendoring feasible at all.
