import Foundation

/// RafiSign first-run seeding: pre-applies every setting that the embedded
/// SideStore build provably reads from host-reachable storage, so the user
/// never has to hunt through SideStore's advanced settings.
///
/// Why this works (source-verified against LiveContainer/SideStore @ 044bd72a
/// and this repo's LiveContainer bootstrap):
/// - When the built-in SideStore runs, LiveContainer gives it
///   HOME = Documents/SideStore (LiveContainer/LCBootstrap.m, isSideStore
///   branch) and hooks CFPreferences so the guest's standard defaults
///   resolve to the plist at $HOME/Library/Preferences/<bundle id>.plist
///   (LiveContainer/Tweaks/NSUserDefaults.m, NUDGuestHooksInit). The guest
///   app id is the SideStore bundle id (no doUseLCBundleId in
///   .github/sidelc/LCAppInfo.plist), so the file below is exactly the
///   UserDefaults.standard domain the embedded SideStore reads.
/// - Every key written here is defined in the fork's
///   AltStore/Core/Extensions/UserDefaults+AltStore.swift as a
///   UserDefaults.standard property and is read at runtime by
///   SideStore/Core/Anisette/AnisetteProvider.swift (useOnDeviceAnisette,
///   disableAnisetteRotation, menuAnisetteURL),
///   SideStore/Core/Anisette/AnisetteConfigManager.swift
///   (customAnisetteClientInfo), AltStore/AppDelegate.swift
///   (isBackgroundRefreshEnabled) and
///   SideStore/Core/DeviceApi/MinimuxerWrapper.swift (useLocalVPN).
enum RafiSignFirstRun {
    private static let seededKey = "RafiSignFirstRunSeeded.v1"

    /// Runs once, at host app launch, before the embedded SideStore can be
    /// opened for the first time.
    static func seedIfNeeded() {
        let hostDefaults = UserDefaults.standard
        guard !hostDefaults.bool(forKey: seededKey) else { return }

        // Host-side (LiveContainer) defaults: fewer prompts for a
        // non-technical user. Keys: LCSettingsView's @AppStorage properties
        // LCSwitchAppWithoutAsking / LCOpenWebPageWithoutAsking.
        hostDefaults.set(true, forKey: "LCSwitchAppWithoutAsking")
        hostDefaults.set(true, forKey: "LCOpenWebPageWithoutAsking")

        seedSideStoreDefaults()

        hostDefaults.set(true, forKey: seededKey)
    }

    private static func seedSideStoreDefaults() {
        let fm = FileManager.default
        let preferencesDirectory = LCPath.docPath
            .appendingPathComponent("SideStore/Library/Preferences", isDirectory: true)
        let plistURL = preferencesDirectory
            .appendingPathComponent("com.SideStore.SideStore.plist")
        do {
            try fm.createDirectory(at: preferencesDirectory, withIntermediateDirectories: true)

            // Merge into any existing guest defaults; never delete other keys.
            var defaults: [String: Any] = [:]
            if let data = try? Data(contentsOf: plistURL),
               let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
               let existing = object as? [String: Any] {
                defaults = existing
            }

            // On-Device Anisette OFF (SideStore issue #1693 repair step 1).
            defaults["useOnDeviceAnisette"] = false
            // Auto-rotation OFF: always start from the selected server.
            defaults["disableAnisetteRotation"] = true
            // Selected anisette server: "SideStore (New)".
            defaults["menuAnisetteURL"] = "https://new.ani.sidestore.io"
            // Client-info override for the 2026-11-20 GrandSlam rejection
            // (SideStore issue #1761): "Mac OS X", not "macOS;", akd client.
            defaults["customAnisetteClientInfo"] = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
            // Refresh machinery on (also SideStore's registered defaults;
            // written explicitly so they persist in the guest domain).
            defaults["isBackgroundRefreshEnabled"] = true
            defaults["isBackgroundServiceEnabled"] = true
            // LocalDevVPN loopback transport.
            defaults["useLocalVPN"] = true

            let data = try PropertyListSerialization.data(fromPropertyList: defaults, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } catch {
            NSLog("[RafiSign] Failed to seed SideStore defaults: \(error)")
        }
    }
}
