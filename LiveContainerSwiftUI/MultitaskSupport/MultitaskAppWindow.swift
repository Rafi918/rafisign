//
//  MultitaskAppWindow.swift
//  LiveContainer
//
//  Created by s s on 2025/5/17.
//
import SwiftUI

@available(iOS 16.1, *)
struct MultitaskAppInfo {
    var displayName: String
    var dataUUID: String
    var bundleId: String
    
    init(displayName: String, dataUUID: String, bundleId: String) {
        self.displayName = displayName
        self.dataUUID = dataUUID
        self.bundleId = bundleId
    }
}

@available(iOS 16.1, *)
@objc class MultitaskWindowManager: NSObject {
    @Environment(\.openWindow) static var openWindow
    static var appDict: [String: MultitaskAppInfo] = [:]
    
    @objc class func openAppWindow(displayName: String, dataUUID: String, bundleId: String, pidCallback: ((NSNumber, Error?) -> Void)?) {
        DataManager.shared.model.enableMultipleWindow = true
        DataManager.shared.model.pidCallback = pidCallback
        appDict[dataUUID] = MultitaskAppInfo(displayName: displayName, dataUUID: dataUUID, bundleId: bundleId)
        openWindow(id: "appView", value: dataUUID)
    }
    
    @objc class func openExistingAppWindow(dataUUID: String) -> Bool {
        for a in appDict {
            if a.value.dataUUID == dataUUID {
                openWindow(id: "appView", value: a.key)
                return true
            }
        }
        return false
    }
}

@available(iOS 16.1, *)
struct AppSceneViewSwiftUI: UIViewControllerRepresentable {
    @Binding var show: Bool
    // RafiSign batch 2 (pass 2b): set ONLY by the coordinator's exit
    // callback, so the parent view can tell a genuine guest
    // self-exit apart from the other paths that clear show (scene
    // disconnect, caps eviction).
    @Binding var guestExited: Bool
    let bundleId: String
    let dataUUID: String
    let initSize: CGSize
    let onAppInitialize: (Int32, Error?) -> Void
    
    class Coordinator: NSObject, AppSceneViewControllerDelegate {
        let onExit: () -> Void
        let onAppInitialize: (Int32, Error?) -> Void
        init(onAppInitialize: @escaping (Int32, Error?) -> Void, onExit: @escaping () -> Void) {
            self.onAppInitialize = onAppInitialize
            self.onExit = onExit
        }
        
        func appSceneVCAppDidExit(_: AppSceneViewController!) {
            onExit()
        }
        
        func appSceneVC(_ vc: AppSceneViewController!, didInitializeWithError error: (any Error)!) {
            DispatchQueue.main.async {
                (vc.view.window?.windowScene?.statusBarManager as? LCStatusBarManager)?.nativeWindowViewController = vc
            }
            onAppInitialize(vc.pid, error)
        }
        
        func appSceneVCWillActivateScene(_ vc: AppSceneViewController!) {
            vc.updateSettings { settings in
                guard let settings else { return }
                let defaultInsets = vc.view.window?.safeAreaInsets ?? .zero
                settings.peripheryInsets = defaultInsets
                settings.safeAreaInsetsPortrait = defaultInsets
                settings.deviceOrientation = UIDevice.current.orientation
                settings.setInterfaceOrientation(UIApplication.shared.statusBarOrientation)
                if(settings.interfaceOrientation().isLandscape) {
                    settings.setFrame(CGRect(x: 0, y: 0, width: vc.view.frame.size.height, height: vc.view.frame.size.width))
                } else {
                    settings.setFrame(CGRect(x: 0, y: 0, width: vc.view.frame.size.width, height: vc.view.frame.size.height))
                }
            }
            // fix live resize
            vc.contentView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        
        func appSceneVC(_ vc: AppSceneViewController!, didUpdateFrom settings: UIMutableApplicationSceneSettings!, transitionContext context: Any!, lifecycleActionType actionType: UInt32) {
            settings.interruptionPolicy = 0
            //settings.peripheryInsets = vc.view.window?.safeAreaInsets ?? .zero
            vc.presenter.scene.updateSettings(settings, withTransitionContext: context, completion: nil)
            // Not sure what actionType 2 is, but it's only set when this scene enters foreground, so we can pass URL scheme here
            if actionType == 2, let launchUrl = UserDefaults.standard.string(forKey: "launchAppUrlScheme") {
                UserDefaults.standard.removeObject(forKey: "launchAppUrlScheme")
                vc.openURLScheme(launchUrl)
            }
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(onAppInitialize: onAppInitialize, onExit: {
            // RafiSign batch 2 (W4): a clean exit frees the guest's
            // multitask ledger slot — without this the ledger only
            // ever grew, and every leftover was later presumed jetsam.
            RafiSignMultitaskCaps.noteExited(dataUUID: dataUUID)
            // Pass 2b: mark WHY show is clearing — this callback is
            // the one path that means the guest ended itself.
            guestExited = true
            show = false
        })
    }
    
    func makeUIViewController(context: Context) -> UIViewController {
        return AppSceneViewController(bundleId: bundleId, dataUUID: dataUUID, delegate: context.coordinator)
    }
    
    func updateUIViewController(_ vc: UIViewController, context _: Context) {
        if let vc = vc as? AppSceneViewController {
            if !show {
                vc.terminate()
            }
        }
    }

    static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: Coordinator) {
        // RafiSign batch 2 (B2-10): updateUIViewController is not
        // guaranteed to run before the representable leaves the
        // hierarchy, so a guest whose window was removed by a
        // re-render (close, cap eviction) could keep running with
        // no window. Terminate here, where removal is certain —
        // and thanks to the launch-cancellation flag this also
        // cancels a start that is still in flight. For an
        // already-dead guest terminate() is a no-op.
        (uiViewController as? AppSceneViewController)?.terminate()
    }
}

@available(iOS 16.1, *)
struct MultitaskAppWindow: View {
    @State var show = true
    @State var pid = 0
    @State var appInfo: MultitaskAppInfo? = nil
    @State var errorMessage: String? = nil
    @State private var hasScheduledAutoClose = false
    @State private var didRequestManualClose = false
    // RafiSign batch 2 (pass 2b): true only when the guest process
    // itself exited (see AppSceneViewSwiftUI.guestExited).
    @State private var guestDidExit = false
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @Environment(\.openWindow) var openWindow
    @AppStorage("LCMultitaskMode", store: LCUtils.appGroupUserDefault) var multitaskMode: MultitaskMode = .virtualWindow
    @AppStorage("LCSkipTerminatedScreen", store: LCUtils.appGroupUserDefault) var skipTerminatedScreen = false
    let pub = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)
    init(id: String) {
        guard let appInfo = MultitaskWindowManager.appDict[id] else {
            return
        }
        _appInfo = State(initialValue: appInfo)
    }
    
    var body: some View {
        let isVirtualWindowMode = multitaskMode == .virtualWindow
        if show, let appInfo {
            GeometryReader { geometry in
                AppSceneViewSwiftUI(show: $show, guestExited: $guestDidExit, bundleId: appInfo.bundleId, dataUUID: appInfo.dataUUID, initSize: geometry.size,
                                    onAppInitialize: { pid, error in
                    DispatchQueue.main.async {
                        if error == nil {
                            self.pid = Int(pid)
                        } else {
                            self.errorMessage = error?.localizedDescription
                        }
                        DataManager.shared.model.pidCallback?(NSNumber(value: pid), error)
                        DataManager.shared.model.pidCallback = nil
                    }
                })
                .background(.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea(.all, edges: .all)
            .navigationTitle(Text("\(appInfo.displayName) - \(String(pid))"))
            .onReceive(pub) { out in
                if let scene1 = sceneDelegate.window?.windowScene, let scene2 = out.object as? UIWindowScene, scene1 == scene2 {
                    // RafiSign batch 2 (W4): scene disconnect is also
                    // a clean exit for the multitask ledger.
                    RafiSignMultitaskCaps.noteExited(dataUUID: appInfo.dataUUID)
                    show = false
                }
            }
            // RafiSign batch 1 (SS2.8.8): cap eviction - the caps
            // engine posts this with the dataUUID to close; show=false
            // terminates the scene through the existing path above.
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("RafiSignEvictMultitaskGuest"))) { note in
                if (note.userInfo?["dataUUID"] as? String) == appInfo.dataUUID {
                    show = false
                }
            }
            
        } else if skipTerminatedScreen, appInfo != nil {
            // RafiSign batch 2 (pass 2b): this branch used to require
            // virtual-window mode, so under the native-window default
            // (B2-13) a self-exiting guest fell through to the
            // terminated label with no auto-relaunch — the B2-9 cure
            // never reached native mode. Native scenes now take the
            // branch too: the scene destroys itself and the manager
            // relaunches, exactly as in virtual mode. The body below
            // is the pre-pass one untouched except for the relaunch
            // condition; only the relaunch is gated per mode. In
            // native mode a relaunch requires guestDidExit, because
            // show also clears on a scene disconnect (the user
            // swiped the card away — a manual close) and on a caps
            // eviction, and neither is the guest asking to return.
            Color.clear
                .ignoresSafeArea(.all, edges: .all)
                .onAppear {
                    guard !didRequestManualClose else { return }
                    // Pass 2b: virtual mode relaunches on any
                    // show=false, as before. Native mode relaunches
                    // only on a genuine guest self-exit (guestDidExit)
                    // — a scene disconnect or caps eviction also
                    // clears show but is not the guest returning.
                    if isVirtualWindowMode || guestDidExit, let appInfo {
                        MultitaskRelaunchManager.scheduleRelaunchIfNeeded(bundleId: appInfo.bundleId, dataUUID: appInfo.dataUUID, isManualTermination: false)
                    }
                    if !hasScheduledAutoClose {
                        hasScheduledAutoClose = true
                        DispatchQueue.main.async {
                            requestSceneDestruction(isManual: false)
                        }
                    }
                }
        } else {
            VStack {
                Text("lc.multitaskAppWindow.appTerminated".loc)
                    .font(.largeTitle)
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(.body, design: .monospaced))
                    Button("lc.common.copy".loc) {
                        UIPasteboard.general.string = errorMessage
                        requestSceneDestruction(isManual: true)
                    }
                    .buttonStyle(.bordered)
                }
                Button("lc.common.close".loc) {
                    requestSceneDestruction(isManual: true)
                }
                .buttonStyle(.bordered)
            }.onAppear {
                // appInfo == nil indicates this is the first scene opened in this launch. We don't want this so we open lc's main scene and close this view
                // however lc's main view may already be starting in another scene so we wait a bit before opening the main view
                // also we have to keep the view open for a little bit otherwise lc will be killed by iOS
                if appInfo == nil {
                    if DataManager.shared.model.mainWindowOpened {
                        requestSceneDestruction()
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            if !DataManager.shared.model.mainWindowOpened {
                                openWindow(id: "Main")
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                requestSceneDestruction()
                            }
                        }
                    }
                }
            }
        }
    }
    
    private func requestSceneDestruction(isManual: Bool = false) {
        if isManual {
            didRequestManualClose = true
        }
        guard let session = sceneDelegate.window?.windowScene?.session else { return }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { error in
            print(error)
        }
    }
}

@objcMembers
class MultitaskRelaunchManager: NSObject {
    private static var pendingKeys: Set<String> = []
    private static let pendingLock = NSLock()
    
    static func scheduleRelaunchIfNeeded(bundleId: String, dataUUID: String, isManualTermination: Bool) {
        let defaults = LCUtils.appGroupUserDefault
        // RafiSign batch 2 (pass 2b): the virtualWindow-only mode
        // guard is gone — native scenes relaunch through this same
        // manager, and relaunchApp's runApp routes by whatever mode
        // is current when the relaunch fires.
        guard defaults.bool(forKey: "LCSkipTerminatedScreen"),
              defaults.bool(forKey: "LCRestartTerminatedApp"),
              !isManualTermination else { return }

        let key = "\(bundleId)#\(dataUUID)"
        guard markPendingIfNeeded(key: key) else { return }

        // Pass 2b: the shared bound. One stamp per committed
        // automatic relaunch, whichever mode asked for it.
        guard claimRelaunchSlot(bundleId: bundleId) else {
            clearPending(key: key)
            RafiSignHistory.record(kind: "auto-relaunch", outcome: "refused",
                                   detail: "bound reached for \(bundleId): \(relaunchMaxPerWindow) auto-relaunches within \(Int(relaunchWindow / 60)) min; guest left closed")
            return
        }

        Task {
            defer { clearPending(key: key) }
            try? await Task.sleep(nanoseconds: 500_000_000)
            await relaunchApp(bundleId: bundleId, dataUUID: dataUUID)
        }
    }

    // MARK: - RafiSign batch 2 (pass 2b): shared auto-relaunch bound

    /// One ledger for BOTH window modes, keyed by the bundle id this
    /// manager is called with (the guest's relative bundle path —
    /// the same string lookupAppModel matches on). At most
    /// `relaunchMaxPerWindow` automatic relaunches inside any
    /// `relaunchWindow` seconds; beyond that the guest stays closed
    /// and the refusal is recorded in the repair history. A guest
    /// that restarts itself once (YTLite's first-run self-restart)
    /// is unaffected; a crash loop is not resurrected forever —
    /// previously there was no attempt counter at all. Manual
    /// launches clear the ledger via noteManualLaunch, called from
    /// LCAppModel.runApp for every launch that is not this
    /// manager's own.
    private static let relaunchLedgerKeyPrefix = "RafiSignAutoRelaunchLedger."
    private static let relaunchWindow: TimeInterval = 600
    private static let relaunchMaxPerWindow = 2
    private static let ledgerLock = NSLock()

    private static func ledgerKey(bundleId: String) -> String {
        relaunchLedgerKeyPrefix + bundleId
    }

    /// Stamps one automatic relaunch for the app and returns true,
    /// or returns false (stamping nothing) when the bound is hit.
    /// Stamps older than the window are pruned on every call.
    private static func claimRelaunchSlot(bundleId: String) -> Bool {
        ledgerLock.lock()
        defer { ledgerLock.unlock() }
        let defaults = LCUtils.appGroupUserDefault
        let key = ledgerKey(bundleId: bundleId)
        let cutoff = Date().timeIntervalSince1970 - relaunchWindow
        var stamps = (defaults.array(forKey: key) ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }.filter { $0 > cutoff }
        guard stamps.count < relaunchMaxPerWindow else { return false }
        stamps.append(Date().timeIntervalSince1970)
        defaults.set(stamps, forKey: key)
        return true
    }

    /// A manual launch resets the app's bound: a launch the user
    /// asked for is always allowed, and earlier automatic relaunches
    /// stop counting against the app.
    static func noteManualLaunch(bundleId: String) {
        ledgerLock.lock()
        defer { ledgerLock.unlock() }
        LCUtils.appGroupUserDefault.removeObject(forKey: ledgerKey(bundleId: bundleId))
    }
    
    private static func markPendingIfNeeded(key: String) -> Bool {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        if pendingKeys.contains(key) {
            return false
        }
        pendingKeys.insert(key)
        return true
    }
    
    private static func clearPending(key: String) {
        pendingLock.lock()
        pendingKeys.remove(key)
        pendingLock.unlock()
    }
    
    private static func relaunchApp(bundleId: String, dataUUID: String) async {
        guard let appModel = await MainActor.run(body: { lookupAppModel(bundleId: bundleId) }),
              appModel.appInfo.lastLaunched.distance(to: .now) > 2
        else {
            return
        }
        
        do {
            try await appModel.runApp(multitask: true, containerFolderName: dataUUID, isAutoRelaunch: true)
        } catch {
            print("Failed to restart \(bundleId): \(error)")
        }
    }
    
    @MainActor private static func lookupAppModel(bundleId: String) -> LCAppModel? {
        let sharedModel = DataManager.shared.model
        if let app = sharedModel.apps.first(where: { $0.appInfo.relativeBundlePath == bundleId }) {
            return app
        }
        return sharedModel.hiddenApps.first(where: { $0.appInfo.relativeBundlePath == bundleId })
    }
}
