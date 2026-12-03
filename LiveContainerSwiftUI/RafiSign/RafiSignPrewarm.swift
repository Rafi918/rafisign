//
//  RafiSignPrewarm.swift
//  RafiSign 2.5.0 (Wave E) — batch-3 B3-4: faster first launch.
//
//  What a guest's first launch actually pays for, in order: the
//  PlugInKit discovery lookup for the LiveProcess extension
//  (NSExtension extensionWithIdentifier:), the extension process
//  spawn, and the guest's own boot. This file pre-pays the FIRST
//  cost only, and says so plainly: LiveProcess/main.m requires a
//  `selected` app in every request and enters LiveContainerMain
//  with it — there is no guest-less warm request, so beginning a
//  request "to warm up" would boot a real guest (caps ledger,
//  death records and all) or assert. The process spawn therefore
//  stays on the first launch's path; what leaves that path is the
//  discovery lookup, resolved early and held.
//
//  Discipline (the spec's own): idle-cheap — one PlugInKit lookup
//  on a utility queue, throttled, skipped whenever a guest is
//  already on stage (the process is already spawned then, there
//  is nothing to warm). It NEVER touches the multitask caps
//  ledger: the ledger is read once (onStage) as the skip signal
//  and never written, so pre-warming cannot fight the caps engine
//  by construction. Call sites: the host launch pass and the
//  return to the Apps tab (LCTabView selection change).
//

import Foundation

enum RafiSignPrewarm {
    private static var lastWarmAt: Date?
    private static var heldExtension: NSExtension?
    private static let throttle: TimeInterval = 120

    static func warmUp() {
        DispatchQueue.global(qos: .utility).async {
            // Throttle: at most one lookup per window, however the
            // user wanders between tabs.
            if let last = lastWarmAt, Date().timeIntervalSince(last) < throttle { return }
            // A secondary copy has no LiveProcess of its own to warm.
            guard DataManager.shared.model.multiLCStatus != 2 else { return }
            // The extension must exist in this install at all (the
            // same presence check the repair screen reports).
            guard RafiSignHealth.multitaskChecks().liveProcessPresent else { return }
            // A guest on stage means the extension process already
            // spawned this session — the cold cost is already paid.
            guard RafiSignMultitaskCaps.onStage.isEmpty else { return }
            if #available(iOS 16.0, *) {
                let anyLive = AppSceneViewController.liveGuestViewControllers().contains { $0.isAppRunning }
                if anyLive { return }
            }
            guard let identifier = LCUtils.liveProcessBundleIdentifier() else { return }
            // The lookup itself is the warm: PlugInKit discovery +
            // extension bundle resolution, done here on a background
            // queue instead of inside the first tap's launch.
            if let ext = try? NSExtension(identifier: identifier) {
                heldExtension = ext
                lastWarmAt = Date()
            }
        }
    }
}
