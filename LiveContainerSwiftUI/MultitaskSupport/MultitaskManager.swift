//
//  MultitaskManager.swift
//  LiveContainer
//
//  Created by s s on 2026/3/20.
//

enum MultitaskMode : Int {
    case virtualWindow = 0
    case nativeWindow = 1
}

@objc class MultitaskManager : NSObject {
    static private var usingMultitaskContainers : [String] = []

    // RafiSign 2.5.2: one-shot launch-mode choices from the
    // apps-list chooser (شاشة كاملة / النوافذ), keyed by container
    // (dataUUID). LCUtils.launchMultitaskGuestApp records the
    // choice here BEFORE it branches, and AppSceneViewController's
    // init consults it before falling back to the global
    // LCMultitaskMode default — the global itself is never written
    // from a launch. The entry is cleared by the guest's
    // appTerminationCleanUp, so a choice can never outlive the
    // launch it was made for.
    static private var launchNativeSceneChoices : [String : Bool] = [:]

    @objc class func setLaunchNativeSceneChoice(nativeScene: Bool, container: String) {
        launchNativeSceneChoices[container] = nativeScene
    }

    @objc class func launchNativeSceneChoice(container: String) -> NSNumber? {
        guard let choice = launchNativeSceneChoices[container] else {
            return nil
        }
        return NSNumber(value: choice)
    }

    @objc class func clearLaunchNativeSceneChoice(container: String) {
        launchNativeSceneChoices.removeValue(forKey: container)
    }

    @objc class func registerMultitaskContainer(container: String) {
        usingMultitaskContainers.append(container)
    }
    
    @objc class func unregisterMultitaskContainer(container: String) {
        usingMultitaskContainers.removeAll(where: { c in
            return c == container
        })
    }
    
    @objc class func isUsing(container: String) -> Bool {
        return usingMultitaskContainers.contains { c in
            return c == container
        }
    }
    
    @objc class func isMultitasking() -> Bool {
        return usingMultitaskContainers.count > 0
    }
}
