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

## Fallback A restructure (2026-12-05, panel 1.3.0 build attempt 2)

The hand-written SPM scaffold described above failed on Bitrise
(build #98: `'WebDriverAgentLib/WebDriverAgentLib.h' file not found`
and sibling header-resolution errors), so the vendored tree was
restructured to the **exact upstream layout** and the framework is now
built from upstream's own Xcode project instead:

- `Sources/` + `Package.swift` — **removed** (the SPM scaffold).
- `WebDriverAgentLib/` — the lib sources, moved byte-unchanged from
  `Sources/WebDriverAgentLib/`; `Info.plist` restored from upstream
  (it is the framework target's `INFOPLIST_FILE`).
- `PrivateHeaders/` — moved byte-unchanged from
  `Sources/WebDriverAgentLib/PrivateHeaders/` to the vendor root,
  where the upstream project expects it.
- `WebDriverAgent.xcodeproj/` + `Configurations/` — fetched verbatim
  from the upstream **git tree** at v16.15.3 (the tarball copy above
  had not included them; `PrivateHeaders/XCTest/CDStructures.h` also
  only exists in the git tree).
- Every file in the new layout was verified byte-identical to the
  upstream git blob at tag v16.15.3 (408 files, git blob SHA-1).
- The Bitrise `panel-build` workflow builds `WebDriverAgentLib.framework`
  from this project in a prep step (scheme `WebDriverAgentLib`,
  Release, iphoneos), places it in `Vendor/Frameworks/`, and writes a
  minimal `Modules/module.modulemap` into it (`FBWebServer.h` +
  `FBConfiguration.h` — the only two headers the panel imports; the
  upstream umbrella header cannot serve as the module umbrella because
  one of its 45 imports, `XCUIDevice+FBVoiceOver.h`, is a Project-only
  header the framework does not ship). `project.yml` links that
  framework with `embed: true, weak: true` (weak, so a device where
  the framework — or its hard-linked XCTest dependency — cannot load
  still launches the panel with agent mode unavailable; see
  INTEGRATION-REPORT.md §5.1/§6 Fallback A).
