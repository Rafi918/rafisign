#pragma once
//
//  PiPManager.h
//  LiveContainer
//
//  Created by s s on 2025/6/3.
//
@import Foundation;
@import AVKit;
@import UIKit;
#import "FoundationPrivate.h"
#import "AppSceneViewController.h"

// RafiSign fix wave (F2.1): the window-side surface PiPManager
// drives when PiP starts/stops. Implemented by
// DecoratedAppSceneViewController (virtual windows: minimize /
// unminimize the decorated window) and by the native scene's
// Coordinator in MultitaskAppWindow.swift (native "minimize" =
// background the guest scene through its settings). PiPManager
// talks only to this protocol, never to a concrete window class.
API_AVAILABLE(ios(16.0))
@protocol LCPiPWindowControlling <NSObject>
- (void)minimizeWindowPiP;
- (void)unminimizeWindowPiP;
- (void)updateVerticalConstraints;
@end

API_AVAILABLE(ios(16.0))
@interface PiPManager : NSObject<AVPictureInPictureControllerDelegate>
@property (class, nonatomic, readonly) PiPManager *shared;
@property (nonatomic, readonly) bool isPiP;
- (BOOL)isPiPWithVC:(AppSceneViewController*)vc;
- (BOOL)isPiPWithDecoratedVC:(UIViewController*)vc;
- (void)stopPiP;
- (void)startPiPWithVC:(AppSceneViewController*)vc;

@end
