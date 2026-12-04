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
    // RafiSign fix wave (F1.1): set ONLY by the parent view's
    // explicit-close paths (scene disconnect = user swiped the card
    // away, caps eviction). updateUIViewController and
    // dismantleUIViewController terminate the guest only when this
    // is true — show == false alone no longer kills the process.
    @Binding var closeRequested: Bool
    let bundleId: String
    let dataUUID: String
    let initSize: CGSize
    let onAppInitialize: (Int32, Error?) -> Void

    class Coordinator: NSObject, AppSceneViewControllerDelegate {
        let onExit: () -> Void
        let onAppInitialize: (Int32, Error?) -> Void
        // RafiSign fix wave (F1.1/F2.2/F3.1): the coordinator keeps
        // the bundle id (per-app gates), the explicit-close binding
        // (read by dismantleUIViewController), and a weak ref to
        // its view controller (PiP entry point + orientation
        // forwarding target).
        let bundleId: String
        let dataUUID: String
        var closeRequested: Binding<Bool>?
        weak var appSceneVC: AppSceneViewController?
        private var isObservingOrientation = false
        init(bundleId: String, dataUUID: String, onAppInitialize: @escaping (Int32, Error?) -> Void, onExit: @escaping () -> Void) {
            self.bundleId = bundleId
            self.dataUUID = dataUUID
            self.onAppInitialize = onAppInitialize
            self.onExit = onExit
        }

        deinit {
            if isObservingOrientation {
                NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
            }
        }

        func appSceneVCAppDidExit(_ vc: AppSceneViewController!) {
            // RafiSign consolidated cure (H1), mirror of B2-10
            // (DecoratedAppSceneViewController.m): if this guest's
            // scene is in PiP, stop PiP first — otherwise the
            // frozen PiP window outlives the guest and its window,
            // and PiPManager keeps retaining the dead controller.
            if let vc, PiPManager.shared!.isPiP(withVC: vc) {
                PiPManager.shared!.stopPiP()
            }
            onExit()
        }

        func appSceneVC(_ vc: AppSceneViewController!, didInitializeWithError error: (any Error)!) {
            appSceneVC = vc
            // RafiSign playkill round-2 fix (item 1a): a launch-stage
            // error arriving here with no death cause recorded is
            // the init-error path (extensionWithIdentifier failed
            // inside init, which returns nil after this callback).
            // The nil-identifier branch stamps its own cause before
            // calling here, and the interruption funnel stamps its
            // cause before its error callback, so the cause==nil
            // gate leaves exactly one history record per failure.
            if let error, AppSceneViewController.rsDeathCause(forBundleId: bundleId) == nil {
                AppSceneViewController.rsRecordDeathCause("launch-failed", forBundleId: bundleId)
                let nsError = error as NSError
                RafiSignHistory.record(kind: "guest-launch", outcome: "failed",
                                       detail: "\(bundleId): launch failed before the guest started (\(nsError.domain) \(nsError.code): \(nsError.localizedDescription))")
            }
            DispatchQueue.main.async {
                (vc.view.window?.windowScene?.statusBarManager as? LCStatusBarManager)?.nativeWindowViewController = vc
            }
            onAppInitialize(vc.pid, error)
        }

        func appSceneVCWillActivateScene(_ vc: AppSceneViewController!) {
            appSceneVC = vc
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
            // RafiSign fix wave (F3.1): follow device rotation for
            // this native scene from now on.
            startObservingOrientationIfNeeded()
            forwardOrientation()
            // RafiSign 2.5.0 (Wave B, round-5 §5.2 Option 1):
            // foreground arbitration. This guest is taking the
            // foreground, so every other live native guest yields
            // it — through the F1.3-as-cured detach (bookkeeping +
            // observer-removal shield), never a raw foreground=NO
            // settings push: that push is what made guests
            // suspendable with unmarked file locks (the DEAD10CC
            // kills). Exactly one guest carries the foreground at
            // a time; the yielded guests keep running behind their
            // shields and reattach in place on return.
            RafiSignGuestArbitration.detachOtherGuests(except: vc)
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

        // MARK: - RafiSign fix wave (F2.2): native PiP entry point

        /// Starts the synthetic PiP for this native guest. Called by
        /// the PiP button overlaid on the native scene in
        /// MultitaskAppWindow and by SceneDelegate's auto-PiP-on-exit
        /// (through AppSceneViewController's registry + PiPManager
        /// directly). PiPManager drives this coordinator back through
        /// the LCPiPWindowControlling conformance below.
        func startPiP() {
            guard let vc = appSceneVC, vc.isAppRunning else { return }
            PiPManager.shared!.startPiP(withVC: vc)
        }

        // MARK: - RafiSign fix wave (F3.1): device-orientation forwarding

        private func startObservingOrientationIfNeeded() {
            guard !isObservingOrientation else { return }
            isObservingOrientation = true
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            NotificationCenter.default.addObserver(self, selector: #selector(deviceOrientationDidChange), name: UIDevice.orientationDidChangeNotification, object: nil)
        }

        @objc private func deviceOrientationDidChange() {
            forwardOrientation()
        }

        /// RafiSign 2.5.2: the guest itself asked for an orientation
        /// — its own fullscreen button, arriving through the
        /// scene's client settings (see AppSceneViewController's
        /// FBScene observer). The request becomes the target of the
        /// same push forwardOrientation() makes, still bounded by
        /// the per-app orientation lock.
        func appSceneVC(_ vc: AppSceneViewController!, guestDidRequestInterfaceOrientation orientation: UIInterfaceOrientation) {
            forwardOrientation(guestRequested: orientation)
        }

        /// Forwards an orientation to this guest. The per-app
        /// orientation lock (LCOrientationLock, previously dead in
        /// multitask mode because the guest-side hooks skip
        /// LiveProcess) is honoured here, host-side: Landscape
        /// forces landscape, Portrait never rotates, Disabled
        /// follows the device — or, for a guest-initiated request,
        /// the guest.
        func forwardOrientation() {
            forwardOrientation(guestRequested: nil)
        }

        private func forwardOrientation(guestRequested: UIInterfaceOrientation?) {
            guard let vc = appSceneVC, vc.isAppRunning, !vc.isDetached,
                  let windowScene = vc.view.window?.windowScene else { return }
            let lock = MultitaskRelaunchManager.lookupAppModelOnMainThread(bundleId: bundleId)?.appInfo.orientationLock ?? .Disabled
            let target: UIInterfaceOrientationMask
            let targetOrientation: UIInterfaceOrientation
            if let guestRequested, guestRequested != .unknown {
                switch lock {
                case .Landscape:
                    target = .landscape
                    targetOrientation = .landscapeRight
                case .Portrait:
                    target = .portrait
                    targetOrientation = .portrait
                default:
                    target = guestRequested.isLandscape ? .landscape : .portrait
                    targetOrientation = guestRequested
                }
            } else {
                switch lock {
                case .Landscape:
                    target = .landscape
                case .Portrait:
                    target = .portrait
                default:
                    let device = UIDevice.current.orientation
                    guard device.isLandscape || device.isPortrait else { return }
                    target = device.isLandscape ? .landscape : .portrait
                }
                if target == .landscape {
                    // UIDeviceOrientation.landscapeLeft is the
                    // interface's landscapeRight (the device turns
                    // one way, the interface the other); with the
                    // device flat or portrait (a lock-forced
                    // landscape) the fallback is landscapeLeft.
                    targetOrientation = UIDevice.current.orientation == .landscapeLeft ? .landscapeRight : .landscapeLeft
                } else {
                    targetOrientation = .portrait
                }
            }
            // RafiSign 2.5.2: the driver is now a DIRECT push of the
            // target into the guest's FBScene settings — the same
            // updateSettings push appSceneVCWillActivateScene makes
            // — because the geometry request below does not rotate
            // a SwiftUI WindowGroup scene on iPhone (investigation
            // §2.1: the request was issued for two releases while
            // the scene stayed portrait, and its failure was
            // print-only). The frame is normalized from the view's
            // size, so the push is right whether or not the host
            // scene has already rotated. The old trailing
            // updateFrame re-send is gone: it re-derives
            // interfaceOrientation from the host scene — still
            // portrait exactly when it matters — and would have
            // undone this push.
            vc.updateSettings { settings in
                guard let settings else { return }
                settings.deviceOrientation = UIDevice.current.orientation
                settings.setInterfaceOrientation(targetOrientation)
                let viewSize = vc.view.frame.size
                let longSide = max(viewSize.width, viewSize.height)
                let shortSide = min(viewSize.width, viewSize.height)
                if targetOrientation.isLandscape {
                    settings.setFrame(CGRect(x: 0, y: 0, width: longSide, height: shortSide))
                } else {
                    settings.setFrame(CGRect(x: 0, y: 0, width: shortSide, height: longSide))
                }
            }
            // The geometry request stays on as an accelerator only:
            // when it works, the host scene itself rotates and
            // everything downstream (status bar, host chrome)
            // follows. Its failures are recorded now, not printed —
            // a diagnostic export can finally show them.
            if windowScene.interfaceOrientation.isLandscape != (target == .landscape) {
                windowScene.requestGeometryUpdate(UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: target)) { error in
                    RafiSignHistory.record(kind: "guest-orientation", outcome: "geometry-request-failed",
                                           detail: "\(self.bundleId): geometry update to \(target == .landscape ? "landscape" : "portrait") failed: \(error.localizedDescription)")
                }
            }
        }
    }

    // RafiSign fix wave (F2.2): live coordinators by dataUUID, so
    // the window view's PiP button can reach its own scene's
    // coordinator. Registered in makeCoordinator, removed in
    // dismantleUIViewController.
    private static var coordinatorsByDataUUID: [String: Coordinator] = [:]

    static func requestPiP(dataUUID: String) {
        coordinatorsByDataUUID[dataUUID]?.startPiP()
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(bundleId: bundleId, dataUUID: dataUUID, onAppInitialize: onAppInitialize, onExit: {
            // RafiSign fix wave (F1.4): if the view controller did
            // not already record a death cause (a foreground or
            // backgrounded interruption records its own), this exit
            // is the guest ending itself.
            if AppSceneViewController.rsDeathCause(forBundleId: bundleId) == nil {
                AppSceneViewController.rsRecordDeathCause("self-exit", forBundleId: bundleId)
            }
            // RafiSign batch 2 (W4): a clean exit frees the guest's
            // multitask ledger slot — without this the ledger only
            // ever grew, and every leftover was later presumed jetsam.
            RafiSignMultitaskCaps.noteExited(dataUUID: dataUUID)
            // Pass 2b: mark WHY show is clearing — this callback is
            // the one path that means the guest ended itself.
            guestExited = true
            show = false
        })
        coordinator.closeRequested = $closeRequested
        AppSceneViewSwiftUI.coordinatorsByDataUUID[dataUUID] = coordinator
        return coordinator
    }

    func makeUIViewController(context: Context) -> UIViewController {
        // RafiSign 2.5.1 (W1 ⑤): contained construction. The ObjC
        // factory converts any NSException raised inside the guest
        // scene init into the recorded launch-failure delivery
        // (death-cause stamp + history record + the coordinator's
        // error callback, which drives this window's error screen
        // and the pid callback) and returns nil; a blank controller
        // then hosts the window while the parent presents the
        // failure. The host never dies from a guest's bad data.
        // This also retires a latent trap in the old shape: init's
        // own delegate-error paths return nil, and returning that
        // nil through this non-optional signature force-unwrapped
        // it.
        if let vc = AppSceneViewController.rsCreateContained(withBundleId: bundleId, dataUUID: dataUUID, delegate: context.coordinator) {
            return vc
        }
        return UIViewController()
    }

    func updateUIViewController(_ vc: UIViewController, context _: Context) {
        if let vc = vc as? AppSceneViewController {
            // RafiSign fix wave (F1.1): terminate ONLY on an
            // explicit close. show == false also happens for a
            // guest self-exit (process already dead — terminate is
            // a no-op there) and must never be the sole reason to
            // kill a guest that is merely detached or re-rendered.
            if !show, closeRequested {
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
        // RafiSign fix wave (F1.1): the termination now requires
        // the explicit-close signal (carried on the coordinator,
        // because dismantle can run without a final
        // updateUIViewController). The B2-10 cases are preserved:
        // both explicit-close paths in MultitaskAppWindow (scene
        // disconnect, caps eviction) set closeRequested before
        // clearing show.
        if coordinator.closeRequested?.wrappedValue == true {
            (uiViewController as? AppSceneViewController)?.terminate()
        } else if let vc = uiViewController as? AppSceneViewController, vc.isNativeWindow,
                  AppSceneViewController.rsDeathCause(forBundleId: coordinator.bundleId) == nil {
            // RafiSign playkill round-2 fix (items 1b + 2): the
            // system dismantled this native guest's window with no
            // explicit close and no recorded exit — the silent
            // teardown fingerprint (the iOS 27.2 native-scene
            // invalidation class, upstream #1741). Record it
            // (death cause + history), then route the controller
            // through the normal termination cleanup so the exit
            // delegate frees the multitask ledger slot and drives
            // the terminated screen / bounded auto-relaunch
            // machinery, instead of the guest vanishing with a
            // poisoned ledger and cause=- in the export.
            // terminate() first mirrors the explicit-close branch
            // above: removal is certain here, so a still-living
            // guest process — or a launch still in flight, via the
            // B2-10 cancellation flag — must not be left running
            // invisibly behind a window that no longer exists.
            // The cause==nil gate keeps every processed exit
            // (self-exit, interruption, manual close, eviction,
            // launch failure) out of this road: those stamp first.
            AppSceneViewController.rsRecordDeathCause("teardown-unrecorded", forBundleId: coordinator.bundleId)
            RafiSignHistory.record(kind: "guest-death", outcome: "info",
                                   detail: "\(coordinator.bundleId): native window dismantled by the system with no recorded exit; routed through termination cleanup")
            vc.terminate()
            vc.appTerminationCleanUp()
        }
        // RafiSign fix wave (F2.2): leave the coordinator registry.
        if AppSceneViewSwiftUI.coordinatorsByDataUUID[coordinator.dataUUID] === coordinator {
            AppSceneViewSwiftUI.coordinatorsByDataUUID.removeValue(forKey: coordinator.dataUUID)
        }
    }
}

// RafiSign fix wave (F2.1): the native scene's PiP window surface.
// PiPManager calls these instead of casting the delegate to the
// decorated view controller. Native "minimize" backgrounds the
// guest scene through its settings (the PiP window itself is
// system-owned and stays on screen); WillStart calls this BEFORE
// PiPManager freezes scene updates, and WillStop unfreezes first,
// so both pushes land. updateVerticalConstraints is the native
// equivalent of the decorated window's constraint refresh:
// re-activate the scene so frame/orientation/insets are re-sent.
@available(iOS 16.1, *)
extension AppSceneViewSwiftUI.Coordinator: LCPiPWindowControlling {
    func minimizeWindowPiP() {
        appSceneVC?.updateSettings { settings in
            // The scene-settings `foreground` property is NOT
            // visible to Swift as a property (see fixwave-build15-fix.md):
            // its getter collides with the superclass category's
            // isForeground method, so the property is dropped from
            // the Swift surface. setForeground: is declared as a
            // plain method on this exact class (UIKitPrivate+
            // MultitaskSupport.h:177) and imports as a method —
            // the same message the ObjC writes send
            // (AppSceneViewController.m:125/146/278).
            settings?.setForeground(false)
        }
    }

    func unminimizeWindowPiP() {
        appSceneVC?.updateSettings { settings in
            settings?.setForeground(true)
            settings?.deactivationReasons = 0
        }
    }

    func updateVerticalConstraints() {
        if let vc = appSceneVC {
            appSceneVCWillActivateScene(vc)
        }
    }
}

// RafiSign 2.5.0 (Wave B, round-5 §5.2 Option 1): foreground
// arbitration for native guests. Exactly one live native guest
// holds the foreground at a time; the yield mechanism is the
// F1.3-as-cured detach (bookkeeping + the observer-removal /
// foreground-snap shield inside setBackgroundNotificationEnabled:),
// never a raw foreground=NO settings push — that push is what
// made guests suspendable with unmarked file locks (DEAD10CC).
// Road-agnostic by construction: it drives AppSceneViewController
// state only, so FBSceneManager (legacy, iOS 27+) and hosting
// (18–26) scenes arbitrate identically. Virtual windows are out
// of scope — their foreground is the dock's z-order, and several
// virtual guests are legitimately visible at once.
@available(iOS 16.1, *)
enum RafiSignGuestArbitration {
    /// Called when one native guest activates (setup, reattach,
    /// PiP unminimize): every other live native guest detaches.
    static func detachOtherGuests(except foregroundVC: AppSceneViewController) {
        guard foregroundVC.isNativeWindow else { return }
        for vc in AppSceneViewController.liveGuestViewControllers() {
            guard vc !== foregroundVC, vc.isNativeWindow, vc.isAppRunning, !vc.isDetached else { continue }
            vc.detachForBackground()
        }
    }

    /// Scene-level twin, called by SceneDelegate when a scene
    /// comes to the foreground: guests hosted in OTHER scenes
    /// yield. This is the path that covers the host's own UI
    /// scene, whose foregrounding activates no guest at all —
    /// while the user is in the host UI, every guest sits
    /// detached behind its shield, alive.
    static func detachGuests(outside scene: UIWindowScene?) {
        for vc in AppSceneViewController.liveGuestViewControllers() {
            guard vc.isNativeWindow, vc.isAppRunning, !vc.isDetached else { continue }
            if let scene, vc.view.window?.windowScene == scene { continue }
            vc.detachForBackground()
        }
    }
}

// RafiSign 2.5.0 (Wave B, round-5 §5.2 Option 1): the in-host
// guest switcher — the surface native mode never had (switching
// was the system scene switcher only, and the dock is
// virtual-only). One sheet, two doors: the button overlaid on a
// running native guest's scene (MultitaskAppWindow) and the
// apps-list header (RafiSignHomeViews). Rows come from the live
// view-controller registry, never the caps ledger, so a row is
// always a guest that provably exists right now. Switching goes
// through the same bring-existing path LCAppModel uses (native
// window first, dock second); the activation that follows runs
// the arbitration above, so the guest being left yields through
// detach instead of being killed or left claiming the foreground.
@available(iOS 16.1, *)
struct RafiSignGuestSwitcherView: View {
    /// The guest this sheet is presented over (nil from the host
    /// UI); its row is marked and not tappable.
    let currentDataUUID: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var tick = 0

    private struct Row: Identifiable {
        var id: String { dataUUID }
        let dataUUID: String
        let name: String
        let icon: UIImage?
        let stateText: String
        let isCurrent: Bool
        let isNative: Bool
    }

    private var rows: [Row] {
        _ = tick // re-read the live registry on every refresh tick
        return AppSceneViewController.liveGuestViewControllers()
            .filter { $0.isAppRunning }
            .map { vc in
                let model = MultitaskRelaunchManager.lookupAppModelOnMainThread(bundleId: vc.bundleId)
                let state: String
                if PiPManager.shared!.isPiP(withVC: vc) {
                    state = "بنافذة عائمة"
                } else if vc.isDetached {
                    state = "بالخلفية — محفوظ"
                } else {
                    state = "بالواجهة"
                }
                return Row(dataUUID: vc.dataUUID,
                           // W5/A1: a clone reads as a copy here
                           // too («YouTube — نسخة 1»), not a third
                           // identical «YouTube».
                           name: model.map {
                               RafiSignClones.presentationName(
                                   for: $0.appInfo,
                                   among: DataManager.shared.model.apps + DataManager.shared.model.hiddenApps)
                           } ?? MultitaskWindowManager.appDict[vc.dataUUID]?.displayName ?? vc.bundleId,
                           icon: model?.appInfo.iconIsDarkIcon(colorScheme == .dark),
                           stateText: state,
                           isCurrent: vc.dataUUID == currentDataUUID,
                           isNative: vc.isNativeWindow)
            }
            .sorted { $0.name < $1.name }
    }

    var body: some View {
        NavigationStack {
            Group {
                if rows.isEmpty {
                    Text("ما كو ضيوف شغالين هسه")
                        .foregroundStyle(.secondary)
                } else {
                    List(rows) { row in
                        // W5: the current guest's row used to be
                        // a DISABLED button — SwiftUI dims a
                        // disabled row's whole content, so the
                        // RUNNING guest in front of the user read
                        // as dead/greyed (the «شغّال» contrast
                        // complaint). Every row in this list is a
                        // live guest by construction (the registry
                        // filter above), so no row is ever dimmed:
                        // the current row is plain content at full
                        // primary contrast with a checkmark, the
                        // others stay tappable buttons.
                        if row.isCurrent {
                            rowContent(row)
                        } else {
                            Button {
                                switchTo(row)
                            } label: {
                                rowContent(row)
                            }
                        }
                    }
                }
            }
            .navigationTitle("بدّل بين الضيوف")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }
                }
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            tick += 1
        }
    }

    private func rowContent(_ row: Row) -> some View {
        HStack(spacing: 12) {
            if let icon = row.icon {
                IconImageView(icon: icon)
                    .frame(width: 38, height: 38)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .foregroundStyle(.primary)
                Text(row.isCurrent ? "هذا الضيف — \(row.stateText)" : row.stateText)
                    .font(.caption)
                    .foregroundStyle(row.isCurrent ? .primary : .secondary)
            }
            Spacer()
            if row.isCurrent {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            } else {
                Image(systemName: "chevron.forward")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func switchTo(_ row: Row) {
        // The bring-existing path from LCAppModel: native window
        // first, dock second. If neither knows the guest the row
        // stays — the registry said it was alive a moment ago, and
        // a vanished window is a no-op, not an error.
        if row.isNative {
            if !MultitaskWindowManager.openExistingAppWindow(dataUUID: row.dataUUID) {
                _ = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: row.dataUUID)
            }
        } else {
            _ = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: row.dataUUID)
        }
        dismiss()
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
    // RafiSign 2.5.0 (Wave B): guest-switcher sheet presentation.
    @State private var showGuestSwitcher = false
    // RafiSign 2.5.1 (W4): native-shell chrome auto-hide — the
    // overlaid PiP / switcher buttons are this shell's chrome
    // bar; they fade out on an idle timer so they never sit over
    // the guest's video, and any tap on the window brings them
    // back (the decorated shell's twin is rsChromeHidden in
    // DecoratedAppSceneViewController.m).
    @State private var chromeVisible = true
    @State private var chromeHideToken = 0
    // RafiSign batch 2 (pass 2b): true only when the guest process
    // itself exited (see AppSceneViewSwiftUI.guestExited).
    @State private var guestDidExit = false
    // RafiSign fix wave (F1.1): true only when THIS view initiated
    // an explicit close (scene disconnect, caps eviction). Gates
    // termination in AppSceneViewSwiftUI.
    @State private var closeRequested = false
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
                AppSceneViewSwiftUI(show: $show, guestExited: $guestDidExit, closeRequested: $closeRequested, bundleId: appInfo.bundleId, dataUUID: appInfo.dataUUID, initSize: geometry.size,
                                    onAppInitialize: { pid, error in
                    DispatchQueue.main.async {
                        if error == nil {
                            self.pid = Int(pid)
                            // RafiSign 2.5.0 (Wave B): feed the
                            // caps engine's pid registry — the
                            // generation sweep's provable-liveness
                            // probe for the next host generation.
                            RafiSignMultitaskCaps.notePid(Int(pid), dataUUID: appInfo.dataUUID)
                        } else {
                            self.errorMessage = error?.localizedDescription
                        }
                        DataManager.shared.model.pidCallback?(NSNumber(value: pid), error)
                        DataManager.shared.model.pidCallback = nil
                    }
                })
                // RafiSign 2.5.1 (W5, first frame): until the
                // guest process initialises (pid lands), the
                // scene surface renders nothing and this shell
                // showed a bare black rectangle for the whole
                // launch (~1–2 s on device). The background is
                // now an honest placeholder — the guest's icon
                // and name with an opening line — never a fake
                // frame: it states "opening", and the guest's
                // own first frame replaces it the moment the
                // scene presents. Error/terminated states keep
                // the plain black (their own surfaces speak).
                .background {
                    if pid == 0 && errorMessage == nil {
                        ZStack {
                            Color.black
                            VStack(spacing: 10) {
                                if let icon = MultitaskRelaunchManager.lookupAppModelOnMainThread(bundleId: appInfo.bundleId)?.appInfo.iconIsDarkIcon(false) {
                                    Image(uiImage: icon)
                                        .resizable().scaledToFit()
                                        .frame(width: 64, height: 64)
                                        .clipShape(RoundedRectangle(cornerRadius: 14))
                                }
                                Text(appInfo.displayName)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                ProgressView()
                                    .tint(.white)
                                Text("جاري فتح التطبيق")
                                    .font(.footnote)
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                        }
                    } else {
                        Color.black
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // RafiSign fix wave (F2.2): the native scene's PiP
                // action — upstream PiPManager was reachable only
                // from the virtual window's title menu. This button
                // is the MANUAL PiP entry for native guests and is
                // shown for every native scene; autoPiPOnExit does
                // NOT gate it. Since the C1 play-crash mitigation
                // that flag defaults OFF for every app, and it now
                // governs only the automatic start in
                // SceneDelegate.sceneWillResignActive — gating the
                // button on it silently deleted the native manual
                // PiP feature (deep audit, Decision 3). The
                // coordinator for this scene is reached through the
                // registry keyed by dataUUID.
                .overlay(alignment: .topTrailing) {
                    if !isVirtualWindowMode {
                        VStack(spacing: 10) {
                            Button {
                                revealChrome()
                                AppSceneViewSwiftUI.requestPiP(dataUUID: appInfo.dataUUID)
                            } label: {
                                Image(systemName: "pip.enter")
                                    .font(.system(size: 15, weight: .semibold))
                                    .padding(9)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            // RafiSign 2.5.0 (Wave B): the in-guest
                            // door to the guest switcher — the same
                            // sheet the apps-list header presents.
                            Button {
                                showGuestSwitcher = true
                            } label: {
                                Image(systemName: "rectangle.stack")
                                    .font(.system(size: 15, weight: .semibold))
                                    .padding(9)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                        }
                        .padding(.top, 52)
                        .padding(.trailing, 12)
                        // RafiSign 2.5.1 (W4): the auto-hide —
                        // faded chrome neither draws over the
                        // guest nor intercepts its touches.
                        .opacity(chromeVisible ? 1 : 0)
                        .allowsHitTesting(chromeVisible)
                        .animation(.easeInOut(duration: 0.25), value: chromeVisible)
                    }
                }
                // RafiSign 2.5.1 (W4): a tap anywhere on the guest
                // window reveals the chrome and restarts its idle
                // timer. Simultaneous, so the guest receives every
                // tap exactly as before.
                .simultaneousGesture(TapGesture().onEnded { revealChrome() })
                .onAppear { revealChrome() }
                .sheet(isPresented: $showGuestSwitcher) {
                    if !isVirtualWindowMode {
                        RafiSignGuestSwitcherView(currentDataUUID: appInfo.dataUUID)
                    }
                }
            }
            .ignoresSafeArea(.all, edges: .all)
            .navigationTitle(Text("\(appInfo.displayName) - \(String(pid))"))
            .onReceive(pub) { out in
                if let scene1 = sceneDelegate.window?.windowScene, let scene2 = out.object as? UIWindowScene, scene1 == scene2 {
                    // RafiSign batch 2 (W4): scene disconnect is also
                    // a clean exit for the multitask ledger.
                    RafiSignMultitaskCaps.noteExited(dataUUID: appInfo.dataUUID)
                    // RafiSign fix wave (F1.1/F1.4): swiping the
                    // scene's card away IS an explicit close — arm
                    // the close signal so the guest terminates, and
                    // record the death cause as manual.
                    AppSceneViewController.rsRecordDeathCause("manual", forBundleId: appInfo.bundleId)
                    closeRequested = true
                    show = false
                }
            }
            // RafiSign batch 1 (SS2.8.8): cap eviction - the caps
            // engine posts this with the dataUUID to close; show=false
            // terminates the scene through the existing path above.
            // RafiSign fix wave (F1.1/F1.4): eviction is also an
            // explicit close from the app's side — same arming.
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("RafiSignEvictMultitaskGuest"))) { note in
                if (note.userInfo?["dataUUID"] as? String) == appInfo.dataUUID {
                    AppSceneViewController.rsRecordDeathCause("manual", forBundleId: appInfo.bundleId)
                    closeRequested = true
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
                // RafiSign fix wave (F1.4): when the system stopped
                // the guest (an interruption, foreground or
                // backgrounded), say so plainly under the terminated
                // label — the generic label alone reads as if the
                // app failed. Shown when the relaunch bound was hit
                // or the terminated screen was not skipped.
                if let appInfo,
                   let cause = AppSceneViewController.rsDeathCause(forBundleId: appInfo.bundleId),
                   cause.hasPrefix("interruption") {
                    Text("rafisign.multitaskAppWindow.stoppedBySystem".loc)
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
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
    
    // RafiSign 2.5.1 (W4): show the native shell's chrome and
    // restart its 3-second idle hide. Token-guarded, the same
    // pattern as the decorated shell's rsScheduleChromeHide.
    private func revealChrome() {
        chromeVisible = true
        chromeHideToken += 1
        let token = chromeHideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if chromeHideToken == token {
                chromeVisible = false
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

        // RafiSign fix wave (F1.4): a relaunch after the system
        // stopped the guest while it was backgrounded is a
        // RECOVERY, and the repair history says so — the death is
        // not silently papered over as if nothing happened.
        // Fix wave audit C1: AppSceneViewController is
        // API_AVAILABLE(ios(16.0)) while this manager compiles at
        // the 15.0 deployment target, so the read is availability-
        // guarded. The death cause is advisory (history labelling
        // only); multitask guests cannot exist below iOS 16, so
        // skipping the read there loses nothing.
        if #available(iOS 16.0, *) {
            if AppSceneViewController.rsDeathCause(forBundleId: bundleId) == "interruption-while-backgrounded" {
                RafiSignHistory.record(kind: "guest-recovery", outcome: "relaunching",
                                       detail: "\(bundleId) was stopped by the system while backgrounded; relaunching on return")
            }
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
    
    // RafiSign fix wave (F2.2/F3.1): internal (was private) — the
    // native coordinator's per-app gates (auto-PiP flag,
    // orientation lock) and SceneDelegate's auto-PiP lookup go
    // through this same matcher.
    @MainActor static func lookupAppModel(bundleId: String) -> LCAppModel? {
        lookupAppModelOnMainThread(bundleId: bundleId)
    }

    /// Non-isolated twin of lookupAppModel for callers that are on
    /// the main thread by construction (UIKit scene/delegate
    /// callbacks, which Swift concurrency does not annotate).
    /// DataManager's model is only mutated on the main thread, so
    /// reading it there is safe — the same pattern
    /// MultitaskWindowManager.openAppWindow already uses.
    static func lookupAppModelOnMainThread(bundleId: String) -> LCAppModel? {
        let sharedModel = DataManager.shared.model
        if let app = sharedModel.apps.first(where: { $0.appInfo.relativeBundlePath == bundleId }) {
            return app
        }
        return sharedModel.hiddenApps.first(where: { $0.appInfo.relativeBundlePath == bundleId })
    }
}
