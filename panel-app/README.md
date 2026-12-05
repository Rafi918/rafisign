# لوحة رافي — Rafi Panel

Native iOS app (SwiftUI, iOS 16+, zero third-party dependencies) that controls
Rafi's Kali laptop through the **panel-agent** already running on it
(`panel-agent.py`, port 8790). Arabic-first, RTL, palm-green/fired-clay on
warm ivory. Bundle id: `me.dev-rafi.panel`. All user-facing credits: **RAFI**.

## What it does

| Tab | Contents |
|---|---|
| الرئيسية | Device state, CPU temperature (+ per-sensor), battery % and health, AC on/off, uptime, load, Baghdad power cuts today. Pull-to-refresh + auto-refresh every 30 s. |
| الطاقة | نوم (sleep) · إيقاف (off) · نوم حتى ساعة (time picker → `sleepuntil`), thermal-guard (powerbrain) status + log, power-events log. All actions ask for confirmation first. |
| الوظائف | Read-only job states from `/status`: حاجب الإعلانات · مصنع الطباعة · السينما · إصلاح القنوات. |
| الإعدادات | One-time token entry (secure field), stored in Keychain, plus the connection addresses the app tries. |

If Kali can't be reached, the app says so plainly:
«الكالي ما يرد — يمكن نايم أو مطفي» — and keeps the last good snapshot on screen.

## How it talks to Kali

- Base URLs, tried in order: `http://100.127.90.98:8790` (Tailscale),
  then `http://192.168.0.110:8790` (home LAN).
- Every request carries the header `X-Token: <token>`.
- `GET /status` → the JSON the home/power/jobs screens render.
- `POST /action` with `{"action": "sleep" | "off" | "sleepuntil", "arg": "HH:MM"}`
  (arg only for sleepuntil). The agent acts ~2 s after accepting.

The API client is `PanelApp/PanelAPI.swift`; the agent itself is **not**
part of this repo and must not be changed to fit the app.

## One-time token setup (the only manual step)

1. Install the app (signed with RafiSign, see below).
2. Open **الإعدادات**.
3. Paste the panel-agent token (the one stored on Kali at
   `/root/panel-agent/token`) into the secure field and tap **حفظ الرمز**.
4. Done — the token lives in the iOS Keychain and is sent automatically.
   It is never hardcoded in the source and never shown again.

## Project layout

```
rafi-panel-app/
├── project.yml            XcodeGen spec (xcodegen generate → RafiPanel.xcodeproj)
├── BUILD-NOTES.md         Exact target/settings + Bitrise wiring for the lead
├── README.md              This file
└── PanelApp/
    ├── Info.plist         Display name «لوحة رافي», ATS allowance for LAN/HTTP
    ├── RafiPanelApp.swift @main entry, RTL + Arabic locale
    ├── RootView.swift     Tab bar + 30 s auto-refresh loop
    ├── HomeView.swift     الرئيسية
    ├── PowerView.swift    الطاقة
    ├── JobsView.swift     الوظائف
    ├── SettingsView.swift الإعدادات (token)
    ├── PanelStore.swift   Shared @MainActor state (status, refresh, actions)
    ├── PanelAPI.swift     URLSession client, base-URL fallback, X-Token
    ├── Models.swift       Lenient Decodable models for /status
    ├── Keychain.swift     Token storage (Security framework)
    ├── Theme.swift        Palette + shared cards/stat blocks
    └── Assets.xcassets/   AppIcon set (slots defined, artwork TBD)
```

## Building & signing

- Generate the project: `xcodegen generate` (or build the project by hand
  from `BUILD-NOTES.md` — identical settings).
- CI: Bitrise, same pattern as the RafiSign app — see `BUILD-NOTES.md`.
- Signing/distribution: the resulting IPA is signed and installed with
  **RafiSign**, exactly like Rafi's other apps. No App Store, no paid
  developer account involved.
