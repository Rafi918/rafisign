//
//  RafiSignSelfUpdate.swift
//  RafiSign batch 1 — features-v1 F1: RafiSign self-update DETECTION.
//  Wave D (2.5.0) — update-path phase 1: the detector fixed to match
//  the per-build release discipline (one version number for the app,
//  the engine and the release tag; a new tag per build; the asset
//  name frozen as `RafiSign.ipa`).
//
//  Honest scope: an app cannot re-sign and reinstall itself from
//  inside — that is `rafiboot update`'s job (RafiBoot 2.5's app
//  half, driven by the engine's release pin). What lives here is the
//  in-app half: watch the project's GitHub Releases, and when a newer
//  RafiSign exists, offer it with the one command. No release = no
//  offer, ever (F1 rule).
//
//  PUBLISH-TIME PINS: `releaseAssetName` must match the asset the
//  publish step uploads; the expected SHA-256 for the offered release
//  is read from the release asset's digest when GitHub provides one.
//  If the publish flow changes the asset name, change it here in the
//  same commit.
//

import Foundation
import CryptoKit

enum RafiSignSelfUpdate {
    static let stateKey = "RafiSignSelfUpdateState"
    static let releasesURL = URL(string: "https://api.github.com/repos/Rafi918/rafisign/releases/latest")!
    static let releaseAssetName = "RafiSign.ipa" // the frozen asset name of every per-build release
    static let checkThrottle: TimeInterval = 6 * 3600

    struct Offer {
        var version: String
        var assetURL: URL
        var assetSize: Int64
        var digestSHA256: String? // "sha256:..." from the GitHub API, when present
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    private static func state() -> [String: Any] {
        UserDefaults.standard.dictionary(forKey: stateKey) ?? [:]
    }

    private static func setState(_ mutate: (inout [String: Any]) -> Void) {
        var s = state()
        mutate(&s)
        UserDefaults.standard.set(s, forKey: stateKey)
    }

    static func snoozeCurrentOffer() {
        setState { $0["snoozedUntil"] = Date().addingTimeInterval(24 * 3600).timeIntervalSince1970 }
    }

    /// Checks the releases feed (throttled to 6h). Returns an offer
    /// only when the latest release is strictly newer than the running
    /// build AND carries the pinned asset name.
    static func check() async -> Offer? {
        let last = state()["lastCheck"] as? Double ?? 0
        if Date().timeIntervalSince1970 - last < checkThrottle {
            return storedOffer()
        }
        var request = URLRequest(url: releasesURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            // X2: the throttle stamp is written only once a check has
            // actually completed — batch 1 stamped BEFORE fetching,
            // so a failed check (offline launch) burned the throttle
            // and hid real offers for hours.
            setState { $0["lastCheck"] = Date().timeIntervalSince1970 }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = dict["tag_name"] as? String,
                  let assets = dict["assets"] as? [[String: Any]] else { return storedOffer() }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard RafiSignUpdates.version(version, isNewerThan: currentVersion),
                  let asset = assets.first(where: { ($0["name"] as? String) == releaseAssetName }),
                  let urlString = asset["browser_download_url"] as? String,
                  let url = URL(string: urlString) else {
                setState { $0.removeValue(forKey: "offer") }
                return nil
            }
            let offerDict: [String: Any] = [
                "version": version,
                "url": urlString,
                "size": (asset["size"] as? NSNumber)?.int64Value ?? 0,
                "digest": asset["digest"] as? String ?? "",
            ]
            setState { $0["offer"] = offerDict }
            return storedOffer()
        } catch {
            return storedOffer()
        }
    }

    /// The repair page's manual «فحص تحديث»: the same check with the
    /// 6h throttle lifted — an explicit tap always asks the feed.
    static func checkNow() async -> Offer? {
        setState { $0["lastCheck"] = 0 }
        return await check()
    }

    static func storedOffer() -> Offer? {
        guard let dict = state()["offer"] as? [String: Any],
              let version = dict["version"] as? String,
              let urlString = dict["url"] as? String, let url = URL(string: urlString) else { return nil }
        if let snoozed = state()["snoozedUntil"] as? Double, Date().timeIntervalSince1970 < snoozed {
            return nil
        }
        let digest = dict["digest"] as? String
        return Offer(version: version, assetURL: url,
                     assetSize: (dict["size"] as? NSNumber)?.int64Value ?? 0,
                     digestSHA256: (digest?.isEmpty == false) ? digest : nil)
    }

    /// SHA-256 of a downloaded file, for the digest check before the
    /// handoff. Returns nil when the file cannot be read.
    static func sha256(ofFileAt url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func digestMatches(_ offer: Offer, fileSHA256: String) -> Bool {
        guard let digest = offer.digestSHA256 else { return false }
        let expected = digest.hasPrefix("sha256:") ? String(digest.dropFirst("sha256:".count)) : digest
        return expected.lowercased() == fileSHA256.lowercased()
    }
}
