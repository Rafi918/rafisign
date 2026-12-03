//
//  RafiSignInstall.swift
//  RafiSign batch 1 — features-v1 F3 (deep links + install confirm
//  card) extended by features-v2 V2-9 (pre-install report), and the
//  §1.4 fresh-install guest template application point.
//
//  Wave C (2.5.0): the standalone F3 card and its confirmer are
//  RETIRED — absorbed into the canonical install sheet
//  (RafiSignInstallSheet.swift), whose Stage 1 is this report and
//  whose Stage 2 is the B3-2 scan verdict. What survives here is
//  the report builder itself (the sheet's identity data) and the
//  fresh-install template. The report stays facts only (V2-9
//  wording discipline): «هذا التقرير يقرأ اللي مكتوب بالملف بس —
//  مو حكم على التطبيق». The verdict lives in the scanner, not here.
//

import Foundation
import SwiftUI

struct RafiSignPreInstallReport: Identifiable {
    let id = UUID()
    var name: String
    var bundleID: String
    var version: String
    var sizeBytes: Int64
    var sourceLabel: String
    var capabilities: [String] // Arabic labels of declared usage keys
    var hasTweakDylibs: Bool
    var impersonationWarning: String?
    var accountBan: Bool

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

enum RafiSignInstallReport {
    static let usageLabels: [(key: String, label: String)] = [
        ("NSCameraUsageDescription", "كاميرا"),
        ("NSMicrophoneUsageDescription", "مايك"),
        ("NSPhotoLibraryUsageDescription", "صور"),
        ("NSPhotoLibraryAddUsageDescription", "إضافة صور"),
        ("NSLocationWhenInUseUsageDescription", "موقع"),
        ("NSLocationAlwaysUsageDescription", "موقع دائم"),
        ("NSLocationAlwaysAndWhenInUseUsageDescription", "موقع دائم"),
        ("NSContactsUsageDescription", "جهات اتصال"),
        ("NSMotionUsageDescription", "حركة"),
        ("NSFaceIDUsageDescription", "بصمة وجه"),
        ("NSBluetoothAlwaysUsageDescription", "بلوتوث"),
        ("NSLocalNetworkUsageDescription", "شبكة محلية"),
        ("NSSpeechRecognitionUsageDescription", "تعرف على الكلام"),
        ("NSHealthShareUsageDescription", "بيانات صحية"),
        ("NSCalendarsUsageDescription", "تقويم"),
        ("NSRemindersUsageDescription", "تذكيرات"),
    ]

    static func build(appInfo: LCAppInfo, context: RafiSignPendingInstall.Context?) -> RafiSignPreInstallReport {
        let bundleID = appInfo.bundleIdentifier() ?? ""
        let name = appInfo.displayName() ?? bundleID
        let version = appInfo.version() ?? ""
        var size: Int64 = 0
        var capabilities: [String] = []
        var hasDylibs = false
        if let bundlePath = appInfo.bundlePath() {
            let bundleURL = URL(fileURLWithPath: bundlePath)
            size = RafiSignSnapshots.directorySize(bundleURL)
            let infoURL = bundleURL.appendingPathComponent("Info.plist")
            if let data = try? Data(contentsOf: infoURL),
               let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                for (key, label) in usageLabels where info[key] != nil {
                    if !capabilities.contains(label) { capabilities.append(label) }
                }
            }
            if let enumerator = FileManager.default.enumerator(at: bundleURL, includingPropertiesForKeys: nil) {
                for case let file as URL in enumerator {
                    if file.pathExtension == "dylib" { hasDylibs = true; break }
                }
            }
        }

        // The impersonation check (V2-9's hard check): the bundle ID
        // claims a catalog app, but the file did not come from the
        // catalog entry it claims.
        var impersonation: String? = nil
        var accountBan = context?.accountBanFlag ?? false
        if let entry = RafiSignCatalog.entries().first(where: { $0.bundleID == bundleID }) {
            if entry.riskFlag == "account-ban" { accountBan = true }
            if entry.isDirectlyInstallable && context?.catalogEntryID != entry.id {
                impersonation = "هذا مو النسخة الموثقة من \(entry.nameAr) — هويته نفس الاسم بس الملف من مصدر ثاني"
            }
        }

        // Wave C: the source line reports how the file ARRIVED
        // (the context's origin) when a Wave-C entry set it; legacy
        // contexts keep the shipped kind-based labels byte-identical.
        let sourceLabel: String
        switch context?.origin ?? .legacy {
        case .sharedFile: sourceLabel = "ملف شاركته انت"
        case .sharedLink: sourceLabel = "رابط نزلته انت"
        case .catalog: sourceLabel = "كتالوج RafiSign"
        case .manualSource: sourceLabel = "مصدر ضفته انت"
        case .manualFile: sourceLabel = "ملف من بره الكتالوج"
        case .update, .legacy:
            switch context?.kind {
            case .catalog: sourceLabel = "كتالوج RafiSign"
            case .manualSource: sourceLabel = "مصدر ضفته انت"
            case .manualFile, nil: sourceLabel = "ملف من بره الكتالوج"
            }
        }

        return RafiSignPreInstallReport(
            name: name, bundleID: bundleID, version: version, sizeBytes: size,
            sourceLabel: sourceLabel, capabilities: capabilities,
            hasTweakDylibs: hasDylibs, impersonationWarning: impersonation,
            accountBan: accountBan
        )
    }

    /// §1.4 guest template, applied at the install seam for FRESH
    /// installs only (never on replace — LCAppModel.copy owns that
    /// path). Everything not listed here stays at upstream defaults by
    /// absence; the two explicit writes exist because both keys have
    /// non-obvious failure modes when inherited.
    static func applyFreshInstallTemplate(to appInfo: LCAppInfo) {
        appInfo.fixFilePickerNew = true
        appInfo.dontSign = false
    }
}
