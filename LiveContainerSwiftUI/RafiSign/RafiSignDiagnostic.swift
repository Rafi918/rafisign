//
//  RafiSignDiagnostic.swift
//  RafiSign batch 1 — repair-rope M7: the diagnostic export, with the
//  H7 stats footer (refresh-hardening §5.2).
//
//  The export is an ALLOWLIST, built field by field (§6.3): nothing
//  enters it except the values assembled below. It never contains an
//  Apple ID, a password, a token, pairing-file contents, adi.pb, a
//  certificate or its private key, the handover seed or its contents,
//  or any guest's data. The student sends it to Rafi; Rafi reads state,
//  not secrets.
//

import Foundation

enum RafiSignDiagnostic {
    static var deviceModel: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }

    static func buildText(apps: [LCAppModel]) -> String {
        let report = RafiSignHealth.evaluate(apps: apps)
        var lines: [String] = []
        // Wave E (Muse's addition a): a plain-Arabic summary
        // header at the very top — the state a student (and Rafi,
        // triaging a student's export) reads first, in words, with
        // no raw keys. Everything in it comes from the same
        // evaluated values the machine block below reports; it
        // adds no new data and nothing secret (the §6.3 allowlist
        // discipline is unchanged).
        lines.append("ملخص الحالة:")
        if let days = report.daysRemaining, let expiry = report.expiry {
            lines.append("الشهادة: باقي \(String(format: "%.1f", days)) يوم (تنتهي \(expiry.formatted(date: .abbreviated, time: .shortened)))")
        } else {
            lines.append("الشهادة: ما انقرأت من الملف الشخصي")
        }
        if let last = report.lastVerifiedRefresh {
            lines.append("آخر تجديد مؤكد: \(last.formatted(date: .abbreviated, time: .shortened))")
        } else {
            lines.append("آخر تجديد مؤكد: بعد ما صار")
        }
        switch RafiSignPairing.recordState() {
        case .remoteRP(let ageDays):
            lines.append("الاقتران: ملف الاقتران موجود (عمره \(ageDays) يوم)")
        case .lockdownOnly:
            lines.append("الاقتران: الملف من النوع القديم")
        case .unreadable:
            lines.append("الاقتران: ملف الاقتران ما ينقرأ")
        case .missing:
            lines.append("الاقتران: ما كو ملف اقتران")
        }
        lines.append("التطبيقات الضيوف: \(apps.count)")
        if let lastEntry = RafiSignHistory.all().last {
            lines.append("آخر حدث: \(lastEntry.kind) — \(lastEntry.outcome)")
        }
        lines.append("")
        lines.append("RafiSign diagnostic")
        lines.append("app: \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))")
        lines.append("ios: \(RafiSignIOSLine.versionString) line=\(report.line.stampToken) model=\(deviceModel)")
        if let stamp = UserDefaults.standard.dictionary(forKey: RafiSignHealth.readinessStampKey) {
            lines.append("readiness: \(stamp)")
        }
        lines.append("handover: \(report.handoverState)")
        // B2-1: the guest-signing record's state — date + issue token
        // only, never certificate contents.
        lines.append("guest-cert: updated=\(report.guestCertUpdatedAt?.ISO8601Format() ?? "none") issue=\(RafiSignGuestCert.status().diagnosticToken)")
        // Wave E (pairing design §3.4): the one pairing line —
        // tier, route, record age, last failure code. Outcome
        // codes and timestamps only, never record contents.
        lines.append(RafiSignPairing.exportLine())
        if let expiry = report.expiry {
            lines.append("cert-expiry: \(expiry.ISO8601Format()) days=\(String(format: "%.2f", report.daysRemaining ?? -1)) tier=\(report.tier.rawValue)")
        } else {
            lines.append("cert-expiry: unreadable tier=\(report.tier.rawValue)")
        }
        if let last = report.lastVerifiedRefresh {
            lines.append("last-verified-refresh: \(last.ISO8601Format())")
        } else {
            lines.append("last-verified-refresh: none")
        }
        lines.append("budget: \(report.budget) attempts-today=\(RafiSignHistory.automatedAttemptsToday().count)")
        lines.append("guard:")
        for finding in report.guardFindings {
            lines.append("  \(finding.key) = \(finding.state)")
        }
        let soft = RafiSignSettingsGuard.softWatch()
        lines.append("soft-watch: jitEnablerSideStore=\(soft.jitEnablerIsSideStore) idleTimeoutDisabled=\(String(describing: soft.idleTimeoutDisabled))")
        lines.append("overrides: \(RafiSignOverrides.all().keys.sorted().joined(separator: ","))")
        lines.append("friends-mode: \(RafiSignMode.friendsModeEnabled) developer-marker: \(RafiSignMode.hasDeveloperMarker)")
        lines.append("multitask: \(RafiSignMultitaskCaps.summary())")
        // RafiSign 2.5.0 (Wave B, round-5 P3): the host-restart
        // restoration list — which guests the last generation
        // ended with, unrestored (session shape only).
        lines.append("restoration: \(RafiSignMultitaskCaps.restorationSummary())")
        // Playkill round-3 fix (item 1): the launch-stage beacon —
        // the last stage the most recent launch reached before it
        // either completed or the host died trying (see
        // RafiSignLaunchBeacon in RafiSignCore.swift).
        if let beacon = RafiSignLaunchBeacon.last {
            var beaconLine = "launch-stage: \(beacon.stage) at=\(beacon.at?.ISO8601Format() ?? "-")"
            if let dataUUID = beacon.dataUUID {
                beaconLine += " dataUUID=\(dataUUID)"
            }
            lines.append(beaconLine)
        } else {
            lines.append("launch-stage: none")
        }
        if let stamp = UserDefaults.standard.string(forKey: "RafiSignCatalogStamp") {
            lines.append("catalog-stamp: \(stamp)")
        }
        lines.append("guests: \(apps.count)")
        for record in RafiSignGuestSources.allRecords().sorted(by: { $0.key < $1.key }) {
            lines.append("  guest \(record.key): kind=\(record.value.kind.rawValue) version=\(record.value.installedVersion) profile=\(record.value.signedByProfile ?? "-") cause=\(UserDefaults.lcShared().string(forKey: "RafiSignGuestDeathCause.\(record.key)") ?? "-")")
        }
        lines.append("history (latest 40):")
        for entry in RafiSignHistory.all().suffix(40) {
            let cls = entry.errorClass.map { " class=\($0)" } ?? ""
            lines.append("  \(entry.ts.ISO8601Format()) \(entry.kind) \(entry.outcome)\(cls) \(entry.detail)")
        }
        lines.append(RafiSignStats.footer())
        return lines.joined(separator: "\n")
    }
}
