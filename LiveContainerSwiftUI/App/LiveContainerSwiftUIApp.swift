//
//  LiveContainerSwiftUIApp.swift
//  LiveContainer
//
//  Created by s s on 2025/5/16.
//
import SwiftUI

@main
struct LiveContainerSwiftUIApp : SwiftUI.App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    init() {
        // RafiSign fix wave (standalone design 1.4): a secondary
        // LiveContainer copy (multiLCStatus == 2) has its SideStore
        // frameworks stripped by archiveIPA and shares this app-group
        // suite with the primary, so the RafiSign launch pass must run
        // in the primary only. Detection is upstream's own:
        // SharedModel.updateMultiLCStatus() sets 2 when
        // LCUtils.appUrlScheme() != "livecontainer"
        // (LiveContainerSwiftUI/Utilities/Shared.swift). A copy's
        // launch only enumerates the shared guests below, exactly
        // like upstream.
        let isSecondaryCopy = DataManager.shared.model.multiLCStatus == 2
        // RafiSign: pre-apply best settings before anything else can run.
        if !isSecondaryCopy {
            RafiSignFirstRun.seedIfNeeded()
            // 2.5.8 (audit-258 F3): a re-planted handover seed must
            // never reach a guest while a healthy session lives —
            // removed here, synchronously, before any UI or guest.
            RafiSignHealth.removeStaleHandoverSeedIfNeeded()
        }
        let fm = FileManager()
        var tempApps: [LCAppModel] = []
        var tempArm32EmuApps: [LCAppModel] = []
        var tempHiddenApps: [LCAppModel] = []
        var tempURLSchemes: Set<String>? = DataManager.shared.model.multiLCStatus != 2 ? Set() : nil

        do {
            // load apps
            try fm.createDirectory(at: LCPath.bundlePath, withIntermediateDirectories: true)
            let appDirs = try fm.contentsOfDirectory(atPath: LCPath.bundlePath.path)
            for appDir in appDirs {
                if !appDir.hasSuffix(".app") {
                    continue
                }
                let newApp = LCAppInfo(bundlePath: "\(LCPath.bundlePath.path)/\(appDir)")!
                newApp.relativeBundlePath = appDir
                newApp.isShared = false
                let model = LCAppModel(appInfo: newApp)
                if newApp.isHidden {
                    tempHiddenApps.append(model)
                } else {
                    tempApps.append(model)
                    tempURLSchemes?.formUnion(newApp.urlSchemes() as! [String])
                }
                if newApp.is32bitEmulator {
                    tempArm32EmuApps.append(model)
                }
            }
            if LCPath.lcGroupDocPath != LCPath.docPath {
                try fm.createDirectory(at: LCPath.lcGroupBundlePath, withIntermediateDirectories: true)
                let appDirsShared = try fm.contentsOfDirectory(atPath: LCPath.lcGroupBundlePath.path)
                for appDir in appDirsShared {
                    if !appDir.hasSuffix(".app") {
                        continue
                    }
                    let newApp = LCAppInfo(bundlePath: "\(LCPath.lcGroupBundlePath.path)/\(appDir)")!
                    newApp.relativeBundlePath = appDir
                    newApp.isShared = true
                    let model = LCAppModel(appInfo: newApp)
                    if newApp.isHidden {
                        tempHiddenApps.append(model)
                    } else {
                        tempApps.append(model)
                        tempURLSchemes?.formUnion(newApp.urlSchemes() as! [String])
                    }
                    if newApp.is32bitEmulator {
                        tempArm32EmuApps.append(model)
                    }
                }
            }
        } catch {
            NSLog("[LC] error:\(error)")
        }
        
        DataManager.shared.model.apps = tempApps
        DataManager.shared.model.arm32EmuApps = tempArm32EmuApps
        DataManager.shared.model.hiddenApps = tempHiddenApps

        // RafiSign batch 1 launch pass: LC-defaults seed (spec-audit
        // O-1 step 2), the settings guard (repair-rope M1), the
        // multitask caps generation roll (SS2.8.8), then the watchdog
        // (M3/M4/M5) on a background task so launch never blocks on it.
        // Fix wave: the whole pass is skipped in a secondary copy (see
        // isSecondaryCopy above) — the seed, guard and caps/catalog
        // writers would race the primary on the shared suite, and the
        // watchdog's renewal handover (2.6.2: plant the guest
        // request and open the builtin SideStore guest) belongs to
        // the primary copy alone.
        if !isSecondaryCopy {
            RafiSignFirstRun.seedLCDefaultsIfNeeded()
            RafiSignSettingsGuard.verifyAndRepair()
            RafiSignMultitaskCaps.beginGeneration()
            RafiSignCatalog.applyCapsTable()
            // 2.5.3: reconcile the standalone ledger against the
            // system before any surface reads it — pending handoffs
            // from earlier sessions are confirmed or pruned here,
            // so the quota counter never presents a phantom as a
            // real install (fix253).
            RafiSignStandaloneLedger.reconcile()
            // Wave E (B3-7): the renewal round-trip's foreground
            // observer (the app may also have been KILLED while the
            // student was in LocalDevVPN — the launch pass below
            // covers that return; the observer covers the warm one).
            RafiSignRenewalController.installForegroundObserver()
            Task {
                await RafiSignHealth.launchRefreshPass(apps: tempApps + tempHiddenApps)
                await RafiSignUpdates.runAutoUpdates(apps: tempApps + tempHiddenApps)
                // V2-7: rebuild host quick actions from last-used guests.
                RafiSignQuickActions.refresh(apps: tempApps + tempHiddenApps)
                // Wave E: B3-7's cold-return continuation, the
                // first-launch self-check (once per version), the
                // B3-3 post-update verification sweep, and B3-4's
                // pre-warm — in that order, after every self-healing
                // layer above has run.
                RafiSignRenewalController.resumePendingIfNeeded()
                RafiSignSelfCheck.runIfNeeded(apps: tempApps + tempHiddenApps)
                RafiSignUpdateRollback.evaluate(apps: tempApps + tempHiddenApps)
                RafiSignPrewarm.warmUp()
            }
        }
        if let tempURLSchemes {
            UserDefaults.lcShared().set(Array(tempURLSchemes), forKey: "LCGuestURLSchemes")
        }
        Task {
            await Self.initMiscellaneous()
        }
    }
    private static func initMiscellaneous() async {
        let fm = FileManager()
        var tempAppDataFolderNames : [String] = []
        var tempTweakFolderNames : [String] = []

        do {
            // load document folders
            try fm.createDirectory(at: LCPath.dataPath, withIntermediateDirectories: true)
            let dataDirs = try fm.contentsOfDirectory(atPath: LCPath.dataPath.path)
            for dataDir in dataDirs {
                let dataDirUrl = LCPath.dataPath.appendingPathComponent(dataDir)
                if !dataDirUrl.hasDirectoryPath {
                    continue
                }
                tempAppDataFolderNames.append(dataDir)
            }
            
            // load tweak folders
            try fm.createDirectory(at: LCPath.tweakPath, withIntermediateDirectories: true)
            let tweakDirs = try fm.contentsOfDirectory(atPath: LCPath.tweakPath.path)
            for tweakDir in tweakDirs {
                let tweakDirUrl = LCPath.tweakPath.appendingPathComponent(tweakDir)
                if !tweakDirUrl.hasDirectoryPath {
                    continue
                }
                let folderName = tweakDir.hasSuffix(".disabled") ? String(tweakDir.dropLast(".disabled".count)) : tweakDir
                tempTweakFolderNames.append(folderName)
            }
        } catch {
            NSLog("[LC] error:\(error)")
        }
        
        DataManager.shared.model.appDataFolderNames = tempAppDataFolderNames
        DataManager.shared.model.tweakFolderNames = tempTweakFolderNames
    }
    
    var body: some Scene {
        WindowGroup(id: "Main") {
            LCTabView()
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .environmentObject(DataManager.shared.model)
                .environmentObject(LCAppSortManager.shared)
        }
        
        if UIApplication.shared.supportsMultipleScenes, #available(iOS 16.1, *) {
            WindowGroup(id: "appView", for: String.self) { $id in
                if let id {
                    MultitaskAppWindow(id: id)
                }
            }

        }
    }
    
}
