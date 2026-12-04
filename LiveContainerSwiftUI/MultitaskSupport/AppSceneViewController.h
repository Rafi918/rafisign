#pragma once
//
//  AppSceneView.h
//  LiveContainer
//
//  Created by s s on 2025/5/17.
//
#import "UIKitPrivate+MultitaskSupport.h"
#import "FoundationPrivate.h"
@import UIKit;
@import Foundation;


@class AppSceneViewController;

API_AVAILABLE(ios(16.0))
@protocol AppSceneViewControllerDelegate <NSObject>
- (void)appSceneVCAppDidExit:(AppSceneViewController*)vc;
- (void)appSceneVC:(AppSceneViewController*)vc didInitializeWithError:(NSError*)error;
@optional
- (void)appSceneVC:(AppSceneViewController*)vc didUpdateFromSettings:(UIMutableApplicationSceneSettings *)settings transitionContext:(id)context lifecycleActionType:(uint32_t)actionType;
- (void)appSceneVCWillActivateScene:(AppSceneViewController *)vc;
// RafiSign 2.5.2: the guest asked its scene for a different
// interface orientation — its own fullscreen button, arriving via
// the scene's client settings (see the FBScene observer in
// AppSceneViewController.m). The native-road Coordinator
// implements this; it re-runs its orientation push with the
// requested orientation as the target. RafiSign 2.5.3: the
// decorated controller implements it too — the observer's
// isNativeWindow gate passes exactly for the
// substituted-fullscreen launches, and the request gets the
// decorated road's direct settings push.
- (void)appSceneVC:(AppSceneViewController*)vc guestDidRequestInterfaceOrientation:(UIInterfaceOrientation)orientation;
@end

API_AVAILABLE(ios(16.0))
@interface AppSceneViewController : UIViewController<_UISceneSettingsDiffAction>
@property(nonatomic) NSString* bundleId;
@property(nonatomic) NSString* dataUUID;
@property(nonatomic) int pid;
@property(nonatomic) id<AppSceneViewControllerDelegate> delegate;
@property(nonatomic) BOOL isAppRunning;
@property(nonatomic) BOOL shouldIgnoreSceneUpdates, shouldSkipDebounceOnce;
@property(nonatomic) CGFloat scaleRatio;
@property(nonatomic) UIView* contentView;
@property(nonatomic) _UIScenePresenter *presenter;
@property(nonatomic) _UISceneHostingController *hostingController API_AVAILABLE(ios(17.0));
- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate;
// RafiSign fix wave (F1.1/F1.3): guest lifecycle preservation.
// isNativeWindow is written once in init; the detach state below is
// driven by SceneDelegate background/foreground callbacks. Detach
// is bookkeeping only (consolidated cure A1): the guest scene is
// shielded with upstream setBackgroundNotificationEnabled:
// semantics, never pushed a genuine foreground=NO transition —
// that push made guests suspendable per-scene with unmarked file
// locks and caused the 0xDEAD10CC kills.
@property(nonatomic, readonly) bool isNativeWindow;
@property(nonatomic, readonly) bool isDetached;
@property(nonatomic, readonly) bool diedWhileDetached;
+ (NSArray<AppSceneViewController*>*)liveGuestViewControllers;
- (void)detachForBackground;
- (void)reattachForForeground;
// RafiSign fix wave (F1.4): per-guest death-cause record in the
// app-group defaults, keyed RafiSignGuestDeathCause.<bundleId> — the
// same bundle-id string the launch chain passes to this class.
+ (void)rsRecordDeathCause:(NSString*)cause forBundleId:(NSString*)bundleId;
+ (NSString*)rsDeathCauseForBundleId:(NSString*)bundleId;
// RafiSign 2.5.1 (W1 ⑤): contained construction for the native
// shell (MultitaskAppWindow's makeUIViewController). On success it
// is exactly initWithBundleId:; if construction raises an
// NSException, the raise is converted into the recorded
// launch-failure delivery — death-cause stamp + history record +
// the delegate's didInitializeWithError (delivered with a bare
// placeholder controller, so the callback's non-nil-vc contract
// holds without re-entering the guest init) — and nil is
// returned. The host never dies from a guest's bad data.
+ (nullable instancetype)rsCreateContainedWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate;
- (void)setBackgroundNotificationEnabled:(bool)enabled;
- (void)updateFrameWithSettingsBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block;
- (void)updateSettingsWithBlock:(void(^)(UIMutableApplicationSceneSettings *settings))block;
- (void)appTerminationCleanUp;
- (void)terminate;
- (void)openURLScheme:(NSString *)urlString;
- (void)handleStatusBarTapAction:(UIAction *)action;
- (BOOL)usesHostingControllerAPI;
@end

