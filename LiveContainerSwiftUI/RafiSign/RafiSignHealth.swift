//
//  RafiSignHealth.swift
//  RafiSign batch 1 — repair-rope M3 (watchdog), M4 (escalation
//  alerts), M5 (launch-time refresh), with refresh-hardening H4 (true
//  expiry), H5 (iOS line) and the V2-4 readiness proof built on top.
//
//  The watchdog's currency is VERIFIED refreshes only. It never signs
//  in, never retries auth, and every automated refresh attempt draws
//  from the single H2 budget in RafiSignHistory.
//

import Foundation
import Security
import UserNotifications
#if canImport(SideStoreSupport)
import SideStoreSupport
#endif

/// Wave E (B3-8 sweep cure 1): the health writers in this file —
/// the refresh engine and the guest-cert record — write
/// UserDefaults/files silently, so any screen holding a snapshot
/// of their values goes stale the moment they land (sweep S3/S4).
/// This notification is the one change signal they post; screens
/// that snapshot health state observe it and re-run the evaluation
/// they already do on appear.
extension Notification.Name {
    static let rafiSignHealthDidChange = Notification.Name("RafiSignHealthDidChange")
}

// MARK: - H4: true expiry, read from the profile itself

enum RafiSignProfileExpiry {
    /// Parses ExpirationDate out of an embedded.mobileprovision (the
    /// plist is embedded in the CMS blob; scan for it — the standard
    /// technique, no ASN.1 needed for this one field).
    static func expirationDate(ofProvisionAt url: URL) -> Date? {
        provisionPlist(at: url)?["ExpirationDate"] as? Date
    }

    /// §2.8.4: the increased-memory-limit entitlement must be in the
    /// PROFILE (not just an entitlements file) of the host AND of
    /// LiveProcess — and a refresh re-sign can silently drop it.
    static func hasIncreasedMemoryLimit(at url: URL) -> Bool {
        guard let entitlements = provisionPlist(at: url)?["Entitlements"] as? [String: Any] else { return false }
        return (entitlements["com.apple.developer.kernel.increased-memory-limit"] as? Bool) == true
    }

    /// The full plist of a provision (expiry + entitlements readers).
    static func provisionPlist(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)) else { return nil }
        let plistData = data[start.lowerBound..<(end.upperBound)]
        return try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
    }

    /// The effective expiry: the earliest profile among the host and
    /// every installed guest (they share one signing certificate in
    /// practice; the earliest is the honest deadline).
    static func effectiveExpiry(apps: [LCAppModel]) -> Date? {
        var dates: [Date] = []
        if let host = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let d = expirationDate(ofProvisionAt: host) {
            dates.append(d)
        }
        for app in apps {
            guard let bundlePath = app.appInfo.bundlePath() else { continue }
            let provision = URL(fileURLWithPath: bundlePath).appendingPathComponent("embedded.mobileprovision")
            if let d = expirationDate(ofProvisionAt: provision) {
                dates.append(d)
            }
        }
        return dates.min()
    }

    /// 2.5.7 (audit-257): the host term of effectiveExpiry, read
    /// alone. The host's embedded profile can only be replaced by
    /// a reinstall, which replaces the running process with it —
    /// so a refresh that renewed the host is observable only from
    /// a LATER process, never by the one that asked. The pending-
    /// verification marker stores this value before an attempt and
    /// the launch pass compares against it.
    static func hostExpiry() -> Date? {
        guard let host = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") else { return nil }
        return expirationDate(ofProvisionAt: host)
    }

    /// 2.6.0 (Zeus take ⑦): ONE guest's own expiry, read from its
    /// own embedded profile. This is the exact read guestExpiry
    /// always performed per app, extracted so the repair screen's
    /// per-app countdown lists the same numbers the aggregate is
    /// computed from — never a second, divergent reader.
    static func expiry(for app: LCAppModel) -> Date? {
        guard let bundlePath = app.appInfo.bundlePath() else { return nil }
        let provision = URL(fileURLWithPath: bundlePath).appendingPathComponent("embedded.mobileprovision")
        return expirationDate(ofProvisionAt: provision)
    }

    /// 2.5.7 (audit-257): the guest terms of effectiveExpiry, read
    /// alone — the half of the comparison an in-process refresh
    /// CAN move (a guest re-sign rewrites these files in place).
    static func guestExpiry(apps: [LCAppModel]) -> Date? {
        apps.compactMap { expiry(for: $0) }.min()
    }
}

// MARK: - H5: iOS line detection

enum RafiSignIOSLine {
    case supported
    case supported18 // 18.x: adds the weekly manual-refresh reminder
    case caveat26    // 26.4–26.7: reported breakage — deferral card
    case warning27   // 27.x: SUPPORTED-WITH-WARNING (verbatim card)
    case pastBoundary // beyond 27.2.1: W6

    static var current: RafiSignIOSLine {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        switch v.majorVersion {
        case 27:
            // 27.0–27.2.1 is the proven envelope; anything past it is W6.
            if v.minorVersion > 2 || (v.minorVersion == 2 && v.patchVersion > 1) { return .pastBoundary }
            return .warning27
        case 26:
            return (v.minorVersion >= 4) ? .caveat26 : .supported
        case 18:
            return .supported18
        default:
            return .supported
        }
    }

    static var versionString: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    var stampToken: String {
        switch self {
        case .supported: return "supported"
        case .supported18: return "supported-18"
        case .caveat26: return "caveat-26.4"
        case .warning27: return "ios27-unproven"
        case .pastBoundary: return "past-27.2.1"
        }
    }
}

// MARK: - M3: the watchdog

enum RafiSignLadderTier: String {
    case calm, watch, warn, urge, critical, expired, unknown

    var isUrgent: Bool { self == .urge || self == .critical || self == .expired }
}

struct RafiSignHealthReport {
    var expiry: Date?
    var daysRemaining: Double?
    var tier: RafiSignLadderTier
    var lastVerifiedRefresh: Date?
    var guardFindings: [RafiSignSettingsGuard.Finding]
    var handoverState: String // imported / session-live / failed:<reason> / none / pending
    var line: RafiSignIOSLine
    var budget: RafiSignHistory.BudgetDecision
    /// B2-1: the JIT-less guest-signing certificate record's health —
    /// a plain-Arabic issue string when it needs the automatic repair
    /// (or the repair screen's manual action), nil when healthy.
    var guestCertIssue: String?
    var guestCertUpdatedAt: Date?
    /// 2.5.8 (audit-258 F5): true while Apple's servers are refusing
    /// broadly (rate-limited failures clustering inside the stop
    /// window) — the surfaces warn the مستخدم to stop retrying,
    /// the behavioural layer the -20209 lock protection rests on.
    var waveWarning: Bool
}

/// 2.6.0 (Zeus take ⑩): the user's own spacing for AUTOMATED
/// refresh attempts. Zeus lets its users pick a refresh frequency
/// because daily-by-default spends attempts the budget would
/// rather keep; our ladder already spaces attempts by cert
/// pressure, and this setting adds the user's floor on top of it.
/// 0 (the default, and the fallback for any unreadable value) is
/// exactly the pre-2.6.0 behaviour. The gate that honours this
/// lives in launchRefreshPass and NEVER applies to urgent tiers:
/// in the cert's last days the ladder outranks the preference.
enum RafiSignRefreshSettings {
    static let frequencyDaysKey = "RafiSignAutoRefreshMinDays"
    static let allowedValues = [0, 2, 3, 5]

    static var minDaysBetweenAutoAttempts: Int {
        let v = UserDefaults.standard.integer(forKey: frequencyDaysKey)
        return allowedValues.contains(v) ? v : 0
    }

    static func setMinDays(_ days: Int) {
        UserDefaults.standard.set(allowedValues.contains(days) ? days : 0, forKey: frequencyDaysKey)
    }
}

enum RafiSignHealth {
    static let readinessStampKey = "RafiSignReadinessStamp"

    static func evaluate(apps: [LCAppModel]) -> RafiSignHealthReport {
        let expiry = RafiSignProfileExpiry.effectiveExpiry(apps: apps)
        let days = expiry.map { $0.timeIntervalSinceNow / 86400 }
        let last = RafiSignHistory.lastVerifiedRefresh
        let tier: RafiSignLadderTier
        if let days {
            switch days {
            case ..<0: tier = .expired
            case ..<0.5: tier = .critical
            case ..<1: tier = .urge
            case ..<2: tier = .warn
            case ..<4:
                // Watch requires "no verified refresh in 48h" (§3.2).
                if let last, Date().timeIntervalSince(last) < 48 * 3600 { tier = .calm } else { tier = .watch }
            default: tier = .calm
            }
        } else {
            tier = .unknown
        }
        let guestCert = RafiSignGuestCert.status()
        // 2.5.8 (audit-258 F5): a refusal wave is a pattern across
        // BOTH attempt kinds — two rate-limited failures inside the
        // stop window, or the class already stopped by the budget.
        let waveCutoff = Date().addingTimeInterval(-RafiSignHistory.sameClassStopWindow)
        let recentRateFails = RafiSignHistory.all().filter {
            $0.outcome == "failed"
                && $0.errorClass == RafiSignErrorClass.rateLimited.rawValue
                && $0.ts > waveCutoff
        }.count
        let wave = recentRateFails >= 2 || RafiSignHistory.classIsStopped(.rateLimited)
        let report = RafiSignHealthReport(
            expiry: expiry,
            daysRemaining: days,
            tier: tier,
            lastVerifiedRefresh: last,
            guardFindings: RafiSignSettingsGuard.verify(),
            handoverState: handoverState(),
            line: RafiSignIOSLine.current,
            budget: RafiSignHistory.budgetDecision(),
            guestCertIssue: guestCert.issue,
            guestCertUpdatedAt: guestCert.updatedAt,
            waveWarning: wave
        )
        // B3-6: the home-screen widget renders this same
        // evaluation — publish it to the app group on every pass.
        RafiSignWidgetSnapshot.publish(report: report, apps: apps)
        return report
    }

    /// The handover's visible state. M1: the receipt/tombstone alone
    /// lie — an old tombstone warned forever even with a live session,
    /// and a stale receipt outranked a newer failure. The truth is the
    /// session itself: the guest keychain items the import writes
    /// (service com.SideStore.SideStore). "imported" is claimed only
    /// for the latest outcome; a tombstone warns only when NO live
    /// session exists alongside it.
    static func handoverState() -> String {
        let prefs = RafiSignPaths.readGuestPreferences()
        let receipt = prefs["RafiBootHandoverImported.v1"] as? [String: Any]
        let tomb = prefs["RafiBootHandoverFailed.v1"] as? [String: Any]
        let receiptAt = (receipt?["importedAt"] as? NSNumber)?.doubleValue ?? -1
        let tombAt = (tomb?["at"] as? NSNumber)?.doubleValue ?? -1
        if receipt != nil && receiptAt >= tombAt { return "imported" }
        if liveSessionPresent() { return "session-live" }
        if let reason = tomb?["reason"] as? String {
            return "failed:\(reason)"
        }
        let seedPath = LCPath.docPath.appendingPathComponent("SideStore/Documents/RafiBootHandover.json")
        if FileManager.default.fileExists(atPath: seedPath.path) { return "pending" }
        return "none"
    }

    /// 2.5.8 (audit-258 F3): the stale-seed guard. An engine update
    /// (rafiboot update) re-plants `RafiBootHandover.json` — the
    /// engine's STORED session — into the guest's Documents, and the
    /// guest's import hook consumes any seed present at its next
    /// launch, replacing the live keychain session wholesale. That
    /// is the 2.5.6 incident: a healthy interactive session was
    /// clobbered by the reimport, the account resolved to
    /// "Organization", and provisioning broke. The rule: reimport
    /// only when the existing session is missing or broken. When a
    /// live session demonstrably exists, the seed has nothing
    /// legitimate to do, so the host removes it before any guest can
    /// launch. A fresh install is never touched — no live session
    /// exists there yet, so the legitimate seed survives to its one
    /// import. Runs synchronously at launch, ahead of every guest.
    /// 2.6.8: the service the embedded SideStore ACTUALLY reads.
    /// SideStoreHooks swizzles appbundleIdentifier to
    /// com.kdt.livecontainer, and AltStore's KeychainAccess uses
    /// that as its service — so a session that exists only under
    /// com.SideStore.SideStore is live for the host and invisible
    /// to the guest ("You are not signed in", device-proven
    /// 2026-12-17: 2.6.7's dual-write never ran because this
    /// guard deleted the seed before any guest launch).
    static let guestKeychainService = "com.kdt.livecontainer"
    static let sessionKeychainKeys = ["appleIDEmailAddress", "appleIDAdsid",
                                      "appleIDXcodeToken", "signingCertificate",
                                      "signingCertificatePassword"]

    private static func keychainData(account: String, service: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, !data.isEmpty else { return nil }
        return data
    }

    /// Copies every session/certificate item that exists under
    /// any known service into the guest's own service (and back
    /// into com.SideStore.SideStore), update-first so a working
    /// value is never destroyed. Runs on every host launch:
    /// opening RafiSign alone heals a guest that cannot see its
    /// session, seed or no seed. Returns true when the guest
    /// service now holds email + token + certificate.
    @discardableResult
    static func migrateSessionToGuestService() -> Bool {
        let services = ["com.SideStore.SideStore", guestKeychainService]
            + (Bundle.main.bundleIdentifier.map { [$0] } ?? [])
        for key in sessionKeychainKeys {
            var found: (service: String, data: Data)?
            for service in services {
                if let data = keychainData(account: key, service: service) {
                    found = (service, data)
                    break
                }
            }
            guard let found else {
                RafiSignLog.line("session-migrate \(key): absent under every service")
                continue
            }
            for service in services where keychainData(account: key, service: service) == nil {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: key,
                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                ]
                let changes: [String: Any] = [
                    kSecValueData as String: found.data,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
                ]
                var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
                if status == errSecItemNotFound {
                    var attrs = query
                    attrs[kSecValueData as String] = found.data
                    attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                    attrs[kSecAttrSynchronizable as String] = true
                    status = SecItemAdd(attrs as CFDictionary, nil)
                }
                RafiSignLog.line("session-migrate \(key): \(found.service) -> \(service) status=\(status)")
            }
        }
        let visible = ["appleIDEmailAddress", "appleIDXcodeToken", "signingCertificate"]
            .allSatisfy { keychainData(account: $0, service: guestKeychainService) != nil }
        RafiSignLog.line("session-migrate: guestVisible=\(visible) service=\(guestKeychainService)")
        return visible
    }

    static func removeStaleHandoverSeedIfNeeded() {
        // 2.6.8: migrate FIRST, then judge. The seed is removed
        // ONLY when the session is fully live AND visible to the
        // guest itself (items under com.kdt.livecontainer).
        // A host-only-live session keeps the seed: it is the
        // guest's road back, and deleting it was the exact
        // 2026-12-17 failure (seed deleted 10:34 + 11:12, guest
        // still "not signed in", import never ran).
        let guestVisible = migrateSessionToGuestService()
        let seedURL = LCPath.docPath.appendingPathComponent("SideStore/Documents/RafiBootHandover.json")
        guard FileManager.default.fileExists(atPath: seedURL.path) else { return }
        let live = liveSessionPresent()
        let removable = live && guestVisible
        RafiSignLog.line("stale-seed guard: seed present, liveSession=\(live) guestVisible=\(guestVisible) -> \(removable ? "seed removed" : "seed KEPT for guest import")")
        guard removable else { return }
        do {
            try FileManager.default.removeItem(at: seedURL)
            RafiSignHistory.record(kind: "handover", outcome: "seed-removed-stale",
                                   detail: "fully live session (items+cert+free team+account); re-planted seed removed before any guest launch (2.6.6)")
        } catch {
            RafiSignHistory.record(kind: "handover", outcome: "seed-remove-failed",
                                   detail: "live session present but the stale seed could not be removed: \(error.localizedDescription)")
        }
    }

    /// 2.6.6: THE live-session definition, host side — identical
    /// to Gate A's in RafiBootHandoverImport.m: session items and
    /// the signing certificate present in the keychain, an active
    /// free Team row and an active Account row in the guest
    /// store. Cached briefly: evaluate() asks on every screen.
    private static var liveCache: (at: Date, value: Bool)?
    static func liveSessionPresent() -> Bool {
        if let liveCache, Date().timeIntervalSince(liveCache.at) < 20 { return liveCache.value }
        func itemPresent(_ account: String) -> Bool {
            // 2.6.7: try both services (the guest reads under
            // com.kdt.livecontainer via the appbundleIdentifier
            // hook; older imports wrote com.SideStore.SideStore).
            for service in ["com.SideStore.SideStore", "com.kdt.livecontainer"] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var result: CFTypeRef?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
               let data = result as? Data, !data.isEmpty {
                RafiSignLog.line("live-session item \(account) hit service=\(service)")
                return true
            }
            }
            return false
        }
        let items = itemPresent("appleIDEmailAddress") && itemPresent("appleIDXcodeToken")
        let cert = RafiSignGuestCert.keychainCertificatePresent()
        let store = RafiSignLedgerExpiry.sessionState()
        let live = items && cert && (store?.activeFreeTeam ?? false) && (store?.activeAccount ?? false)
        RafiSignLog.line("live-session check: items=\(items) cert=\(cert) store=\(store.map { "freeTeam=\($0.activeFreeTeam) account=\($0.activeAccount) rows=\($0.teamRows)/\($0.accountRows)" } ?? "unreadable") live=\(live)")
        liveCache = (Date(), live)
        return live
    }

    // MARK: M4 — escalation alerts, scheduled from the read-back expiry

    static func scheduleEscalationAlerts(expiry: Date?) {
        let center = UNUserNotificationCenter.current()
        let ids = ["rafisign.cert.t48", "rafisign.cert.t24", "rafisign.cert.t12"]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        guard let expiry else { return }
        let schedule: [(String, TimeInterval, String)] = [
            (ids[0], 48 * 3600, RafiSignWordings.notifyT48),
            (ids[1], 24 * 3600, RafiSignWordings.notifyT24),
            (ids[2], 12 * 3600, RafiSignWordings.notifyT12),
        ]
        for (id, before, text) in schedule {
            let fireDate = expiry.addingTimeInterval(-before)
            guard fireDate > Date() else { continue }
            let content = UNMutableNotificationContent()
            content.title = "RafiSign"
            content.body = text
            content.sound = .default
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }

    // MARK: M5 — launch-time refresh

    /// Called once per host launch (after the guard). Attempts one
    /// foreground refresh when the ladder says one is due and the H2
    /// budget allows it; records the attempt either way. Never signs in.
    static func launchRefreshPass(apps: [LCAppModel]) async {
        // B2-1: the guest-signing certificate record heals itself
        // first — silently, before anything tries to sign a guest.
        RafiSignGuestCert.autoRepairPass()
        // 2.5.7 (audit-257): deliver the pending verdict of the
        // previous attempt BEFORE anything evaluates — this pass's
        // own report and budget decision must see the landed stamp
        // and the deferred attempt record, never a stale picture.
        consumePendingVerification(apps: apps)
        let report = evaluate(apps: apps)
        scheduleEscalationAlerts(expiry: report.expiry)
        // 2.6.2: a standing shortcut request is consumed before
        // the watchdog considers its own attempt — the user
        // explicitly asked for a renewal, the guest is being
        // opened for it, and a second (watchdog) handover in the
        // same launch would race the first. The verdict for the
        // shortcut's attempt rides its marker exactly like any
        // other (the intent prelude planted it; the consumer
        // attached the ledger baseline).
        if await MainActor.run(body: { RafiSignGuestRefresh.consumeShortcutRequestIfNeeded() }) {
            return
        }
        guard report.tier == .watch || report.tier == .warn || report.tier == .urge || report.tier == .critical else { return }
        guard case .allowed = report.budget else {
            // A refusal is NOT an attempt: it records under its own
            // kind so it never feeds the budget's own counters.
            RafiSignHistory.record(kind: "refresh-refused", outcome: "refused",
                                   detail: "budget: \(report.budget)")
            return
        }
        // 2.6.0 (Zeus take ⑩): the user's spacing floor. Inside
        // the window after a VERIFIED refresh, and only while the
        // ladder is not urgent, the watchdog stands down — the
        // attempt pool is spent on pressure, not on the calendar.
        // A skip is a deferral, recorded under the F1 kind the
        // budget counters never read; due-ness by the ladder is
        // untouched, so the first launch past the window (or the
        // first urgent tier) attempts exactly as before.
        let minDays = RafiSignRefreshSettings.minDaysBetweenAutoAttempts
        if minDays > 0, !report.tier.isUrgent,
           let last = report.lastVerifiedRefresh,
           Date().timeIntervalSince(last) < Double(minDays) * 86400 {
            RafiSignHistory.record(kind: "refresh-deferred", outcome: "deferred",
                                   detail: "watchdog: inside the user-set \(minDays)-day spacing after the last verified refresh (2.6.0)")
            return
        }
        await attemptRefresh(source: "watchdog")
    }

    // MARK: 2.5.7 — pending refresh verification (audit-257)

    /// An attempt whose intent completed cleanly but whose
    /// effective expiry did not move in-process leaves NO verdict
    /// behind — only this marker. The host term of the comparison
    /// can only move via a reinstall, which replaces the running
    /// process, so the earliest honest observation point is the
    /// NEXT launch. The launch pass consumes the marker once:
    /// host expiry later than the marker's → the attempt is
    /// verified (same evidence standard as always: a profile on
    /// disk provably moved); 24 h with no movement → the attempt
    /// is recorded "unverified". An intent error never reaches
    /// here — it records "failed" immediately and clears the
    /// marker, exactly as before 2.5.7. A newer attempt replaces
    /// an unconsumed marker (its pre-attempt expiries are the
    /// fresher evidence).
    private static let pendingVerificationKey = "RafiSignPendingRefreshVerification"

    static var hasPendingVerification: Bool {
        UserDefaults.standard.dictionary(forKey: pendingVerificationKey) != nil
    }

    private static func plantPendingVerification(hostBefore: Date?, guestBefore: Date?, effectiveBefore: Date?, source: String, budgeted: Bool, appsBefore: [String: Date] = [:]) {
        var marker: [String: Any] = [
            "hostBefore": hostBefore?.timeIntervalSince1970 ?? 0,
            "guestBefore": guestBefore?.timeIntervalSince1970 ?? 0,
            "effectiveBefore": effectiveBefore?.timeIntervalSince1970 ?? 0,
            "at": Date().timeIntervalSince1970,
            "source": source,
            "budgeted": budgeted,
        ]
        // 2.6.2: the per-app ledger snapshot (RafiSignLedgerExpiry)
        // rides the marker so the launch verdict can record WHICH
        // apps renewed — the host-term verdict alone is what let
        // a host-only renewal pass as a renewal for years of
        // funnel design. Absent when the ledger was unreadable;
        // the verdict then behaves exactly as before 2.6.2.
        if !appsBefore.isEmpty {
            marker["appsBefore"] = appsBefore.mapValues { $0.timeIntervalSince1970 }
        }
        UserDefaults.standard.set(marker, forKey: pendingVerificationKey)
    }

    /// 2.6.2: merges a ledger snapshot into a marker that is
    /// already standing — the shortcut flow, whose intent
    /// prelude plants the marker before the host has had any
    /// chance to read the ledger (the snapshot is taken when
    /// the host consumes the request, still before the guest
    /// opens, so it is a true pre-attempt baseline). A marker
    /// that already carries a snapshot keeps its own (the
    /// fresher, attempt-time evidence wins).
    static func attachLedgerSnapshotToPendingMarker(_ snapshot: [String: Date]) {
        guard !snapshot.isEmpty,
              var marker = UserDefaults.standard.dictionary(forKey: pendingVerificationKey),
              marker["appsBefore"] == nil else { return }
        marker["appsBefore"] = snapshot.mapValues { $0.timeIntervalSince1970 }
        UserDefaults.standard.set(marker, forKey: pendingVerificationKey)
    }

    private static func clearPendingVerification() {
        UserDefaults.standard.removeObject(forKey: pendingVerificationKey)
    }

    /// The launch-time verdict for a pending attempt. Called once
    /// per launch from launchRefreshPass, before any evaluation.
    static func consumePendingVerification(apps: [LCAppModel]) {
        guard let marker = UserDefaults.standard.dictionary(forKey: pendingVerificationKey) else { return }
        let plantedAt = (marker["at"] as? Double) ?? 0
        let source = (marker["source"] as? String) ?? "unknown"
        let budgeted = (marker["budgeted"] as? Bool) ?? true
        let hostBeforeT = (marker["hostBefore"] as? Double) ?? 0
        let hostBefore = hostBeforeT > 0 ? Date(timeIntervalSince1970: hostBeforeT) : nil
        let effectiveBeforeT = (marker["effectiveBefore"] as? Double) ?? 0
        let effectiveBefore = effectiveBeforeT > 0 ? Date(timeIntervalSince1970: effectiveBeforeT) : nil
        // 2.6.2: the per-app baseline, when the attempt carried
        // one. Judged at the same two verdict exits as the host
        // term (recordPerAppVerdicts) — never earlier, so a
        // per-app line is a verdict, not a hope.
        let appsBefore: [String: Date] = ((marker["appsBefore"] as? [String: Double]) ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }

        // The audit's condition: the HOST term moved. (When no
        // host profile was readable at attempt time there is no
        // host term to judge — fall back to the effective expiry,
        // the pre-2.5.7 standard, read at the same launch point.)
        let hostNow = RafiSignProfileExpiry.hostExpiry()
        var verified = false
        if let hostBefore {
            verified = hostNow != nil && hostNow! > hostBefore
        } else if let effectiveBefore {
            let now = RafiSignProfileExpiry.effectiveExpiry(apps: apps)
            verified = now != nil && now! > effectiveBefore
        }

        if verified {
            recordPerAppVerdicts(appsBefore: appsBefore, source: source)
            clearPendingVerification()
            if budgeted {
                RafiSignHistory.recordRefreshAttempt(outcome: "ok", detail: "\(source): host expiry moved (verified at launch)")
            } else {
                RafiSignHistory.record(kind: "manual-refresh", outcome: "ok", detail: source)
                RafiSignStats.bump("refreshSuccess")
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "RafiSignLastVerifiedRefresh")
            }
            // A verdict landed: screens holding a health snapshot
            // re-evaluate (the same sweep attemptRefresh posts).
            NotificationCenter.default.post(name: .rafiSignHealthDidChange, object: nil)
        } else if Date().timeIntervalSince1970 - plantedAt > 24 * 3600 {
            recordPerAppVerdicts(appsBefore: appsBefore, source: source)
            clearPendingVerification()
            if budgeted {
                RafiSignHistory.recordRefreshAttempt(outcome: "unverified", detail: "\(source): no profile movement within 24h (verdict at launch)")
            } else {
                RafiSignHistory.record(kind: "manual-refresh", outcome: "unverified", detail: source)
            }
            // 2.6.0 (Zeus take ⑤): an "unverified" verdict used to
            // exist only inside the app — the user who launched,
            // saw nothing, and backgrounded never learned the
            // automation's renewal did not land. The verdict now
            // also leaves as a notification on a short delay
            // trigger, so it can surface after this launch is over.
            scheduleUnverifiedVerdictNotification()
            NotificationCenter.default.post(name: .rafiSignHealthDidChange, object: nil)
        }
        // Inside the window with no movement yet: the marker
        // waits for a later launch. Nothing is recorded and
        // nothing stamps — the verdict is still out (fail-closed).
    }

    /// 2.6.2: the per-app half of a launch verdict. Compares
    /// the attempt's ledger baseline against a fresh snapshot
    /// and records one history line per app — "ok" only when
    /// that app's own expiry provably moved, "unmoved"
    /// otherwise (including an app that vanished from the
    /// ledger). This is the record the host-only renewal hid
    /// behind for so long: the aggregate verdict can say what
    /// it says about the host term, but no app is ever silently
    /// carried by another app's movement. An unreadable ledger
    /// at verdict time records nothing (the aggregate verdict
    /// above still lands — the pre-2.6.2 behaviour).
    private static func recordPerAppVerdicts(appsBefore: [String: Date], source: String) {
        guard !appsBefore.isEmpty else {
            RafiSignLog.line("per-app verdicts (\(source)): none — no ledger baseline was captured at attempt time")
            RafiSignHistory.record(kind: "refresh-app", outcome: "unverifiable",
                                   detail: "no ledger baseline at attempt time (\(source))")
            return
        }
        guard let now = RafiSignLedgerExpiry.snapshot() else {
            RafiSignLog.line("per-app verdicts (\(source)): none — ledger snapshot nil at verdict time (reason logged above)")
            RafiSignHistory.record(kind: "refresh-app", outcome: "unverifiable",
                                   detail: "ledger unreadable at verdict time (\(source))")
            return
        }
        RafiSignLog.line("per-app verdicts (\(source)): before=\(appsBefore.count) apps after=\(now.count) apps")
        let fmt = ISO8601DateFormatter()
        for (bundleID, beforeDate) in appsBefore.sorted(by: { $0.key < $1.key }) {
            RafiSignLog.line("guest verdict \(bundleID): before=\(fmt.string(from: beforeDate)) after=\(now[bundleID].map { fmt.string(from: $0) } ?? "absent-from-ledger")")
            if let afterDate = now[bundleID], afterDate > beforeDate {
                RafiSignHistory.record(kind: "refresh-app", outcome: "ok",
                                       detail: "\(bundleID): expiry moved \(fmt.string(from: beforeDate)) -> \(fmt.string(from: afterDate)) (\(source))")
            } else {
                RafiSignHistory.record(kind: "refresh-app", outcome: "unmoved",
                                       detail: "\(bundleID): expiry did not move from \(fmt.string(from: beforeDate)) (\(source))")
            }
        }
    }

    /// 2.6.0 (Zeus take ⑤): the unverified-verdict notification.
    /// A 60-second delay: the verdict is consumed during the
    /// launch pass, while the user is looking at the app — an
    /// immediate banner would be noise on top of the in-app
    /// surfaces that already show it. Delayed, it reaches the
    /// user who backgrounded the app without reading, which is
    /// exactly the silent-failure case this closes.
    private static func scheduleUnverifiedVerdictNotification() {
        let content = UNMutableNotificationContent()
        content.title = "RafiSign"
        content.body = RafiSignWordings.notifyRefreshUnverified
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        let request = UNNotificationRequest(identifier: "rafisign.refresh.unverified", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// 2.5.8 (audit-258 F1/F4): what an attempt actually did, so the
    /// calling surface can say WHY — never a bare «ما انجحت».
    enum AttemptOutcome {
        /// The true expiry moved in-process; verified on the spot.
        case verified
        /// The intent completed cleanly; the verdict rides the
        /// pending marker to the next launch (2.5.7).
        case pendingVerification
        /// No attempt was made: the LocalDevVPN tunnel is down, so a
        /// refresh cannot reach the device endpoint. Recorded as a
        /// deferral — no budget stamp, no error class, no stats.
        case deferredNoTunnel
        /// The intent threw; the class says why (F4 renders it).
        case failed(RafiSignErrorClass)
    }

    /// One refresh-all for EVERY app in the embedded SideStore's
    /// ledger. 2.6.2 execution (device-proven defect — the full
    /// analysis lives in RafiSignGuestRefresh.swift): the attempt
    /// no longer drives SideStore's RefreshAllAppsIntent inside
    /// the LiveProcess guest, the path that renewed only the
    /// host. It plants the pending-verification marker (2.5.7,
    /// now carrying the per-app ledger baseline), plants the
    /// one-shot guest request, and opens the builtin SideStore
    /// guest, whose My Apps hook runs SideStore's own manual
    /// full-refresh operation to completion. The outcome is
    /// therefore ALWAYS .pendingVerification from this process:
    /// the verdict — aggregate and per-app — is delivered by
    /// consumePendingVerification at the next launch, fail-closed
    /// exactly as 2.5.7 designed. (.verified/.failed remain in
    /// the enum for the surfaces that switch over it; this
    /// funnel no longer produces them, because nothing in this
    /// process can honestly judge a refresh that runs in the
    /// guest after this process is handed over.)
    /// - Parameter budgeted: automated attempts (watchdog) draw from
    /// the H2 budget counter. Human-initiated attempts (the V2-4
    /// readiness proof, the repair screen's button) are recorded under
    /// their own kind and never consume the automated budget
    /// (spec-audit B-4).
    @discardableResult
    static func attemptRefresh(source: String, budgeted: Bool = true) async -> AttemptOutcome {
        // 2.5.8 (audit-258 F1): the tunnel pre-check lives HERE, at
        // the one seam every attempt flows through. Before 2.5.8 only
        // the manual button path gated on the tunnel; the watchdog
        // (launchRefreshPass) called in unguarded, so every launch
        // with the VPN off — the normal state — burned a budgeted
        // attempt that failed in the guest, and two same-class
        // failures inside 6h stopped that class for the automation
        // that later ran WITH the VPN on. A down tunnel is not a
        // failure and not an attempt: it records under its own kind
        // (never read by the budget counters) and due-ness is
        // untouched, so the next launch with the VPN up retries.
        // The check is the synchronous interface scan (own OR peer
        // 10.7.x — the 2026-12-03 fix); the manual path's stronger
        // UDP-echo verify still runs before it ever calls in.
        guard RafiSignTunnelCheck.isTunnelUp() else {
            RafiSignHistory.record(kind: "refresh-deferred", outcome: "deferred",
                                   detail: "\(source): tunnel down — no attempt made")
            return .deferredNoTunnel
        }
        let apps = DataManager.shared.model.apps
        let before = RafiSignProfileExpiry.effectiveExpiry(apps: apps)
        // 2.5.7 (audit-257): plant the pending-verification marker
        // BEFORE the refresh runs. The host's own embedded profile
        // can never move inside this process (a host renewal is a
        // reinstall, which replaces the process), so the verdict
        // was never honestly available here — the marker carries
        // the pre-attempt expiries to the next launch, where
        // consumePendingVerification delivers it. Nothing stamps
        // on the refresh's word alone (fail-closed preserved).
        // 2.6.2: the marker also carries the per-app ledger
        // baseline (read from the guest's own store, while the
        // guest is not running), so the launch verdict records
        // every app's movement individually.
        let ledgerBefore = RafiSignLedgerExpiry.snapshot()
        if let ledgerBefore {
            let fmt = ISO8601DateFormatter()
            RafiSignLog.line("renewal attempt (\(source)): ledger before = " + ledgerBefore.sorted { $0.key < $1.key }
                .map { "\($0.key) expires \(fmt.string(from: $0.value))" }.joined(separator: "; "))
        } else {
            RafiSignLog.line("renewal attempt (\(source)): ledger before = nil (reason logged above); per-app verdict will be unverifiable")
        }
        plantPendingVerification(hostBefore: RafiSignProfileExpiry.hostExpiry(),
                                 guestBefore: RafiSignProfileExpiry.guestExpiry(apps: apps),
                                 effectiveBefore: before,
                                 source: source, budgeted: budgeted,
                                 appsBefore: ledgerBefore ?? [:])
        // 2.6.2 execution: hand the renewal to the SideStore
        // guest. The one-shot request is what the guest's My
        // Apps hook consumes to run SideStore's own manual
        // full-refresh operation (RafiSignGuestRefresh.swift);
        // opening the guest is the handover itself. There is no
        // throwing call left in this funnel — a handover that
        // cannot be judged in-process is pending by definition,
        // and the failure classes the old intent path produced
        // (its errors were the intent machinery's, not the
        // refresh's) are gone with it.
        RafiSignGuestRefresh.plantOneShotRequest(source: source)
        await MainActor.run { LCUtils.openSideStore() }
        RafiSignHistory.record(kind: "refresh-request", outcome: "guest-launched",
                               detail: "\(source): renewal handed to the SideStore guest (full-refresh operation)")
        scheduleEscalationAlerts(expiry: before)
        // Wave E (B3-8): screens holding a health snapshot
        // re-evaluate now (sweep S3/S4).
        NotificationCenter.default.post(name: .rafiSignHealthDidChange, object: nil)
        return .pendingVerification
    }

    // MARK: §2.8.7 — repair-screen multitask checks (report-only)

    struct MultitaskChecks {
        var liveProcessPresent: Bool
        var hostMemoryLimit: Bool
        var liveProcessMemoryLimit: Bool
    }

    static func multitaskChecks() -> MultitaskChecks {
        let plugIns = Bundle.main.builtInPlugInsURL
        let liveProcess = plugIns?.appendingPathComponent("LiveProcess.appex")
        let present = liveProcess.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let hostProvision = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        let lpProvision = liveProcess?.appendingPathComponent("embedded.mobileprovision")
        return MultitaskChecks(
            liveProcessPresent: present,
            hostMemoryLimit: hostProvision.map { RafiSignProfileExpiry.hasIncreasedMemoryLimit(at: $0) } ?? false,
            liveProcessMemoryLimit: lpProvision.map { RafiSignProfileExpiry.hasIncreasedMemoryLimit(at: $0) } ?? false
        )
    }

    // MARK: V2-4 — readiness proof

    struct ReadinessResult {
        var passed: Bool
        var lines: [String]
        var stamp: [String: Any]
    }

    /// The onboarding exit proof: guard green, expiry readable, line
    /// recorded, and one real refresh through the intent path. The
    /// result is stamped (RafiSignReadinessStamp) and rides the
    /// diagnostic export. On a 27.x line a green proof is stamped
    /// `ios27-unproven` — "worked today", never "proven unattended".
    static func runReadinessProof(apps: [LCAppModel]) async -> ReadinessResult {
        // V2-4's limiter: one proof per 6 hours. A fresher stamp is
        // returned as-is instead of spending another refresh.
        if let stamp = UserDefaults.standard.dictionary(forKey: readinessStampKey),
           let at = stamp["at"] as? Double,
           Date().timeIntervalSince1970 - at < 6 * 3600 {
            return ReadinessResult(passed: stamp["passed"] as? Bool ?? false,
                                   lines: ["انفحصت قبل أقل من ٦ ساعات — النتيجة محفوظة ومؤرخة"],
                                   stamp: stamp)
        }
        var lines: [String] = []
        var passed = true

        let findings = RafiSignSettingsGuard.verifyAndRepair()
        let drifted = findings.filter { $0.state == .drifted }
        if drifted.isEmpty {
            lines.append("الإعدادات المحروسة: سليمة")
        } else {
            passed = false
            lines.append("الإعدادات المحروسة: بيها انحراف (\(drifted.map(\.key).joined(separator: ", ")))")
        }

        let expiry = RafiSignProfileExpiry.effectiveExpiry(apps: apps)
        if let expiry {
            lines.append("الشهادة: تنتهي \(expiry.formatted(date: .abbreviated, time: .shortened))")
        } else {
            passed = false
            lines.append("الشهادة: ما انقرأت من الملف الشخصي")
        }

        let handover = handoverState()
        lines.append("تسليم الدخول: \(handover)")

        let attemptOutcome = await attemptRefresh(source: "readiness", budgeted: false)
        let last = RafiSignHistory.lastVerifiedRefresh
        if let last, Date().timeIntervalSince(last) < 600 {
            lines.append("التجديد: انجح بمحاولة حقيقية")
        } else {
            passed = false
            // 2.5.8 (audit-258 F4): say WHY, never the bare line.
            switch attemptOutcome {
            case .deferredNoTunnel:
                lines.append("التجديد: انأجّل — الـ VPN مطفي، شغّل LocalDevVPN وجرّب مرة ثانية")
            case .failed(let cls):
                lines.append("التجديد: ما انجح — \(cls.userReason)")
            case .pendingVerification:
                lines.append("التجديد: انطلب — يتأكد عند إعادة فتح التطبيق")
            case .verified:
                lines.append("التجديد: المحاولة ما انجحت — شوف شاشة الإصلاح")
            }
        }

        let line = RafiSignIOSLine.current
        let stamp: [String: Any] = [
            "at": Date().timeIntervalSince1970,
            "ios": RafiSignIOSLine.versionString,
            "line": line.stampToken,
            "passed": passed,
            "handover": handover,
        ]
        UserDefaults.standard.set(stamp, forKey: readinessStampKey)
        RafiSignHistory.record(kind: "readiness", outcome: passed ? "ok" : "failed",
                               detail: "line=\(line.stampToken) ios=\(RafiSignIOSLine.versionString)")
        return ReadinessResult(passed: passed, lines: lines, stamp: stamp)
    }
}

// MARK: - B2-1: the JIT-less guest-signing certificate record

/// Guests are signed JIT-less with the certificate RECORD in the
/// app-group defaults (LCCertificateData) — a copy of the embedded
/// SideStore's keychain certificate. The record goes stale silently:
/// it survives reinstalls (it can predate the current install
/// entirely), and neither sign-in nor Refresh All rewrites it — in
/// batch 1 the only cure was a settings button nobody could find.
///
/// Batch 2 makes the record SELF-HEALING (the user's order: "update
/// it from your side — not teach them every time"). On every launch
/// the record is compared against the host's current provisioning;
/// when it is missing, stale, revoked, or team-mismatched, the app
/// re-imports it from the keychain itself, verifies by re-reading,
/// and records the outcome in history. The repair screen keeps the
/// same action as a manual override with before/after status. Only
/// when the keychain holds no certificate at all is guidance
/// surfaced — once, never as repeated nagging.
enum RafiSignGuestCert {
    struct Status {
        var present: Bool
        var updatedAt: Date?
        var teamID: String?
        var validation: Int? // last stored verdict: 0 valid, 1 revoked, 2 error
        var stale: Bool
        var teamMismatch: Bool
        var issue: String? // plain Arabic, nil when healthy
        var diagnosticToken: String // missing / revoked / team / unreadable / stale / none
    }

    struct ReimportOutcome {
        var succeeded: Bool
        var message: String
        var before: Status
        var after: Status
        var keychainMissing: Bool
    }

    private static let validationKey = "RafiSignGuestCertValidation"
    private static let guidanceNeededKey = "RafiSignGuestCertGuidanceNeeded"

    static var hostTeamID: String? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let plist = RafiSignProfileExpiry.provisionPlist(at: url) else { return nil }
        return (plist["TeamIdentifier"] as? [String])?.first
    }

    private static var hostCreationDate: Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let plist = RafiSignProfileExpiry.provisionPlist(at: url) else { return nil }
        return plist["CreationDate"] as? Date
    }

    static func status() -> Status {
        let data = LCUtils.certificateData()
        let updatedAt = LCUtils.appGroupUserDefault.object(forKey: "LCCertificateUpdateDate") as? Date
        let teamID = data.flatMap { LCUtils.getCertTeamId(withKeyData: $0, password: LCSharedUtils.certificatePassword() ?? "") }
        let validation = (UserDefaults.standard.dictionary(forKey: validationKey)?["status"] as? NSNumber)?.intValue
        let hostTeam = hostTeamID
        let mismatch = data != nil && hostTeam != nil && teamID != nil && teamID != hostTeam
        let stale = data != nil && hostCreationDate != nil && (updatedAt == nil || updatedAt! < hostCreationDate!)
        let issue: String
        let token: String
        if data == nil {
            issue = "سجل شهادة توقيع الضيوف فارغ — الضيوف ما تنوقّع أبداً"
            token = "missing"
        } else if validation == 1 {
            issue = "الشهادة اللي بسجل توقيع الضيوف ملغاة"
            token = "revoked"
        } else if mismatch {
            issue = "شهادة توقيع الضيوف لفريق ثاني — مو فريق حسابك الحالي"
            token = "team"
        } else if teamID == nil {
            issue = "سجل شهادة توقيع الضيوف ما ينقرأ"
            token = "unreadable"
        } else if stale {
            issue = "سجل شهادة توقيع الضيوف قديم — أقدم من توقيع التطبيق الحالي"
            token = "stale"
        } else {
            issue = ""
            token = "none"
        }
        return Status(present: data != nil, updatedAt: updatedAt, teamID: teamID,
                      validation: validation, stale: stale, teamMismatch: mismatch,
                      issue: token == "none" ? nil : issue, diagnosticToken: token)
    }

    /// Validates the record as it stands (upstream's own checker, the
    /// one the JIT-less diagnose view uses) and stores the verdict
    /// for status(). The completion runs on the main queue.
    static func refreshValidation(completion: (() -> Void)? = nil) {
        guard LCUtils.certificateData() != nil else {
            DispatchQueue.main.async { completion?() }
            return
        }
        LCUtils.validateCertificate { status, _, _, error in
            let verdict = error != nil ? 2 : Int(status)
            UserDefaults.standard.set(["status": verdict, "at": Date().timeIntervalSince1970],
                                      forKey: validationKey)
            // Wave E (B3-8): a validation write is a health-state
            // write — screens snapshotting the guest-cert status
            // re-read it (sweep S4).
            NotificationCenter.default.post(name: .rafiSignHealthDidChange, object: nil)
            DispatchQueue.main.async { completion?() }
        }
    }

    /// 2.6.6: the certificate pair has lived under TWO keychain
    /// services — the handover import writes
    /// com.SideStore.SideStore (the guest's own service), while
    /// this reader historically asked only com.kdt.livecontainer
    /// (LCSettingsView's query) and reported "no certificate"
    /// while the import had planted one. Every read/write now
    /// tries both services plus the host bundle id, and logs
    /// which service answered.
    static var keychainServices: [String] {
        var services = ["com.SideStore.SideStore", "com.kdt.livecontainer"]
        if let own = Bundle.main.bundleIdentifier, !services.contains(own) { services.append(own) }
        return services
    }

    private static func keychainItem(account: String, service: String) -> (OSStatus, Data?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item as? Data)
    }

    /// First service that holds the item wins; the log names it.
    /// Returns the last status seen when no service holds it
    /// (errSecItemNotFound only when every service said so).
    private static func keychainItem(account: String) -> (status: OSStatus, data: Data?, service: String?) {
        var lastStatus: OSStatus = errSecItemNotFound
        for service in keychainServices {
            let (status, data) = keychainItem(account: account, service: service)
            if status == errSecSuccess, let data, !data.isEmpty {
                RafiSignLog.line("cert keychain read \(account): found via service \(service) (\(data.count) bytes)")
                return (status, data, service)
            }
            if status != errSecItemNotFound { lastStatus = status }
            RafiSignLog.line("cert keychain read \(account): service \(service) -> status \(status)")
        }
        return (lastStatus, nil, nil)
    }

    /// Keychain-certificate presence for the live-session
    /// definition (any service).
    static func keychainCertificatePresent() -> Bool {
        keychainItem(account: "signingCertificate").data != nil
    }

    /// The re-import itself: keychain certificate -> app-group record
    /// (data + password + update date = now), then verification by
    /// re-reading — record present, team matches the host's, update
    /// date fresh, fresh validation verdict not "revoked". Used by
    /// the automatic pass and by the repair screen's manual action.
    static func reimportFromSideStore(completion: @escaping (ReimportOutcome) -> Void) {
        let before = status()
        let (certStatus, certData, certService) = keychainItem(account: "signingCertificate")
        guard certStatus == errSecSuccess, let data = certData else {
            let message = certStatus == errSecItemNotFound
                ? "SideStore المدمج ما عنده شهادة محفوظة بعد — افتحه وسجّل دخولك مرة وحدة، وبعدها ارجع اضغط الزر"
                : "تعذّرت قراءة الشهادة من مخزن المفاتيح (خطأ \(certStatus))"
            completion(ReimportOutcome(succeeded: false, message: message, before: before, after: before,
                                       keychainMissing: certStatus == errSecItemNotFound))
            return
        }
        let (_, passwordData, _) = keychainItem(account: "signingCertificatePassword")
        RafiSignLog.line("guest-cert reimport: certificate from service \(certService ?? "?"), record before issue=\(before.diagnosticToken)")
        let password = passwordData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let defaults = LCUtils.appGroupUserDefault
        defaults.set(data, forKey: "LCCertificateData")
        defaults.set(password, forKey: "LCCertificatePassword")
        defaults.set(Date(), forKey: "LCCertificateUpdateDate")
        // The stored verdict described the OLD record; drop it, then
        // validate the new record before judging the outcome.
        UserDefaults.standard.removeObject(forKey: validationKey)
        refreshValidation {
            let after = status()
            let verified = after.present && after.validation != 1
                && (hostTeamID == nil || after.teamID == hostTeamID)
                && after.updatedAt != nil && Date().timeIntervalSince(after.updatedAt!) < 300
            if verified {
                clearGuidance()
                RafiSignHistory.record(kind: "guest-cert", outcome: "ok",
                                       detail: "reimport via service \(certService ?? "?"): updated \(before.updatedAt.map { "\($0)" } ?? "none") -> \(after.updatedAt!), team \(after.teamID ?? "?")")
                completion(ReimportOutcome(succeeded: true,
                                           message: "انحدّث سجل الشهادة — الضيوف تنوقّع بشهادة التطبيق الحالية هسه",
                                           before: before, after: after, keychainMissing: false))
            } else {
                RafiSignHistory.record(kind: "guest-cert", outcome: "failed",
                                       detail: "reimport written but verification failed (issue: \(after.diagnosticToken))")
                completion(ReimportOutcome(succeeded: false,
                                           message: "انكتب السجل بس التحقق منه ما نجح — جرّب مرة ثانية من شاشة الإصلاح",
                                           before: before, after: after, keychainMissing: false))
            }
        }
    }

    // MARK: 2.6.0 (Zeus take ⑧) — certificate portability

    /// The certificate blob exactly as the proven reimport path
    /// reads it — this IS the .p12 the embedded store keeps. The
    /// export writes it to a file the user hands over themselves;
    /// nothing here logs it, exports it in diagnostics, or keeps a
    /// second copy.
    static func exportCertificateData() -> Data? {
        let (status, data, _) = keychainItem(account: "signingCertificate")
        guard status == errSecSuccess else { return nil }
        return data
    }

    /// The stored certificate password, for the export UI: the
    /// user needs it to use the exported file anywhere, and it is
    /// theirs, on their device. Nil when no password item exists
    /// (an empty-password certificate is a real shape).
    static var storedCertificatePassword: String? {
        let (status, data, _) = keychainItem(account: "signingCertificatePassword")
        guard status == errSecSuccess, let data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Writes one keychain item under one service (update first,
    /// add when absent).
    private static func writeKeychainItem(account: String, data: Data, service: String) -> Bool {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        let updateStatus = SecItemUpdate(identity as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }
        var add = identity
        add[kSecValueData as String] = data
        add.removeValue(forKey: kSecAttrSynchronizable as String)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// 2.6.6: writes the cert+password PAIR under one service —
    /// the service already holding a certificate first, then the
    /// import's service, then the rest — so the pair never splits
    /// across services. Logs the service that took it.
    private static func writeKeychainPair(cert: Data, password: Data) -> String? {
        var order = keychainServices
        if let existing = keychainItem(account: "signingCertificate").service {
            order.removeAll { $0 == existing }
            order.insert(existing, at: 0)
        }
        for service in order {
            if writeKeychainItem(account: "signingCertificate", data: cert, service: service),
               writeKeychainItem(account: "signingCertificatePassword", data: password, service: service) {
                RafiSignLog.line("cert keychain write: pair written via service \(service)")
                return service
            }
            RafiSignLog.line("cert keychain write: service \(service) refused")
        }
        return nil
    }

    private static func deleteKeychainItem(account: String) {
        for service in keychainServices {
            let identity: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ]
            SecItemDelete(identity as CFDictionary)
        }
    }

    /// Imports a user-supplied .p12: writes the pair at the proven
    /// identity, then lets the EXISTING reimport judge it — team
    /// match against the host, freshness, revocation — before
    /// anything trusts it. The pair is written cert-first; if the
    /// password write then refuses, the cert write is rolled back
    /// (restored, or deleted when there was none), so a failed
    /// import genuinely changes nothing and can say so. A
    /// validation failure surfaces through the same
    /// outcome/message the manual reimport button renders.
    static func importCertificate(p12: Data, password: String, completion: @escaping (ReimportOutcome) -> Void) {
        let before = status()
        let (_, oldCert, _) = keychainItem(account: "signingCertificate")
        let oldPassword = storedCertificatePassword ?? ""
        let writtenService = writeKeychainPair(cert: p12, password: Data(password.utf8))
        guard writtenService != nil else {
            if let oldCert {
                _ = writeKeychainPair(cert: oldCert, password: Data(oldPassword.utf8))
            } else {
                deleteKeychainItem(account: "signingCertificate")
                deleteKeychainItem(account: "signingCertificatePassword")
            }
            RafiSignHistory.record(kind: "guest-cert", outcome: "failed",
                                   detail: "p12 import: keychain write refused on every service; rolled back, nothing changed (2.6.6)")
            completion(ReimportOutcome(succeeded: false,
                                       message: "تعذّرت كتابة الشهادة بمخزن المفاتيح — ما تبدّل شي",
                                       before: before, after: before, keychainMissing: false))
            return
        }
        RafiSignHistory.record(kind: "guest-cert", outcome: "info",
                               detail: "p12 import: pair written via service \(writtenService!); reimport validation follows (2.6.6)")
        reimportFromSideStore(completion: completion)
    }

    /// The launch pass (called from launchRefreshPass): validate the
    /// record as it stands, and if it then shows any issue, repair it
    /// in-process — silently, no user action. Guidance is raised only
    /// when the keychain holds no certificate to import.
    static func autoRepairPass() {
        refreshValidation {
            let current = status()
            guard current.issue != nil else { return }
            reimportFromSideStore { outcome in
                if !outcome.succeeded && outcome.keychainMissing {
                    raiseGuidance()
                }
            }
        }
    }

    // MARK: One-time guidance (no repeated nagging)

    static var guidanceNeeded: Bool {
        UserDefaults.standard.bool(forKey: guidanceNeededKey)
    }

    static func clearGuidance() {
        UserDefaults.standard.set(false, forKey: guidanceNeededKey)
    }

    private static func raiseGuidance() {
        if !guidanceNeeded {
            RafiSignHistory.record(kind: "guest-cert", outcome: "guidance",
                                   detail: "no certificate in the embedded store keychain; repair-screen guidance raised once")
        }
        UserDefaults.standard.set(true, forKey: guidanceNeededKey)
    }
}
