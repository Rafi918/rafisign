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
