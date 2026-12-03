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
    /// The extracted bundle's on-disk size (what 2.5.0 showed as
    /// «الحجم» — 69.5 MB for a 22.9 MB file).
    var sizeBytes: Int64
    /// W5: the IPA FILE's size — the number the user knows from
    /// where he got the file. The identity stage's «الحجم» is
    /// THIS; the extracted figure is a separate «بعد الفك» line.
    /// Nil when the file's size could not be read (the stage then
    /// falls back to the extracted figure, labelled as such).
    var fileSizeBytes: Int64?
    var sourceLabel: String
    var capabilities: [String] // Arabic labels of declared usage keys
    var hasTweakDylibs: Bool
    var impersonationWarning: String?
    var accountBan: Bool
    /// W3: the catalog entry this install is bound to carries an
    /// untested ("unknown") guest verdict — the identity stage
    /// repeats the catalog row's «ما جرّبناه عندنا» label.
    var untestedVerdict: Bool
    /// W3: the install arrived as a catalog install (it carries a
    /// catalogEntryID) but that entry id is absent from the catalog
    /// data this device currently holds — the identity stage says so
    /// instead of proceeding anonymously.
    var catalogEntryMissing: Bool

    /// W5: «الحجم» = the IPA file size when known.
    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes ?? sizeBytes, countStyle: .file)
    }

    /// The extracted bundle size, for the separate «بعد الفك» line.
    var extractedSizeText: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    /// The «بعد الفك» line shows only when it adds information:
    /// a file size was read AND the extracted size differs from it.
    var showsExtractedSize: Bool {
        guard let fileSizeBytes else { return false }
        return fileSizeBytes != sizeBytes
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

    static func build(appInfo: LCAppInfo, context: RafiSignPendingInstall.Context?,
                      ipaFileSizeBytes: Int64? = nil) -> RafiSignPreInstallReport {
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
        //
        // W3 keying: when the context carries a catalogEntryID (a
        // catalog tap or a catalog update offer — the only origins
        // that mint one), the entry is bound by that PRECISE id.
        // The old bundle-ID `first(where:)` silently bound whichever
        // of the catalog's duplicate-bundle-ID entries sorted first
        // (sidestore / sidestore-nightly share com.SideStore.SideStore,
        // likewise the livecontainer and delta pairs), so the wrong
        // entry's risk flag or impersonation verdict could attach.
        // File/share origins carry no entry id and keep the bundle-ID
        // fallback, as before.
        var impersonation: String? = nil
        var accountBan = context?.accountBanFlag ?? false
        var untestedVerdict = false
        var catalogEntryMissing = false
        let allEntries = RafiSignCatalog.entries()
        var boundEntry: RafiSignCatalogEntry? = nil
        if let entryID = context?.catalogEntryID {
            boundEntry = allEntries.first(where: { $0.id == entryID })
            if boundEntry == nil { catalogEntryMissing = true }
        } else {
            boundEntry = allEntries.first(where: { $0.bundleID == bundleID })
        }
        if let entry = boundEntry {
            if entry.riskFlag == "account-ban" { accountBan = true }
            if entry.isDirectlyInstallable && context?.catalogEntryID != entry.id {
                impersonation = "هذا مو النسخة الموثقة من \(entry.nameAr) — هويته نفس الاسم بس الملف من مصدر ثاني"
            }
            // The untested label belongs to the catalog copy: it is
            // raised only when the install is bound to the entry by
            // id (i.e. the file IS the catalog's file), never for a
            // same-bundle file that merely arrived from elsewhere.
            if context?.catalogEntryID == entry.id && entry.isUntestedGuest {
                untestedVerdict = true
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
            fileSizeBytes: ipaFileSizeBytes,
            sourceLabel: sourceLabel, capabilities: capabilities,
            hasTweakDylibs: hasDylibs, impersonationWarning: impersonation,
            accountBan: accountBan, untestedVerdict: untestedVerdict,
            catalogEntryMissing: catalogEntryMissing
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
