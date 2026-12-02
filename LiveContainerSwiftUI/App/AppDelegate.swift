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
    // per-app autoPiPOnExit flag is on (default: YouTube) starts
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

    // RafiSign fix wave (F1.3): real background/foreground
    // transitions for every live guest scene. Backgrounding pushes
    // foreground=NO into each guest's scene settings, so the guest
    // app itself runs its background path and saves state (YouTube
    // persists playback position) before the system can kill it;
    // foregrounding restores foreground=YES and re-sends settings.
    // A guest the system killed while detached reports its deferred
    // exit from reattachForForeground, and the window layer's
    // relaunch path treats it as a recovery (F1.4). SceneDelegate
    // fires per scene; detach/reattach are idempotent, so looping
    // over all live guests from every scene's callback is safe.
    func sceneDidEnterBackground(_ scene: UIScene) {
        // Fix wave audit C2/C3: see sceneWillResignActive above.
        if #available(iOS 16.0, *) {
            for vc in AppSceneViewController.liveGuestViewControllers() {
                vc.detachForBackground()
            }
        }
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        // Fix wave audit C2/C3: see sceneWillResignActive above.
        if #available(iOS 16.0, *) {
            for vc in AppSceneViewController.liveGuestViewControllers() {
                vc.reattachForForeground()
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
