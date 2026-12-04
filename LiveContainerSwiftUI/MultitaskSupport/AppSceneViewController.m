//
//  AppSceneView.m
//  LiveContainer
//
//  Created by s s on 2025/5/17.
//
#import "AppSceneViewController.h"
#import "DecoratedAppSceneViewController.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "../../LiveContainerSwiftUI/Utilities/LCUtils.h"
#import "PiPManager.h"
#import "Localization.h"
#import "LCSharedUtils.h"
#import "utils.h"
#import "UIKitPrivate+MultitaskSupport.h"
#include <signal.h> // SIGTERM/SIGKILL for -terminate below
#include <errno.h> // errno, for the round-3 presenter guard's probe diagnosis below

// RafiSign 2.5.4 (audit-254 D1): orientation names for the
// guest-orientation history lines — the export must say which
// orientation a push or re-push carried, in words a reader can
// compare across lines, not bare enum numbers.
static NSString *rsOrientationName(UIInterfaceOrientation orientation) {
    switch(orientation) {
        case UIInterfaceOrientationPortrait: return @"portrait";
        case UIInterfaceOrientationPortraitUpsideDown: return @"portraitUpsideDown";
        case UIInterfaceOrientationLandscapeLeft: return @"landscapeLeft";
        case UIInterfaceOrientationLandscapeRight: return @"landscapeRight";
        default: return @"unknown";
    }
}

@interface AppSceneViewController() <FBSceneObserver>
@property int resizeDebounceToken;
@property CFTimeInterval lastResizeRequestTime;
@property CGPoint normalizedOrigin;
@property bool isNativeWindow;
@property NSUUID* identifier;
// RafiSign 2.5.2: YES while registered as an FBScene observer for
// guest client-settings updates (see rsObserveGuestClientSettings).
@property(nonatomic) bool rsObservingGuestClientSettings;
// RafiSign 2.5.5 (audit-255 C1): the last client orientation the
// observer actually FORWARDED to the delegate. The callback used
// to forward every client-settings diff's orientation — a guest
// player republishing its settings for playback reasons re-asserts
// the orientation it already has, so echoes arrived as fresh
// "requests" (~15 identical portrait forwards in 9 s on the 2.5.4
// device test), flooding the history and letting a stale echo
// revert a host-side push. Only transitions forward now.
@property(nonatomic) UIInterfaceOrientation rsLastForwardedClientOrientation;
@end

@interface AppSceneViewController()
@property(nonatomic) UIWindowScene *hostScene;
@property(nonatomic) NSString *sceneID;
@property(nonatomic) NSExtension* extension;
@property(nonatomic) bool isAppTerminationCleanUpCalled;
@property(nonatomic) bool isLaunchCancelled;
// RafiSign fix wave (F1.1): detach state. isDetached is set by
// detachForBackground while the host is backgrounded; an extension
// interruption in that state is a system kill, not a guest exit, so
// it is recorded (F1.4) and its exit delegate deferred until the
// host returns to the foreground (reattachForForeground).
@property(nonatomic) bool isDetached;
@property(nonatomic) bool diedWhileDetached;
@property(nonatomic) bool sceneResourcesDestroyed;
@property(nonatomic) bool exitDelegateFired;
@property(nonatomic) BOOL rsDetachSuppressedNotifications;
@end

@implementation AppSceneViewController

// RafiSign fix wave (F1.3): registry of live guest view controllers
// so SceneDelegate can drive detach/reattach bookkeeping for every
// guest scene on host background/foreground transitions. Weak: a
// controller leaves the registry when it is deallocated;
// explicit-close teardown is guarded separately by
// sceneResourcesDestroyed.
static NSHashTable<AppSceneViewController*> *rsLiveGuestViewControllers = nil;

+ (void)initialize {
    if(self == [AppSceneViewController class]) {
        rsLiveGuestViewControllers = [NSHashTable weakObjectsHashTable];
    }
}

+ (NSArray<AppSceneViewController*>*)liveGuestViewControllers {
    return rsLiveGuestViewControllers.allObjects ?: @[];
}

// RafiSign fix wave (F1.4): death-cause record. Values used:
// "self-exit", "interruption-while-foreground",
// "interruption-while-backgrounded", "manual" (the last one is
// recorded by the SwiftUI close paths, which know the close was
// explicit). Read by MultitaskRelaunchManager and by the terminated
// screen so a system kill is never presented as a guest failure.
// Playkill round-2 fix adds: "launch-failed" (the launch never
// produced a working scene) and "teardown-unrecorded" (the native
// window layer was dismantled, or this controller deallocated,
// with the exit never processed).
static NSString *const RafiSignGuestDeathCauseKeyPrefix = @"RafiSignGuestDeathCause.";

+ (void)rsRecordDeathCause:(NSString*)cause forBundleId:(NSString*)bundleId {
    if(bundleId.length == 0 || cause.length == 0) {
        return;
    }
    [NSUserDefaults.lcSharedDefaults setObject:cause forKey:[RafiSignGuestDeathCauseKeyPrefix stringByAppendingString:bundleId]];
}

+ (NSString*)rsDeathCauseForBundleId:(NSString*)bundleId {
    if(bundleId.length == 0) {
        return nil;
    }
    return [NSUserDefaults.lcSharedDefaults stringForKey:[RafiSignGuestDeathCauseKeyPrefix stringByAppendingString:bundleId]];
}

+ (void)rsClearDeathCauseForBundleId:(NSString*)bundleId {
    if(bundleId.length == 0) {
        return;
    }
    [NSUserDefaults.lcSharedDefaults removeObjectForKey:[RafiSignGuestDeathCauseKeyPrefix stringByAppendingString:bundleId]];
}

// RafiSign 2.5.1 (W1 ⑤): contained construction for the native
// shell. See the header for the contract. The placeholder exists
// only for the duration of the delegate callback: the Coordinator
// reads pid (0) and the error, and its cause==nil recording gate
// sees a cause already stamped (here, or by a dealloc during
// unwinding — giant-audit F-2), so this launch keeps exactly one
// history record. The placeholder's own dealloc recorder is
// gated by the same stamp, so it stays silent.
+ (instancetype)rsCreateContainedWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate {
    @try {
        return [[self alloc] initWithBundleId:bundleId dataUUID:dataUUID delegate:delegate];
    } @catch (NSException *exception) {
        // RafiSign 2.5.1 (giant-audit F-2): stamp + record only
        // when nothing has recorded this failure yet — a
        // partially constructed controller deallocated during
        // unwinding stamps + records in its dealloc first (its
        // gate is the same stamp). The delegate error delivery
        // below is NOT gated — the Coordinator always learns of
        // the failure.
        if([self rsDeathCauseForBundleId:bundleId] == nil) {
            [self rsRecordDeathCause:@"launch-failed" forBundleId:bundleId];
            [RafiSignHistoryRecorder recordWithKind:@"guest-launch" outcome:@"failed" detail:[NSString stringWithFormat:@"%@: window construction raised %@ (%@); converted into a recorded launch failure, host kept alive", bundleId, exception.name, exception.reason ?: @""]];
        }
        NSError *error = [NSError errorWithDomain:@"LiveProcess" code:4 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Failed to start app. Window construction raised an exception (%@: %@)", exception.name, exception.reason ?: @"unknown"]}];
        AppSceneViewController *placeholder = [[AppSceneViewController alloc] initWithNibName:nil bundle:nil];
        placeholder.bundleId = bundleId;
        placeholder.dataUUID = dataUUID;
        [delegate appSceneVC:placeholder didInitializeWithError:error];
        return nil;
    }
}

// RafiSign fix wave (F1.1): single funnel for extension
// interruption/cancellation. Returns YES when the interruption was
// absorbed silently (guest was detached/backgrounded): the death
// cause is recorded, the scene resources are destroyed, and the
// exit delegate is deferred to reattachForForeground so the window
// layer runs its relaunch path as a recovery on return, instead of
// tearing the window down while the user is away. Returns NO when
// the caller should continue with the historic foreground
// behaviour (full cleanup, plus the error callback on the
// cancellation path).
- (BOOL)rsHandleExtensionInterruption {
    if(self.isDetached) {
        [AppSceneViewController rsRecordDeathCause:@"interruption-while-backgrounded" forBundleId:self.bundleId];
        self.diedWhileDetached = YES;
        [self rsDestroySceneResources];
        return YES;
    }
    [AppSceneViewController rsRecordDeathCause:@"interruption-while-foreground" forBundleId:self.bundleId];
    [self appTerminationCleanUp];
    return NO;
}

// RafiSign fix wave (F1.3), revised by the consolidated cure (A1):
// on host backgrounding the guest is marked detached for
// bookkeeping only (a kill while detached is recorded by F1.4 and
// its exit deferred — F1.1), and the scene itself is handled with
// upstream's setBackgroundNotificationEnabled: semantics: the guest
// is NOT pushed a genuine foreground=NO transition. On the
// hosting-API path that call snaps the scene back to foreground=YES
// (the #942 workaround — FBSSceneObserver otherwise delivers
// resign-active to the guest and playback stops); on the legacy
// path it removes the extension's background/resign notification
// observers, so the guest never sees a background it didn't ask
// for (upstream's comment there: "so apps like YouTube can
// continue playing video"). The original F1.3 raw foreground=NO
// push broke BOTH upstream protection layers at once: the guest
// became suspendable per-scene while Dead10ccFix's marking trigger
// (whole-host backgrounding) never fired — the 0xDEAD10CC kills at
// the play tap. Upstream's design is two-layered: shield the guest
// from transitions, and mark locked files for the suspensions
// that happen anyway (Dead10ccFix, plus the A2 per-scene trigger
// added there). While PiP is active PiPManager owns the
// notification state (it set it in WillStart and restores it in
// DidStop), so the call is skipped then — the same "PiP'd guest is
// left untouched" invariant the old settings push had via
// updateSettingsWithBlock's shouldIgnoreSceneUpdates no-op.
- (void)detachForBackground {
    if(self.isDetached || self.sceneResourcesDestroyed) {
        return;
    }
    self.isDetached = YES;
    if(!self.shouldIgnoreSceneUpdates) {
        [self setBackgroundNotificationEnabled:NO];
        self.rsDetachSuppressedNotifications = YES;
    }
}

// RafiSign fix wave (F1.3/F1.4): return path. A guest that died
// while detached gets its deferred exit now (the window layer's
// relaunch branch treats it as a recovery). A surviving guest is
// foregrounded again and, for native scenes, re-activated so
// frame/orientation/insets are re-sent (F1.2). Consolidated cure
// (A1): notification delivery suppressed by detachForBackground
// is restored first (legacy path re-adds the extension's
// observers; the hosting path performs the same foreground snap
// the settings push below does). Skipped while PiP is active —
// PiPManager restores it in DidStop, and a second restore here
// would double-register the observers on the legacy path.
- (void)reattachForForeground {
    if(self.diedWhileDetached) {
        self.diedWhileDetached = NO;
        self.isDetached = NO;
        [self rsFireExitDelegateIfNeeded];
        return;
    }
    if(!self.isDetached || self.sceneResourcesDestroyed) {
        return;
    }
    self.isDetached = NO;
    if(self.rsDetachSuppressedNotifications) {
        [self setBackgroundNotificationEnabled:YES];
        self.rsDetachSuppressedNotifications = NO;
    }
    [self updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.foreground = YES;
        settings.deactivationReasons = 0;
    }];
    if(self.isNativeWindow && [self.delegate respondsToSelector:@selector(appSceneVCWillActivateScene:)]) {
        [self.delegate appSceneVCWillActivateScene:self];
    }
}

- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate {
    self = [super initWithNibName:nil bundle:nil];
    self.delegate = delegate;
    self.dataUUID = dataUUID;
    self.bundleId = bundleId;
    // RafiSign 2.5.1 (W1 ④, site A1): entry validation. A nil/empty
    // guest identifier or container used to sail through to the
    // extension-request dictionary literal below and throw inside
    // it — an uncaught NSInvalidArgumentException that killed the
    // host (the 2.5.0 crash, launch-crash-nil-diagnosis §1). Fail
    // through init's own existing delegate-error pattern instead —
    // the extension-creation failure just below does exactly this.
    if(bundleId.length == 0 || dataUUID.length == 0) {
        NSError *error = [NSError errorWithDomain:@"LiveProcess" code:4 userInfo:@{NSLocalizedDescriptionKey: @"Failed to start app. The guest launch was missing its app or container identifier"}];
        [delegate appSceneVC:self didInitializeWithError:error];
        return nil;
    }
    [AppSceneViewController rsClearDeathCauseForBundleId:bundleId];
    self.scaleRatio = 1.0;
    self.isAppTerminationCleanUpCalled = false;
    // RafiSign 2.5.2: a one-shot launch-mode choice from the
    // apps-list chooser — recorded in MultitaskManager's registry
    // by LCUtils before it branched — wins over the global
    // default for this launch only. The global is never written
    // from a launch, and the registry entry is cleared by
    // appTerminationCleanUp.
    NSNumber *rsLaunchNativeSceneChoice = [MultitaskManager launchNativeSceneChoiceWithContainer:dataUUID];
    self.isNativeWindow = rsLaunchNativeSceneChoice ? rsLaunchNativeSceneChoice.boolValue : ([NSUserDefaults.lcSharedDefaults integerForKey:@"LCMultitaskMode"] == 1);
    
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIKitFixesInit();
    });
    
    // init extension
    NSError* error = nil;
    _extension = [NSExtension extensionWithIdentifier:LCUtils.liveProcessBundleIdentifier error:&error];
    if(error) {
        [delegate appSceneVC:self didInitializeWithError:error];
        return nil;
    }
    _extension.preferredLanguages = @[];
    
    NSExtensionItem *item = [NSExtensionItem new];
    NSMutableArray* bookmarks = [NSMutableArray array];
    // RafiSign 2.5.1 (W1 ④, sites A1–A3): the extension-request
    // userInfo is built with guarded setObject: calls, not a
    // dictionary literal. The literal threw on the first nil
    // per-guest value (objects[1], the transported bundle path —
    // the 2.5.0 crash); the entry validation above already rejects
    // nil identifiers, and this construction keeps every remaining
    // value (the host scheme included) from ever re-arming a throw
    // inside init.
    NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
    if(NSUserDefaults.lcAppUrlScheme) {
        [userInfo setObject:NSUserDefaults.lcAppUrlScheme forKey:@"hostUrlScheme"];
    }
    if(_bundleId) {
        [userInfo setObject:_bundleId forKey:@"selected"];
    }
    if(_dataUUID) {
        [userInfo setObject:_dataUUID forKey:@"selectedContainer"];
    }
    [userInfo setObject:bookmarks forKey:@"bookmarks"];
    [userInfo setObject:NSHomeDirectory() forKey:@"lcHomePath"];
    
    NSString* launchAppUrlScheme = [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    [NSUserDefaults.lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
    if(launchAppUrlScheme) {
        [userInfo setValue:launchAppUrlScheme forKey:@"launchAppUrlScheme"];
    }
    
    NSURL *docURL = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LCSharePrivateDataWithLiveProcess"]) {
        NSData* bookmarkData = [docURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
        // RafiSign 2.5.1 (W1 ④, site A4): a failed bookmark call
        // returns nil, and addObject:nil throws inside init — the
        // guarded container bookmark below is the template.
        if(bookmarkData) {
            [bookmarks addObject:bookmarkData];
        }
    } else {
        bool isSharedApp = false;
        NSBundle* bundle = [LCSharedUtils findBundleWithBundleId:bundleId isSharedAppOut:&isSharedApp];
        // when mutlitask with private app, we can restrict its sandbox to only its own container
        if (!isSharedApp) {
            NSURL *dataURL = [docURL URLByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@", dataUUID]];
            NSURL *tweaksURL = [docURL URLByAppendingPathComponent:@"Tweaks"];
            // RafiSign 2.5.1 (W1 ④, sites A5/A6): both bookmark
            // insertions were unguarded — an unfindable guest
            // (findBundleWithBundleId: nil) or a bookmark error
            // produced nil and threw inside init. Guarded exactly
            // like the container bookmark between them.
            NSData* bundleBookmark = [bundle.bundleURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
            if(bundleBookmark) {
                [bookmarks addObject:bundleBookmark];
            }
            NSData* containerBookmark = [dataURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
            if(containerBookmark) {
                [bookmarks addObject:containerBookmark];
            }
            NSData* tweaksBookmark = [tweaksURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
            if(tweaksBookmark) {
                [bookmarks addObject:tweaksBookmark];
            }
        }
    }
    item.userInfo = userInfo;
    
    __weak typeof(self) weakSelf = self;
    [_extension setRequestCancellationBlock:^(NSUUID *uuid, NSError *error) {
        // RafiSign fix wave (F1.1): a cancellation while detached is
        // absorbed silently; the error callback is a launch-time
        // surface and must not fire for a backgrounded guest.
        if(![weakSelf rsHandleExtensionInterruption]) {
            [weakSelf.delegate appSceneVC:weakSelf didInitializeWithError:error];
        }
    }];
    [_extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf rsHandleExtensionInterruption];
    }];
    [_extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *identifier) {
        if(identifier) {
            // RafiSign fix wave (F1.4): a fresh successful launch
            // clears the previous death record for this guest.
            [AppSceneViewController rsClearDeathCauseForBundleId:self.bundleId];
            [MultitaskManager registerMultitaskContainerWithContainer:self.dataUUID];
            self.identifier = identifier;
            self.pid = [self.extension pidForRequestIdentifier:self.identifier];
            // RafiSign playkill round-3 fix (item 1): launch-stage
            // beacon — the extension request returned a pid.
            // Round-5 step 1: the stamp now also carries this
            // attempt's dataUUID, so a beacon left at "pid" can be
            // attributed to the container that produced it.
            [RafiSignLaunchBeaconRecorder markWithStage:@"pid" dataUUID:self.dataUUID];
            if(self.isLaunchCancelled) {
                // RafiSign batch 2 (B2-10): the window was closed
                // while the extension was still starting. Kill the
                // guest now that it exists and run the normal exit
                // cleanup (which also unregisters the container
                // above) instead of presenting a scene whose window
                // is already gone.
                // RafiSign playkill round-5 fix (step 1): this
                // branch used to be silent by design — it stamps
                // the beacon at "pid" and then produces no record
                // at all, which is exactly the 13:20:06Z fingerprint
                // (round-5 report §3, candidate 1). Record it. A
                // cancelled launch is not a failure, so no death
                // cause is stamped; and no other path records this
                // launch (the delegate error is never delivered
                // here, and the cleanup below suppresses the
                // -dealloc recorder), so the exactly-one-record
                // discipline for real failures is untouched.
                [RafiSignHistoryRecorder recordWithKind:@"guest-launch" outcome:@"cancelled" detail:[NSString stringWithFormat:@"%@: launch cancelled after the extension started (pid %d); guest terminated before its scene was created", self.bundleId, self.pid]];
                [self terminate];
                [self appTerminationCleanUp];
                return;
            }
            [delegate appSceneVC:self didInitializeWithError:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setUpAppPresenter];
            });
        } else {
            if(self.isLaunchCancelled) {
                // RafiSign batch 2 (B2-10): closed while starting
                // and the start failed too — the window is already
                // gone, so don't surface an error alert from it.
                return;
            }
            NSError* error = [NSError errorWithDomain:@"LiveProcess" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Failed to start app. Child process has unexpectedly crashed"}];
            // RafiSign playkill round-2 fix (item 1a): this branch
            // used to be display-only — the error sat in a window
            // the user may never read and the failed launch left
            // no trace (cause=- in the export). Stamp the cause
            // and land the error in the repair history. The
            // Coordinator's didInitializeWithError records the
            // same failure class for the init-error path; its
            // cause==nil gate keeps this branch to one record.
            [AppSceneViewController rsRecordDeathCause:@"launch-failed" forBundleId:self.bundleId];
            [RafiSignHistoryRecorder recordWithKind:@"guest-launch" outcome:@"failed" detail:[NSString stringWithFormat:@"%@: extension request returned no identifier (%@ %ld: %@)", self.bundleId, error.domain, (long)error.code, error.localizedDescription]];
            [delegate appSceneVC:self didInitializeWithError:error];
        }
    }];

    // RafiSign fix wave (F1.3): join the live-guest registry.
    [rsLiveGuestViewControllers addObject:self];
    return self;
}

- (void)setUpAppPresenter {
    // RafiSign playkill round-5 fix (step 1): launch-stage beacon —
    // presenter setup ENTERED, stamped before the guard and before
    // either presenter branch. Round 5 showed a launch can stop
    // between the "pid" stamp and "presenter-done" leaving no trace
    // of ever having entered this method (the 13:20:06Z
    // fingerprint). With this stamp the export discriminates:
    // beacon at "pid" = this dispatch never ran; beacon at
    // "presenter-entry" + a guard record = the dead-pid guard
    // fired; beacon at "presenter-entry" alone = the stop is
    // inside one of the branches below.
    [RafiSignLaunchBeaconRecorder markWithStage:@"presenter-entry" dataUUID:self.dataUUID];
    RBSProcessPredicate* predicate = [PrivClass(RBSProcessPredicate) predicateMatchingIdentifier:@(self.pid)];
    FBProcessManager *manager = [PrivClass(FBProcessManager) sharedInstance];
    // At this point, the process is spawned and we're ready to create a scene to render in our app
    RBSProcessHandle* processHandle = [PrivClass(RBSProcessHandle) handleForPredicate:predicate error:nil];
    // RafiSign playkill round-3 fix (item 2): never build a scene on
    // a dead process identity. The extension delivered a pid, but the
    // guest can exit in the window before this main-queue dispatch
    // runs; the handle lookup then fails (or the pid is already
    // gone) and proceeding would hand FrontBoard a stale identity.
    // Route the failure through the launch-failure path instead —
    // the same cause stamp + history record + delegate delivery as
    // the nil-identifier branch in init, and the Coordinator's
    // cause==nil gate keeps it to exactly one record. Scope note:
    // this covers the dead-pid road only. The 2026-12-03 15:07 host
    // crash happens with the guest ALIVE (activation begins and
    // FrontBoard traps inside it) — that is the presenter-path
    // change further below, not this check.
    // RafiSign playkill round-4 fix (C1): the liveness probe is
    // getpgid(), NOT kill(pid, 0). The host and the LiveProcess
    // extension are separate sandboxed processes, and a signal-0
    // probe across that boundary fails with EPERM for a LIVE
    // process — so the round-3 guard fired on every launch, and
    // the child exited as a consequence of this error path; it
    // was never dead. getpgid() is this file's own proven
    // cross-process probe (isAppRunning, below). The guard also
    // names which sub-condition fired, with the probe's errno,
    // in its history record, so a genuine recurrence is
    // self-diagnosing. The probe never runs for pid <= 0
    // (getpgid(0) would report our own process group).
    BOOL rsGuardHandleMissing = (processHandle == nil);
    BOOL rsGuardBadPid = (self.pid <= 0);
    BOOL rsGuardProbeFailed = NO;
    int rsGuardProbeErrno = 0;
    if(!rsGuardBadPid) {
        errno = 0;
        rsGuardProbeFailed = (getpgid(self.pid) <= 0);
        rsGuardProbeErrno = errno;
    }
    if(rsGuardHandleMissing || rsGuardBadPid || rsGuardProbeFailed) {
        NSString* rsGuardReason = rsGuardHandleMissing ? @"nil-handle" : (rsGuardBadPid ? @"bad-pid" : @"probe-failed");
        NSError* error = [NSError errorWithDomain:@"LiveProcess" code:3 userInfo:@{NSLocalizedDescriptionKey: @"Failed to start app. Child process exited before its scene could be created"}];
        [AppSceneViewController rsRecordDeathCause:@"launch-failed" forBundleId:self.bundleId];
        [RafiSignHistoryRecorder recordWithKind:@"guest-launch" outcome:@"failed" detail:[NSString stringWithFormat:@"%@: guest process %d was not alive at scene setup (%@ %ld: %@) [guard: %@, probe errno %d]", self.bundleId, self.pid, error.domain, (long)error.code, error.localizedDescription, rsGuardReason, rsGuardProbeErrno]];
        [self.delegate appSceneVC:self didInitializeWithError:error];
        return;
    }
    [manager registerProcessForAuditToken:processHandle.auditToken];
    UIApplicationSceneSpecification *specification = [UIApplicationSceneSpecification specification];
    
    void (^updateSceneSettings)(id) = ^void(UIMutableApplicationSceneSettings *settings) {
        settings.canShowAlerts = YES;
        settings.cornerRadiusConfiguration = [[PrivClass(BSCornerRadiusConfiguration) alloc] initWithTopLeft:self.view.layer.cornerRadius bottomLeft:self.view.layer.cornerRadius bottomRight:self.view.layer.cornerRadius topRight:self.view.layer.cornerRadius];
        settings.displayConfiguration = UIScreen.mainScreen.displayConfiguration;
        settings.foreground = YES;
        //settings.interruptionPolicy = 2; // reconnect
        settings.level = 1;
        settings.persistenceIdentifier = self.dataUUID;
        settings.statusBarDisabled = !self.isNativeWindow;
        //settings.previewMaximumSize =
        //settings.deviceOrientationEventsEnabled = YES;
        if(!self.usesHostingControllerAPI) {
            settings.safeAreaInsetsPortrait = self.view.safeAreaInsets;
            // RafiSign playkill round-7 cure (C3): on the legacy
            // road, let the scene be born fully specified, as the
            // legacy-era code created it — frame, device
            // orientation, interface orientation and periphery
            // insets carried in the initial settings instead of
            // deferred to the F-5 willActivate push (which still
            // runs afterwards and re-pushes the same values, so
            // this thins the synchronous post-creation traffic on
            // a seconds-old scene). The four values are computed
            // exactly as the legacy era computed them, and as the
            // Coordinator's willActivate still computes them. The
            // hosting branch never enters this gate, so its
            // creation payload is untouched.
            settings.deviceOrientation = UIDevice.currentDevice.orientation;
            settings.interfaceOrientation = UIApplication.sharedApplication.statusBarOrientation;
            if(UIInterfaceOrientationIsLandscape(settings.interfaceOrientation)) {
                settings.frame = CGRectMake(0, 0, self.view.frame.size.height, self.view.frame.size.width);
            } else {
                settings.frame = CGRectMake(0, 0, self.view.frame.size.width, self.view.frame.size.height);
            }
            settings.peripheryInsets = self.view.window.safeAreaInsets;
        }
    };
    void (^updateSceneClientSettings)(id) = ^void(UIMutableApplicationSceneClientSettings *clientSettings) {
        clientSettings.interfaceOrientation = UIInterfaceOrientationPortrait;
        clientSettings.statusBarStyle = 0;
    };

    // RafiSign playkill round-3 fix (item 3): on iOS 27+ the
    // _UISceneHostingController presenter path is a proven trap.
    // Device crash log 2026-12-03 15:07:35 (+0300): EXC_BREAKPOINT
    // inside -[FBSceneWorkspace scene:didPrepareUpdate:], reached
    // from -[FBScene activate:] during the settings update the
    // hosting machinery drives SYNCHRONOUSLY when _contentView is
    // added at the end of this method (trap frames: _UISceneHosting
    // ActivationStateHostComponent _activate: <= _scene: isMovingTo
    // Parent: <= _UISceneRelationshipManagementHostComponent
    // _scenePresenterIsMovingToWindow: <= _UIScenePresentationView
    // didMoveToWindow <= addSubview). FrontBoard asserts on the
    // scene the hosting controller built from our process identity
    // and settings, and the host dies with the guest still alive.
    // The legacy FBSceneManager path below shares none of that
    // machinery: the scene is created explicitly under a fixed
    // identity (sceneID:LiveProcess-<dataUUID>) and the presenter
    // is activated by our own call BEFORE the content view is
    // attached, so no activation rides the addSubview. Route iOS
    // 27+ through it; iOS 18–26 keep the modern path byte-identical
    // and iOS 16–17 already use the legacy path. Both branch bodies
    // below are unchanged.
    BOOL rsUseHostingPresenter = NO;
    if (@available(iOS 18.0, *)) {
        rsUseHostingPresenter = YES;
        if (@available(iOS 27.0, *)) {
            rsUseHostingPresenter = NO;
        }
    }
    if (rsUseHostingPresenter) {
        // Use new API for iOS 18+. While some of these APIs are available since 17.0, we're only interested in fixing event deferring issue
        _UISceneHostingControllerAdvancedConfiguration *config = [[_UISceneHostingControllerAdvancedConfiguration alloc] initWithProcessIdentity:processHandle.identity];
        config.sceneSpecification = specification;
        if (@available(iOS 27.0, *)) {} else {
            // on 27 manually adding this is not need, also setAdditionalExtensions: doesn't exist for some reason
            config.additionalExtensions = [NSOrderedSet orderedSetWithArray:@[
                PrivClass(_UISceneHostingEventDeferringExtension),
            ]];
        }
        self.hostingController = [[_UISceneHostingController alloc] initWithAdvancedConfiguration:config];
        /// !! do NOT use self.hostingController.sceneView here as it breaks keyboard focus on iOS 26 below. I have no idea why this happens even though both return the same object. Maybe sceneView didn't initialize its ViewController properly?
        self.contentView = self.hostingController.sceneViewController.view;
        self.contentView.clipsToBounds = NO;
        // _scenePresenter was a property in 26, but made only ivar in 27
        self.presenter = [self.contentView valueForKey:@"_scenePresenter"];
        self.sceneID = self.presenter.identifier;
        FBScene *scene = self.presenter.scene;
        [scene configureParameters:^(FBSMutableSceneParameters *parameters) {
            [parameters updateSettingsWithBlock:updateSceneSettings];
            [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        }];
        
        /// Fix keyboard focus by setting up event deferring extension. Previously we worked around it by changing identifier, but that broke other things
        _UISceneEventDeferringHostComponent *deferringComponent = self.hostingController._eventDeferringComponent;
        NSAssert(deferringComponent, @"Unexpectedly nil _UISceneEventDeferringHostComponent");
        if (@available(iOS 27.0, *)) { // _UIKeyboardArbiterUsesDeferringGraph()
            /// UIKitCore`__85-[_UIRemoteViewControllerSceneHostingImpl _viewServiceHostSessionDidConnectToClient:]_block_invoke
            /// iOS 27 requires setting up _UISceneEventDeferringHostComponent for keyboard focus to work
            
            /// Replicate these methods since they are made private
            /// -[_UISceneEventDeferringHostComponent setFirstResponderTrackingSelectionPath:]:
            [deferringComponent setValue:self forKey:@"_firstResponderTrackingSelectionPath"];
            // if (!deferringComponent->_flags.clientIsInChain) return;
            /// -[_UISceneEventDeferringHostComponent becomeFirstResponderIfNecessary]:
            // if (deferringComponent->_flags.maintainHostFirstResponderWhenClientWantsKeyboard)
            
            deferringComponent.grantBehavior = 2;
            deferringComponent.selectionRequestBehavior = 2;
        }
        /// UIKitCore`-[_UISceneHostingController createSceneWithConfiguration:]
        /// Lower iOS uses _UISceneHostingEventDeferringExtension, no further setup needed
        
        // Now it's time to get the initial settings from decorated VC
        [self.delegate appSceneVCWillActivateScene:self];
        [self addChildViewController:self.hostingController.sceneViewController];
        
        // For new API, let FBSSceneObserver send host scene events instead of NSExtensionContext
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center removeObserver:self.extension name:UIApplicationDidBecomeActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillEnterForegroundNotification object:UIApp];
    } else {
        self.sceneID = [NSString stringWithFormat:@"sceneID:%@-%@", @"LiveProcess", self.dataUUID];
        FBSMutableSceneDefinition *definition = [PrivClass(FBSMutableSceneDefinition) definition];
        definition.identity = [PrivClass(FBSSceneIdentity) identityForIdentifier:self.sceneID];
        definition.clientIdentity = [PrivClass(FBSSceneClientIdentity) identityForProcessIdentity:processHandle.identity];
        definition.specification = specification;
        
        FBSMutableSceneParameters *parameters = [PrivClass(FBSMutableSceneParameters) parametersForSpecification:specification];
        [parameters updateSettingsWithBlock:updateSceneSettings];
        [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        FBScene *scene = [[PrivClass(FBSceneManager) sharedInstance] createSceneWithDefinition:definition initialParameters:parameters];
        self.presenter = [scene.uiPresentationManager createPresenterWithIdentifier:self.sceneID];
        if(!scene || !self.presenter) {
            // RafiSign playkill round-7 hardening (nil-defence,
            // round-6 §5.2 item 6 — kept by round-7 §5.6 as
            // hardening, NOT the trap fix): if scene or presenter
            // creation came back nil, marching on would end at
            // [self.contentView addSubview:
            // self.presenter.presentationView] with a nil view
            // and raise. Route through the launch-failure path
            // instead — cause stamp + exactly one history record
            // naming the nil piece + delegate error delivery, the
            // same shape as the dead-pid guard above. No
            // destroy-then-retry (round-7 §5.6): a retry cannot
            // run if creation itself is the trap site, and the
            // identity-collision variant it targeted remains
            // hypothetical.
            NSString* rsNilPiece = !scene ? @"scene" : @"presenter";
            NSError* error = [NSError errorWithDomain:@"LiveProcess" code:4 userInfo:@{NSLocalizedDescriptionKey: @"Failed to start app. Scene could not be created"}];
            [AppSceneViewController rsRecordDeathCause:@"launch-failed" forBundleId:self.bundleId];
            [RafiSignHistoryRecorder recordWithKind:@"guest-launch" outcome:@"failed" detail:[NSString stringWithFormat:@"%@: %@ creation returned nil at scene setup (%@ %ld: %@)", self.bundleId, rsNilPiece, error.domain, (long)error.code, error.localizedDescription]];
            [self.delegate appSceneVC:self didInitializeWithError:error];
            return;
        }
        [self.presenter modifyPresentationContext:^(UIMutableScenePresentationContext *context) {
            context.appearanceStyle = 2;
        }];
        [self.presenter activate];
        
        self.contentView = [[UIView alloc] init];
        [self.contentView addSubview:self.presenter.presentationView];

        // RafiSign playkill round-5 fix (step 1, F-5): the hosting
        // branch above calls appSceneVCWillActivateScene during
        // setup; this branch never did (guard audit F-5), so on the
        // legacy road the delegate's initial settings push,
        // orientation forwarding and frame setup began only at the
        // first reattachForForeground. Call it here with the same
        // timing — scene created and presenter activated, content
        // view built, before the shared tail attaches the content
        // view — and the same single argument the hosting branch
        // passes, so a legacy guest's first session starts from the
        // same activation state. Both delegates implement the
        // selector (the Coordinator and Decorated), and the hosting
        // branch has always made this call unconditionally. The
        // hosting branch is untouched, so iOS 18–26 behaviour is
        // unchanged; iOS 16–17 take the same legacy road and get
        // the same correction.
        [self.delegate appSceneVCWillActivateScene:self];
    }
    [self.view addSubview:_contentView];
    
    // If we have a staging URL scheme, pass it now
    NSString *launchUrl = [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    if(launchUrl) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
        [self openURLScheme:launchUrl];
    }
    
    __weak typeof(self) weakSelf = self;
    [self.extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf rsHandleExtensionInterruption];
    }];
    self.contentView.layer.anchorPoint = CGPointMake(0, 0);
    self.contentView.layer.position = CGPointMake(0, 0);
    
    [self.view.window.windowScene _registerSettingsDiffActionArray:@[self] forKey:self.sceneID];
    // RafiSign 2.5.2: start consuming the guest's own orientation
    // requests (its client settings) — both roads have a live
    // presenter and scene here.
    [self rsObserveGuestClientSettings];
    // RafiSign playkill round-3 fix (item 1): launch-stage beacon —
    // presenter setup completed; the launch sequence is done.
    // Round-5 step 1: carries the attempt's dataUUID, like the
    // "pid" and "presenter-entry" stamps above.
    [RafiSignLaunchBeaconRecorder markWithStage:@"presenter-done" dataUUID:self.dataUUID];
}

// RafiSign 2.5.2: guest-initiated orientation requests. A guest's
// player asking for landscape (its fullscreen button) writes the
// request into the scene's CLIENT settings; until now nothing
// consumed them after creation — the creation seed in
// setUpAppPresenter was the only client-settings write in this
// file, so the request died there (2.5.2 investigation §2.2).
// Observe the scene's client settings and hand the requested
// orientation to the delegate, which owns orientation policy
// (the native-road Coordinator). Registration is guarded: on a
// system whose FBScene has no addObserver:, observation silently
// never happens and device-orientation forwarding is unaffected.
- (void)rsObserveGuestClientSettings {
    if(self.rsObservingGuestClientSettings) {
        return;
    }
    FBScene *scene = self.presenter.scene;
    if(!scene || ![scene respondsToSelector:@selector(addObserver:)]) {
        // RafiSign 2.5.4 (audit-254 D1): this failure used to be
        // silent, which made the guest-request trigger unprovable
        // on device — the export could not distinguish "the guest
        // never asked" from "the observer never registered".
        // Record which half failed.
        [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"observer-unavailable" detail:[NSString stringWithFormat:@"%@: guest client-settings observer NOT registered (%@); the guest's own orientation requests will not be forwarded", self.bundleId, scene ? @"FBScene has no addObserver:" : @"no scene"]];
        return;
    }
    [scene addObserver:self];
    self.rsObservingGuestClientSettings = YES;
    // RafiSign 2.5.5 (audit-255 C1): a fresh observation starts
    // with no forwarded value, so the guest's first real request
    // after (re)registration always forwards.
    self.rsLastForwardedClientOrientation = UIInterfaceOrientationUnknown;
    [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"observer-registered" detail:[NSString stringWithFormat:@"%@: guest client-settings observer registered; the guest's own orientation requests will be forwarded", self.bundleId]];
}

- (void)scene:(FBScene *)scene didUpdateClientSettings:(FBSSceneClientSettingsDiff *)diff {
    if(!self.isNativeWindow) {
        return;
    }
    // Read the request synchronously (client settings are
    // immutable snapshots); observer delivery is not documented
    // as main-queue, and the delegate drives UIKit, so hop before
    // handing it over.
    UIInterfaceOrientation requested = scene.clientSettings.interfaceOrientation;
    if(requested == UIInterfaceOrientationUnknown) {
        return;
    }
    // RafiSign 2.5.5 (audit-255 C1): transition-only forwarding.
    // A diff whose orientation equals the last forwarded value is
    // an ECHO — the guest re-asserting the state it already has
    // (players republish client settings for track/playback
    // changes) — not a request. Echoes are neither forwarded nor
    // recorded: forwarding them flooded the history (see the ivar
    // note) and could revert a host-side landscape push with a
    // stale portrait re-assertion. The comparison and the store
    // happen here, synchronously, so two diffs racing the main
    // queue hop cannot both pass as transitions.
    if(requested == self.rsLastForwardedClientOrientation) {
        return;
    }
    self.rsLastForwardedClientOrientation = requested;
    dispatch_async(dispatch_get_main_queue(), ^{
        if(self.isAppRunning && [self.delegate respondsToSelector:@selector(appSceneVC:guestDidRequestInterfaceOrientation:)]) {
            // RafiSign 2.5.4 (audit-254 D1): record each forwarded
            // guest request — paired with the push line the
            // delegate's push records, the export can now show
            // the whole chain (request -> push -> read-back)
            // instead of none of it.
            [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"guest-request" detail:[NSString stringWithFormat:@"%@: guest requested %@; forwarding to the window delegate", self.bundleId, rsOrientationName(requested)]];
            [self.delegate appSceneVC:self guestDidRequestInterfaceOrientation:requested];
        }
    });
}

- (void)terminate {
    if(self.isAppRunning) {
        [self.extension _kill:SIGTERM];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.extension _kill:SIGKILL];
        });
    } else if(!self.identifier) {
        // RafiSign batch 2 (B2-10): no process exists yet — the
        // extension request is still in flight. Flag it so the
        // completion handler kills the guest the moment it starts
        // instead of letting it run invisibly behind a closed
        // window. (Once an identifier exists the guest either is
        // running, handled above, or already exited, where there
        // is nothing to cancel.)
        self.isLaunchCancelled = YES;
    }
}

- (void)_performActionsForUIScene:(UIScene *)scene withUpdatedFBSScene:(id)fbsScene settingsDiff:(FBSSceneSettingsDiff *)diff fromSettings:(UIApplicationSceneSettings *)settings transitionContext:(id)context lifecycleActionType:(uint32_t)actionType {
    if(!self.isAppRunning) {
        [self appTerminationCleanUp];
    }
    if(!diff) return;
    
    UIMutableApplicationSceneSettings *baseSettings = [diff settingsByApplyingToMutableCopyOfSettings:settings];
    UIApplicationSceneTransitionContext *newContext = [context copy];
    newContext.actions = nil;
    [self.delegate appSceneVC:self didUpdateFromSettings:baseSettings transitionContext:newContext lifecycleActionType:actionType];
}

- (void)viewWillLayoutSubviews {
    /// For native window we let iPadOS handle it however it wants, which is usually live resize (autoresizingMask set in appSceneVCWillActivateScene)
    if(_contentView.autoresizingMask != (UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight)) {
        [self updateFrameWithSettingsBlock:nil];
    }
}
- (void)updateFrameWithSettingsBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block {
    __block int currentDebounceToken = ++_resizeDebounceToken;
    dispatch_block_t queueBlock = ^{
        if(currentDebounceToken != self.resizeDebounceToken) {
            return;
        }
        [self updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.deviceOrientation = UIDevice.currentDevice.orientation;
            // RafiSign 2.5.4 (audit-254 F1): the orientation term
            // comes from the SCENE's own current settings, never
            // from the host window scene. The host scene on iPhone
            // is permanently portrait, so the old term reverted
            // every landscape the 2.5.3 direct push delivered on
            // the very next layout pass — and the born-maximized
            // window guarantees one within seconds (the chrome
            // auto-hide at ~3 s, and every tap that reveals the
            // chrome). The native road disarmed this same trap in
            // 2.5.2 by REMOVING the re-send from the Coordinator's
            // forwardOrientation (MultitaskAppWindow.swift: "would
            // have undone this push"); the re-send cannot be
            // removed here — the decorated road's live resize
            // rides this method's frame term — so it re-sends
            // the guest's OWN orientation instead: a pushed
            // landscape survives, and a guest that never rotated
            // keeps the orientation it already has. The host
            // value survives only as the no-scene fallback: before
            // a presenter exists there is no push to protect and
            // the old behaviour is the only one available. The
            // frame transposition below reads the same term, so
            // frame and orientation now agree.
            // RafiSign 2.5.5 (relay-review-254 hardening): the term
            // is read from the SETTINGS OBJECT THIS BLOCK IS
            // MUTATING, not from a second read of
            // presenter.scene.settings. The 2.5.4 code read the
            // presenter snapshot — a different object from the one
            // being written — so a layout pass landing after a
            // push but before the snapshot reflected it could
            // write the old portrait back (the relay panel's
            // stale-snapshot race). The block's own settings ARE
            // the scene's live settings (legacy path) or their
            // mutable copy (hosting path), so their current
            // orientation is the value being preserved, with no
            // second snapshot to lag. The host fallback now fires
            // only when that value is Unknown — there is then no
            // scene orientation to protect.
            UIInterfaceOrientation rsNewOrientation = settings.interfaceOrientation;
            if(rsNewOrientation == UIInterfaceOrientationUnknown) {
                rsNewOrientation = self.view.window.windowScene.interfaceOrientation;
            }
            if(rsNewOrientation != settings.interfaceOrientation) {
                // RafiSign 2.5.4 (audit-254 D1): an orientation
                // CHANGE through this re-push is recorded as it
                // happens, so an overwrite is visible in the
                // export instead of inferred. Same-value re-sends
                // — the steady state after F1 — stay silent.
                // (2.5.5: with the term sourced from the settings
                // object itself, this now fires only on the
                // Unknown→host-value fallback — a genuine change
                // of the scene's orientation by this pass.)
                [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"repush" detail:[NSString stringWithFormat:@"%@: layout re-push changes orientation %@ -> %@", self.bundleId, rsOrientationName(settings.interfaceOrientation), rsOrientationName(rsNewOrientation)]];
            }
            settings.interfaceOrientation = rsNewOrientation;
            CGRect frame = self.view.frame;
            if(!self.usesHostingControllerAPI) {
                frame.size.width /= self.scaleRatio;
                frame.size.height /= self.scaleRatio;
            }
            if(UIInterfaceOrientationIsLandscape(settings.interfaceOrientation)) {
                CGSize size = frame.size;
                frame.size.width = size.height;
                frame.size.height = size.width;
            }
            settings.frame = frame;
            if(block) {
                block(settings);
            }
        }];
    };
    if(_shouldSkipDebounceOnce) {
        _shouldSkipDebounceOnce = NO;
        queueBlock();
    } else {
        dispatch_time_t delay = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC));
        dispatch_after(delay, dispatch_get_main_queue(), queueBlock);
    }
}
- (void)updateSettingsWithBlock:(void(^)(UIMutableApplicationSceneSettings *settings))updateSettingsBlock {
    if(_shouldIgnoreSceneUpdates) {
        // Ignore all updates when in PiP mode
        return;
    }
    
    if(!_hostingController && self.contentView) {
        // Legacy path
        [self.presenter.scene updateSettingsWithBlock:updateSettingsBlock];
        return;
    }
    
    /// iOS 18.0 path, most are automatically handled by setting values to _UISceneHostingViewController
    /// This is also reachable on legacy path when contentView is nil during early setup
    UIMutableApplicationSceneSettings *tempSettings = [self.presenter.scene.settings mutableCopy];
    if(!tempSettings) {
        tempSettings = [UIMutableApplicationSceneSettings new];
    }
    updateSettingsBlock(tempSettings);
    CGRect frame = tempSettings.frame;
    if(UIInterfaceOrientationIsLandscape(tempSettings.interfaceOrientation)) {
        frame = CGRectMake(frame.origin.x, frame.origin.y, frame.size.height, frame.size.width);
    }
    
    if (self.contentView) {
        BOOL isiOS26 = NO;
        if(@available(iOS 19.0, *)) { if(@available(iOS 27.0, *)) {} else isiOS26 = YES; }
        // Discard position
        frame.origin = CGPointZero;
        self.contentView.frame = frame;
    } else {
        // This method can be called while contentView is nil to set up initial frame
        self.view.frame = frame;
    }
}

- (BOOL)isAppRunning {
    return _pid > 0 && getpgid(_pid) > 0;
}

// RafiSign fix wave (F1.1): cleanup split in two halves so a
// backgrounded guest's death can destroy its scene resources
// WITHOUT firing the exit delegate — the delegate call is what
// tears the window down and (in native mode) gates the relaunch,
// and for a detached guest both must wait until the host returns
// to the foreground. appTerminationCleanUp keeps its historic
// combined semantics for every existing caller.
- (void)rsDestroySceneResources {
    if(_sceneResourcesDestroyed) {
        return;
    }
    _sceneResourcesDestroyed = true;
    // RafiSign 2.5.2: stop observing the guest's client settings
    // before the scene and presenter are torn down below.
    if(self.rsObservingGuestClientSettings) {
        self.rsObservingGuestClientSettings = NO;
        // RafiSign 2.5.5 (audit-255 C1): the next observation (a
        // rebuilt presenter re-registers) starts transition-fresh.
        self.rsLastForwardedClientOrientation = UIInterfaceOrientationUnknown;
        FBScene *rsScene = self.presenter.scene;
        if(rsScene && [rsScene respondsToSelector:@selector(removeObserver:)]) {
            [rsScene removeObserver:self];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if(self.sceneID) {
            [[PrivClass(FBSceneManager) sharedInstance] destroyScene:self.sceneID withTransitionContext:nil];
        }
        if(self.usesHostingControllerAPI) {
            if(@available(iOS 17.0, *)) {
                [self.hostingController invalidate];
                [self.hostingController.sceneViewController removeFromParentViewController];
                self.hostingController = nil;
            }
        } else if(self.presenter){
            [self.presenter deactivate];
            [self.presenter invalidate];
        }
        self.presenter = nil;

        [MultitaskManager unregisterMultitaskContainerWithContainer:self.dataUUID];
    });
}

- (void)rsFireExitDelegateIfNeeded {
    if(_exitDelegateFired) {
        return;
    }
    _exitDelegateFired = true;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate appSceneVCAppDidExit:self];
    });
}

- (void)appTerminationCleanUp {
    if(_isAppTerminationCleanUpCalled) {
        return;
    }
    _isAppTerminationCleanUpCalled = true;
    // RafiSign 2.5.2: the launch-mode choice that selected this
    // guest's road (MultitaskManager's registry, read in init)
    // dies with the guest — a later launch of the same container
    // starts from the global default unless the chooser speaks
    // again.
    [MultitaskManager clearLaunchNativeSceneChoiceWithContainer:self.dataUUID];
    [self rsDestroySceneResources];
    [self rsFireExitDelegateIfNeeded];
}

- (void)setBackgroundNotificationEnabled:(bool)enabled {
    if(self.usesHostingControllerAPI) {
        /// Issue with new API: FBSSceneObserver takes priority over to send UIApplicationWillResignActiveNotification regressed #942,
        /// so here we make it foreground (UIApplicationDidBecomeActiveNotification) again.
        [self.presenter.scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.foreground = YES;
            settings.deactivationReasons = 0;
        }];
        return;
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if(enabled) {
        // Re-add UIApplicationDidEnterBackgroundNotification
        [center addObserver:self.extension selector:@selector(_hostDidEnterBackgroundNote:) name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center addObserver:self.extension selector:@selector(_hostWillResignActiveNote:) name:UIApplicationWillResignActiveNotification object:UIApp];
    } else {
        // Remove UIApplicationDidEnterBackgroundNotification so apps like YouTube can continue playing video
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
    }
}

- (void)viewDidMoveToWindow:(UIWindow *)newWindow shouldAppearOrDisappear:(BOOL)appear {
    [super viewDidMoveToWindow:newWindow shouldAppearOrDisappear:appear];
    if(!newWindow) {
        if(self.sceneID) {
            [self.view.window.windowScene _unregisterSettingsDiffActionArrayForKey:self.sceneID];
        }
        self.delegate = nil;
    }
}

- (void)openURLScheme:(NSString *)urlString {
    // RafiSign 2.5.1 (W1 ④, site D1): the payload literal below was
    // fed the raw urlString — a nil one (a caller reading an unset
    // launch-url default) threw at the literal, and a malformed one
    // produced a nil NSURL for UIOpenURLAction. Drop the delivery
    // instead; a running guest never dies over a deep link.
    if(urlString.length == 0) {
        return;
    }
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        // pull from UserDefaults.standard.setValue(launchURLStr, forKey: "launchAppUrlScheme")
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        NSURL *url = [NSURL URLWithString:urlString];
        if(url) {
            context.payload = @{UIApplicationLaunchOptionsURLKey: urlString};
            context.actions = [NSSet setWithObject:[[UIOpenURLAction alloc] initWithURL:url]];
        }
        return context;
    }];
}

- (void)handleStatusBarTapAction:(UIAction *)action {
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        context.actions = [NSSet setWithObject:action];
        return context;
    }];
}

- (BOOL)usesHostingControllerAPI {
    return _hostingController != nil;
}

// RafiSign playkill round-2 fix (item 1c): the last silent branch.
// A controller that deallocates with its cleanup never run and no
// death cause recorded takes an unrecorded guest session with it:
// either the launch never produced a working scene (no identifier,
// or setUpAppPresenter never ran), or the extension request was
// still live and the exit was never processed — the teardown
// fingerprint when the SwiftUI dismantle road also missed. Every
// processed road stamps first (interruption funnel, the SwiftUI
// close paths, the Coordinator's self-exit, the launch-failure
// records above), so the two gates below keep this to genuinely
// unrecorded deaths. Ivars are read directly: no delegate, no
// async work, only defaults writes, which are safe in dealloc.
- (void)dealloc {
    if(_bundleId != nil && !_isAppTerminationCleanUpCalled
       && [AppSceneViewController rsDeathCauseForBundleId:_bundleId] == nil) {
        if(_identifier == nil || _sceneID == nil) {
            [AppSceneViewController rsRecordDeathCause:@"launch-failed" forBundleId:_bundleId];
            [RafiSignHistoryRecorder recordWithKind:@"guest-launch" outcome:@"failed" detail:[NSString stringWithFormat:@"%@: view controller deallocated before its scene was activated (identifier %@)", _bundleId, _identifier ? @"present" : @"nil"]];
        } else {
            [AppSceneViewController rsRecordDeathCause:@"teardown-unrecorded" forBundleId:_bundleId];
            [RafiSignHistoryRecorder recordWithKind:@"guest-death" outcome:@"info" detail:[NSString stringWithFormat:@"%@: view controller deallocated with a live extension request and no recorded exit", _bundleId]];
        }
    }
}

@end
 
