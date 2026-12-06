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
    // 2.6.0 (full-spectrum audit M1): the LIST endpoint, not
    // `releases/latest`. The repo also publishes PANEL releases
    // (tag `panel-v…`), and `latest` is repo-global: while a panel
    // release was newest (~12 h on 2026-12-05/06) its tag compared
    // "newer" than the running RafiSign under the numeric
    // comparator, the asset guard then failed, and the old check()
    // deleted any stored valid offer. The check now selects the
    // first release that is provably a RafiSign release (strict
    // version tag AND the frozen asset) and touches nothing when
    // no release matches.
    static let releasesURL = URL(string: "https://api.github.com/repos/Rafi918/rafisign/releases?per_page=10")!
    static let releaseAssetName = "RafiSign.ipa" // the frozen asset name of every per-build release
    static let checkThrottle: TimeInterval = 6 * 3600
    /// A RafiSign release tag: `v` + a strict three-part version.
    /// Panel tags (`panel-v1.3.1`) and every other shape fail this.
    private static let tagPattern = try! NSRegularExpression(pattern: #"^v\d+\.\d+\.\d+$"#)

    static func isRafiSignTag(_ tag: String) -> Bool {
        tagPattern.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) != nil
    }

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
    /// only when the newest RAFISIGN release (strict tag + the
    /// pinned asset) is strictly newer than the running build.
    /// Releases of anything else in this repo (the panel) are
    /// invisible to this check, and a feed with no RafiSign release
    /// in it leaves any stored offer exactly as it was (M1).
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
                  let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return storedOffer() }
            // M1: the first release (the API lists newest first)
            // that is provably ours — strict version tag AND the
            // frozen asset name. Anything else is skipped, never
            // judged, and never clears state.
            let selected = list.first { dict in
                guard let tag = dict["tag_name"] as? String, isRafiSignTag(tag),
                      let assets = dict["assets"] as? [[String: Any]] else { return false }
                return assets.contains { ($0["name"] as? String) == releaseAssetName }
            }
            guard let dict = selected,
                  let tag = dict["tag_name"] as? String,
                  let assets = dict["assets"] as? [[String: Any]] else {
                // No RafiSign release in the window: the stored
                // offer (if any) was issued against real evidence
                // and stays untouched.
                return storedOffer()
            }
            let version = String(tag.dropFirst()) // the matched tag always carries the v
            guard RafiSignUpdates.version(version, isNewerThan: currentVersion),
                  let asset = assets.first(where: { ($0["name"] as? String) == releaseAssetName }),
                  let urlString = asset["browser_download_url"] as? String,
                  let url = URL(string: urlString) else {
                // A genuine RafiSign release was selected and it is
                // not an upgrade for this build: only NOW is a
                // stored offer stale, and only now is it cleared.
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
