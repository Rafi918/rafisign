//
//  RafiSignCatalogView.swift
//  RafiSign batch 1 — features-v1 F9 catalog tab + V2-5 hub
//  announcements + the F1 self-update card.
//
//  The catalog is curated (23 entries, project data file). An entry
//  installs directly only when S-3 says it can (ipa + direct URL +
//  guest-verdict ok); source-json entries offer to add their source;
//  build-required entries say what they are instead of pretending.
//

import SwiftUI

struct RafiSignCatalogView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @State private var entries: [RafiSignCatalogEntry] = []
    @State private var announcements: [RafiSignAnnouncement] = []
    @State private var selfUpdate: RafiSignSelfUpdate.Offer?

    var body: some View {
        NavigationView {
            List {
                if !announcements.isEmpty {
                    Section(header: Text("من رافي")) {
                        ForEach(announcements) { announcement in
                            VStack(alignment: .leading) {
                                Text(announcement.titleAr).font(.headline)
                                if !announcement.bodyAr.isEmpty {
                                    Text(announcement.bodyAr).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .foregroundStyle(announcement.level == "warn" ? .orange : .primary)
                        }
                    }
                }

                if let offer = selfUpdate {
                    Section(header: Text("تحديث RafiSign")) {
                        Text("أكو نسخة أحدث: \(offer.version) (انت على \(RafiSignSelfUpdate.currentVersion))")
                        Text("افتح a-Shell واكتب:")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text("rafiboot update")
                            .font(.system(.body, design: .monospaced))
                        Button("أجّل") { RafiSignSelfUpdate.snoozeCurrentOffer(); selfUpdate = nil }
                    }
                }

                Section(header: Text("الكتالوج")) {
                    ForEach(entries) { entry in
                        entryRow(entry)
                    }
                }
            }
            .navigationTitle("الكتالوج")
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .task {
            entries = RafiSignCatalog.entries()
            announcements = RafiSignCatalog.announcements()
            selfUpdate = await RafiSignSelfUpdate.check()
            await RafiSignCatalog.refreshFromRemote()
            entries = RafiSignCatalog.entries()
            announcements = RafiSignCatalog.announcements()
        }
    }

    private func entryRow(_ entry: RafiSignCatalogEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(entry.nameAr).font(.headline)
                Spacer()
                Text(entry.version).font(.subheadline).foregroundStyle(.secondary)
            }
            if !entry.descAr.isEmpty {
                Text(entry.descAr).font(.subheadline).foregroundStyle(.secondary)
            }
            if entry.riskFlag == "account-ban" {
                Label("تحذير: هذا التطبيق ممكن يعرّض حسابك للحظر", systemImage: "exclamationmark.octagon")
                    .font(.caption).foregroundStyle(.red)
            }
            if entry.riskFlag == "ios-version-lock" {
                Label("يشتغل على إصدارات نظام محددة بس", systemImage: "lock")
                    .font(.caption).foregroundStyle(.orange)
            }
            // Wave E (B3-3): an installed catalog guest whose
            // catalog version has moved says so on its own row.
            if updateOffer(for: entry) != nil {
                Label("يوجد إصدار أحدث", systemImage: "arrow.up.circle")
                    .font(.caption).foregroundStyle(.orange)
            }
            actionRow(entry)
        }
    }

    /// Wave E (B3-3): the update offer for an installed catalog
    /// guest, built exactly as RafiSignUpdates.checkForOffers
    /// builds it (same record, same version comparison) so the
    /// catalog row and the offers engine can never disagree.
    private func updateOffer(for entry: RafiSignCatalogEntry) -> RafiSignUpdateOffer? {
        guard let bundleID = entry.bundleID, entry.isDirectlyInstallable,
              let record = RafiSignGuestSources.record(for: bundleID), record.kind == .catalog,
              RafiSignUpdates.version(entry.version, isNewerThan: record.installedVersion),
              let urlString = entry.ipaURL, let url = URL(string: urlString) else { return nil }
        return RafiSignUpdateOffer(bundleID: bundleID, name: entry.nameAr,
                                   fromVersion: record.installedVersion, toVersion: entry.version,
                                   downloadURL: url, kind: .catalog, catalogEntryID: entry.id)
    }

    @ViewBuilder
    private func actionRow(_ entry: RafiSignCatalogEntry) -> some View {
        // Wave E (B3-3): one tap updates in place — the same
        // installOffer the repair screen's offers use (snapshot +
        // rollback tracking + the Wave C sheet seam), never a
        // second flow.
        if let offer = updateOffer(for: entry) {
            Button("حدّث") {
                RafiSignUpdates.installOffer(offer, apps: sharedModel.apps + sharedModel.hiddenApps)
            }
            .font(.subheadline)
        } else if entry.isDirectlyInstallable, let urlString = entry.ipaURL, let url = URL(string: urlString) {
            Button("تثبيت") {
                RafiSignPendingInstall.set(.init(kind: .catalog, sourceURL: entry.sourceURL,
                                                 catalogEntryID: entry.id,
                                                 accountBanFlag: entry.riskFlag == "account-ban",
                                                 origin: .catalog))
                var components = URLComponents()
                components.scheme = "livecontainer"
                components.host = "install"
                components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
                if let deepLink = components.url {
                    sharedModel.deepLink = deepLink
                    sharedModel.selectedTab = .apps
                }
            }
            .font(.subheadline)
        } else if entry.distribution == "source-json" {
            Text("ينزل من مصدره — ضيف المصدر من تبويب المصادر")
                .font(.caption).foregroundStyle(.secondary)
        } else if entry.distribution == "build-required" {
            Text("يحتاج بناء خاص — ما ينزل مباشرة")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("مو متاح للتثبيت المباشر هسه")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
