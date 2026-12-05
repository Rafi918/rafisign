# BUILD NOTES — لوحة رافي (Rafi Panel)

For the lead: everything needed to turn this source tree into a Bitrise-built
IPA, wired exactly like the RafiSign project. No `.xcodeproj` is committed —
generate it from `project.yml` (XcodeGen) or recreate it by hand with the
settings below; both routes produce the same target.

## Option A — XcodeGen (preferred)

```sh
brew install xcodegen        # on the build Mac / CI prep step
cd rafi-panel-app
xcodegen generate            # writes RafiPanel.xcodeproj from project.yml
```

## Option B — by hand in Xcode

1. New Project → iOS → App. Interface: **SwiftUI**. Language: **Swift**.
   Storage: None. Product Name: **RafiPanel**.
2. Delete the template's generated `*.swift`, `Assets.xcassets`, and
   `Info.plist`, then drag in everything under `PanelApp/` (copy items).
3. Point the target's Info.plist at `PanelApp/Info.plist`
   (build setting `INFOPLIST_FILE = PanelApp/Info.plist`,
   `GENERATE_INFOPLIST_FILE = NO`).

## Target settings (must match exactly)

| Setting | Value |
|---|---|
| Product Name | `RafiPanel` |
| Bundle Identifier | `me.dev-rafi.panel` |
| Display Name | لوحة رافي (from Info.plist `CFBundleDisplayName`) |
| Deployment Target | iOS **16.0** |
| Swift Language Version | 5.0 |
| Marketing Version | 1.0 |
| Current Project Version | 1 |
| Targeted Device Family | 1,2 (iPhone + iPad) |
| App Icon | `AppIcon` (ASSETCATALOG_COMPILER_APPICON_NAME) |
| Signing Style | Automatic (CI overrides, same as RafiSign) |
| Swift files | All of `PanelApp/*.swift` in the app target |
| Dependencies | **None** — Foundation/SwiftUI/Security only |

## Info.plist notes

- `NSAppTransportSecurity → NSAllowsArbitraryLoads = true` is required:
  panel-agent is plain HTTP on the tailnet (`100.127.90.98:8790`) and the
  home LAN (`192.168.0.110:8790`). No public-internet endpoints are used.
- `CFBundleDevelopmentRegion = ar`; the app also forces RTL + `ar` locale
  in code (`RafiPanelApp.swift`).

## Bitrise wiring (mirror the RafiSign app)

1. Add this repo/folder as a new Bitrise app (or a second workflow on the
   existing project if the repo is merged — the sources are self-contained
   under `rafi-panel-app/`).
2. Workflow steps, same shape as `rafisign-build`:
   - Git Clone
   - (prep) `xcodegen generate` in `rafi-panel-app/` — script step:
     `brew install xcodegen && xcodegen generate`
   - Xcode Archive (scheme **RafiPanel**, configuration Release)
   - Deploy / artifact export → unsigned-or-ad-hoc IPA artifact, downloaded
     the same way as the RafiSign IPA.
3. Signing for the phone happens **outside** CI: the IPA is signed with
   RafiSign on-device, like every other Rafi app. Bitrise does not need the
   Apple ID or any certificates.
4. Artifact to expect: `RafiPanel.ipa` (~a few hundred KB — no bundled
   frameworks, no assets beyond the icon set).

## Self-update manifest (dev-rafi.me/panel/latest.json)

The app's الإعدادات tab has a «تحديث التطبيق» button that fetches
`https://dev-rafi.me/panel/latest.json` (`version`, `ipa_url`, `notes`),
compares it with the running version, and — when newer — downloads the IPA
and hands it to the share sheet so the user installs it over the current
app via RafiSign (Keychain token + data survive install-over).
**Each future panel release must update this manifest on dev-rafi.me**
(bump `version`, point `ipa_url` at the new release's `RafiPanel.ipa`).
The sample manifest lives at `site/panel/latest.json` in this folder,
ready for the site deploy to pick up.

## Runtime checklist after install

1. Open الإعدادات → paste the token from Kali `/root/panel-agent/token` →
   حفظ الرمز.
2. الرئيسية should show live status within seconds (Tailscale) or on the
   home Wi-Fi (LAN fallback).
3. الطاقة → نوم is the safe first action test (device wakes on LAN/timer).
