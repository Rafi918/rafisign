//
//  RafiSignInstall.swift
//  RafiSign batch 1 — features-v1 F3 (deep links + install confirm
//  card) extended by features-v2 V2-9 (pre-install report), and the
//  §1.4 fresh-install guest template application point.
//
//  The seam lives in LCAppListView.installIpaFile: every install route
//  (file picker, URL, share extension, catalog, update) funnels through
//  it, and the card is presented after the bundle is staged and read
//  but BEFORE patchExecAndSignIfNeed — nothing is signed until the
//  user taps «تثبيت». Cancelling removes the staged bundle.
//
//  The report is facts only (V2-9 wording discipline): «هذا التقرير
//  يقرأ اللي مكتوب بالملف بس — مو حكم على التطبيق». No verdicts.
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

        let sourceLabel: String
        switch context?.kind {
        case .catalog: sourceLabel = "كتالوج RafiSign"
        case .manualSource: sourceLabel = "مصدر ضفته انت"
        case .manualFile, nil: sourceLabel = "ملف من بره الكتالوج"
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

/// Continuation-backed presenter for the F3 card, mirroring the
/// codebase's AlertHelper pattern: installIpaFile awaits, the sheet
/// resolves.
final class RafiSignInstallConfirmer: ObservableObject {
    @Published var current: RafiSignPreInstallReport?
    private var continuation: CheckedContinuation<Bool, Never>?

    func confirm(_ report: RafiSignPreInstallReport) async -> Bool {
        await withCheckedContinuation { continuation in
            // C2: never overwrite an unresolved continuation — a card
            // dismissed without resolve (or a second confirm route)
            // would leak it and hang that install forever. The stale
            // card's answer is a refusal.
            self.continuation?.resume(returning: false)
            self.continuation = continuation
            DispatchQueue.main.async { self.current = report }
        }
    }

    func resolve(_ install: Bool) {
        current = nil
        continuation?.resume(returning: install)
        continuation = nil
    }
}

struct RafiSignInstallCardView: View {
    let report: RafiSignPreInstallReport
    let confirmer: RafiSignInstallConfirmer

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(report.name).font(.headline)
                    Text(report.bundleID).font(.caption).foregroundStyle(.secondary)
                    Text("الإصدار \(report.version) · الحجم \(report.sizeText)")
                        .font(.subheadline)
                    Text("المصدر: \(report.sourceLabel)").font(.subheadline)
                }
            }
            if let warning = report.impersonationWarning {
                Section {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            if report.accountBan {
                Section {
                    Label("تحذير: هذا التطبيق ممكن يعرّض حسابك للحظر", systemImage: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                }
            }
            Section(header: Text("شنو يطلب التطبيق")) {
                if report.capabilities.isEmpty {
                    Text("ما معلن عن صلاحيات خاصة")
                } else {
                    ForEach(report.capabilities, id: \.self) { capability in
                        Text(capability)
                    }
                }
                if report.hasTweakDylibs {
                    Label("بيه ملفات تعديل (dylib) داخل الحزمة", systemImage: "wrench.and.screwdriver")
                }
            }
            Section {
                Text("هذا التقرير يقرأ اللي مكتوب بالملف بس — مو حكم على التطبيق")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button("تثبيت") { confirmer.resolve(true) }
                    .font(.headline)
                Button("إلغاء", role: .destructive) { confirmer.resolve(false) }
            }
        }
    }
}
