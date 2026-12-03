//
//  RafiSignCatalogView.swift
//  RafiSign batch 1 — features-v1 F9 catalog tab + V2-5 hub
//  announcements + the F1 self-update card.
//
//  The catalog is curated (project data file). An entry installs
//  directly when it carries a direct IPA and no recorded `blocked`
//  verdict (W3 re-keying — an untested "unknown" verdict installs
//  with an honest label; see RafiSignCatalogEntry); source-json
//  entries offer to add their source; build-required entries say
//  what they are instead of pretending.
//

import SwiftUI

struct RafiSignCatalogView: View {
    @EnvironmentObject var sharedModel: SharedModel
    @State private var entries: [RafiSignCatalogEntry] = []
    @State private var announcements: [RafiSignAnnouncement] = []
    @State private var selfUpdate: RafiSignSelfUpdate.Offer?
    @State private var catalogStamp: String = ""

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

                // W3: the loaded catalog's version stamp, on screen —
                // a device stranded on a stale copy is visible at a
                // glance (and this string is the same one the
                // diagnostic export prints as `catalog-stamp:`).
                if !catalogStamp.isEmpty {
                    Section {
                        Text("بيانات الكتالوج: \(catalogStamp)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("الكتالوج")
        }
        .navigationViewStyle(StackNavigationViewStyle())
        // W7: the JIT card host for this tab (J1 is offered from
        // the «تثبيت» action below).
        .overlay {
            RafiSignJITCardOverlay()
        }
        .task {
            entries = RafiSignCatalog.entries()
            catalogStamp = RafiSignCatalog.catalogStamp()
            announcements = RafiSignCatalog.announcements()
            selfUpdate = await RafiSignSelfUpdate.check()
            await RafiSignCatalog.refreshFromRemote()
            entries = RafiSignCatalog.entries()
            catalogStamp = RafiSignCatalog.catalogStamp()
            announcements = RafiSignCatalog.announcements()
        }
    }

    /// The «تثبيت» tap (W7 hook J1): the first time ever, the
    /// first-install card is offered BEFORE the sheet opens; the
    /// install itself proceeds when the card is dismissed (the
    /// user's own tap on «فهمت — كمّل»). If the offer is dropped
    /// (card seen, or another card up), the tap proceeds at once,
    /// untouched — the teaching layer never eats an install tap.
    private func installFromCatalog(_ entry: RafiSignCatalogEntry, url: URL) {
        let proceed = {
            // W3: the pending context carries a per-request
            // token, and the token rides INSIDE the deep link —
            // installFromUrl consumes only the context whose
            // token the link carries, so an intervening install
            // (share handoff, typed URL) can neither consume nor
            // overwrite this entry's identity on its way in.
            let context = RafiSignPendingInstall.Context(
                kind: .catalog, sourceURL: entry.sourceURL,
                catalogEntryID: entry.id,
                accountBanFlag: entry.riskFlag == "account-ban",
                origin: .catalog, deepLinkBound: true)
            RafiSignPendingInstall.set(context)
            var components = URLComponents()
            components.scheme = "livecontainer"
            components.host = "install"
            components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString),
                                     URLQueryItem(name: "ctx", value: context.token)]
            if let deepLink = components.url {
                sharedModel.deepLink = deepLink
                sharedModel.selectedTab = .apps
            }
        }
        if !RafiSignJITPresenter.shared.offer(.j1Catalog, onDismiss: proceed) {
            proceed()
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
            // W3: an untested-verdict entry IS installable now (see
            // RafiSignCatalogEntry.isDirectlyInstallable) — its row
            // says plainly that we never ran it, instead of the old
            // gate's false "doesn't open inside RafiSign".
            if entry.isUntestedGuest {
                Label("ما جرّبناه عندنا — التثبيت على مسؤوليتك", systemImage: "exclamationmark.triangle")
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
                installFromCatalog(entry, url: url)
            }
            .font(.subheadline)
        } else if entry.distribution == "ipa" && entry.isBlockedGuest {
            // W3: the only hard refusal — a verdict the generator
            // recorded deliberately (known-broken / not a guest).
            Text("ما ينفتح داخل رافي ساين")
                .font(.caption).foregroundStyle(.secondary)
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
