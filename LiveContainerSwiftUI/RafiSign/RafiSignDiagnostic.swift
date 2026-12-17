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
        if report.waveWarning {
            lines.append("تنبيه: خوادم أبل ترفض الطلبات على نطاق واسع هسه — لا تعيد المحاولة حتى تهدأ")
        }
        lines.append("")
        lines.append("RafiSign diagnostic")
        lines.append("app: \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))")
        lines.append("ios: \(RafiSignIOSLine.versionString) line=\(report.line.stampToken) model=\(deviceModel)")
        // RafiSign 2.5.1 (W6, tunnel-check diagnosis Appendix A):
        // the readiness line is computed LIVE at export time from
        // the same evaluation the handover: line below prints, so
        // the two can never contradict each other again. The old
        // line dumped the frozen RafiSignReadinessStamp verbatim —
        // a point-in-time record of the last onboarding proof whose
        // "handover" field could stay stale indefinitely (it read
        // failed:store-save-failed while the live state was
        // imported). The stamp itself is untouched — it remains
        // the record of the last onboarding proof — and when it is
        // printed at all it is printed as its own line, labelled
        // with its age. The live line deliberately carries no
        // passed verdict: the proof's verdict rests on a real
        // refresh attempt, and an export must never run one — the
        // line reports the live components the verdict is built
        // from instead.
        let driftedKeys = report.guardFindings.filter { $0.state == .drifted }.map(\.key)
        lines.append("readiness: live"
                     + " handover=\(report.handoverState)"
                     + " guard=\(driftedKeys.isEmpty ? "ok" : "drifted:\(driftedKeys.joined(separator: ","))")"
                     + " expiry=\(report.expiry != nil ? "readable" : "unreadable")"
                     + " verified-refresh=\(report.lastVerifiedRefresh?.ISO8601Format() ?? "none")")
        if let stamp = UserDefaults.standard.dictionary(forKey: RafiSignHealth.readinessStampKey) {
            let stampAt = (stamp["at"] as? NSNumber)?.doubleValue
            let atText = stampAt.map { Date(timeIntervalSince1970: $0).ISO8601Format() } ?? "?"
            let ageText = stampAt.map { String(format: "%.1fd", (Date().timeIntervalSince1970 - $0) / 86400) } ?? "?"
            let passedText = (stamp["passed"] as? NSNumber).map { $0.boolValue ? "1" : "0" } ?? "?"
            lines.append("readiness-proof: at=\(atText) age=\(ageText) passed=\(passedText) handover=\(stamp["handover"] as? String ?? "?") line=\(stamp["line"] as? String ?? "?") (last onboarding proof)")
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
        // 2.5.8 (richer diagnostic export): the SideStore-state
        // snapshot — every value read from the very profile files
        // SideStore itself installs and reads (AppIDName + dates),
        // never from a parallel estimate. The portal-side App ID
        // registry (10/week) has NO on-device source; the header
        // line says so instead of inventing a count. The account
        // type is labelled DERIVED: a free team's profile lives
        // 7 days from creation, a longer lifetime means it is not
        // the free pattern. No Apple ID, no seed contents — the
        // §6.3 allowlist discipline is unchanged.
        lines.append("sidestore-state: source=profile-files (portal App ID registry is not readable on-device)")
        if let hostURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let plist = RafiSignProfileExpiry.provisionPlist(at: hostURL) {
            let appID = plist["AppIDName"] as? String ?? "?"
            let created = plist["CreationDate"] as? Date
            let expires = plist["ExpirationDate"] as? Date
            lines.append("  profile host: appid=\(appID) created=\(created?.ISO8601Format() ?? "?") expires=\(expires?.ISO8601Format() ?? "?")")
            if let created, let expires {
                let lifetimeDays = expires.timeIntervalSince(created) / 86400
                lines.append("  account-type: derived-from-profile-lifetime=\(lifetimeDays <= 8 ? "free-7-day" : "longer-than-free")")
            }
        }
        for app in apps {
            guard let bundlePath = app.appInfo.bundlePath() else { continue }
            let provision = URL(fileURLWithPath: bundlePath).appendingPathComponent("embedded.mobileprovision")
            guard let plist = RafiSignProfileExpiry.provisionPlist(at: provision) else { continue }
            let appID = plist["AppIDName"] as? String ?? "?"
            let expires = plist["ExpirationDate"] as? Date
            lines.append("  profile guest \(app.appInfo.relativeBundlePath ?? "?"): appid=\(appID) expires=\(expires?.ISO8601Format() ?? "?")")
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
        // RafiSign 2.5.4 (audit-254 F4): the standalone ledger,
        // dumped beside the restoration line — bundleID, state
        // and handoff date per entry. The 2.5.3 export printed
        // no standalone state at all, so it could not show
        // whether an entry existed, let alone its verdict.
        lines.append(contentsOf: RafiSignStandaloneLedger.exportLines())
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
        // W3: read the stamp through the catalog's own accessor —
        // the same string the catalog footer shows (the loadJSON
        // winner's stamp), so the export and the screen can never
        // disagree about which catalog this device is running.
        let catalogStamp = RafiSignCatalog.catalogStamp()
        if !catalogStamp.isEmpty {
            lines.append("catalog-stamp: \(catalogStamp)")
        }
        lines.append("guests: \(apps.count)")
        // RafiSign 2.5.1 (W1 ⑦): itemise from the SAME apps list
        // the count above reads. The old itemiser iterated the F2
        // source records instead — a different set: clones (which
        // never get a source record) were counted but could never
        // be itemised, and any guest without a record was silently
        // invisible in the export (launch-crash-nil-diagnosis §4).
        // Each line is keyed by the guest's folder name — the
        // identity the launch chain and the death-cause store both
        // key on — and merges the source record's fields when the
        // record belongs to this guest. A guest that shares its
        // bundle id with another listed guest under a clone folder
        // name (the shape RafiSignClones generates) is reported as
        // kind=clone instead of inheriting the original's record.
        let sourceRecords = RafiSignGuestSources.allRecords()
        let itemisedApps = apps.sorted(by: { ($0.appInfo.relativeBundlePath ?? "") < ($1.appInfo.relativeBundlePath ?? "") })
        for app in itemisedApps {
            let folder = app.appInfo.relativeBundlePath ?? "?"
            let bundleID = app.appInfo.bundleIdentifier()
            let record = bundleID.flatMap { sourceRecords[$0] }
            let folderBase = (folder as NSString).deletingPathExtension
            let hasCloneSuffix = folderBase.hasSuffix("-clone")
                || folderBase.range(of: "-clone[0-9]+$", options: .regularExpression) != nil
            let sharesBundleID = bundleID != nil && apps.contains {
                $0.appInfo.bundleIdentifier() == bundleID && $0.appInfo.relativeBundlePath != folder
            }
            let isClone = hasCloneSuffix && sharesBundleID
            let kind = isClone ? "clone" : (record?.kind.rawValue ?? "-")
            let version = (!isClone ? record?.installedVersion : nil) ?? app.appInfo.version() ?? "-"
            let profile = (!isClone ? record?.signedByProfile : nil) ?? "-"
            let cause = UserDefaults.lcShared().string(forKey: "RafiSignGuestDeathCause.\(folder)") ?? "-"
            lines.append("  guest \(folder): kind=\(kind) version=\(version) profile=\(profile) cause=\(cause) bundle=\(bundleID ?? "-")")
        }
        // 2.6.6: quota as SideStore's active snapshot sees it,
        // beside the ledger dump above — the two numbers that
        // disagreed (app 3/3, engine 2/3) now print together.
        if let snapshot = RafiSignLedgerExpiry.snapshot() {
            let fmt = ISO8601DateFormatter()
            lines.append("sidestore-active: \(snapshot.count) apps")
            for (bundleID, expiry) in snapshot.sorted(by: { $0.key < $1.key }) {
                lines.append("  active \(bundleID): expires \(fmt.string(from: expiry))")
            }
        } else {
            lines.append("sidestore-active: unreadable (reason in log tail below)")
        }
        if let session = RafiSignLedgerExpiry.sessionState() {
            lines.append("guest-session: activeFreeTeam=\(session.activeFreeTeam) activeAccount=\(session.activeAccount) teamRows=\(session.teamRows) accountRows=\(session.accountRows)")
        } else {
            lines.append("guest-session: store unreadable")
        }
        lines.append("history (latest 100):")
        for entry in RafiSignHistory.all().suffix(100) {
            let cls = entry.errorClass.map { " class=\($0)" } ?? ""
            // 2.5.5 (audit-255 C2): a folded entry renders its
            // repeat count, so a run of identical records reads as
            // one line with a (×N) suffix instead of N lines.
            let rep = entry.repeatCount > 1 ? " (×\(entry.repeatCount))" : ""
            lines.append("  \(entry.ts.ISO8601Format()) \(entry.kind) \(entry.outcome)\(cls) \(entry.detail)\(rep)")
        }
        lines.append(RafiSignStats.footer())
        // 2.6.6 strong log tails: the guest import's own file
        // and the host log — every seed/cert/quota/verdict step,
        // timestamped, credential-free.
        lines.append("import-log (latest 80):")
        let importTail = RafiSignLog.tail(of: RafiSignLog.importLogURL, lines: 80)
        lines.append(contentsOf: importTail.isEmpty ? ["  (empty — guest import has not run under 2.6.6 yet)"] : importTail.map { "  " + $0 })
        lines.append("host-log (latest 80):")
        let hostTail = RafiSignLog.tail(of: RafiSignLog.fileURL, lines: 80)
        lines.append(contentsOf: hostTail.isEmpty ? ["  (empty)"] : hostTail.map { "  " + $0 })
        return lines.joined(separator: "\n")
    }
}
