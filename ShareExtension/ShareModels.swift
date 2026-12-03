import Combine
import Foundation
import UniformTypeIdentifiers

final class SharePayload: ObservableObject {
    enum Kind {
        case loading
        case url(URL)
        case file(URL)
        case empty
        case failed(String)
    }

    @Published var kind: Kind = .loading

    var sharedURL: URL? {
        if case .url(let url) = kind {
            return url
        }
        return nil
    }

    /// Wave C: the trampoline card names the shared file.
    var sharedFileURL: URL? {
        if case .file(let url) = kind {
            return url
        }
        return nil
    }
    
    static func load(from context: NSExtensionContext?) async throws -> SharePayload.Kind {
        guard let items = context?.inputItems as? [NSExtensionItem] else {
            return .empty
        }

        let providers = items.flatMap { $0.attachments ?? [] }
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                let item = try await provider.loadItem(forTypeIdentifier: UTType.url.identifier)
                if let url = item as? URL {
                    return url.isFileURL ? .file(url) : .url(url)
                }
                if let data = item as? Data, let string = String(data: data, encoding: .utf8), let url = URL(string: string) {
                    return url.isFileURL ? .file(url) : .url(url)
                }
                if let string = item as? String, let url = URL(string: string) {
                    return url.isFileURL ? .file(url) : .url(url)
                }
            }
        }
        // Wave C (design §2, defect A5): file shares arrive as
        // public.file-url or as a raw data representation — the old
        // loader only accepted UTType.url, so a file shared as data
        // never produced the install action at all.
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                let item = try await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier)
                if let url = item as? URL {
                    return .file(url)
                }
                if let data = item as? Data, let string = String(data: data, encoding: .utf8),
                   let url = URL(string: string), url.isFileURL {
                    return .file(url)
                }
            }
        }
        // A3-1: a link shared as plain TEXT — a chat message that
        // is (or contains) a link, which is how Telegram and most
        // chat apps hand a link over — conforms to public.plain-text
        // only. Without this pass it fell through to .empty and the
        // link was silently lost: the picker opened with no URL, so
        // no recommendation, no «دائماً» default, and a guest
        // launched from the picker never received the link at all.
        // The first http(s) URL in the text is the payload.
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                let item = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier)
                let text = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                if let text, let url = firstWebURL(in: text) {
                    return .url(url)
                }
            }
        }
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.data.identifier) {
                let item = try await provider.loadItem(forTypeIdentifier: UTType.data.identifier)
                if let url = item as? URL, url.isFileURL {
                    return .file(url)
                }
                if let data = item as? Data, isZipArchive(data),
                   let written = writeSharedDataToGroupContainer(data) {
                    return .file(written)
                }
            }
        }
        return .empty
    }

    /// The first http(s) URL inside a shared text, if any
    /// (A3-1 plain-text pass above).
    private static func firstWebURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url, let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }
            return url
        }
        return nil
    }

    /// An IPA is a zip: the PK magic is the honest test for a data
    /// share being an installable file at all.
    private static func isZipArchive(_ data: Data) -> Bool {
        data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B
            && (data[2] == 0x03 || data[2] == 0x05 || data[2] == 0x07)
    }

    /// Data shares live in the extension's own memory — the file
    /// must land in the shared app-group container so the host can
    /// read it after the trampoline handoff.
    private static func writeSharedDataToGroupContainer(_ data: Data) -> URL? {
        guard let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: LCSharedUtils.appGroupID()) else {
            return nil
        }
        let inbox = groupURL.appendingPathComponent("SharedInstallInbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let fileURL = inbox.appendingPathComponent("shared-\(UUID().uuidString).ipa")
        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }
}

struct ShareContainer: Identifiable, Hashable {
    let id: String
    let folderName: String
    let name: String
    let isShared: Bool
}

struct ShareApp: Identifiable, Hashable {
    let id: String
    let relativeBundlePath: String
    let displayName: String
    let bundleIdentifier: String
    let isShared: Bool
    let isHidden: Bool
    let isLocked: Bool
    let isJITNeeded: Bool
    /// URL schemes the guest declares in its Info.plist
    /// (CFBundleURLTypes), mirroring LCAppInfo.urlSchemes().
    /// Used by link routing v1's scheme fallback (§4.5.4).
    let urlSchemes: [String]
    let containers: [ShareContainer]
    let iconURL: URL?
    let lastLaunched: Date?
    let installationDate: Date?
    let isBuiltInSideStore: Bool

    var primaryContainer: ShareContainer? {
        containers.first
    }
}

struct ShareLaunchItem: Identifiable, Hashable {
    let app: ShareApp
    let container: ShareContainer

    var id: String {
        "\(app.id)|\(container.id)"
    }
}

struct ShareExtensionError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        message
    }
}
