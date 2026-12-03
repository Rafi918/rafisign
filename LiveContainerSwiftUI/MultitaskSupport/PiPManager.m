//
//  PiPManager.m
//  LiveContainer
//
//  Created by s s on 2025/6/3.
//
#include "PiPManager.h"
#include "AppSceneViewController.h"
#include "DecoratedAppSceneViewController.h"
#include "../../LiveContainer/utils.h"
#import "LiveContainerSwiftUI-Swift.h"

API_AVAILABLE(ios(16.0))
@interface PiPManager()
@property(nonatomic, strong) UIView *pipVideoCallContentView;
@property(nonatomic, strong) AVPictureInPictureVideoCallViewController *pipVideoCallViewController;
@property(nonatomic, strong) AVPictureInPictureController *pipController;
@property(nonatomic) AppSceneViewController* displayingVC;
// RafiSign consolidated cure (M1): tracks whether self is
// currently registered as KVO observer of the PiP view
// controller's layer bounds, so WillStart never double-registers
// and DidStop removes the observation exactly once. The flag is
// mandatory — an unguarded removeObserver for an unregistered
// observer raises, and a never-removed observation crashes when
// the observed layer deallocates.
@property(nonatomic) BOOL rsPiPLayerObserved;
@end


@implementation PiPManager
API_AVAILABLE(ios(16.0))
static PiPManager* sharedInstance = nil;

+ (instancetype)shared {
    if(!sharedInstance)
        sharedInstance = [[self alloc] init];
    return sharedInstance;
}

// RafiSign fix wave (F2.1): the mode-agnostic window controller
// behind the current PiP session — the AppSceneViewController's
// delegate, whichever window mode created it, as long as it
// implements the PiP window protocol. The old code cast the
// delegate straight to DecoratedAppSceneViewController, which the
// native scene's Coordinator is not.
- (id<LCPiPWindowControlling>)displayingWindowController {
    id delegate = self.displayingVC.delegate;
    if([delegate conformsToProtocol:@protocol(LCPiPWindowControlling)]) {
        return delegate;
    }
    return nil;
}

- (DecoratedAppSceneViewController *)displayingDecoratedVC {
    id controller = [self displayingWindowController];
    if([controller isKindOfClass:DecoratedAppSceneViewController.class]) {
        return controller;
    }
    return nil;
}

- (BOOL)isPiP {
    return self.pipController.isPictureInPictureActive;
}

- (BOOL)isPiPWithVC:(AppSceneViewController*)vc {
    return self.pipController.isPictureInPictureActive && self.displayingVC == vc;
}

- (BOOL)isPiPWithDecoratedVC:(UIViewController*)vc {
    return self.pipController.isPictureInPictureActive && self.displayingDecoratedVC == vc;
}

- (instancetype)init {
    NSError* error = nil;
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:&error];
    [[AVAudioSession sharedInstance] setActive:YES withOptions:1 error:&error];
    return self;
}

- (void)startPiPWithVC:(AppSceneViewController*)vc {
    // RafiSign 2.5.0 (Wave B, round-5 §4.3 P-b): the
    // one-PiP-at-a-time policy is explicit and recorded.
    // PiPManager is a singleton with a single displayingVC, so
    // starting PiP for a second guest ends the first guest's PiP
    // (it is un-minimized back into its scene below) — that used
    // to happen silently; the repair history now names the
    // displaced guest and the reason.
    if(self.displayingVC && self.displayingVC != vc && self.pipController.isPictureInPictureActive) {
        [RafiSignHistoryRecorder recordWithKind:@"pip" outcome:@"displaced"
            detail:[NSString stringWithFormat:@"%@: PiP ended because %@ started PiP (one PiP at a time); the displaced guest was re-foregrounded in its scene", self.displayingVC.bundleId, vc.bundleId]];
    }
    [self.pipController stopPictureInPicture];
    if(self.displayingVC) {
        [self.displayingWindowController unminimizeWindowPiP];
        [self pictureInPictureControllerDidStopPictureInPicture:self.pipController];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([self.pipController isPictureInPictureActive] * 0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.displayingVC = vc;
        self.pipVideoCallViewController = [AVPictureInPictureVideoCallViewController new];
        self.pipVideoCallViewController.preferredContentSize = vc.view.bounds.size;
        if(vc.usesHostingControllerAPI) {
            self.pipVideoCallContentView = [[UIView alloc] initWithFrame:self.pipVideoCallViewController.view.bounds];
            //self.pipVideoCallContentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            self.pipVideoCallContentView.layer.anchorPoint = CGPointMake(0, 0);
            self.pipVideoCallContentView.layer.position = CGPointMake(0, 0);
            [self.pipVideoCallViewController.view addSubview:self.pipVideoCallContentView];
        } else {
            self.pipVideoCallContentView = vc.contentView;
        }
        AVPictureInPictureControllerContentSource* contentSource =  [[AVPictureInPictureControllerContentSource alloc] initWithActiveVideoCallSourceView:vc.view contentViewController:self.pipVideoCallViewController];
        self.pipController = [[AVPictureInPictureController alloc] initWithContentSource:contentSource];
        self.pipController.canStartPictureInPictureAutomaticallyFromInline = YES;
        self.pipController.delegate = self;
        [self.pipController setValue:@1 forKey:@"controlsStyle"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.pipController startPictureInPicture];
        });
    });

}

- (void)stopPiP {
    [self.pipController stopPictureInPicture];
}

// PIP delegate
- (void)pictureInPictureControllerWillStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    // RafiSign 2.5.0 (Wave B, round-5 §4.3 P-a): PiP lifecycle
    // events go to the repair history — before this wave the
    // failure delegate was NSLog-only and none of this reached
    // the repair rope.
    [RafiSignHistoryRecorder recordWithKind:@"pip" outcome:@"started"
        detail:[NSString stringWithFormat:@"%@: guest-window PiP started", self.displayingVC.bundleId]];
    [self.displayingWindowController minimizeWindowPiP];
    if(self.displayingVC.usesHostingControllerAPI) {
        self.pipVideoCallContentView.frame = CGRectMake(0, 0, self.displayingVC.view.bounds.size.width, self.displayingVC.view.bounds.size.height);
        self.pipVideoCallViewController.additionalSafeAreaInsets = self.displayingVC.view.safeAreaInsets;
        [self.pipVideoCallContentView addSubview:self.displayingVC.contentView];
    } else {
        self.displayingVC.contentView.frame = CGRectMake(0, 0, self.displayingVC.view.bounds.size.width, self.displayingVC.view.bounds.size.height);
    }
    [self.pipVideoCallViewController.view addSubview:self.pipVideoCallContentView];
    if(!self.rsPiPLayerObserved) {
        [self.pipVideoCallViewController.view.layer addObserver:self
                                    forKeyPath:@"bounds"
                                       options:NSKeyValueObservingOptionNew
                                       context:NULL];
        self.rsPiPLayerObserved = YES;
    }
    self.pipVideoCallViewController.preferredContentSize = self.displayingVC.view.bounds.size;
    [self.displayingVC setBackgroundNotificationEnabled:false];
    self.displayingVC.shouldIgnoreSceneUpdates = YES;
}



- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    
}

- (void)pictureInPictureControllerWillStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    self.displayingVC.shouldIgnoreSceneUpdates = NO;
    [self.displayingWindowController unminimizeWindowPiP];
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    // RafiSign consolidated cure (M1): remove the layer-bounds KVO
    // observation before anything below can nil out the PiP view
    // controller — an observation left registered on a released
    // controller's layer is the classic KVO deallocation crash.
    if(self.rsPiPLayerObserved) {
        [self.pipVideoCallViewController.view.layer removeObserver:self forKeyPath:@"bounds"];
        self.rsPiPLayerObserved = NO;
    }
    // RafiSign 2.5.0 (Wave B, §4.3 P-a): the stop is recorded too,
    // after the M1 KVO removal above has made the teardown safe.
    [RafiSignHistoryRecorder recordWithKind:@"pip" outcome:@"stopped"
        detail:[NSString stringWithFormat:@"%@: guest-window PiP stopped", self.displayingVC.bundleId]];
    [self.displayingVC.view insertSubview:self.displayingVC.contentView atIndex:0];
    [self.displayingVC setBackgroundNotificationEnabled:true];
    // resize if needed (eg orientation differs)
    [self.displayingWindowController updateVerticalConstraints];
    
    self.pipVideoCallContentView.transform = CGAffineTransformIdentity;
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCAutoEndPiP"]) {
        self.pipController = nil;
        self.pipVideoCallViewController = nil;
    }
    // FIXME: HostingController path causes a tiny flicker during transition to and from PiP.
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController failedToStartPictureInPictureWithError:(NSError *)error {
    // RafiSign 2.5.0 (Wave B, round-5 §4.3 P-a): was NSLog-only —
    // invisible in every diagnostic export. The failure now goes
    // to the repair history in the same shape as the other
    // guest-lifecycle failures.
    [RafiSignHistoryRecorder recordWithKind:@"pip" outcome:@"failed"
        detail:[NSString stringWithFormat:@"%@: PiP failed to start (%@ %ld: %@)", self.displayingVC.bundleId, error.domain, (long)error.code, error.localizedDescription]];
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(NSObject*)object change:(NSDictionary<NSString *,id> *) change context:(void *) context {
    CGRect rect = [change[@"new"] CGRectValue];
    CGFloat scale = self.displayingVC.usesHostingControllerAPI ? self.displayingVC.scaleRatio : 1;
    CGAffineTransform transform1 = CGAffineTransformScale(CGAffineTransformIdentity, rect.size.width / self.displayingVC.contentView.bounds.size.width/scale,rect.size.height /self.displayingVC.contentView.bounds.size.height/scale);
    self.pipVideoCallContentView.transform = transform1;
}

@end
