//
//  RafiSignCatalog.swift
//  RafiSign batch 1 — features-v1 F9 (curated catalog), features-v2
//  V2-5 (hub announcements) and the §2.8.8 remote caps table.
//
//  Freshness discipline (spec-audit S-2/S-5): each file — catalog,
//  hub, caps — carries its OWN `generated` stamp, and a fetched copy
//  replaces the cache only when its stamp is strictly newer. The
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
    var lcGuest: String      // ok | unknown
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

    /// S-3 installability: a direct install needs a direct IPA and a
    /// verified guest verdict. Everything else is info or source-add.
    var isDirectlyInstallable: Bool {
        distribution == "ipa" && ipaURL != nil && lcGuest == "ok"
    }

    var isHeavy: Bool { weight == "heavy" }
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

    // MARK: Loading (cache -> bundled fallback)

    private static func loadJSON(_ name: String, cacheName: String) -> [String: Any]? {
        RafiSignPaths.ensureDirs()
        let cacheURL = RafiSignPaths.catalogDir.appendingPathComponent(cacheName)
        if let data = try? Data(contentsOf: cacheURL),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return dict
        }
        if name == "catalog" {
            let bundles = [Bundle.main, Bundle(for: RafiSignBundleToken.self)]
            for bundle in bundles {
                if let url = bundle.url(forResource: "catalog-fallback", withExtension: "json"),
                   let data = try? Data(contentsOf: url),
                   let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    return dict
                }
            }
        }
        return nil
    }

    static func entries() -> [RafiSignCatalogEntry] {
        guard let dict = loadJSON("catalog", cacheName: "catalog-cache.json"),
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
                  let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let generated = dict["generated"] as? String else { return }
            let current = UserDefaults.standard.string(forKey: stampKey) ?? ""
            guard generated > current else { return } // older or equal: rejected
            RafiSignPaths.ensureDirs()
            try data.write(to: RafiSignPaths.catalogDir.appendingPathComponent(cacheName), options: .atomic)
            UserDefaults.standard.set(generated, forKey: stampKey)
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
