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
    private static let seededKeyV2 = "RafiSignFirstRunSeeded.v2"
    private static let lcDefaultsSeededKey = "RafiSignLCDefaultsSeeded.v1"
    private static let lcDefaultsSeededKeyV2 = "RafiSignLCDefaultsSeeded.v2"
    private static let lcDefaultsSeededKeyV3 = "RafiSignLCDefaultsSeeded.v3"
    private static let lcDefaultsSeededKeyV4 = "RafiSignLCDefaultsSeeded.v4"

    /// Runs once, at host app launch, before the embedded SideStore can be
    /// opened for the first time.
    static func seedIfNeeded() {
        let hostDefaults = UserDefaults.standard
        guard !hostDefaults.bool(forKey: seededKey) else {
            migrateSeedToV2IfNeeded()
            return
        }

        // Host-side (LiveContainer) defaults: fewer prompts for a
        // non-technical user. Keys: LCSettingsView's @AppStorage properties
        // LCSwitchAppWithoutAsking / LCOpenWebPageWithoutAsking.
        hostDefaults.set(true, forKey: "LCSwitchAppWithoutAsking")
        hostDefaults.set(true, forKey: "LCOpenWebPageWithoutAsking")

        // F6: Friends Mode is the default surface on fresh installs
        // (features-v1 S1). The mode store also defaults to ON when the
        // key is absent; writing it here makes the seed explicit.
        hostDefaults.set(true, forKey: RafiSignMode.friendsKey)

        // RafiSign consolidated cure (M3): stamp the seed flags
        // only when the SideStore defaults write actually landed.
        // A failed write leaves the flags unstamped, so the seed
        // retries on the next launch instead of being recorded as
        // done while the anisette values silently never landed.
        guard seedSideStoreDefaults() else { return }

        hostDefaults.set(true, forKey: seededKey)
        // A fresh install is born at the current seed revision.
        hostDefaults.set(true, forKey: seededKeyV2)
    }

    /// Audit gap 2 - seed .v2 migration. Devices seeded by the phase-8
    /// build carry only the .v1 flag, so a corrected seed value would
    /// never reach them. The migration re-runs the guest merge with the
    /// CURRENT table (the merge only ever writes the seed's own keys;
    /// keys the seed does not own are left alone), then stamps .v2.
    /// Runs once per device, from the same launch entry as the seed.
    private static func migrateSeedToV2IfNeeded() {
        let hostDefaults = UserDefaults.standard
        guard hostDefaults.bool(forKey: seededKey), !hostDefaults.bool(forKey: seededKeyV2) else { return }
        // M3: stamp .v2 only on a landed write (see seedIfNeeded).
        guard seedSideStoreDefaults() else { return }
        hostDefaults.set(true, forKey: seededKeyV2)
    }

    /// S1 seeding extension (spec-audit O-1 step 2): the host-side
    /// LiveContainer defaults the batch-1 features rely on.
    /// - F8 multitask seed: `LCJITEnablerType` = 4 (the built-in
    ///   SideStore JIT enabler) in the app-group defaults - the domain
    ///   LCSettingsView binds that key to.
    /// - `LCLaunchInMultitaskMode` = true in the standard defaults -
    ///   the domain LCAppModel.runApp reads it from.
    /// - B2-9 terminated-app seed: see seedTerminatedAppBehaviour().
    /// - B2-11 dock width seed: see seedDockWidth().
    /// - B2-13 (revised) multitask-mode seed: see
    ///   seedNativeMultitaskMode(). `LCLaunchInMultitaskMode` stays
    ///   true (batch 1) — guests launch into multitask, but as
    ///   native system scenes that feel like standalone apps.
    /// Guarded by its own one-shot flag so a later user change stands.
    static func seedLCDefaultsIfNeeded() {
        let hostDefaults = UserDefaults.standard
        guard !hostDefaults.bool(forKey: lcDefaultsSeededKey) else {
            migrateLCDefaultsToV2IfNeeded()
            migrateLCDefaultsToV3IfNeeded()
            migrateLCDefaultsToV4IfNeeded()
            return
        }
        LCUtils.appGroupUserDefault.set(4, forKey: "LCJITEnablerType")
        hostDefaults.set(true, forKey: "LCLaunchInMultitaskMode")
        seedTerminatedAppBehaviour()
        seedDockWidth()
        seedNativeMultitaskMode()
        hostDefaults.set(true, forKey: lcDefaultsSeededKey)
        // A fresh install is born at the current LC-defaults revision.
        hostDefaults.set(true, forKey: lcDefaultsSeededKeyV2)
        hostDefaults.set(true, forKey: lcDefaultsSeededKeyV3)
        forceNativeMultitaskMode()
        hostDefaults.set(true, forKey: lcDefaultsSeededKeyV4)
    }

    /// B2-13 (revised) migration: batch 1 left `LCMultitaskMode`
    /// unset, which upstream reads as virtual windows — guests
    /// staged as windows inside the host. The migration seeds the
    /// native-window mode once (see seedNativeMultitaskMode);
    /// `LCLaunchInMultitaskMode` is deliberately NOT touched, so
    /// multiple guests stay alive at once.
    private static func migrateLCDefaultsToV3IfNeeded() {
        let hostDefaults = UserDefaults.standard
        guard hostDefaults.bool(forKey: lcDefaultsSeededKey),
              !hostDefaults.bool(forKey: lcDefaultsSeededKeyV3) else { return }
        seedNativeMultitaskMode()
        hostDefaults.set(true, forKey: lcDefaultsSeededKeyV3)
    }

    /// Batch-3 fix-wave migration: the .v3 migration above ran on
    /// upgraded devices but its write was nil-guarded, so it stamped
    /// .v3 without changing a stored `LCMultitaskMode`. This revision
    /// force-writes nativeWindow exactly once (see
    /// forceNativeMultitaskMode); afterwards the Settings picker is
    /// the only writer and a user's switch back to virtual windows
    /// stands.
    private static func migrateLCDefaultsToV4IfNeeded() {
        let hostDefaults = UserDefaults.standard
        guard hostDefaults.bool(forKey: lcDefaultsSeededKey),
              !hostDefaults.bool(forKey: lcDefaultsSeededKeyV4) else { return }
        forceNativeMultitaskMode()
        hostDefaults.set(true, forKey: lcDefaultsSeededKeyV4)
    }

    /// B2-13 (revised): guests should feel like normal standalone
    /// apps — several alive at once, each in its own system scene:
    /// full-screen on iPhone, its own card in the app switcher, no
    /// virtual-window chrome or dock staging. Seed `LCMultitaskMode`
    /// = 1 (MultitaskMode.nativeWindow) into the app-group suite —
    /// the suite MultitaskAppWindow's @AppStorage,
    /// LCMultitaskSettingView's picker, LCUtils' launch routing and
    /// AppSceneViewController all read. W9 discipline: write only
    /// when absent, so a mode the user picked in the
    /// «وضع متعدد المهام» settings always stands (and the picker
    /// shows this seeded value as the current selection).
    private static func seedNativeMultitaskMode() {
        let groupDefaults = LCUtils.appGroupUserDefault
        if groupDefaults.object(forKey: "LCMultitaskMode") == nil {
            groupDefaults.set(1, forKey: "LCMultitaskMode")
        }
    }

    /// Batch-3 fix-wave: B2-13's nil-guarded seed never landed on
    /// upgraded devices — any stored LCMultitaskMode (e.g. 0 written
    /// by the upstream Settings picker under batch 1, where virtual
    /// was the presented default) defeated it while the .v3 flag
    /// still stamped. Force nativeWindow exactly once; afterwards
    /// the Settings picker is the only writer and a user's switch
    /// back to virtual windows stands.
    private static func forceNativeMultitaskMode() {
        LCUtils.appGroupUserDefault.set(1, forKey: "LCMultitaskMode")
    }

    /// B2-9 migration: devices seeded by batch 1 carry only the .v1
    /// flag, so the terminated-app seed would never reach them. The
    /// migration applies it once, then stamps .v2. Runs from the same
    /// launch entry as the seed itself.
    private static func migrateLCDefaultsToV2IfNeeded() {
        let hostDefaults = UserDefaults.standard
        guard hostDefaults.bool(forKey: lcDefaultsSeededKey),
              !hostDefaults.bool(forKey: lcDefaultsSeededKeyV2) else { return }
        seedTerminatedAppBehaviour()
        seedDockWidth()
        hostDefaults.set(true, forKey: lcDefaultsSeededKeyV2)
    }

    /// B2-11: the multitask dock's running-app tiles are oversized
    /// at the upstream width (90pt, ~67pt icons). Seed 64pt (~48pt
    /// icons) into the app-group suite — the suite MultitaskDockView
    /// reads `LCDockWidth` from (falling back to its 72pt constant
    /// when the stored value is absent or 0). Same W9 discipline:
    /// write only when absent, so a width the user picked in the
    /// «وضع متعدد المهام» settings always stands.
    private static func seedDockWidth() {
        let groupDefaults = LCUtils.appGroupUserDefault
        if groupDefaults.object(forKey: "LCDockWidth") == nil {
            groupDefaults.set(64.0, forKey: "LCDockWidth")
        }
    }

    /// B2-9: a guest that exits on its own (e.g. a tweak's first-run
    /// self-restart) must not strand the user on LiveContainer's dead
    /// «يجب إنهاء هذا التطبيق» label. Both keys live in the app-group
    /// suite - the suite `NSUserDefaults.lcSharedDefaults` reads
    /// (LiveContainer/LCBootstrap.m builds it with initWithSuiteName:
    /// appGroupID, the same suite LCUtils.appGroupUserDefault wraps):
    /// - `LCSkipTerminatedScreen`: the guest window closes cleanly
    ///   instead of leaving the label (read by
    ///   DecoratedAppSceneViewController appSceneVCAppDidExit: and by
    ///   MultitaskAppWindow).
    /// - `LCRestartTerminatedApp`: MultitaskRelaunchManager relaunches
    ///   only when BOTH keys are true, so seeding the first alone
    ///   would close the window and never bring the guest back.
    /// W9 discipline: write only when the key is absent, so a value
    /// the user picked in the «وضع متعدد المهام» settings (which
    /// binds both keys to this same suite) always stands.
    private static func seedTerminatedAppBehaviour() {
        let groupDefaults = LCUtils.appGroupUserDefault
        if groupDefaults.object(forKey: "LCSkipTerminatedScreen") == nil {
            groupDefaults.set(true, forKey: "LCSkipTerminatedScreen")
        }
        if groupDefaults.object(forKey: "LCRestartTerminatedApp") == nil {
            groupDefaults.set(true, forKey: "LCRestartTerminatedApp")
        }
    }

    /// M3: returns true when the merged defaults were written to
    /// disk, false when the write failed — callers stamp their
    /// seed flags only on true, so a failed seed retries on the
    /// next launch instead of being forgotten.
    private static func seedSideStoreDefaults() -> Bool {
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

            // W9: a key under an active user override is NOT the
            // seed's to rewrite — the .v2 migration re-running this
            // merge used to silently revert e.g. a repair-screen
            // server switch while the override store still claimed
            // the user's choice. Skip overridden keys, exactly as
            // the guard's verifyAndRepair honours them.
            let overrides = RafiSignOverrides.all()
            // On-Device Anisette OFF (SideStore issue #1693 repair step 1).
            if overrides["useOnDeviceAnisette"] == nil { defaults["useOnDeviceAnisette"] = false }
            // Auto-rotation OFF: always start from the selected server.
            if overrides["disableAnisetteRotation"] == nil { defaults["disableAnisetteRotation"] = true }
            // Selected anisette server: "SideStore (New)".
            if overrides["menuAnisetteURL"] == nil { defaults["menuAnisetteURL"] = "https://new.ani.sidestore.io" }
            // Client-info override (SideStore issue #1761; modernised
            // 2.6.4): the a-Shell engine's MacBookPro18,3 / Mac OS X
            // 26.6 akd identity — "Mac OS X", not "macOS;". The old
            // 10.12.6 pin is itself rejected by Apple now. Single
            // source of truth: RafiSignSettingsGuard's pins.
            if overrides["customAnisetteClientInfo"] == nil {
                defaults["customAnisetteClientInfo"] = RafiSignSettingsGuard.pinnedClientInfo
                defaults["customAnisetteUserAgent"] = RafiSignSettingsGuard.pinnedUserAgent
            }
            // Refresh machinery on (also SideStore's registered defaults;
            // written explicitly so they persist in the guest domain).
            if overrides["isBackgroundRefreshEnabled"] == nil { defaults["isBackgroundRefreshEnabled"] = true }
            if overrides["isBackgroundServiceEnabled"] == nil { defaults["isBackgroundServiceEnabled"] = true }
            // LocalDevVPN loopback transport.
            if overrides["useLocalVPN"] == nil { defaults["useLocalVPN"] = true }

            let data = try PropertyListSerialization.data(fromPropertyList: defaults, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
            return true
        } catch {
            NSLog("[RafiSign] Failed to seed SideStore defaults: \(error)")
            return false
        }
    }
}
