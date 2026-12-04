#import "DecoratedAppSceneViewController.h"
#import "ResizeHandleView.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "AppSceneViewController.h"
#import "UIKitPrivate+MultitaskSupport.h"
#import "PiPManager.h"
#import "VirtualWindowsHostView.h"
#import "../../LiveContainer/Localization.h"
#import "../../LiveContainer/LCSharedUtils.h"
#import "LCAppInfo.h"
#import "utils.h"

// RafiSign 2.5.4 (audit-254 D1): orientation names for the
// guest-orientation history lines (twin of the helper in
// AppSceneViewController.m; file-local in both, like the
// recorders they feed).
static NSString *rsOrientationName(UIInterfaceOrientation orientation) {
    switch(orientation) {
        case UIInterfaceOrientationPortrait: return @"portrait";
        case UIInterfaceOrientationPortraitUpsideDown: return @"portraitUpsideDown";
        case UIInterfaceOrientationLandscapeLeft: return @"landscapeLeft";
        case UIInterfaceOrientationLandscapeRight: return @"landscapeRight";
        default: return @"unknown";
    }
}

@interface DecoratedAppSceneViewController() <UIGestureRecognizerDelegate>
@property(nonatomic) NSArray* activatedVerticalConstraints;
@property(nonatomic) NSString* dataUUID;
@property(nonatomic) int pid;
@property(nonatomic) CGRect originalFrame;
@property(nonatomic) UIBarButtonItem *maximizeButton;
@property(nonatomic) bool isAppTerminationRequested;
// RafiSign 2.5.1 (W4): the green chrome button as a real control
// (tap = true fullscreen, long-press = the window menu), and the
// fullscreen chrome auto-hide state + idle-timer token.
@property(nonatomic) UIButton *rsMaximizeControl;
@property(nonatomic) BOOL rsChromeHidden;
@property(nonatomic) NSInteger rsChromeHideToken;
// RafiSign 2.5.1 (W5): the first-frame placeholder surface
// (see setupDecoratedView) — removed on scene activation,
// on init error, and on exit.
@property(nonatomic) UIView *rsPlaceholderView;
@end

@implementation DecoratedAppSceneViewController
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC launchFullscreen:(BOOL)launchFullscreen {
    self = [super initWithNibName:nil bundle:nil];
    self.view = [[UIStackView alloc] initWithFrame:self.view.frame];
    [MultitaskDockManager.shared.windowHostingView addSubview:self.view];
    [rootVC addChildViewController:self];
    
    _dataUUID = dataUUID;
    _scaleRatio = 1.0;
    // RafiSign batch 2 (B2-12): a shortcut launch starts maximized —
    // setupDecoratedView then stores the normalized windowed frame
    // as usual and the scene's FIRST settings frame is the
    // fullscreen frame (the same updateMaximizedFrameWithSettings
    // path the maximize button uses), with no staged window and no
    // maximize transition to wait for. Scale starts at 1.0 via the
    // B2-8 restore below (a stored explicit choice still wins,
    // exactly as with the maximize button).
    _isMaximized = [NSUserDefaults.lcUserDefaults boolForKey:@"LCLaunchMultitaskMaximized"] || launchFullscreen;
    _appSceneVC = [[AppSceneViewController alloc] initWithBundleId:bundleId dataUUID:dataUUID delegate:self];
    // RafiSign batch 2 (B2-8): restore this app's explicit scale
    // choice if the user stored one via the slider; otherwise the
    // window starts at exactly 1.0.
    CGFloat storedScale = 0;
    if([self hasStoredScaleRatio:&storedScale] && storedScale > 0) {
        _scaleRatio = storedScale;
        _appSceneVC.scaleRatio = storedScale;
    }
    self.title = windowName;
    [self setupDecoratedView];
    
    [MultitaskDockManager.shared addRunningApp:windowName appUUID:dataUUID view:self.view];
    
    // RafiSign 2.5.1 (W4): the window menu (PiP / copy PID /
    // scale) used to hang off the navigation item's TITLE menu
    // provider, and the green button's "maximize" stopped at a
    // safe-area-inset frame with the chrome bar permanently on
    // top — on device the menu was the discoverable action and
    // true fullscreen did not exist (batch251-spec W4, Rafi
    // 2026-12-03). Now the green button is a real control: a TAP
    // toggles true fullscreen (maximizeWindow), and the menu
    // lives on its LONG PRESS (showsMenuAsPrimaryAction = NO
    // makes UIKit present a UIButton's menu on long press). The
    // menu content is built by rsRefreshWindowMenu, which runs
    // again when the pid lands.
    UIImage *minimizeImage = [UIImage systemImageNamed:@"minus.circle"];
    UIImageConfiguration *minimizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    minimizeImage = [minimizeImage imageWithConfiguration:minimizeConfig];
    UIBarButtonItem *minimizeButton = [[UIBarButtonItem alloc] initWithImage:minimizeImage style:UIBarButtonItemStylePlain target:self action:@selector(minimizeWindow)];
    minimizeButton.tintColor = [UIColor systemYellowColor];
    
    NSString *maximizeImageName = _isMaximized ? @"arrow.down.right.and.arrow.up.left.circle" : @"arrow.up.left.and.arrow.down.right.circle";
    UIImage *maximizeImage = [UIImage systemImageNamed:maximizeImageName];
    UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    maximizeImage = [maximizeImage imageWithConfiguration:maximizeConfig];
    // RafiSign 2.5.1 (W4): green button as a UIButton control —
    // tap fires maximizeWindow; the window menu is attached by
    // rsRefreshWindowMenu and presented on long press.
    UIButton *maximizeControl = [UIButton buttonWithType:UIButtonTypeSystem];
    [maximizeControl setImage:maximizeImage forState:UIControlStateNormal];
    maximizeControl.tintColor = [UIColor systemGreenColor];
    maximizeControl.showsMenuAsPrimaryAction = NO;
    [maximizeControl addTarget:self action:@selector(maximizeWindow) forControlEvents:UIControlEventTouchUpInside];
    self.rsMaximizeControl = maximizeControl;
    self.maximizeButton = [[UIBarButtonItem alloc] initWithCustomView:maximizeControl];
    [self rsRefreshWindowMenu];

    UIImage *closeImage = [UIImage systemImageNamed:@"xmark.circle"];
    UIImageConfiguration *closeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    closeImage = [closeImage imageWithConfiguration:closeConfig];
    UIBarButtonItem *closeButton = [[UIBarButtonItem alloc] initWithImage:closeImage style:UIBarButtonItemStylePlain target:self action:@selector(closeWindow)];
    closeButton.tintColor = [UIColor systemRedColor];
    
    NSArray *barButtonItems = @[closeButton, self.maximizeButton, minimizeButton];
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        // resize handle overlaps the close button, so put the buttons on the left
        self.navigationItem.leftBarButtonItems = barButtonItems;
    } else {
        self.navigationItem.rightBarButtonItems = barButtonItems;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
    });

    // RafiSign fix wave (F3.2): watch device rotation so a
    // virtual window can ask the host scene to rotate (below).
    [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(rsDeviceOrientationDidChange:) name:UIDeviceOrientationDidChangeNotification object:nil];

    // RafiSign 2.5.1 (W4): a window born maximized (B2-12 shortcut
    // launch) starts with its chrome visible and the auto-hide
    // idle timer running, exactly like a manual maximize.
    if(_isMaximized) {
        [self rsScheduleChromeHide];
    }

    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:UIDeviceOrientationDidChangeNotification object:nil];
    // RafiSign 2.5.5 (audit-255 C3): a closing window hands the
    // host scene back its portrait policy — the widened mask was
    // this window's rotation session, and it must not outlive
    // it. (No geometry request here: if the scene is landscape
    // it returns on the system's own terms once the mask is
    // portrait again; the export's host-rotation-actual lines
    // from the session remain the evidence.)
    if(RafiSignHostRotationPolicy.desiredMask != UIInterfaceOrientationMaskPortrait) {
        RafiSignHostRotationPolicy.desiredMask = UIInterfaceOrientationMaskPortrait;
        RafiSignHostRotationPolicy.generation = RafiSignHostRotationPolicy.generation + 1;
    }
}

// RafiSign 2.5.1 (W4): the window menu, rebuilt whenever the
// pid lands or the running state changes. Contents are the old
// title-menu items (PiP, copy PID, scale slider) plus the F-B
// honest-scoping line directly under the PiP action: the
// floating window's picture lives inside RafiSign — sound
// continues outside, the picture returns on return
// (batch251-spec W4 fix shape 5; the canonical copy is
// RafiSignWordings.pipScope, mirrored here as a literal because
// the Swift wordings enum is not bridged to ObjC).
- (void)rsRefreshWindowMenu {
    if(!self.appSceneVC.isAppRunning) {
        self.rsMaximizeControl.menu = [UIMenu menuWithTitle:NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", nil) children:@[]];
        return;
    }
    UIAction *pipScopeInfo = [UIAction actionWithTitle:@"صورة النافذة العائمة تبقى داخل رافي ساين — الصوت يكمّل برّه، والصورة ترجع من ترجع للتطبيق" image:nil identifier:nil handler:^(__kindof UIAction * _Nonnull action) {}];
    pipScopeInfo.attributes = 1; // UIActionAttributesDisabled (1<<0) — the named constant does not resolve in this file's import context (builds #48/#49), the numeric value is the documented constant
    // The menu is STORED on the button (the old title-menu
    // provider rebuilt a transient menu per presentation), so
    // the handlers capture weakSelf — a strong capture would
    // cycle VC -> bar item -> button -> menu -> handler -> VC
    // and the window could never deallocate.
    __weak typeof(self) weakSelf = self;
    NSArray *menuItems = @[
        [UIAction actionWithTitle:@"lc.multitask.enablePip".loc image:[UIImage systemImageNamed:@"pip.enter"] identifier:nil handler:^(UIAction * _Nonnull action) {
            if ([PiPManager.shared isPiPWithVC:weakSelf.appSceneVC]) {
                [PiPManager.shared stopPiP];
            } else {
                [PiPManager.shared startPiPWithVC:weakSelf.appSceneVC];
            }
        }],
        pipScopeInfo,
        [UIAction actionWithTitle:@"lc.multitask.copyPid".loc image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction * _Nonnull action) {
            UIPasteboard.generalPasteboard.string = @(weakSelf.appSceneVC.pid).stringValue;
        }],
        [UICustomViewMenuElement elementWithViewProvider:^UIView *(UICustomViewMenuElement *element) {
            return [weakSelf scaleSliderViewWithTitle:@"lc.multitask.scale".loc min:0.5 max:2.0 value:weakSelf.scaleRatio stepInterval:0.01];
        }]
    ];
    NSString *pidText = [NSString stringWithFormat:@"PID: %d", self.pid];
    self.rsMaximizeControl.menu = [UIMenu menuWithTitle:pidText children:menuItems];
}

// RafiSign 2.5.1 (W4): fullscreen chrome auto-hide. While the
// window is maximized ("true fullscreen"), the chrome bar hides
// itself after a short idle interval so it never sits over the
// guest's video («هذا الشريط» — Rafi, 2026-12-03); a tap on the
// window brings it back and restarts the interval. The hide
// itself rides the existing updateVerticalConstraints collapse
// (navBarHeight 0 + the guest frame re-push), driven by
// rsChromeHidden. The idle timer is a token-guarded
// dispatch_after, the same pattern as the resize debounce in
// AppSceneViewController — no retained timer, no cycle.
- (void)rsScheduleChromeHide {
    NSInteger token = ++self.rsChromeHideToken;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if(token != self.rsChromeHideToken || !self.isMaximized || self.rsChromeHidden) {
            return;
        }
        self.rsChromeHidden = YES;
        [self updateVerticalConstraints];
    });
}

- (void)rsRevealChrome {
    if(self.rsChromeHidden) {
        self.rsChromeHidden = NO;
        [self updateVerticalConstraints];
    }
    if(self.isMaximized) {
        [self rsScheduleChromeHide];
    }
}

- (void)rsCancelChromeHide {
    self.rsChromeHideToken++;
    if(self.rsChromeHidden) {
        self.rsChromeHidden = NO;
        [self updateVerticalConstraints];
    }
}

// Tap watcher on the window (installed in setupDecoratedView):
// observes only — cancelsTouchesInView is NO and recognition is
// simultaneous, so the guest receives every tap exactly as
// before; the watcher only feeds the chrome idle state.
- (void)rsChromeTapped:(UITapGestureRecognizer *)recognizer {
    if(!self.isMaximized) {
        return;
    }
    if(!self.rsChromeHidden) {
        // Taps on the bar itself are the bar's own business.
        CGPoint point = [recognizer locationInView:self.view];
        if([self.navigationBar pointInside:[self.navigationBar convertPoint:point fromView:self.view] withEvent:nil]) {
            return;
        }
    }
    [self rsRevealChrome];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

// The hosting view's subviews are z-ordered (touchesBegan brings
// a touched window to the front; VirtualWindowsHostView's own
// status-bar routing uses subviews.lastObject as "the frontmost
// app window" the same way).
- (BOOL)rsIsFrontmostWindow {
    return !self.view.hidden && self.view.superview.subviews.lastObject == self.view;
}

// RafiSign 2.5.5 (audit-255 C3): this guest's per-app orientation
// lock (LCOrientationLock), read from the guest's own
// LCAppInfo.plist — the same store LCAppInfo's getter reads,
// resolved the same way the native Coordinator's matcher
// resolves it (DataManager matches on relativeBundlePath, and
// the transport bundleId this controller holds IS the
// relativeBundlePath). Read directly from the plist instead of
// instantiating LCAppInfo: the init migrates and can WRITE the
// guest's Info.plist, a side effect a rotation callback must not
// have. Missing file/key = Disabled, exactly LCAppInfo's default.
- (LCOrientationLock)rsGuestOrientationLock {
    NSString *bundleId = self.appSceneVC.bundleId;
    if(!bundleId) {
        return Disabled;
    }
    NSMutableArray<NSString*> *folders = [NSMutableArray array];
    NSURL *docURL = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
    if(docURL) {
        [folders addObject:[docURL URLByAppendingPathComponent:[NSString stringWithFormat:@"Applications/%@", bundleId]].path];
    }
    NSURL *groupURL = [LCSharedUtils appGroupPath];
    if(groupURL) {
        [folders addObject:[groupURL URLByAppendingPathComponent:[NSString stringWithFormat:@"LiveContainer/Applications/%@", bundleId]].path];
    }
    for(NSString *folder in folders) {
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"LCAppInfo.plist"]];
        NSNumber *lock = info[@"LCOrientationLock"];
        if(lock) {
            return (LCOrientationLock)lock.intValue;
        }
    }
    return Disabled;
}

// RafiSign 2.5.5 (audit-255 C3): the Coordinator's lock-bounded
// target computation (MultitaskAppWindow.swift
// forwardOrientation), mirrored for the decorated road — the
// road upstream leaves lock-blind (LiveContainer #1151: multitask
// does not enforce the orientation lock "due to how it works").
// Landscape lock forces landscape (a guest request keeps the
// Coordinator's landscapeRight; a device-derived target keeps
// its own left/right, with landscapeLeft as the flat/portrait
// fallback — the Coordinator's exact terms). Portrait lock
// forces portrait. Disabled passes the request through.
- (UIInterfaceOrientation)rsLockBoundedTarget:(UIInterfaceOrientation)target guestInitiated:(BOOL)guestInitiated {
    switch([self rsGuestOrientationLock]) {
        case Landscape:
            if(guestInitiated) {
                return UIInterfaceOrientationLandscapeRight;
            }
            return UIInterfaceOrientationIsLandscape(target) ? target : UIInterfaceOrientationLandscapeLeft;
        case Portrait:
            return UIInterfaceOrientationPortrait;
        default:
            return target;
    }
}

// RafiSign 2.5.5 (audit-255 C3): the host-rotation spike (relay
// panel design, relay-solutions-255 §1). For a MAXIMIZED window,
// a rotation target is pursued on the HOST scene itself, the
// direction upstream designed (its layout pass then carries the
// new host orientation into the guest): set the host's runtime
// orientation mask (RafiSignHostRotationPolicy, consumed by the
// app delegate), invalidate the governing controller's supported
// orientations, then request the scene geometry — generation-
// tagged, with the denial recorded and the scene's ACTUAL
// resulting orientation read back into the history, so the next
// device export shows request / denial / actual instead of the
// 2.5.3-era NSLog-only failure. For a WINDOWED window the spike
// does not engage: the pre-2.5.3 accelerator behaviour is kept
// verbatim (geometry request only) — a floating window must not
// drag the whole host scene around (audit-254 F2's settlement).
- (void)rsRequestHostSceneRotationTo:(UIInterfaceOrientation)target {
    UIWindowScene *windowScene = self.view.window.windowScene;
    if(!windowScene) {
        return;
    }
    BOOL wantsLandscape = UIInterfaceOrientationIsLandscape(target);
    if(UIInterfaceOrientationIsLandscape(windowScene.interfaceOrientation) == wantsLandscape) {
        return;
    }
    UIInterfaceOrientationMask mask = wantsLandscape ? UIInterfaceOrientationMaskLandscape : UIInterfaceOrientationMaskPortrait;
    NSString *bundleId = self.appSceneVC.bundleId;
    if(!self.isMaximized) {
        // Windowed: the accelerator exactly as before 2.5.5.
        UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask];
        [windowScene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError * _Nonnull error) {
            [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"failed" detail:[NSString stringWithFormat:@"%@: host-scene geometry request failed (%@ %ld: %@); windowed window (accelerator only)", bundleId, error.domain, (long)error.code, error.localizedDescription]];
            NSLog(@"[RafiSign] virtual-window geometry update failed: %@", error);
        }];
        return;
    }
    // Maximized: the full spike. The mask is set BEFORE the
    // request — a request the effective mask forbids is denied
    // by construction — and the generation tags this request so
    // its denial/read-back cannot be confused with a later one's.
    RafiSignHostRotationPolicy.desiredMask = mask;
    RafiSignHostRotationPolicy.generation = RafiSignHostRotationPolicy.generation + 1;
    NSInteger generation = RafiSignHostRotationPolicy.generation;
    [self.view.window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
    UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask];
    [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"host-rotation-requested" detail:[NSString stringWithFormat:@"%@: host-scene rotation to %@ requested (generation %ld, mask set + root invalidated before the request)", bundleId, rsOrientationName(target), (long)generation]];
    [windowScene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError * _Nonnull error) {
        [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"host-rotation-denied" detail:[NSString stringWithFormat:@"%@: host-scene rotation generation %ld denied (%@ %ld: %@); the direct settings push already delivered the orientation to the guest", bundleId, (long)generation, error.domain, (long)error.code, error.localizedDescription]];
        NSLog(@"[RafiSign] host-scene rotation request failed: %@", error);
    }];
    // The geometry API has no success callback; the scene's
    // actual orientation a beat later is the success evidence.
    // A superseded generation stays silent — its successor's
    // read-back is the one that counts.
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if(RafiSignHostRotationPolicy.generation != generation) {
            return;
        }
        UIInterfaceOrientation actual = weakSelf.view.window.windowScene.interfaceOrientation;
        [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"host-rotation-actual" detail:[NSString stringWithFormat:@"%@: host scene actually reports %@ after generation %ld (wanted %@)", bundleId, rsOrientationName(actual), (long)generation, rsOrientationName(target)]];
    });
}

// RafiSign fix wave (F3.2): a virtual window is bounded by the
// host (main) scene's frame, so rotation has to be requested on
// that scene — the guest then follows through the existing
// appSceneVC:didUpdateFromSettings: frame conversion. The
// native-scene equivalent (with the per-app orientation-lock
// gate) is F3.1 in MultitaskAppWindow.swift.
// RafiSign 2.5.1 (W4, amendment A2) — THE ORIENTATION LOCK,
// found: F3.2 used to return unless the window was MAXIMIZED,
// so a windowed guest never requested rotation at all. Rafi's
// device evidence (2026-12-03) is exactly that shape: the
// guest's video content rotated ~90° inside a still-portrait
// window while the phone status bar and the window chrome never
// moved — the guest received landscape settings pushes (its own
// content reacted) but the host scene, which owns the window's
// geometry, stayed portrait because nothing asked it to rotate.
// (The app-level declaration is NOT the lock: the host declares
// portrait + both landscapes in its Info.plist.) The request now
// comes from the frontmost running window, maximized or not —
// frontmost so two live windows never issue competing requests
// for the same scene.
// RafiSign 2.5.3 — THE DIRECT PUSH, ported from the native
// Coordinator (MultitaskAppWindow.swift forwardOrientation):
// the F3.2/A2 shape above still made the host-scene geometry
// request the only rotation DRIVER, and that request does not
// rotate this app's SwiftUI WindowGroup scene on iPhone — the
// scene stayed portrait for two releases while its failure was
// NSLog-only (fix253 trace H2). Rotation is now driven by
// pushing the target orientation directly into the guest's
// FBScene settings (rsPushOrientationToGuest: below); the
// host-scene request remains only as an accelerator for the
// host's own chrome/status bar, and its failures are recorded
// in RafiSignHistory (kind: guest-orientation).
- (void)rsDeviceOrientationDidChange:(NSNotification *)note {
    UIDeviceOrientation orientation = UIDevice.currentDevice.orientation;
    if(!UIDeviceOrientationIsLandscape(orientation) && !UIDeviceOrientationIsPortrait(orientation)) {
        return;
    }
    // Device/interface mapping mirrors the native Coordinator's:
    // a device turned landscapeLeft presents interface
    // landscapeRight (the device turns one way, the interface
    // the other); any portrait device orientation presents
    // portrait.
    UIInterfaceOrientation target;
    if(UIDeviceOrientationIsLandscape(orientation)) {
        target = orientation == UIDeviceOrientationLandscapeLeft ? UIInterfaceOrientationLandscapeRight : UIInterfaceOrientationLandscapeLeft;
    } else {
        target = UIInterfaceOrientationPortrait;
    }
    if(!self.appSceneVC.isAppRunning || ![self rsIsFrontmostWindow]) {
        // RafiSign 2.5.4 (audit-254 D1): every guard outcome past
        // the validity check above is recorded — the 2.5.3 export
        // could not distinguish "never fired" from "fired and
        // reverted". (The validity check itself stays silent: it
        // also fires for face-up/face-down, which are not
        // orientations and would flood the history.)
        [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"skipped" detail:[NSString stringWithFormat:@"%@: device rotation to %@ not pushed (%@)", self.appSceneVC.bundleId, rsOrientationName(target), self.appSceneVC.isAppRunning ? @"window is not frontmost" : @"guest is not running"]];
        return;
    }
    // RafiSign 2.5.5 (audit-255 C3): the guest's per-app
    // orientation lock bounds the target BEFORE the push and the
    // host request — the Coordinator's computation, mirrored
    // (rsLockBoundedTarget:). The guard records above keep the
    // raw device target, as before.
    target = [self rsLockBoundedTarget:target guestInitiated:NO];
    // RafiSign 2.5.4 (audit-254 F2): the direct push fires ONLY
    // for maximized windows — the substituted-fullscreen case is
    // born maximized, and a maximized guest owns the whole
    // screen, so a pushed landscape is its real geometry. A
    // windowed («النوافذ») window stays a portrait floating
    // rectangle on the host; pushing a landscape interface
    // orientation and a transposed frame into its guest
    // rendered landscape content clipped inside that portrait
    // box. The guest-request trigger was already scoped to the
    // substituted case (the FBScene observer forwards only for
    // native-intent launches); the two triggers now agree.
    // Windowed windows fall through to the accelerator alone —
    // exactly their pre-2.5.3 behaviour.
    if(self.isMaximized) {
        [self rsPushOrientationToGuest:target];
    } else {
        [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"skipped" detail:[NSString stringWithFormat:@"%@: device rotation to %@ not pushed (windowed window — accelerator only, as before 2.5.3)", self.appSceneVC.bundleId, rsOrientationName(target)]];
    }
    // RafiSign 2.5.5 (audit-255 C3): the host-scene request now
    // runs through the spike (rsRequestHostSceneRotationTo:) —
    // for a maximized window it first widens the host's runtime
    // orientation mask and records request/denial/actual; for a
    // windowed window it is the pre-2.5.5 accelerator verbatim.
    [self rsRequestHostSceneRotationTo:target];
}

// RafiSign 2.5.3: push a target interface orientation DIRECTLY
// into the guest's FBScene settings — the decorated-road port
// of the native Coordinator's forwardOrientation push. The
// settings conversion is this controller's own established one,
// the same shape appSceneVC:didUpdateFromSettings: applies to
// host-originated diffs (maximized/windowed frame helper first,
// then the content-area frame with width/height swapped in
// landscape) — with the target substituted for the host scene's
// orientation, which is exactly the term that never changes on
// this device class. Rides updateSettingsWithBlock, so the PiP
// suspension of scene updates is inherited unchanged.
- (void)rsPushOrientationToGuest:(UIInterfaceOrientation)target {
    NSString *bundleId = self.appSceneVC.bundleId;
    if(!self.appSceneVC.isAppRunning) {
        // RafiSign 2.5.4 (audit-254 D1): record the refusal — a
        // push that never happened must not be indistinguishable
        // from one that landed.
        [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"skipped" detail:[NSString stringWithFormat:@"%@: orientation push to %@ skipped (guest not running)", bundleId, rsOrientationName(target)]];
        return;
    }
    UIMutableApplicationSceneSettings *currentSettings = [self.appSceneVC.presenter.scene.settings mutableCopy];
    if(currentSettings && currentSettings.interfaceOrientation == target) {
        // RafiSign 2.5.4 (audit-254 D1): the de-dup decision is
        // recorded too — on the next device test, "already there"
        // and "never attempted" must read differently.
        [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"deduped" detail:[NSString stringWithFormat:@"%@: orientation push to %@ skipped (scene already reports it)", bundleId, rsOrientationName(target)]];
        return;
    }
    [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.deviceOrientation = UIDevice.currentDevice.orientation;
        settings.interfaceOrientation = target;
        settings.foreground = YES;
        if(self.isMaximized) {
            [self updateMaximizedFrameWithSettings:settings];
        } else {
            [self updateWindowedFrameWithSettings:settings];
        }
        CGRect newFrame = CGRectMake(0, 0, self.view.bounds.size.width, self.view.bounds.size.height - self.navigationBar.frame.size.height/self.scaleRatio);
        if(UIInterfaceOrientationIsLandscape(target)) {
            settings.frame = CGRectMake(0, 0, newFrame.size.height, newFrame.size.width);
        } else {
            settings.frame = CGRectMake(0, 0, newFrame.size.width, newFrame.size.height);
        }
    }];
    // RafiSign 2.5.4 (audit-254 D1): the committed read-back —
    // what the scene reports AFTER the block. Target and
    // read-back disagreeing in an export is the signature of a
    // dropped push (e.g. the PiP suspension inside
    // updateSettingsWithBlock, which swallows the block whole);
    // agreeing is the proof of delivery the 2.5.3 export lacked.
    UIInterfaceOrientation committed = self.appSceneVC.presenter.scene.settings.interfaceOrientation;
    [RafiSignHistoryRecorder recordWithKind:@"guest-orientation" outcome:@"pushed" detail:[NSString stringWithFormat:@"%@: pushed %@; scene read-back %@", bundleId, rsOrientationName(target), rsOrientationName(committed)]];
}

- (void)setupDecoratedView {
    CGFloat navBarHeight = 44;
    BOOL isLandscape = UIInterfaceOrientationIsLandscape(UIApp.statusBarOrientation);
    CGRect frame = CGRectMake(0, 0, isLandscape ? 480 : 320, (isLandscape ? 320 : 480) + navBarHeight);
    CGPoint rootViewCenter = self.view.superview.center;
    frame.origin = CGPointMake(rootViewCenter.x - frame.size.width / 2, rootViewCenter.y - frame.size.height / 2);
    
    if(_isMaximized) {
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        // save origin as normalized coordinates
        frame.origin.x /= maxFrame.size.width;
        frame.origin.y /= maxFrame.size.height;
        self.originalFrame = frame;
    } else {
        self.view.frame = frame;
    }
    
    // Navigation bar
    UINavigationBar *navigationBar = [[UINavigationBar alloc] initWithFrame:CGRectMake(0, 0, self.view.frame.size.width, navBarHeight)];
    navigationBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UINavigationItem *navigationItem = [[UINavigationItem alloc] initWithTitle:self.title];
    navigationBar.items = @[navigationItem];
    
    self.view.axis = UILayoutConstraintAxisVertical;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.layer.cornerRadius = 10;
    self.view.layer.masksToBounds = YES;

    self.navigationBar = navigationBar;
    self.navigationItem = navigationBar.items.firstObject;
    if (!self.navigationBar.superview) {
        [self.view addArrangedSubview:self.navigationBar];
    }
    
    CGRect contentFrame = CGRectMake(0, 0, self.view.frame.size.width, self.view.frame.size.height - navBarHeight);
    UIView *fixedPositionContentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        [self.view insertArrangedSubview:fixedPositionContentView atIndex:0];
    } else {
        [self.view addArrangedSubview:fixedPositionContentView];
    }
    [self.view sendSubviewToBack:fixedPositionContentView];
    
    self.contentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.layer.anchorPoint = self.contentView.layer.position = CGPointMake(0, 0);
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [fixedPositionContentView addSubview:self.contentView];

    // RafiSign 2.5.1 (W5, first frame): until the guest scene
    // activates, its presentation view renders nothing and the
    // window showed the bare background — black in dark mode —
    // for the whole launch (~1–2 s on device). Cover the content
    // area with an honest placeholder: the app's name, a spinner,
    // and an "opening" line. It claims nothing beyond "opening"
    // and comes down the moment the scene activates
    // (appSceneVCWillActivateScene:), on init error, and on
    // exit. It lives in the (transparent) content container,
    // which sits above the scene view and below the chrome —
    // exactly the region that used to be black. (This shell's
    // creation site receives only the display name —
    // LCUtils.launchMultitaskGuestApp — so the placeholder is
    // name-based here; the native shell, whose plumbing carries
    // the model, shows the icon as well.)
    UIView *placeholder = [[UIView alloc] initWithFrame:self.contentView.bounds];
    placeholder.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    placeholder.backgroundColor = UIColor.systemBackgroundColor;
    UIStackView *placeholderStack = [[UIStackView alloc] init];
    placeholderStack.axis = UILayoutConstraintAxisVertical;
    placeholderStack.alignment = UIStackViewAlignmentCenter;
    placeholderStack.spacing = 10;
    placeholderStack.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *placeholderName = [[UILabel alloc] init];
    placeholderName.text = self.title;
    placeholderName.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    placeholderName.textAlignment = NSTextAlignmentCenter;
    placeholderName.numberOfLines = 2;
    UIActivityIndicatorView *placeholderSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [placeholderSpinner startAnimating];
    UILabel *placeholderLine = [[UILabel alloc] init];
    placeholderLine.text = @"جاري فتح التطبيق";
    placeholderLine.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    placeholderLine.textColor = UIColor.secondaryLabelColor;
    [placeholderStack addArrangedSubview:placeholderName];
    [placeholderStack addArrangedSubview:placeholderSpinner];
    [placeholderStack addArrangedSubview:placeholderLine];
    [placeholder addSubview:placeholderStack];
    [NSLayoutConstraint activateConstraints:@[
        [placeholderStack.centerXAnchor constraintEqualToAnchor:placeholder.centerXAnchor],
        [placeholderStack.centerYAnchor constraintEqualToAnchor:placeholder.centerYAnchor],
        [placeholderStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:placeholder.leadingAnchor constant:16],
        [placeholderStack.trailingAnchor constraintLessThanOrEqualToAnchor:placeholder.trailingAnchor constant:-16]
    ]];
    [self.contentView addSubview:placeholder];
    self.rsPlaceholderView = placeholder;

    UIPanGestureRecognizer *moveGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moveWindow:)];
    moveGesture.minimumNumberOfTouches = 1;
    moveGesture.maximumNumberOfTouches = 1;
    [self.navigationBar addGestureRecognizer:moveGesture];

    // RafiSign 2.5.1 (W4): fullscreen chrome auto-hide tap
    // watcher (see rsChromeTapped:) — observation only, the
    // guest's touches are never consumed or delayed.
    UITapGestureRecognizer *chromeTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(rsChromeTapped:)];
    chromeTap.cancelsTouchesInView = NO;
    chromeTap.delegate = self;
    [self.view addGestureRecognizer:chromeTap];

    // Resize handle (idea stolen from Notes debugging window)
    UIPanGestureRecognizer *resizeGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resizeWindow:)];
    resizeGesture.minimumNumberOfTouches = 1;
    resizeGesture.maximumNumberOfTouches = 1;
    self.resizeHandle = [[ResizeHandleView alloc] initWithFrame:CGRectMake(self.view.frame.size.width - navBarHeight, self.view.frame.size.height - navBarHeight, navBarHeight, navBarHeight)];
    self.resizeHandle.alpha = _isMaximized ? 0.0 : 1.0;
    [self.resizeHandle addGestureRecognizer:resizeGesture];
    [self.view addSubview:self.resizeHandle];
    
    self.view.layer.borderWidth = _isMaximized ? 0.0 : 1.0;
    self.view.layer.borderColor = UIColor.secondarySystemBackgroundColor.CGColor;
    
    [self addChildViewController:_appSceneVC];
    [self.view insertSubview:_appSceneVC.view atIndex:0];
    _appSceneVC.view.translatesAutoresizingMaskIntoConstraints = NO;
    
    [self updateVerticalConstraints];
    [NSLayoutConstraint activateConstraints:@[
        [_appSceneVC.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_appSceneVC.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    
    
    NSUserDefaults *defaults = NSUserDefaults.lcSharedDefaults;

    [defaults addObserver:self forKeyPath:@"LCMultitaskBottomWindowBar" options:NSKeyValueObservingOptionNew context:NULL];
    [self updateOriginalFrame];
}


// RafiSign batch 2 (B2-8): the scale slider's value is persisted
// per app in the shared defaults, keyed by bundle id. That stored
// value is the ONLY scale other than 1.0 that may ever be restored
// for a window — nothing else in the window layer reads or writes
// a scale, so a window can no longer come up silently enlarged by
// a forgotten slider drag.
- (NSString *)scaleDefaultsKey {
    return [NSString stringWithFormat:@"LCMultitaskScale.%@", self.appSceneVC.bundleId];
}

- (BOOL)hasStoredScaleRatio:(CGFloat *)outValue {
    NSUserDefaults *defaults = NSUserDefaults.lcSharedDefaults;
    NSString *key = [self scaleDefaultsKey];
    if([defaults objectForKey:key] == nil) {
        return NO;
    }
    if(outValue) {
        *outValue = [defaults floatForKey:key];
    }
    return YES;
}

- (void)applyScaleTransform {
    if(self.appSceneVC.usesHostingControllerAPI) {
        self.appSceneVC.contentView.transform = CGAffineTransformMakeScale(_scaleRatio, _scaleRatio);
    } else {
        self.appSceneVC.contentView.layer.sublayerTransform = CATransform3DMakeScale(_scaleRatio, _scaleRatio, 1.0);
    }
}

// Stolen from UIKitester
- (UIView *)scaleSliderViewWithTitle:(NSString *)title min:(CGFloat)minValue max:(CGFloat)maxValue value:(CGFloat)initialValue stepInterval:(CGFloat)step {
    UIView *containerView = [[UIView alloc] init];
    containerView.translatesAutoresizingMaskIntoConstraints = NO;
    containerView.exclusiveTouch = YES;

    UIStackView *stackView = [[UIStackView alloc] init];
    stackView.axis = UILayoutConstraintAxisVertical;
    stackView.spacing = 0.0;
    stackView.translatesAutoresizingMaskIntoConstraints = NO;
    [containerView addSubview:stackView];
    
    [NSLayoutConstraint activateConstraints:@[
        [stackView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:10.0],
        [stackView.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-8.0],
        [stackView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:16.0],
        [stackView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-16.0]
    ]];
    
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = [UIFont boldSystemFontOfSize:12.0];
    [stackView addArrangedSubview:label];
    
    _UIPrototypingMenuSlider *slider = [[_UIPrototypingMenuSlider alloc] init];
    slider.minimumValue = minValue;
    slider.maximumValue = maxValue;
    slider.value = initialValue;
    slider.stepSize = step;
    
    NSLayoutConstraint *sliderHeight = [slider.heightAnchor constraintEqualToConstant:40.0];
    sliderHeight.active = YES;
    
    [stackView addArrangedSubview:slider];
    
    [slider addTarget:self action:@selector(scaleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    
    return containerView;
}

- (void)scaleSliderChanged:(_UIPrototypingMenuSlider *)slider {
    self.scaleRatio = slider.value;
    self.appSceneVC.scaleRatio = _scaleRatio;
    // RafiSign batch 2 (B2-8): an explicit slider choice is the one
    // scale that may be restored later — persist it per app.
    [NSUserDefaults.lcSharedDefaults setFloat:slider.value forKey:[self scaleDefaultsKey]];
    [self applyScaleTransform];
    __weak typeof(self) weakSelf = self;
    [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
        if(weakSelf.isMaximized) {
            [weakSelf updateMaximizedSafeAreaWithSettings:settings];
        } else {
            // it seems some apps don't honor these settings so we don't cover the top of the app
            settings.peripheryInsets = UIEdgeInsetsZero;
            settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        }
    }];
}

- (void)closeWindow {
    _isAppTerminationRequested = true;
    // RafiSign batch 2 (B2-10): terminate in every case — for a
    // guest that is still launching it flags the pending start for
    // cancellation, so the guest cannot come up invisibly after
    // its window is gone. For a running guest the exit delegate
    // below fires when the process actually dies.
    [_appSceneVC terminate];
    if(![_appSceneVC isAppRunning]) {
        [self appSceneVCAppDidExit:self.appSceneVC];
    }
}

- (void)minimizeWindow {
    if (self.view.hidden) return;
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
        self.view.transform = CGAffineTransformMakeScale(0.1, 0.1);
    } completion:^(BOOL finished) {
        if (!finished) return;
        self.view.hidden = YES;
        self.view.transform = CGAffineTransformIdentity;
        [self.view.superview sendSubviewToBack:self.view];
    }];
}

- (void)minimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
    } completion:^(BOOL finished) {
        self.view.hidden = YES;
    }];
}

- (void)unminimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.hidden = NO;
        self.view.alpha = 1;
    } completion:nil];
}

- (void)maximizeWindow {
    void (^updateSettingsBlock)(UIMutableApplicationSceneSettings *settings);
    
    [self.view layoutIfNeeded];
    if (self.isMaximized) {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateWindowedFrameWithSettings:settings];
        };
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.view.frame = newFrame;
            self.view.layer.borderWidth = 1;
            self.resizeHandle.alpha = 1;

            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];

            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            self.isMaximized = NO;
            // RafiSign 2.5.1 (W4): leaving fullscreen — the
            // chrome comes back for good (auto-hide cancelled,
            // bar restored at full height by
            // updateVerticalConstraints inside rsCancelChromeHide).
            [self rsCancelChromeHide];
            UIImage *maximizeImage = [UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right.circle"];
            UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            [self.rsMaximizeControl setImage:[maximizeImage imageWithConfiguration:maximizeConfig] forState:UIControlStateNormal];
        }];
    } else {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateMaximizedFrameWithSettings:settings];
        };
        [self updateOriginalFrame];
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.isMaximized = YES;
            // RafiSign batch 2 (B2-8): entering fullscreen
            // normalizes the scale to exactly 1.0, unless the
            // user explicitly chose a scale for this app (the
            // stored slider value).
            CGFloat storedScale = 0;
            if(![self hasStoredScaleRatio:&storedScale] && self.scaleRatio != 1.0) {
                self.scaleRatio = 1.0;
                self.appSceneVC.scaleRatio = 1.0;
                [self applyScaleTransform];
            }
            [self updateVerticalConstraints];
            
            self.view.layer.borderWidth = 0;
            self.resizeHandle.alpha = 0;
            
            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];

            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            UIImage *restoreImage = [UIImage systemImageNamed:@"arrow.down.right.and.arrow.up.left.circle"];
            UIImageConfiguration *restoreConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            [self.rsMaximizeControl setImage:[restoreImage imageWithConfiguration:restoreConfig] forState:UIControlStateNormal];
            // RafiSign 2.5.1 (W4): entering fullscreen — chrome
            // starts visible, then hides itself on the idle
            // timer (rsRevealChrome restarts it on every tap).
            [self rsRevealChrome];
        }];
    }
}

- (void)appSceneVCAppDidExit:(AppSceneViewController*)vc {
    // RafiSign 2.5.1 (W5): an exit before activation (a launch
    // that died on the pad) must not leave the placeholder
    // covering the termination surface below.
    [self rsRemovePlaceholderAnimated:NO];
    // RafiSign batch 2 (B2-10): if this guest's scene is in PiP,
    // stop PiP first — otherwise the frozen PiP window stays on
    // screen after the guest and its window are gone.
    if([PiPManager.shared isPiPWithVC:vc]) {
        [PiPManager.shared stopPiP];
    }
    // RafiSign 2.5.1 (W4): the stored long-press menu reflects
    // the exit (the old title-menu provider evaluated lazily at
    // each presentation; the stored menu must be rebuilt).
    [self rsRefreshWindowMenu];
    BOOL skipTerminationScreen = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCSkipTerminatedScreen"];
    BOOL isManual = _isAppTerminationRequested;
    if(isManual || skipTerminationScreen) {
        
        MultitaskDockManager *dock = [MultitaskDockManager shared];
        [dock removeRunningApp:self.dataUUID];
        
        self.view.layer.masksToBounds = NO;
        [UIView transitionWithView:self.view duration:0.4 options:UIViewAnimationOptionTransitionCurlUp animations:^{
            self.view.hidden = YES;
        } completion:^(BOOL b){
            [self.view removeFromSuperview];
        }];
        
        if(skipTerminationScreen) {
            [MultitaskRelaunchManager scheduleRelaunchIfNeededWithBundleId:self.appSceneVC.bundleId dataUUID:self.dataUUID isManualTermination:isManual];
        }
    } else {
        UILabel *label = [[UILabel alloc] initWithFrame:self.view.bounds];
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.lineBreakMode = NSLineBreakByWordWrapping;
        label.numberOfLines = 0;
        label.text = NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", @"");
        label.textAlignment = NSTextAlignmentCenter;
        [self.view insertSubview:label atIndex:0];
    }
}

- (void)appSceneVC:(AppSceneViewController*)vc didInitializeWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if(error) {
            // RafiSign 2.5.1 (W5): the launch failed — the
            // placeholder comes down with the window's own
            // error surface taking over.
            [self rsRemovePlaceholderAnimated:NO];
            [vc appTerminationCleanUp];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"lc.common.error".loc message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleCancel handler:nil]];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.copy".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
                UIPasteboard.generalPasteboard.string = error.localizedDescription;
            }]];
            [self presentViewController:alert animated:YES completion:nil];
        } else {
            self.pid = vc.pid;
            // RafiSign 2.5.1 (W4): the pid is real now — rebuild
            // the long-press window menu so its title carries it.
            [self rsRefreshWindowMenu];
            [self updateOriginalFrame];
            if (self.pidAvailableHandler) {
                self.pidAvailableHandler(@(self.pid), nil);
            }
        }
    });
}

// RafiSign 2.5.1 (W5): placeholder teardown — the launch is
// over, one way or another; nothing of the placeholder may
// linger over the guest's own surface or the exit surfaces.
- (void)rsRemovePlaceholderAnimated:(BOOL)animated {
    UIView *placeholder = self.rsPlaceholderView;
    if(!placeholder) {
        return;
    }
    self.rsPlaceholderView = nil;
    if(animated) {
        [UIView animateWithDuration:0.2 animations:^{
            placeholder.alpha = 0;
        } completion:^(BOOL finished) {
            [placeholder removeFromSuperview];
        }];
    } else {
        [placeholder removeFromSuperview];
    }
}

- (void)appSceneVCWillActivateScene:(AppSceneViewController *)vc {
    // RafiSign 2.5.1 (W5): the scene is activating — its first
    // frame follows; the placeholder's work is done.
    [self rsRemovePlaceholderAnimated:YES];
    // RafiSign batch 2 (B2-8): at activation, honour a scale above
    // 1.0 only when it is this app's stored explicit choice; clamp
    // anything else back to exactly 1.0 and make the content view
    // match before the first settings are sent.
    CGFloat storedScale = 0;
    CGFloat targetScale = [self hasStoredScaleRatio:&storedScale] ? storedScale : MIN(self.scaleRatio, 1.0);
    if(targetScale > 0 && targetScale != self.scaleRatio) {
        self.scaleRatio = targetScale;
        self.appSceneVC.scaleRatio = targetScale;
    }
    [self applyScaleTransform];
    // Set up initial settings such as frame, safe area, etc
    [self appSceneVC:vc didUpdateFromSettings:vc.presenter.scene.settings.mutableCopy transitionContext:nil lifecycleActionType:0];
}

// RafiSign 2.5.3: the guest itself asked for an orientation —
// YouTube's fullscreen button, delivered by
// AppSceneViewController's FBScene client-settings observer.
// That observer forwards only when the guest's isNativeWindow
// is true; inside a decorated window that is exactly the
// substituted-fullscreen case (the launch registry said native,
// the native road was unavailable on this device, and LCUtils
// delivered this window maximized instead), so the request
// lands here and gets the same direct push the
// device-rotation path uses. Before 2.5.3 this delegate method
// simply did not exist on the decorated road, so the request
// died at the observer's respondsToSelector: gate (fix253
// trace H2). Plain «النوافذ» launches (isNativeWindow false)
// keep the observer's early return — unchanged.
- (void)appSceneVC:(AppSceneViewController*)vc guestDidRequestInterfaceOrientation:(UIInterfaceOrientation)orientation {
    if(orientation == UIInterfaceOrientationUnknown) {
        return;
    }
    // RafiSign 2.5.5 (audit-255 C3): the guest's per-app
    // orientation lock bounds the request before it is honoured
    // — the Coordinator's rule (a landscape lock forces landscape
    // even when the guest asks portrait, and vice versa) — and
    // the host scene is asked to follow through the spike, so a
    // guest-driven rotation can move the host chrome too, not
    // only the guest's own settings. (Before 2.5.5 this road
    // pushed the raw request and never asked the host at all.)
    UIInterfaceOrientation bounded = [self rsLockBoundedTarget:orientation guestInitiated:YES];
    [self rsPushOrientationToGuest:bounded];
    [self rsRequestHostSceneRotationTo:bounded];
}

- (void)appSceneVC:(AppSceneViewController*)vc didUpdateFromSettings:(UIMutableApplicationSceneSettings *)baseSettings transitionContext:(id)newContext lifecycleActionType:(uint32_t)actionType {
    [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.userInterfaceStyle = baseSettings.userInterfaceStyle;
        settings.interfaceOrientation = baseSettings.interfaceOrientation;
        settings.deviceOrientation = baseSettings.deviceOrientation;
        settings.foreground = YES;
        
        if(self.isMaximized) {
            [self updateMaximizedFrameWithSettings:settings];
        } else {
            [self updateWindowedFrameWithSettings:settings];
        }
        CGRect newFrame = CGRectMake(0, 0, self.view.bounds.size.width, self.view.bounds.size.height - self.navigationBar.frame.size.height/self.scaleRatio);
        
        if(UIInterfaceOrientationIsLandscape(baseSettings.interfaceOrientation)) {
            settings.frame = CGRectMake(0, 0, newFrame.size.height, newFrame.size.width);
        } else {
            settings.frame = CGRectMake(0, 0, newFrame.size.width, newFrame.size.height);
        }
    }];
}

- (void)adjustNavigationBarButtonSpacingWithNegativeSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    if (!self.navigationBar) return;
    [self findAndAdjustButtonBarStackView:self.navigationBar withSpacing:spacing rightMargin:margin];
}

- (void)findAndAdjustButtonBarStackView:(UIView *)view withSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:NSClassFromString(@"_UIButtonBarStackView")]) {
            if ([subview respondsToSelector:@selector(setSpacing:)]) {
                [(_UIButtonBarStackView *)subview setSpacing:spacing];
            }
            
            if (subview.superview) {
                for (NSLayoutConstraint *constraint in subview.superview.constraints) {
                    if ((constraint.firstItem == subview && constraint.firstAttribute == NSLayoutAttributeTrailing) ||
                        (constraint.secondItem == subview && constraint.secondAttribute == NSLayoutAttributeTrailing)) {
                        constraint.constant = (constraint.firstItem == subview) ? -margin : margin;
                        break;
                    }
                }
                
                [subview setNeedsLayout];
                [subview.superview setNeedsLayout];
            }
            
            return;
        }
        
        [self findAndAdjustButtonBarStackView:subview withSpacing:spacing rightMargin:margin];
    }
}


- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [change[NSKeyValueChangeNewKey] boolValue];
        if(bottomWindowBar) {
            self.navigationItem.leftBarButtonItems = self.navigationItem.rightBarButtonItems;
            self.navigationItem.rightBarButtonItems = nil;
            [self.view addArrangedSubview:self.navigationBar];
        } else {
            self.navigationItem.rightBarButtonItems = self.navigationItem.leftBarButtonItems;
            self.navigationItem.leftBarButtonItems = nil;
            [self.view insertArrangedSubview:self.navigationBar atIndex:0];
        }
        
        [self updateVerticalConstraints];
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
        
        if(_isMaximized) {
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [self updateMaximizedFrameWithSettings:settings];
            }];
        }
        [self.view layoutIfNeeded];
    }];
}

- (void)moveWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    
    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];

    self.view.center = CGPointMake(self.view.center.x + point.x, self.view.center.y + point.y);
    [self updateOriginalFrame];
}

- (void)resizeWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    
    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];

    CGRect frame = self.view.frame;
    frame.size.width = MAX(50, frame.size.width + point.x);
    frame.size.height = MAX(50, frame.size.height + point.y);
    self.view.frame = frame;
    [self updateOriginalFrame];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    // FIXME: how to bring view to front when touching the passthrough view?
    [self.view.superview bringSubviewToFront:self.view];
}

- (void)updateVerticalConstraints {
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
        // RafiSign 2.5.1 (W4): the chrome also hides on the
        // fullscreen idle timer (rsChromeHidden) — same collapse
        // path, second condition; the dock-collapse condition is
        // unchanged.
        BOOL hideWindowBar = self.isMaximized && (MultitaskDockManager.shared.isCollapsed || self.rsChromeHidden);
        CGFloat navBarHeight = hideWindowBar ? 0 : 44;
        self.navigationBar.alpha = hideWindowBar ? 0 : 1;
        self.navigationBar.hidden = hideWindowBar;
        
        // Update safe area insets
        if(self.isMaximized) {
            self.appSceneVC.shouldSkipDebounceOnce = YES;
            __weak typeof(self) weakSelf = self;
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [weakSelf updateMaximizedFrameWithSettings:settings];
            }];
        }
        
        [NSLayoutConstraint deactivateConstraints:self.activatedVerticalConstraints];
        if(bottomWindowBar) {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-navBarHeight],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        } else {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:navBarHeight],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        }
        [NSLayoutConstraint activateConstraints:self.activatedVerticalConstraints];

        [self.view layoutIfNeeded];
    }];
}

- (UIEdgeInsets)updateMaximizedSafeAreaWithSettings:(UIMutableApplicationSceneSettings *)settings {
    BOOL bottomWindowBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    if(self.navigationBar.hidden) {
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets = UIEdgeInsetsZero;
    } else if(bottomWindowBar) {
        // allow the control bar to overlap the bottom safe area
        safeAreaInsets.bottom = 0;
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets.top = safeAreaInsets.left = safeAreaInsets.right = 0;
    } else {
        settings.peripheryInsets = UIEdgeInsetsMake(0, safeAreaInsets.left, safeAreaInsets.bottom, safeAreaInsets.right);
        safeAreaInsets.bottom = safeAreaInsets.left = safeAreaInsets.right = 0;
    }
    
    // scale peripheryInsets to match the scale ratio
    settings.peripheryInsets = UIEdgeInsetsMake(settings.peripheryInsets.top/_scaleRatio, settings.peripheryInsets.left/_scaleRatio, settings.peripheryInsets.bottom/_scaleRatio, settings.peripheryInsets.right/_scaleRatio);
    if(UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) {
        UIInterfaceOrientation currentOrientation = UIApp.statusBarOrientation;
        if(UIInterfaceOrientationIsLandscape(currentOrientation)) {
            safeAreaInsets.top = 0;
        }
        settings.safeAreaInsetsPortrait = LCUIEdgeInsetsRotateToOrientation(settings.peripheryInsets, currentOrientation);

    } else {
        settings.safeAreaInsetsPortrait = UIEdgeInsetsMake(settings.peripheryInsets.top, settings.peripheryInsets.left, settings.peripheryInsets.bottom, settings.peripheryInsets.right);
    }
    
    safeAreaInsets.bottom = 0;
    return safeAreaInsets;
}

- (void)updateMaximizedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    // RafiSign 2.5.1 (W4): TRUE fullscreen — the window takes
    // the full window bounds. The upstream maximize inset the
    // frame by the (returned) safe-area insets, so "maximized"
    // still floated inside host margins and never read as
    // fullscreen on device. updateMaximizedSafeAreaWithSettings
    // is still called for its settings side effects: the guest
    // keeps receiving the real safe area as periphery insets, so
    // its own layout stays notch-aware while its scene frame is
    // the whole screen.
    [self updateMaximizedSafeAreaWithSettings:settings];
    self.view.frame = self.view.window.bounds;
}

- (void)updateWindowedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, safeAreaInsets);
    settings.peripheryInsets = UIEdgeInsetsZero;
    settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
    
    CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
    CGPoint center = self.view.center;
    CGRect frame = CGRectZero;
    frame.size.width = MIN(newFrame.size.width, maxFrame.size.width);
    frame.size.height = MIN(newFrame.size.height, maxFrame.size.height);
    CGFloat oobOffset = MAX(30, frame.size.width - 30);
    frame.origin.x = MAX(maxFrame.origin.x - oobOffset, MIN(CGRectGetMaxX(maxFrame) - frame.size.width + oobOffset, center.x - frame.size.width / 2));
    frame.origin.y = MAX(maxFrame.origin.y, MIN(center.y - frame.size.height / 2, CGRectGetMaxY(maxFrame) - frame.size.height));
    [UIView animateWithDuration:0.3 animations:^{
        self.view.frame = frame;
    }];
}

- (void)updateOriginalFrame {
    if(_isMaximized) return;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    // save origin as normalized coordinates
    self.originalFrame = CGRectMake(self.view.frame.origin.x / maxFrame.size.width, self.view.frame.origin.y / maxFrame.size.height, self.view.frame.size.width, self.view.frame.size.height);
}

@end
