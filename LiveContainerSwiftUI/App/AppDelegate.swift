import UIKit
import SwiftUI
import Intents

/// RafiSign 2.5.5 (audit-255 C3 spike): the host scene's runtime
/// orientation policy. The host UI is portrait in normal use, so
/// the desired mask starts at .portrait; while a maximized guest
/// window owns a rotation session (a video guest's fullscreen),
/// the decorated road sets the mask to the guest's target and
/// bumps `generation`, then invalidates the root controller's
/// supported orientations and issues the scene geometry request.
/// The generation tags every request so a denial or read-back
/// belonging to a superseded request is recognizable in the
/// diagnostic history. Read by the app delegate's
/// application(_:supportedInterfaceOrientationsFor:) — iPhone
/// only; iPad keeps the Info.plist mask verbatim (see below).
@objc final class RafiSignHostRotationPolicy: NSObject {
    @objc static var desiredMask: UIInterfaceOrientationMask = .portrait
    @objc static var generation: Int = 0
}

@objc class AppDelegate: UIResponder, UIApplicationDelegate {

    /// RafiSign 2.5.5 (audit-255 C3 spike): the app-level half of
    /// the host-rotation mechanism. Before 2.5.5 NO
    /// supportedInterfaceOrientations override existed anywhere
    /// in host code, so the host scene's effective mask was
    /// whatever the SwiftUI scene policy produced — empirically
    /// portrait-locked on iPhone for two releases (the recorded
    /// geometry-request failures in fix253 trace H2). On iPhone
    /// this returns the rotation policy's desired mask (portrait
    /// unless a guest rotation session owns the scene); on iPad
    /// it returns exactly the mask the Info.plist declares, so
    /// iPad behaviour is unchanged by the spike.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            return Self.plistOrientationMask
        }
        return RafiSignHostRotationPolicy.desiredMask
    }

    /// The Info.plist orientation mask for the current idiom,
    /// rebuilt from the declared strings — the pre-2.5.5 iPad
    /// behaviour, preserved verbatim.
    private static let plistOrientationMask: UIInterfaceOrientationMask = {
        let key = UIDevice.current.userInterfaceIdiom == .pad
            ? "UISupportedInterfaceOrientations~ipad" : "UISupportedInterfaceOrientations"
        let names = (Bundle.main.infoDictionary?[key] as? [String])
            ?? (Bundle.main.infoDictionary?["UISupportedInterfaceOrientations"] as? [String])
            ?? []
        var mask: UIInterfaceOrientationMask = []
        for name in names {
            switch name {
            case "UIInterfaceOrientationPortrait": mask.insert(.portrait)
            case "UIInterfaceOrientationPortraitUpsideDown": mask.insert(.portraitUpsideDown)
            case "UIInterfaceOrientationLandscapeLeft": mask.insert(.landscapeLeft)
            case "UIInterfaceOrientationLandscapeRight": mask.insert(.landscapeRight)
            default: break
            }
        }
        return mask.isEmpty ? .all : mask
    }()
    
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? ) -> Bool {
        application.shortcutItems = nil
        UserDefaults.standard.removeObject(forKey: "LCNeedToAcquireJIT")
        
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            // Fix launching app if user opens JIT waiting dialog and kills the app. Won't trigger normally.
            if DataManager.shared.model.isJITModalOpen && !UserDefaults.standard.bool(forKey: "LCKeepSelectedWhenQuit"){
                UserDefaults.standard.removeObject(forKey: "selected")
                UserDefaults.standard.removeObject(forKey: "selectedContainer")
            }
        }
        
        // allow new scene pop up as a new fullscreen window
        method_exchangeImplementations(
            class_getInstanceMethod(UIApplication.self, #selector(UIApplication.requestSceneSessionActivation(_ :userActivity:options:errorHandler:)))!,
            class_getInstanceMethod(UIApplication.self, #selector(UIApplication.hook_requestSceneSessionActivation(_:userActivity:options:errorHandler:)))!)

        // remove symbol caches if user upgraded iOS
        if let lastIOSBuildVersion = LCUtils.appGroupUserDefault.string(forKey: "LCLastIOSBuildVersion"),
           let currentVersion = UIDevice.current.buildVersion,
           lastIOSBuildVersion == currentVersion {
            
        } else {
            LCUtils.appGroupUserDefault.removeObject(forKey: "symbolOffsetCache")
            LCUtils.appGroupUserDefault.setValue(UIDevice.current.buildVersion, forKey: "LCLastIOSBuildVersion")
        }
        
        return true
    }
    
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
    
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        switch intent {
        case is ViewAppIntent: return ViewAppIntentHandler()
        default:
            return nil
        }
    }
}

class SceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject { // Make SceneDelegate conform ObservableObject
    var window: UIWindow?

    // RafiSign 2.5.1 (W4, F-C + F-B): guests whose synthetic
    // window PiP was active when the host app entered the
    // background (dataUUID -> bundleId), remembered so the
    // return can be recorded as pip/foregrounded. Static: the
    // app-level backgrounding is a single event no matter how
    // many scenes the app has.
    private static var rsPiPBackgroundedGuests: [String: String] = [:]
    private static var rsDidRegisterPiPBackgroundObserver = false
    // RafiSign 2.5.1 (giant-audit F-1): the didEnterBackground
    // observer's token, retained for the app's lifetime. The
    // block-based addObserver removes the observer when the
    // token deallocates, so discarding the return value (the
    // pre-fix code) killed the hook almost immediately and
    // rsAppDidEnterBackground() never fired.
    private static var rsPiPBackgroundObserver: NSObjectProtocol?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        self.window = (scene as? UIWindowScene)?.keyWindow
        // RafiSign batch 1 (V2-7): cold start from a guest quick action.
        if let shortcutItem = connectionOptions.shortcutItem {
            RafiSignQuickActions.handle(shortcutItem)
        }
        // RafiSign 2.5.1 (W4): the app-level PiP backgrounding
        // hook, registered once. UIApplication's
        // didEnterBackground notification is the one transition
        // that means the WHOLE app left the foreground — scene
        // backgrounding also fires for in-app scene switches,
        // where the floating picture is legitimately live over
        // RafiSign's own UI and must not be touched.
        if !SceneDelegate.rsDidRegisterPiPBackgroundObserver {
            SceneDelegate.rsDidRegisterPiPBackgroundObserver = true
            SceneDelegate.rsPiPBackgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                SceneDelegate.rsAppDidEnterBackground()
            }
        }
    }

    // RafiSign 2.5.1 (W4, F-C + F-B): the host app backgrounded.
    // If the synthetic window PiP is active, its picture is
    // fenced the moment the app leaves the foreground — the
    // floating window would sit on the Home Screen black, with
    // live sound and controls (pip-black-diagnosis). The honest
    // end (F-B): record pip/backgrounded, end the PiP session
    // cleanly — PiPManager's own WillStop/DidStop path
    // un-minimizes the guest back into its window and restores
    // its notification state, the same path a user-initiated PiP
    // stop takes — and remember the guest so the return records
    // pip/foregrounded. No black rectangle is left floating.
    private static func rsAppDidEnterBackground() {
        // Availability note: see sceneWillResignActive (C2/C3).
        if #available(iOS 16.0, *) {
            guard let pip = PiPManager.shared, pip.isPiP else { return }
            for vc in AppSceneViewController.liveGuestViewControllers() where pip.isPiP(withVC: vc) {
                RafiSignHistory.record(kind: "pip", outcome: "backgrounded",
                                       detail: "\(vc.bundleId): host backgrounded with the guest-window PiP active; the floating picture cannot follow outside RafiSign, so the session ends cleanly and the guest is restored to its window")
                rsPiPBackgroundedGuests[vc.dataUUID] = vc.bundleId
            }
            pip.stopPiP()
        }
    }

    // RafiSign batch 1 (V2-7): warm quick-action taps.
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(RafiSignQuickActions.handle(shortcutItem))
    }

    // RafiSign fix wave (F2.2): auto-PiP on exit. When a scene is
    // about to resign active, a foreground NATIVE guest whose
    // per-app autoPiPOnExit flag is on (a stored opt-in; since the
    // C1 play-crash mitigation the default is OFF for every app) starts
    // the synthetic PiP — the start must begin while the host is
    // still active, which is why this hangs off WillResignActive
    // and not DidEnterBackground. Guests with their own player PiP
    // get their chance from the real background transition below
    // (F1.3/F2.3); the synthetic PiP is the fallback that works for
    // every guest.
    func sceneWillResignActive(_ scene: UIScene) {
        // Fix wave audit C2/C3: AppSceneViewController and
        // PiPManager are API_AVAILABLE(ios(16.0)) while this class
        // compiles at the 15.0 deployment target, so the body is
        // availability-guarded (a method annotation is not safe
        // for UIWindowSceneDelegate optional methods). The method
        // is also a plain class method in the header, so it is
        // called with parens like every other ObjC class method in
        // this tree.
        if #available(iOS 16.0, *) {
            guard let windowScene = scene as? UIWindowScene else { return }
            for vc in AppSceneViewController.liveGuestViewControllers() {
                guard vc.isNativeWindow, vc.isAppRunning, !vc.isDetached,
                      vc.view.window?.windowScene == windowScene,
                      MultitaskRelaunchManager.lookupAppModelOnMainThread(bundleId: vc.bundleId)?.appInfo.autoPiPOnExit == true
                else { continue }
                PiPManager.shared!.startPiP(withVC: vc)
            }
        }
    }

    // RafiSign fix wave (F1.3), revised by the consolidated cure
    // (A1): detach/reattach bookkeeping for live guest scenes.
    // Backgrounding marks the scene's guests detached — a guest
    // the system kills in that state reports its deferred exit
    // from reattachForForeground, and the window layer's relaunch
    // path treats it as a recovery (F1.4). The scene transition
    // itself is handled inside detachForBackground with upstream's
    // setBackgroundNotificationEnabled: semantics: the guest is
    // shielded from the transition, NOT pushed a genuine
    // foreground=NO. The original F1.3 raw settings push broke
    // upstream's #942 protection layer and made guests
    // suspendable per-scene while their file locks were unmarked
    // (Dead10ccFix's trigger is whole-host backgrounding) — the
    // 0xDEAD10CC kills at the play tap. Upstream's design shields
    // guests from transitions and marks locks for the
    // suspensions that happen anyway.
    // RafiSign play-crash mitigation (C4): SceneDelegate fires per
    // scene, and the loops below are scene-matched with the same
    // guard F2.2 uses above — a scene's callback detaches/reattaches
    // ONLY the live guests hosted in that scene. The original
    // all-guests loops let one scene's backgrounding detach a
    // guest playing in another scene.
    func sceneDidEnterBackground(_ scene: UIScene) {
        // Fix wave audit C2/C3: see sceneWillResignActive above.
        if #available(iOS 16.0, *) {
            guard let windowScene = scene as? UIWindowScene else { return }
            for vc in AppSceneViewController.liveGuestViewControllers() {
                guard vc.view.window?.windowScene == windowScene else { continue }
                vc.detachForBackground()
            }
        }
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        // Fix wave audit C2/C3: see sceneWillResignActive above.
        if #available(iOS 16.0, *) {
            guard let windowScene = scene as? UIWindowScene else { return }
            for vc in AppSceneViewController.liveGuestViewControllers() {
                guard vc.view.window?.windowScene == windowScene else { continue }
                vc.reattachForForeground()
            }
            // RafiSign 2.5.0 (Wave B): foreground arbitration,
            // scene-level twin of the Coordinator's activation
            // hook. The guests this scene just reattached hold
            // the foreground now; guests in OTHER scenes yield
            // through the same cured detach. This also covers
            // the host's own UI scene, whose foregrounding
            // activates no guest: while the user is in the host
            // UI every live guest sits detached behind its
            // shield — alive, not suspended by us, not claiming
            // the foreground.
            if #available(iOS 16.1, *) {
                RafiSignGuestArbitration.detachGuests(outside: windowScene)
            }
            // RafiSign 2.5.1 (W4, F-C): the return half of the
            // backgrounded-PiP pair. Recorded once, at the first
            // scene to foreground after the backgrounding (the
            // registry is app-level and cleared here), so an
            // export distinguishes "PiP ran with picture" from
            // "PiP was backgrounded and ended" instead of the
            // old unqualified started/stopped pair.
            if !SceneDelegate.rsPiPBackgroundedGuests.isEmpty {
                for (dataUUID, bundleId) in SceneDelegate.rsPiPBackgroundedGuests {
                    RafiSignHistory.record(kind: "pip", outcome: "foregrounded",
                                           detail: "\(bundleId): host returned to the foreground after a backgrounded guest-window PiP session (\(dataUUID)); the guest is back in its window with its picture")
                }
                SceneDelegate.rsPiPBackgroundedGuests.removeAll()
            }
        }
    }

}


@objc extension UIApplication {
    
    func hook_requestSceneSessionActivation(
        _ sceneSession: UISceneSession?,
        userActivity: NSUserActivity?,
        options: UIScene.ActivationRequestOptions?,
        errorHandler: ((any Error) -> Void)? = nil
    ) {
        var newOptions = options
        if newOptions == nil {
            newOptions = UIScene.ActivationRequestOptions()
        }
        newOptions!._setRequestFullscreen(UIScreen.main.bounds == self.keyWindow!.bounds)
        self.hook_requestSceneSessionActivation(sceneSession, userActivity: userActivity, options: newOptions, errorHandler: errorHandler)
    }
    
}

public class ViewAppIntentHandler: NSObject, ViewAppIntentHandling
{
    public func provideAppOptionsCollection(for intent: ViewAppIntent, with completion: @escaping (INObjectCollection<App>?, Error?) -> Void)
    {
        completion(INObjectCollection(items:[]), nil)
    }
}
