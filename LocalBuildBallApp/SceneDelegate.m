//
//  SceneDelegate.m
//  LocalBuildBall
//  Based on lixuqiang888/IOSFullScreenOverlayWindow-TrollStore (SysView)
//
#import "SceneDelegate.h"
#import "UIKitPrivate.h"
#import "ViewController.h"
#import "Window.h"
#import "OverlayTouchWindow.h"
#import "AppDelegate.h"

@implementation UINavigationBar(forceFullHeightInLandscape)
- (BOOL)forceFullHeightInLandscape { return YES; }
@end

@interface SceneDelegate () {
    FBSOrientationObserver *_orientationObserver;
}
@end

@implementation SceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    UIWindowScene *windowScene = (UIWindowScene *)scene;
    AppDelegate *appDelegate = (AppDelegate *)[UIApplication sharedApplication].delegate;
    BOOL isMainScene = [session.persistentIdentifier isEqual:NSBundle.mainBundle.bundleIdentifier];
    BOOL isFloatingScene = [session.persistentIdentifier isEqual:LBFloatingSceneIdentifier];

    if (isMainScene) {
        self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
        self.window.rootViewController = [[ViewController alloc] init];
        [self.window makeKeyAndVisible];
    } else if (isFloatingScene) {
        OverlayTouchWindow *overlay = [[OverlayTouchWindow alloc] initWithWindowScene:windowScene];
        overlay.backgroundColor = [UIColor clearColor];
        UIViewController *rootVC = [[UIViewController alloc] init];
        rootVC.view.backgroundColor = [UIColor clearColor];
        overlay.rootViewController = rootVC;
        appDelegate.overlayWindowIsTouch = overlay;
        [appDelegate.ballController attachToWindow:overlay];
        [overlay makeKeyAndVisible];
    } else {
        return;
    }

    self.window.frame = windowScene.coordinateSpace.bounds;

    _orientationObserver = [[FBSOrientationObserver alloc] init];
    __weak SceneDelegate *weakSelf = self;
    [_orientationObserver setHandler:^(FBSOrientationUpdate *orientationUpdate) {
        dispatch_async(dispatch_get_main_queue(), ^{
            UIInterfaceOrientation orientation = orientationUpdate.orientation;
            double duration = orientationUpdate.duration;
            [weakSelf.window _rotateWindowToOrientation:orientation updateStatusBar:true duration:duration skipCallbacks:false];
        });
    }];
}

- (void)sceneDidDisconnect:(UIScene *)scene {}
- (void)sceneDidBecomeActive:(UIScene *)scene {}
- (void)sceneWillResignActive:(UIScene *)scene {}
- (void)sceneWillEnterForeground:(UIScene *)scene {}
- (void)sceneDidEnterBackground:(UIScene *)scene {}

@end
