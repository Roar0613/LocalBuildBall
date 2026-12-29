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

@interface SceneDelegate ()
@property (nonatomic, assign) BOOL isMainScene;
@property (nonatomic, strong, nullable) FBSOrientationObserver *orientationObserver;
@end

@implementation SceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    UIWindowScene *windowScene = (UIWindowScene *)scene;
    AppDelegate *appDelegate = (AppDelegate *)[UIApplication sharedApplication].delegate;
    NSString *ident = session.persistentIdentifier ?: @"";
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier ?: @"";

    // 场景路由：UIApplicationSupportsMultipleScenes=YES 时主会话 ID 由系统生成，
    // 不能只认包名，否则主界面不建窗口；未知会话按连接顺序兜底（参照 edgevolume）。
    BOOL isFloating = [ident isEqualToString:LBFloatingSceneIdentifier];
    BOOL isMain = [ident isEqualToString:bundleID];
    if (!isFloating && !isMain) {
        isMain = !appDelegate.mainSceneConnected;
        isFloating = !isMain;
    }

    if (isMain) {
        appDelegate.mainSceneConnected = YES;
        self.isMainScene = YES;
        self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
        self.window.rootViewController = [[ViewController alloc] init];
        self.window.frame = windowScene.coordinateSpace.bounds;
        [self.window makeKeyAndVisible];
    } else if (isFloating) {
        if (appDelegate.overlaySceneConnected) return;
        OverlayTouchWindow *overlay = [[OverlayTouchWindow alloc] initWithWindowScene:windowScene];
        overlay.backgroundColor = [UIColor clearColor];
        // 浮窗 scene 的 settings.frame 已预留底部 28pt 给 Home Indicator。
        overlay.frame = windowScene.coordinateSpace.bounds;
        UIViewController *rootVC = [[UIViewController alloc] init];
        rootVC.view.backgroundColor = [UIColor clearColor];
        overlay.rootViewController = rootVC;

        // 把球挂到浮窗上，但先保持隐藏：等用户点「显示悬浮球并切到后台」再显示，
        // 平时不抢设置页的触摸、键盘与底部手势。
        [appDelegate.ballController attachToWindow:overlay];
        overlay.hidden = YES;
        [appDelegate overlaySceneDidConnect:overlay];
    } else {
        return;
    }

    self.orientationObserver = [[FBSOrientationObserver alloc] init];
    __weak SceneDelegate *weakSelf = self;
    [self.orientationObserver setHandler:^(FBSOrientationUpdate *orientationUpdate) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SceneDelegate *strongSelf = weakSelf;
            if (!strongSelf.window) return;
            [strongSelf.window _rotateWindowToOrientation:orientationUpdate.orientation
                                          updateStatusBar:true
                                                   duration:orientationUpdate.duration
                                              skipCallbacks:false];
        });
    }];
}

- (void)sceneDidDisconnect:(UIScene *)scene {}
- (void)sceneDidBecomeActive:(UIScene *)scene {
    // 重新打开 App 回到设置页时，确保主窗口是当前场景的 key window，键盘可以正常弹出。
    if (self.isMainScene && self.window) {
        [self.window makeKeyAndVisible];
    }
}
- (void)sceneWillResignActive:(UIScene *)scene {}
- (void)sceneWillEnterForeground:(UIScene *)scene {}
- (void)sceneDidEnterBackground:(UIScene *)scene {}

@end
