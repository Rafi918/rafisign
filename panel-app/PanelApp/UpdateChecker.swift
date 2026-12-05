import Foundation
import SwiftUI
import UIKit

/// Fast self-update: fetch the manifest from dev-rafi.me, compare it with
/// the running version, download the new IPA to a temp file, and hand it to
/// the system share sheet so the user sends it to RafiSign and installs it
/// OVER the current app — install-over keeps the Keychain token and all
/// app data. No token is involved anywhere in this flow.
enum UpdateChecker {
    struct Manifest: Decodable {
        let version: String
        let ipa_url: String
        let notes: String?
    }

    enum UpdateError: Error {
        case badManifest
        case downloadFailed
    }

    static let manifestURL = URL(string: "https://dev-rafi.me/panel/latest.json")!

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static func fetchManifest() async throws -> Manifest {
        var request = URLRequest(url: manifestURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError.badManifest
        }
        do {
            return try JSONDecoder().decode(Manifest.self, from: data)
        } catch {
            throw UpdateError.badManifest
        }
    }

    /// True when `remote` is strictly newer than `local` (dotted numeric compare).
    static func isNewer(_ remote: String, than local: String) -> Bool {
        let r = remote.split(separator: ".").map { Int($0) ?? 0 }
        let l = local.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(r.count, l.count) {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }

    static func downloadIPA(from urlString: String) async throws -> URL {
        guard let url = URL(string: urlString) else { throw UpdateError.badManifest }
        let (temp, response) = try await URLSession.shared.download(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError.downloadFailed
        }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("RafiPanel.ipa")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temp, to: dest)
        return dest
    }
}

/// Wrapper so a downloaded IPA file URL can drive a `.sheet(item:)`.
struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// Minimal share sheet (UIActivityViewController) for handing the IPA file
/// to RafiSign.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
