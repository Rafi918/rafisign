//
//  RafiSignLinkDefaults.swift
//  RafiSign fix wave — link routing v1 (design: fixwave-guest-lifecycle.md §4.5).
//
//  Remembered per-site link defaults: which guest a shared link opens in
//  without asking again. Stored in the app-group defaults under
//  `RafiSignLinkDefaults.v1` as a plist dictionary:
//
//      [ key: [ "relativeBundlePath": ...,
//               "containerFolderName": ...,
//               "bundleID": ... ] ]
//
//  Keys are normalized hosts (lowercased, leading "www." stripped) for
//  http(s) links, or "scheme:<scheme>" for custom-scheme links (§4.5.4).
//
//  FORMAT CONTRACT: the host app keeps an identical implementation in
//  LCWebView.swift — the two targets share no Swift sources, so the
//  store exists once per target by necessity. Both sides must agree on
//  the defaults key, the field names and the normalization rules:
//  change them together or not at all.
//

import Foundation

enum RafiSignLinkDefaults {
    struct Entry: Equatable {
        var relativeBundlePath: String
        var containerFolderName: String
        var bundleID: String
    }

    static let defaultsKey = "RafiSignLinkDefaults.v1"
    private static let schemeKeyPrefix = "scheme:"

    // MARK: Key normalization

    static func normalizedHost(_ host: String) -> String {
        var result = host.lowercased()
        if result.hasPrefix("www.") {
            result = String(result.dropFirst(4))
        }
        return result
    }

    static func schemeKey(_ scheme: String) -> String {
        schemeKeyPrefix + scheme.lowercased()
    }

    /// The defaults-table key for a shared/opened URL: normalized host
    /// for http(s), "scheme:<scheme>" for everything else.
    static func key(for url: URL) -> String? {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            guard let host = url.host else {
                return nil
            }
            return normalizedHost(host)
        }
        guard !scheme.isEmpty else {
            return nil
        }
        return schemeKey(scheme)
    }

    // MARK: Reads

    static func all(in defaults: UserDefaults) -> [String: Entry] {
        guard let raw = defaults.dictionary(forKey: defaultsKey) as? [String: [String: String]] else {
            return [:]
        }
        var result: [String: Entry] = [:]
        for (key, fields) in raw {
            if let entry = Entry(fields: fields) {
                result[key] = entry
            }
        }
        return result
    }

    static func entry(forKey key: String, in defaults: UserDefaults) -> Entry? {
        all(in: defaults)[key]
    }

    static func entry(forHost host: String, in defaults: UserDefaults) -> Entry? {
        entry(forKey: normalizedHost(host), in: defaults)
    }

    static func entry(forScheme scheme: String, in defaults: UserDefaults) -> Entry? {
        entry(forKey: schemeKey(scheme), in: defaults)
    }

    /// AASA equivalence (§4.5.3): a default stored under one host also
    /// applies to another host when that host's AASA bundle-ID set
    /// contains the default's bundleID (youtu.be ≡ youtube.com).
    /// Scheme entries never participate. Keys are scanned in sorted
    /// order so the choice is deterministic when several defaults match.
    static func entry(matchingBundleIDs bundleIDs: [String], in defaults: UserDefaults) -> (key: String, entry: Entry)? {
        let wanted = Set(bundleIDs.map { $0.lowercased() })
        guard !wanted.isEmpty else {
            return nil
        }
        let table = all(in: defaults)
        for key in table.keys.sorted() where !key.hasPrefix(schemeKeyPrefix) {
            if let entry = table[key], wanted.contains(entry.bundleID.lowercased()) {
                return (key, entry)
            }
        }
        return nil
    }

    // MARK: Writes

    static func set(_ entry: Entry, forKey key: String, in defaults: UserDefaults) {
        var raw = defaults.dictionary(forKey: defaultsKey) as? [String: [String: String]] ?? [:]
        raw[key] = entry.fields
        defaults.set(raw, forKey: defaultsKey)
    }

    static func remove(forKey key: String, in defaults: UserDefaults) {
        var raw = defaults.dictionary(forKey: defaultsKey) as? [String: [String: String]] ?? [:]
        raw.removeValue(forKey: key)
        defaults.set(raw, forKey: defaultsKey)
    }
}

private extension RafiSignLinkDefaults.Entry {
    init?(fields: [String: String]) {
        guard let relativeBundlePath = fields["relativeBundlePath"],
              let containerFolderName = fields["containerFolderName"],
              let bundleID = fields["bundleID"] else {
            return nil
        }
        self.init(relativeBundlePath: relativeBundlePath, containerFolderName: containerFolderName, bundleID: bundleID)
    }

    var fields: [String: String] {
        [
            "relativeBundlePath": relativeBundlePath,
            "containerFolderName": containerFolderName,
            "bundleID": bundleID
        ]
    }
}
