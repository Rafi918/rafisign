//
//  RafiSignSettingsGuard.swift
//  RafiSign batch 1 — repair-rope M1 (settings guard) + M2 honouring,
//  with refresh-hardening H1 applied.
//
//  H1 / E1 VERDICT (recorded, not improvised): refresh-hardening §1.1 E1
//  asked for a "Refresh Attempts" seed IF the pinned SideStore build
//  exposes it under a seedable defaults key. It does not: in the pinned
//  source (LiveContainer/SideStore @ 044bd72a) refresh attempts are
//  CoreData `RefreshAttempt` records (AltStore/Settings/
//  RefreshAttemptsViewController.swift; cleared via a batch delete in
//  SideStore/Views/Settings/Diagnostics/DeveloperOptionsView.swift
//  `clearRefreshAttempts()`), and UserDefaults+AltStore.swift defines no
//  attempts key. Per §1.1's own rule ("else dropped, not improvised"),
//  E1 is DROPPED. The attempt budget still exists — it is H2's counter
//  in RafiSignHistory, enforced by the watchdog before it triggers.
//
//  E2 is a soft-watch only: `isIdleTimeoutDisableEnabled` is reported
//  when off, never forced (the user may want the screen to sleep).
//

import Foundation

enum RafiSignSettingsGuard {
    struct Row {
        let key: String
        let expectedDescription: String
        let matches: ([String: Any]) -> Bool
        let apply: (inout [String: Any]) -> Void
    }

    static let pinnedAnisetteServer = "https://new.ani.sidestore.io"
    static let pinnedClientInfo = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"

    /// The client-info invariant (repair-rope M1): the string must name
    /// the akd client and must never name Xcode or a "macOS;" OS token —
    /// either of those is the September-2026 Apple 503 trigger.
    static func isValidClientInfo(_ value: String) -> Bool {
        value.contains("com.apple.akd") && !value.contains("macOS;") && !value.contains("com.apple.dt.Xcode")
    }

    /// The §4.1 guard table. Every row is a value the phase-8 seed plants;
    /// the guard's job is drift: SideStore's own UI, a restore, or a
    /// future build can move them, and a moved value fails silently
    /// weeks later at refresh time.
    static let table: [Row] = [
        Row(key: "useOnDeviceAnisette", expectedDescription: "Off",
            matches: { ($0["useOnDeviceAnisette"] as? Bool) == false },
            apply: { $0["useOnDeviceAnisette"] = false }),
        Row(key: "disableAnisetteRotation", expectedDescription: "On (rotation off)",
            matches: { ($0["disableAnisetteRotation"] as? Bool) == true },
            apply: { $0["disableAnisetteRotation"] = true }),
        Row(key: "menuAnisetteURL", expectedDescription: pinnedAnisetteServer,
            matches: { ($0["menuAnisetteURL"] as? String) == pinnedAnisetteServer },
            apply: { $0["menuAnisetteURL"] = pinnedAnisetteServer }),
        Row(key: "customAnisetteClientInfo", expectedDescription: "MacBookPro13,3 / akd",
            matches: { ($0["customAnisetteClientInfo"] as? String).map(isValidClientInfo) == true },
            apply: { $0["customAnisetteClientInfo"] = pinnedClientInfo }),
        Row(key: "isBackgroundRefreshEnabled", expectedDescription: "On",
            matches: { ($0["isBackgroundRefreshEnabled"] as? Bool) == true },
            apply: { $0["isBackgroundRefreshEnabled"] = true }),
        Row(key: "isBackgroundServiceEnabled", expectedDescription: "On",
            matches: { ($0["isBackgroundServiceEnabled"] as? Bool) == true },
            apply: { $0["isBackgroundServiceEnabled"] = true }),
        Row(key: "useLocalVPN", expectedDescription: "On",
            matches: { ($0["useLocalVPN"] as? Bool) == true },
            apply: { $0["useLocalVPN"] = true }),
    ]

    enum RowState {
        case ok
        case drifted
        case overridden
    }

    struct Finding {
        let key: String
        let expectedDescription: String
        let state: RowState
    }

    static func verify() -> [Finding] {
        let prefs = RafiSignPaths.readGuestPreferences()
        let overrides = RafiSignOverrides.all()
        return table.map { row in
            if overrides[row.key] != nil {
                return Finding(key: row.key, expectedDescription: row.expectedDescription, state: .overridden)
            }
            return Finding(key: row.key, expectedDescription: row.expectedDescription,
                           state: row.matches(prefs) ? .ok : .drifted)
        }
    }

    /// Runs at every launch (after seeding): restores drifted guarded
    /// values, honours overrides, and advances the §4.2 stand-down rule
    /// for overrides whose value no longer matches reality.
    @discardableResult
    static func verifyAndRepair() -> [Finding] {
        // X1: the batch-1 dead read of the guest prefs lived here —
        // the mutate closure below works on its own plist snapshot.
        let overrides = RafiSignOverrides.all()
        var repaired: [String] = []
        var stoodDown: [String] = []

        RafiSignPaths.mutateGuestPreferences { plist in
            for row in table {
                if let existingOverride = overrides[row.key] {
                    // X1: prefer the real string value; stringifying
                    // is only the fallback for non-string plist values.
                    let current: String
                    if let s = plist[row.key] as? String { current = s }
                    else if let v = plist[row.key] { current = "\(v)" }
                    else { current = "" }
                    let stood = RafiSignOverrides.noteLaunchComparison(
                        settingKey: row.key, currentValueMatchesOverride: current == existingOverride.value)
                    if stood {
                        row.apply(&plist)
                        stoodDown.append(row.key)
                    }
                    continue
                }
                if !row.matches(plist) {
                    row.apply(&plist)
                    repaired.append(row.key)
                }
            }
        }

        if !repaired.isEmpty {
            RafiSignHistory.record(kind: "guard-repair", outcome: "ok",
                                   detail: "restored: \(repaired.joined(separator: ","))")
        }
        if !stoodDown.isEmpty {
            RafiSignHistory.record(kind: "guard-repair", outcome: "info",
                                   detail: "override stood down, guarded value restored: \(stoodDown.joined(separator: ","))")
        }
        return verify()
    }

    // MARK: Soft-watch (report-only, never repaired)

    struct SoftWatch {
        let jitEnablerIsSideStore: Bool   // LCJITEnablerType == 4 (app-group)
        let idleTimeoutDisabled: Bool?    // guest isIdleTimeoutDisableEnabled (E2)
    }

    static func softWatch() -> SoftWatch {
        let jit = LCUtils.appGroupUserDefault.integer(forKey: "LCJITEnablerType")
        let prefs = RafiSignPaths.readGuestPreferences()
        return SoftWatch(jitEnablerIsSideStore: jit == 4,
                         idleTimeoutDisabled: prefs["isIdleTimeoutDisableEnabled"] as? Bool)
    }

    /// Manual server switch (repair-rope §5, batch-1 scope): plants a
    /// different vetted server as a user override so the guard honours
    /// it instead of fighting it. The vetted list lives in
    /// boot/components.conf (ANISETTE_FAILOVER_SERVERS) and is mirrored
    /// here per the M15 one-commit discipline.
    static let vettedServers = ["https://new.ani.sidestore.io", "https://mac-ani.jkcoxson.com"]

    static func switchAnisetteServer(to url: String) {
        guard vettedServers.contains(url) else { return }
        RafiSignPaths.mutateGuestPreferences { $0["menuAnisetteURL"] = url }
        RafiSignOverrides.set("menuAnisetteURL", value: url)
        RafiSignHistory.record(kind: "guard-repair", outcome: "info", detail: "anisette server switched to \(url)")
    }
}
