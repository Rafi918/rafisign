import UIKit
import SwiftUI
import Intents

@objc class AppDelegate: UIResponder, UIApplicationDelegate {
        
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

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        self.window = (scene as? UIWindowScene)?.keyWindow
        // RafiSign batch 1 (V2-7): cold start from a guest quick action.
        if let shortcutItem = connectionOptions.shortcutItem {
            RafiSignQuickActions.handle(shortcutItem)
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
