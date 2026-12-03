//
//  RafiSignUpdates.swift
//  RafiSign batch 1 — features-v1 F2/F2+: guest updates.
//
//  Rules that keep this safe (spec-audit B-1/B-2):
//  - Guests DO consume App IDs at install/sign, so an update is a real
//    install: it runs only inside a healthy refresh window, never when
//    the certificate ladder is urgent (the cert always wins).
//  - Auto-update covers CATALOG guests only in batch 1. Manual-source
//    guests are check-and-offer: the user taps, then it installs.
//    The F2+ opt-in toggle for manual sources is batch 2 (V2-12) and
//    is deliberately NOT built here.
//  - Every update snapshots the guest first (F5); a failed update
//    aborts and leaves the old install untouched.
//

import Foundation

struct RafiSignUpdateOffer: Identifiable {
    var id: String { bundleID }
    var bundleID: String
    var name: String
    var fromVersion: String
    var toVersion: String
    var downloadURL: URL
    var kind: RafiSignGuestSourceKind
    /// The catalog entry's slug id (W5) — distinct from the bundle ID.
    /// Carried through so the pre-install report can tell a genuine
    /// catalog update from a foreign file claiming the same bundle ID.
    var catalogEntryID: String? = nil
}

enum RafiSignUpdates {
    static let offersKey = "RafiSignUpdateOffers"

    /// Pass 2d: the host is never a guest-update candidate — not
    /// RafiSign itself, not an inherited upstream host record
    /// ("LiveContainer + SideStore", com.kdt.livecontainer), and not
    /// the embedded SideStore. Without this, a legacy source record
    /// for the host would surface the upstream update prompt inside
    /// our own repair screen.
    static let hostBundleIDs: Set<String> = [RafiSignStandalonePins.selfBundleID,
                                             "com.kdt.livecontainer",
                                             "com.SideStore.SideStore"]

    static func version(_ a: String, isNewerThan b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }

    // MARK: Check (manual sources: check-and-offer; catalog: offers too)

    static func checkForOffers(apps: [LCAppModel]) async -> [RafiSignUpdateOffer] {
        var offers: [RafiSignUpdateOffer] = []
        let records = RafiSignGuestSources.allRecords()
        // C1: clones are separate models sharing one bundle ID, so the
        // trapping Dictionary(uniqueKeysWithValues:) init is unusable
        // here — keep the first model per bundle ID instead.
        let byBundle = Dictionary(apps.compactMap { app -> (String, LCAppModel)? in
            guard let id = app.appInfo.bundleIdentifier() else { return nil }
            return (id, app)
        }, uniquingKeysWith: { first, _ in first })

        // Catalog guests: the catalog entry itself is the offer source.
        for entry in RafiSignCatalog.entries() {
            guard let bundleID = entry.bundleID, !hostBundleIDs.contains(bundleID), entry.isDirectlyInstallable,
                  let record = records[bundleID], record.kind == .catalog,
                  let app = byBundle[bundleID],
                  version(entry.version, isNewerThan: record.installedVersion),
                  let url = URL(string: entry.ipaURL ?? "") else { continue }
            offers.append(RafiSignUpdateOffer(bundleID: bundleID,
                                              name: app.appInfo.displayName() ?? entry.nameEn,
                                              fromVersion: record.installedVersion,
                                              toVersion: entry.version,
                                              downloadURL: url, kind: .catalog,
                                              catalogEntryID: entry.id))
        }

        // Manual-source guests: fetch + parse with upstream's own
        // AltStoreSourceLoader (the same parser the Sources tab uses).
        for (bundleID, record) in records where record.kind == .manualSource && !hostBundleIDs.contains(bundleID) {
            guard let sourceURLString = record.sourceURL, let sourceURL = URL(string: sourceURLString),
                  let app = byBundle[bundleID] else { continue }
            do {
                let (data, _) = try await URLSession.shared.data(from: sourceURL)
                let source = try AltStoreSourceLoader.decode(from: data, baseURL: sourceURL)
                guard let sourceApp = source.apps.first(where: { $0.bundleIdentifier == bundleID }),
                      let latest = sourceApp.latestVersion,
                      version(latest.version, isNewerThan: record.installedVersion) else { continue }
                offers.append(RafiSignUpdateOffer(bundleID: bundleID,
                                                  name: app.appInfo.displayName() ?? sourceApp.name,
                                                  fromVersion: record.installedVersion,
                                                  toVersion: latest.version,
                                                  downloadURL: latest.downloadURL, kind: .manualSource))
            } catch {
                continue // a dead source is not a user-facing error here
            }
        }

        let encoded = offers.map { offer -> [String: Any] in
            var d: [String: Any] = ["bundleID": offer.bundleID, "name": offer.name, "from": offer.fromVersion,
                                    "to": offer.toVersion, "url": offer.downloadURL.absoluteString, "kind": offer.kind.rawValue]
            if let entryID = offer.catalogEntryID { d["entryID"] = entryID }
            return d
        }
        UserDefaults.standard.set(encoded, forKey: offersKey)
        return offers
    }

    static func storedOffers() -> [RafiSignUpdateOffer] {
        let raw = UserDefaults.standard.array(forKey: offersKey) as? [[String: Any]] ?? []
        return raw.compactMap { d in
            guard let bundleID = d["bundleID"] as? String, let name = d["name"] as? String,
                  let from = d["from"] as? String, let to = d["to"] as? String,
                  let urlString = d["url"] as? String, let url = URL(string: urlString),
                  let kindRaw = d["kind"] as? String, let kind = RafiSignGuestSourceKind(rawValue: kindRaw) else { return nil }
            return RafiSignUpdateOffer(bundleID: bundleID, name: name, fromVersion: from, toVersion: to, downloadURL: url, kind: kind,
                                       catalogEntryID: d["entryID"] as? String)
        }
    }

    // MARK: Install routing

    /// Routes an offer into upstream's install path with the pending
    /// context set, so the F3 card and the F2 record land correctly.
    /// W6: the F5 snapshot-or-abort rule is enforced HERE, exactly
    /// once — an update whose snapshot fails is refused before any
    /// routing happens, whichever screen offered it. Returns false
    /// when the update was aborted.
    @discardableResult
    static func installOffer(_ offer: RafiSignUpdateOffer, apps: [LCAppModel]) -> Bool {
        if let app = apps.first(where: { $0.appInfo.bundleIdentifier() == offer.bundleID }) {
            guard let snapshot = RafiSignSnapshots.createSnapshot(of: app) else {
                RafiSignHistory.record(kind: "update", outcome: "refused",
                                       detail: "\(offer.bundleID): snapshot failed, update aborted")
                return false
            }
            // Wave E (B3-3): the bundle backup + pending first-
            // launch verification that make a failed update
            // recoverable in one tap (RafiSignUpdateRollback).
            RafiSignUpdateRollback.beginTracking(app: app, offer: offer, snapshot: snapshot)
        }
        // W3: same token discipline as the catalog tap — the
        // context is deep-link-bound and its token rides the link,
        // so an intervening install cannot steal the offer's
        // identity (kind / entry id) on the way to the sheet.
        let context = RafiSignPendingInstall.Context(
            kind: offer.kind,
            sourceURL: nil,
            catalogEntryID: offer.kind == .catalog ? offer.catalogEntryID : nil,
            accountBanFlag: false,
            origin: .update, deepLinkBound: true)
        RafiSignPendingInstall.set(context)
        var components = URLComponents()
        components.scheme = "livecontainer"
        components.host = "install"
        components.queryItems = [URLQueryItem(name: "url", value: offer.downloadURL.absoluteString),
                                 URLQueryItem(name: "ctx", value: context.token)]
        if let url = components.url {
            DataManager.shared.model.deepLink = url
            DataManager.shared.model.selectedTab = .apps
        }
        return true
    }

    // MARK: F2 auto-update (catalog-only), inside refresh windows

    /// Called after a verified watchdog refresh. Skips entirely when
    /// the ladder is urgent — certificate health always wins the window.
    static func runAutoUpdates(apps: [LCAppModel]) async {
        let report = RafiSignHealth.evaluate(apps: apps)
        guard !report.tier.isUrgent else { return }
        let offers = await checkForOffers(apps: apps)
        for offer in offers where offer.kind == .catalog {
            guard apps.contains(where: { $0.appInfo.bundleIdentifier() == offer.bundleID }) else { continue }
            // installOffer takes the one snapshot and enforces the abort.
            guard installOffer(offer, apps: apps) else { continue }
            RafiSignHistory.record(kind: "update", outcome: "info",
                                   detail: "\(offer.bundleID) \(offer.fromVersion) -> \(offer.toVersion) (catalog auto-update)")
        }
    }
}
