//
//  RafiSignSelfCheck.swift
//  RafiSign 2.5.0 (Wave E) — Muse's addition (b): a first-launch
//  self-check of the whole chain, in Arabic.
//
//  Once per app version (the key carries the version, so 2.5.0's
//  first launch runs it and later launches of the same version do
//  not), the launch pass walks the chain a student's support call
//  would walk — certificate readable with days left, pairing
//  record present and of the right flavour, the guarded anisette
//  configuration intact, the local tunnel's state — and stores
//  the outcome as plain-Arabic lines. The apps-list header shows
//  the result ONCE, quietly: a calm card when everything passes,
//  a card naming the failing link with the road to the repair
//  screen when something does not. Dismissing it («زين») is the
//  acknowledgement; it never reappears for that version.
//
//  Failure is judged honestly per link: an unreadable certificate
//  and a missing/wrong-flavour pairing record are failures (the
//  chain cannot work without them); a tunnel that is simply off
//  is a NOTE, not a failure — the student may not have opened
//  LocalDevVPN yet on a first launch, and the chain is not broken,
//  just not connected. Guard drift is judged AFTER the launch
//  pass's own verifyAndRepair, so drift that survives it is real.
//

import Foundation

enum RafiSignSelfCheck {
    private static let key = "RafiSignSelfCheck.v1"

    struct Stored {
        var passed: Bool
        var lines: [String]
        var acknowledged: Bool
    }

    static func stored() -> Stored? {
        guard let d = UserDefaults.standard.dictionary(forKey: key),
              let version = d["version"] as? String, version == currentVersion,
              let passed = d["passed"] as? Bool, let lines = d["lines"] as? [String] else { return nil }
        return Stored(passed: passed, lines: lines, acknowledged: d["acknowledged"] as? Bool ?? false)
    }

    private static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static func acknowledge() {
        guard var d = UserDefaults.standard.dictionary(forKey: key) else { return }
        d["acknowledged"] = true
        UserDefaults.standard.set(d, forKey: key)
    }

    /// Runs at most once per app version, from the launch pass
    /// (after the guard + guest-cert repair, so every self-healing
    /// layer has already had its chance and what remains is real).
    static func runIfNeeded(apps: [LCAppModel]) {
        if stored() != nil { return }
        var lines: [String] = []
        var passed = true

        // Certificate: readable, with a true day count.
        if let expiry = RafiSignProfileExpiry.effectiveExpiry(apps: apps) {
            let days = expiry.timeIntervalSinceNow / 86400
            lines.append("الشهادة: باقي \(String(format: "%.1f", days)) يوم")
        } else {
            passed = false
            lines.append("الشهادة: ما انقرأت من الملف الشخصي — افتح شاشة الإصلاح")
        }

        // Pairing: present + right flavour for the tier.
        RafiSignPairing.noteTierIfChanged()
        switch RafiSignPairing.recordState() {
        case .remoteRP:
            lines.append("الاقتران: ملف الاقتران موجود")
        case .lockdownOnly:
            if RafiSignPairing.detectWrongFlavour() {
                passed = false
                lines.append("الاقتران: الملف من النوع القديم — نظامك يحتاج النوع الجديد، شوف بطاقة الاقتران بشاشة الإصلاح")
            } else {
                lines.append("الاقتران: ملف الاقتران موجود")
            }
        case .unreadable:
            passed = false
            lines.append("الاقتران: ملف الاقتران ما ينقرأ — شوف بطاقة الاقتران بشاشة الإصلاح")
        case .missing:
            passed = false
            lines.append("الاقتران: ما كو ملف اقتران — شوف بطاقة الاقتران بشاشة الإصلاح")
        }

        // Guarded configuration (post-repair by construction of the
        // launch order): any drift still standing is a real failure.
        let drifted = RafiSignSettingsGuard.verify().filter { $0.state == .drifted }
        if drifted.isEmpty {
            lines.append("الإعدادات المحروسة: سليمة")
        } else {
            passed = false
            lines.append("الإعدادات المحروسة: بيها انحراف — افتح شاشة الإصلاح واضغط إعادة الضبط")
        }

        // Tunnel: a note either way, never a failure (see header).
        lines.append(RafiSignTunnelCheck.isTunnelUp()
                     ? "الاتصال المحلي: شغال"
                     : "الاتصال المحلي: مطفي — شغّله من LocalDevVPN من تحتاج تجديد أو تثبيت حقيقي")

        UserDefaults.standard.set(["version": currentVersion, "passed": passed,
                                   "lines": lines, "acknowledged": false,
                                   "at": Date().timeIntervalSince1970],
                                  forKey: key)
        RafiSignHistory.record(kind: "self-check", outcome: passed ? "ok" : "failed",
                               detail: "first-launch chain check (\(currentVersion)): \(lines.count) lines")
    }
}
