//
//  RafiSignCatalog.swift
//  RafiSign batch 1 — features-v1 F9 (curated catalog), features-v2
//  V2-5 (hub announcements) and the §2.8.8 remote caps table.
//
//  Freshness discipline (spec-audit S-2/S-5): each file — catalog,
//  hub, caps — carries its OWN stamp, and a fetched copy replaces
//  the cache only when its stamp is strictly newer. W3: the stamp
//  is the generator's `version_stamp` epoch (see stampEpoch(of:));
//  `generated` dates remain the legacy fallback. The
//  catalog's data file is the curated one from the project
//  (catalog/catalog.json in the repo, 23 entries); a bundled copy of
//  the same file ships in the app as the offline fallback.
//

import Foundation

/// Bundle-lookup token: the RafiSign module compiles into the
/// LiveContainerSwiftUI framework, whose bundle is where this group's
/// resources (the catalog fallback) are copied at build time.
final class RafiSignBundleToken {}

struct RafiSignCatalogEntry: Identifiable {
    var id: String
    var bundleID: String?
    var category: String
    var descAr: String
    var distribution: String // ipa | source-json | build-required
    var ipaURL: String?
    var lcGuest: String      // ok | unknown | blocked (W3: blocked is
                             // recorded by the generator only — never
                             // a parser default; see isDirectlyInstallable)
    var evidenceTier: String? // hash-pinned | size-verified | url-only |
                              // none — the generator's record of how
                              // much evidence backs this entry's IPA
                              // (W3 pipeline contract; informational)
    var nameAr: String
    var nameEn: String
    var needsJIT: Bool
    var riskFlag: String?    // account-ban | ios-version-lock | nil
    var sourceName: String
    var sourceURL: String?
    var version: String
    var versionDate: String?
    var weight: String?      // absent ⇒ light (§2.8.8 fallback)

    init?(dict: [String: Any]) {
        guard let id = dict["id"] as? String,
              let nameEn = dict["name_en"] as? String,
              let version = dict["version"] as? String else { return nil }
        self.id = id
        self.bundleID = dict["bundle_id"] as? String
        self.category = dict["category"] as? String ?? ""
        self.descAr = dict["desc_ar"] as? String ?? ""
        self.distribution = dict["distribution"] as? String ?? ""
        self.ipaURL = dict["ipa_url"] as? String
        self.lcGuest = dict["lc_guest"] as? String ?? "unknown"
        self.evidenceTier = dict["evidence"] as? String
        self.nameAr = dict["name_ar"] as? String ?? nameEn
        self.nameEn = nameEn
        self.needsJIT = dict["needs_jit"] as? Bool ?? false
        self.riskFlag = dict["risk_flag"] as? String
        self.sourceName = dict["source_name"] as? String ?? ""
        self.sourceURL = dict["source_url"] as? String
        self.version = version
        self.versionDate = dict["version_date"] as? String
        self.weight = dict["weight"] as? String
    }

    /// Installability (W3 re-keying — supersedes the S-3 verdict
    /// gate): a direct install needs a direct IPA and the ABSENCE of
    /// a recorded `blocked` verdict. The old gate required
    /// `lc_guest == "ok"`, a field that is absent by construction
    /// for every feed-ingested entry (463 of 483 ship "unknown" =
    /// "nobody checked"), so it rendered 460 installable apps as
    /// "doesn't open inside RafiSign". "Unknown" now means what it
    /// says — untested by us (see isUntestedGuest) — and the real
    /// guards stay downstream: the install sheet scans every IPA
    /// and the recorded size/sha256 pins are checked there.
    var isDirectlyInstallable: Bool {
        distribution == "ipa" && ipaURL != nil && lcGuest != "blocked"
    }

    /// An entry with a direct IPA that we have never run as a guest
    /// ourselves. Installable, but every surface that offers it must
    /// say so plainly («ما جرّبناه عندنا»).
    var isUntestedGuest: Bool {
        distribution == "ipa" && ipaURL != nil && lcGuest == "unknown"
    }

    /// The ONLY state that renders «ما ينفتح داخل رافي ساين»: a
    /// verdict the generator recorded deliberately (known-broken /
    /// known-not-a-guest). Never defaulted into — the parser default
    /// stays "unknown".
    var isBlockedGuest: Bool {
        lcGuest == "blocked"
    }

    var isHeavy: Bool { weight == "heavy" }
}

/// What a catalog row offers — decided ONCE, here in the model,
/// so every surface that renders an entry (the catalog tab's
/// action row, the home feed's pill) reaches the same verdict
/// from the same record. 2.6.0's home view carried its own copy
/// of the branch table; the copies agreed on paper, but a
/// verdict this visible must have exactly one home.
enum RafiSignCatalogAction {
    case update(RafiSignUpdateOffer)
    case install(URL)
    case blockedGuest
    case fromSource
    case buildRequired
    case unavailable
}

extension RafiSignCatalogEntry {
    /// The update offer for an installed catalog guest, built
    /// exactly as RafiSignUpdates.checkForOffers builds it (same
    /// record, same version comparison) so no surface can
    /// disagree with the offers engine about an update.
    func updateOffer() -> RafiSignUpdateOffer? {
        guard isDirectlyInstallable, let bundleID,
              let record = RafiSignGuestSources.record(for: bundleID), record.kind == .catalog,
              RafiSignUpdates.version(version, isNewerThan: record.installedVersion),
              let urlString = ipaURL, let url = URL(string: urlString) else { return nil }
        return RafiSignUpdateOffer(bundleID: bundleID, name: nameAr,
                                   fromVersion: record.installedVersion, toVersion: version,
                                   downloadURL: url, kind: .catalog, catalogEntryID: id)
    }

    /// The catalog tab's action-row branch table, verbatim:
    /// update → direct install → the one hard refusal (a
    /// `blocked` verdict the generator recorded deliberately) →
    /// source-json → build-required → unavailable. The final
    /// case is reachable only by a record with no direct IPA
    /// and no recognised distribution — never by a record that
    /// carries an installable IPA.
    func catalogAction() -> RafiSignCatalogAction {
        if let offer = updateOffer() { return .update(offer) }
        if isDirectlyInstallable, let urlString = ipaURL, let url = URL(string: urlString) {
            return .install(url)
        }
        if distribution == "ipa" && isBlockedGuest { return .blockedGuest }
        if distribution == "source-json" { return .fromSource }
        if distribution == "build-required" { return .buildRequired }
        return .unavailable
    }
}

struct RafiSignAnnouncement: Identifiable {
    var id: String
    var titleAr: String
    var bodyAr: String
    var level: String // info | warn
    var expires: String?

    init?(dict: [String: Any]) {
        guard let id = dict["id"] as? String, let title = dict["title_ar"] as? String else { return nil }
        self.id = id
        self.titleAr = title
        self.bodyAr = dict["body_ar"] as? String ?? ""
        self.level = dict["level"] as? String ?? "info"
        self.expires = dict["expires"] as? String
    }

    var isExpired: Bool {
        guard let expires else { return false }
        return expires < RafiSignCatalog.todayStamp()
    }
}

enum RafiSignCatalog {
    static let remoteBase = "https://raw.githubusercontent.com/Rafi918/rafisign/main/catalog"
    static let stampKey = "RafiSignCatalogStamp"
    static let hubStampKey = "RafiSignHubStamp"
    static let capsStampKey = "RafiSignCapsStamp"

    static func todayStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    // MARK: Version stamps (W3 freshness)

    /// A data file's version, as epoch seconds. The generator writes
    /// `version_stamp` (its run's epoch) into every file it emits;
    /// that is the real version — the `generated` DATE alone cannot
    /// order two revisions published the same day, and the old
    /// date-granular gate made same-day fixes undeliverable forever
    /// (a device holding the morning revision rejected the evening
    /// one because "2026-12-02 > 2026-12-02" is false). Files from
    /// before the stamp existed fall back to their `generated` date
    /// at 00:00 UTC, which keeps every legacy file older than any
    /// stamped file and preserves date ordering among legacy files.
    static func stampEpoch(of dict: [String: Any]) -> TimeInterval {
        if let v = dict["version_stamp"] as? NSNumber { return v.doubleValue }
        if let s = dict["version_stamp"] as? String, let v = TimeInterval(s) { return v }
        if let g = dict["generated"] as? String { return legacyDateEpoch(g) }
        return 0
    }

    /// The canonical stamp string for a file: what the catalog
    /// footer shows, what the diagnostic export prints, and what is
    /// stored under the file's stamp key — one string, three
    /// readers, so they can never disagree. Stamped files render as
    /// ISO-8601 UTC; legacy files keep their `generated` date.
    static func stampString(of dict: [String: Any]) -> String {
        if dict["version_stamp"] != nil {
            return ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: stampEpoch(of: dict)))
        }
        return (dict["generated"] as? String) ?? ""
    }

    private static func legacyDateEpoch(_ s: String) -> TimeInterval {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.date(from: s)?.timeIntervalSince1970 ?? 0
    }

    /// The stored stamp for a key, parsed back to an epoch. Accepts
    /// every form this app has ever stored: a bare epoch, an
    /// ISO-8601 string, or a legacy `yyyy-MM-dd` date (what shipped
    /// devices hold today).
    private static func storedEpoch(forKey key: String) -> TimeInterval {
        guard let s = UserDefaults.standard.string(forKey: key), !s.isEmpty else { return 0 }
        if let v = TimeInterval(s) { return v }
        if let d = ISO8601DateFormatter().date(from: s) { return d.timeIntervalSince1970 }
        return legacyDateEpoch(s)
    }

    /// The stored catalog stamp tracks the newest catalog this
    /// device has actually loaded, so a remote fetch is gated
    /// against the bundle the app shipped with — not against
    /// whatever an old cache left behind.
    private static func reconcileCatalogStamp(with winner: [String: Any]) {
        if stampEpoch(of: winner) > storedEpoch(forKey: stampKey) {
            UserDefaults.standard.set(stampString(of: winner), forKey: stampKey)
        }
    }

    /// The stamp of the catalog copy this device is actually
    /// showing (the loadJSON winner). The catalog view's footer and
    /// the diagnostic export both read through here.
    static func catalogStamp() -> String {
        guard let dict = loadJSON("catalog", cacheName: "catalog-cache.json") else { return "" }
        return stampString(of: dict)
    }

    // MARK: Loading (newer of cache / bundled fallback wins)

    private static func loadBundledCatalog() -> [String: Any]? {
        let bundles = [Bundle.main, Bundle(for: RafiSignBundleToken.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: "catalog-fallback", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return dict
            }
        }
        return nil
    }

    private static func loadJSON(_ name: String, cacheName: String) -> [String: Any]? {
        RafiSignPaths.ensureDirs()
        let cacheURL = RafiSignPaths.catalogDir.appendingPathComponent(cacheName)
        let cached = (try? Data(contentsOf: cacheURL)).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        if name == "catalog" {
            // W3: the cache no longer wins by default. Whichever of
            // {cache, bundled fallback} carries the NEWER stamp is
            // what the device shows — an app update bundling a
            // fresher catalog beats a stale cache with no remote
            // fetch needed, and a fresher cache still beats an older
            // bundle. Ties go to the cache (same stamp = same
            // generation).
            let bundled = loadBundledCatalog()
            switch (cached, bundled) {
            case let (cache?, bundle?):
                if stampEpoch(of: bundle) > stampEpoch(of: cache) {
                    reconcileCatalogStamp(with: bundle)
                    return bundle
                }
                reconcileCatalogStamp(with: cache)
                return cache
            case let (cache?, nil):
                reconcileCatalogStamp(with: cache)
                return cache
            case let (nil, bundle?):
                reconcileCatalogStamp(with: bundle)
                return bundle
            case (nil, nil):
                return nil
            }
        }
        return cached
    }

    static func entries() -> [RafiSignCatalogEntry] {
        guard let dict = loadJSON("catalog", cacheName: "catalog-cache.json"),
              let raw = dict["entries"] as? [[String: Any]] else { return [] }
        return raw.compactMap(RafiSignCatalogEntry.init(dict:))
    }

    /// The catalog bundled in THIS build, read directly — no
    /// cache, no stamp gate. The home feed (2.6.1) uses it as a
    /// floor of truth: `entries()` resolves through the
    /// winner-take-all stamp gate in loadJSON, and a cached
    /// generation whose stamp outranks both this bundle and the
    /// remote file can strand the device on stale records
    /// indefinitely (the fetched file is then rejected as
    /// "older" forever). Whatever this build itself carries as
    /// installable must never render as less available than
    /// that on the app's own front door.
    static func bundledEntries() -> [RafiSignCatalogEntry] {
        guard let dict = loadBundledCatalog(),
              let raw = dict["entries"] as? [[String: Any]] else { return [] }
        return raw.compactMap(RafiSignCatalogEntry.init(dict:))
    }

    static func announcements() -> [RafiSignAnnouncement] {
        guard let dict = loadJSON("hub", cacheName: "hub-cache.json"),
              let raw = dict["announcements"] as? [[String: Any]] else { return [] }
        return raw.compactMap(RafiSignAnnouncement.init(dict:)).filter { !$0.isExpired }
    }

    // MARK: Fetching (stamp-gated replacement, S-2/S-5)

    private static func fetchSibling(_ file: String, cacheName: String, stampKey: String) async {
        guard let url = URL(string: "\(remoteBase)/\(file)") else { return }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            // W3: the gate compares real version stamps (epoch),
            // not date strings — a same-day revision now lands.
            // Files with no stamp at all (epoch 0) never replace
            // anything, exactly as a missing `generated` behaved
            // before.
            let fetchedEpoch = stampEpoch(of: dict)
            guard fetchedEpoch > storedEpoch(forKey: stampKey) else { return } // older or equal: rejected
            RafiSignPaths.ensureDirs()
            try data.write(to: RafiSignPaths.catalogDir.appendingPathComponent(cacheName), options: .atomic)
            UserDefaults.standard.set(stampString(of: dict), forKey: stampKey)
        } catch {
            // Offline or unreachable: the cache/fallback stands. Not an
            // error worth a card — the catalog is an enhancement.
        }
    }

    /// X2: appearance-driven refetch throttle — the catalog view
    /// calls this on every appearance, and batch 1 refetched all
    /// three files every time. One fetch round per hour; the stamp is
    /// written BEFORE fetching on purpose (unlike the self-update
    /// check): the throttle's job here is to stop hammering, and the
    /// cache stands whenever a fetch fails.
    private static let remoteFetchKey = "RafiSignCatalogLastRemoteFetch"

    static func refreshFromRemote() async {
        let now = Date().timeIntervalSince1970
        if now - UserDefaults.standard.double(forKey: remoteFetchKey) < 3600 { return }
        UserDefaults.standard.set(now, forKey: remoteFetchKey)
        await fetchSibling("catalog.json", cacheName: "catalog-cache.json", stampKey: stampKey)
        await fetchSibling("hub.json", cacheName: "hub-cache.json", stampKey: hubStampKey)
        await fetchSibling("caps.json", cacheName: "caps-cache.json", stampKey: capsStampKey)
        applyCapsTable()
    }

    /// §2.8.8 item 7: the remote caps table can only ever ADD heavy
    /// marks (a poisoned table must not be able to make a heavy guest
    /// light and crash the phone).
    static func applyCapsTable() {
        guard let dict = loadJSON("caps", cacheName: "caps-cache.json") else { return }
        var heavy = RafiSignMultitaskCaps.heavyGuests
        if let list = dict["heavyGuests"] as? [String] {
            heavy.formUnion(list)
        }
        if let weights = dict["weights"] as? [String: String] {
            for (bundleID, weight) in weights where weight == "heavy" {
                heavy.insert(bundleID)
            }
        }
        // Catalog-declared weights apply the same way.
        for entry in entries() where entry.isHeavy {
            if let bundleID = entry.bundleID { heavy.insert(bundleID) }
        }
        RafiSignMultitaskCaps.heavyGuests = heavy
    }
}
