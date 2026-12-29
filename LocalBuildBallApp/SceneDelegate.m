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

    // 场景路由（参照 edgevolume）：先按标识匹配，系统下发“生成 ID”时按连接顺序兜底。
    // 必须先判悬浮场景，避免悬浮场景先连进来时被误当成主界面。
    BOOL isFloating = [ident isEqualToString:LBFloatingSceneIdentifier];
    BOOL isMain = [ident isEqualToString:bundleID];
    if (!isFloating && !isMain) {
        if (!appDelegate.mainSceneConnected) {
            isMain = YES;
        } else if (!appDelegate.overlaySceneConnected) {
            isFloating = YES;
        } else {
            return; // 多余的场景会话，忽略
        }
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
        overlay.windowLevel = 10000;
        // 浮窗 scene 与整屏同尺寸（settings.frame = 参考全尺寸，无底部裁减）。
        overlay.frame = windowScene.coordinateSpace.bounds;
        UIViewController *rootVC = [[UIViewController alloc] init];
        rootVC.view.backgroundColor = [UIColor clearColor];
        overlay.rootViewController = rootVC;
        self.window = overlay;

        // 悬浮窗保持全屏、初始隐藏；球不显示，等用户点「显示悬浮球并切到后台」。
        // 不调用 makeKeyAndVisible：避免抢占主界面键盘与底部手势；球以外区域由 hitTest 穿透。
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
            [weakSelf applyFloatingOrientation:orientationUpdate.orientation
                                      duration:orientationUpdate.duration];
        });
    }];
    if (!isMain) {
        // 设备已经是横屏时才点「显示悬浮球」：创建后主动同步一次当前方向，
        // 避免悬浮窗停留在竖屏朝向、球被夹在竖屏宽度内导致屏幕右侧拖不过去。
        long long active = [self.orientationObserver activeInterfaceOrientation];
        if (active >= 1 && active <= 4) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [weakSelf applyFloatingOrientation:active duration:0.0];
            });
        }
    }
}

/// 浮窗跟随设备旋转，并在旋转动画结束后多次重新布局（bounds 变化是异步的）
- (void)applyFloatingOrientation:(long long)orientation duration:(double)duration {
    if (!self.window) return;
    if (orientation < 1 || orientation > 4) return;
    [self.window _rotateWindowToOrientation:orientation
                            updateStatusBar:true
                                   duration:duration
                              skipCallbacks:false];
    if (!self.isMainScene) {
        AppDelegate *app = (AppDelegate *)[UIApplication sharedApplication].delegate;
        NSArray<NSNumber *> *delays = @[@0.08, @0.30, @0.70];
        for (NSNumber *delay in delays) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [app.ballController handleOrientationChange];
            });
        }
    }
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
