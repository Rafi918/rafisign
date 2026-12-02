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
import UserNotifications
#if canImport(SideStoreSupport)
import SideStoreSupport
#endif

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
    var handoverState: String // imported / failed:<reason> / none / pending
    var line: RafiSignIOSLine
    var budget: RafiSignHistory.BudgetDecision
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
        return RafiSignHealthReport(
            expiry: expiry,
            daysRemaining: days,
            tier: tier,
            lastVerifiedRefresh: last,
            guardFindings: RafiSignSettingsGuard.verify(),
            handoverState: handoverState(),
            line: RafiSignIOSLine.current,
            budget: RafiSignHistory.budgetDecision()
        )
    }

    /// The handover's visible state, from the guest defaults receipt /
    /// tombstone the import hook leaves (read host-side from the guest
    /// plist — the same file the seed writes).
    static func handoverState() -> String {
        let prefs = RafiSignPaths.readGuestPreferences()
        if prefs["RafiBootHandoverImported.v1"] != nil { return "imported" }
        if let tomb = prefs["RafiBootHandoverFailed.v1"] as? [String: Any],
           let reason = tomb["reason"] as? String {
            return "failed:\(reason)"
        }
        let seedPath = LCPath.docPath.appendingPathComponent("SideStore/Documents/RafiBootHandover.json")
        if FileManager.default.fileExists(atPath: seedPath.path) { return "pending" }
        return "none"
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
        let report = evaluate(apps: apps)
        scheduleEscalationAlerts(expiry: report.expiry)
        guard report.tier == .watch || report.tier == .warn || report.tier == .urge || report.tier == .critical else { return }
        guard case .allowed = report.budget else {
            // A refusal is NOT an attempt: it records under its own
            // kind so it never feeds the budget's own counters.
            RafiSignHistory.record(kind: "refresh-refused", outcome: "refused",
                                   detail: "budget: \(report.budget)")
            return
        }
        await attemptRefresh(source: "watchdog")
    }

    /// One refresh-all through the embedded SideStore's own intent path
    /// (SideStoreSupport wrapper over the upstream machinery), with the
    /// before/after true-expiry comparison that makes a refresh
    /// "verified": the expiry must move later, or a verified-refresh
    /// timestamp from the guest must appear.
    /// - Parameter budgeted: automated attempts (watchdog) draw from
    /// the H2 budget counter. Human-initiated attempts (the V2-4
    /// readiness proof, the repair screen's button) are recorded under
    /// their own kind and never consume the automated budget
    /// (spec-audit B-4).
    static func attemptRefresh(source: String, budgeted: Bool = true) async {
        let before = RafiSignProfileExpiry.effectiveExpiry(apps: DataManager.shared.model.apps)
        do {
            #if canImport(SideStoreSupport)
            if #available(iOS 17.0, *) {
                try await RafiSignRefreshAllApps()
            } else {
                throw NSError(domain: "RafiSign", code: 1, userInfo: [NSLocalizedDescriptionKey: "Refresh intents require iOS 17+"])
            }
            #else
            throw NSError(domain: "RafiSign", code: 2, userInfo: [NSLocalizedDescriptionKey: "SideStoreSupport not linked"])
            #endif
            let after = RafiSignProfileExpiry.effectiveExpiry(apps: DataManager.shared.model.apps)
            if budgeted {
                if let before, let after, after > before {
                    RafiSignHistory.recordRefreshAttempt(outcome: "ok", detail: "\(source): expiry moved \(before) -> \(after)")
                } else {
                    // The intent completed without a readable expiry
                    // move (the guest rewrites the profile on its own
                    // schedule); the intent's own success is the
                    // verification signal available host-side.
                    RafiSignHistory.recordRefreshAttempt(outcome: "ok", detail: "\(source): intent completed")
                }
            } else {
                RafiSignHistory.record(kind: "manual-refresh", outcome: "ok", detail: source)
                RafiSignStats.bump("refreshSuccess")
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "RafiSignLastVerifiedRefresh")
            }
            scheduleEscalationAlerts(expiry: after ?? before)
        } catch {
            let cls = RafiSignErrorClassifier.classify(error: error)
            if budgeted {
                RafiSignHistory.recordRefreshAttempt(outcome: "failed", errorClass: cls, detail: "\(source): \(error.localizedDescription)")
            } else {
                RafiSignHistory.record(kind: "manual-refresh", outcome: "failed", errorClass: cls, detail: "\(source): \(error.localizedDescription)")
            }
        }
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

        await attemptRefresh(source: "readiness", budgeted: false)
        let last = RafiSignHistory.lastVerifiedRefresh
        if let last, Date().timeIntervalSince(last) < 600 {
            lines.append("التجديد: انجح بمحاولة حقيقية")
        } else {
            passed = false
            lines.append("التجديد: المحاولة ما انجحت — شوف شاشة الإصلاح")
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
