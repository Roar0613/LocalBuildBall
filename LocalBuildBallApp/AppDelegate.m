//
//  AppDelegate.m
//  LocalBuildBall
//  Based on lixuqiang888/IOSFullScreenOverlayWindow-TrollStore (SysView)
//
#import "AppDelegate.h"
#import "UIKitPrivate.h"
#import "Window.h"
#import <objc/message.h>

NSString *const LBFloatingSceneIdentifier = @"localbuild.ball";

@interface UIRootSceneWindow : UIWindow
@end

@implementation UIRootSceneWindow(hook)
- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.backgroundColor = UIColor.clearColor.CGColor;
}
- (CGFloat)windowLevel {
    return 10000;
}
@end

@interface AppDelegate ()
@property (nonatomic, strong) UIRootWindowScenePresentationBinder *floatingSceneBinder;
@end

extern void FBSystemShellInitialize(id block);

@implementation AppDelegate

- (UIRootWindowScenePresentationBinder *)createFloatingSceneWithIdentifier:(NSString *)sceneIdentifier {
    FBSceneManager *sharedInstance = [FBSceneManager sharedInstance];

    FBSMutableSceneDefinition *definition = [FBSMutableSceneDefinition definition];
    definition.identity = [FBSSceneIdentity identityForIdentifier:sceneIdentifier];
    definition.clientIdentity = [FBSSceneClientIdentity localIdentity];
    definition.specification = [UIApplicationSceneSpecification specification];

    FBSMutableSceneParameters *parameters = [FBSMutableSceneParameters parametersForSpecification:definition.specification];
    UIMutableApplicationSceneSettings *settings = [UIMutableApplicationSceneSettings new];
    settings.displayConfiguration = UIScreen.mainScreen.displayConfiguration;
    settings.frame = [UIScreen.mainScreen _referenceBounds];
    settings.level = 1;
    settings.foreground = YES;
    settings.interfaceOrientation = UIInterfaceOrientationPortrait;
    settings.deviceOrientationEventsEnabled = YES;
    [settings.ignoreOcclusionReasons addObject:@"SystemApp"];
    parameters.settings = settings;

    UIMutableApplicationSceneClientSettings *clientSettings = [UIMutableApplicationSceneClientSettings new];
    clientSettings.interfaceOrientation = UIInterfaceOrientationPortrait;
    clientSettings.statusBarStyle = 0;
    parameters.clientSettings = clientSettings;

    FBScene *scene = [sharedInstance createSceneWithDefinition:definition initialParameters:parameters];

    UIRootWindowScenePresentationBinder *sceneBinder =
        [[UIRootWindowScenePresentationBinder alloc] initWithPriority:0 displayConfiguration:settings.displayConfiguration];
    [sceneBinder addScene:scene];
    return sceneBinder;
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.ballController = [[BuildBallController alloc] init];
    self.tapMonitor = [[TripleTapMonitor alloc] init];

    __weak typeof(self) weakSelf = self;
    self.ballController.onHidden = ^{
        [weakSelf.tapMonitor start];
    };
    self.ballController.onRevealed = ^{
        [weakSelf.tapMonitor stop];
    };
    self.tapMonitor.onTripleTap = ^{
        [weakSelf.ballController revealBall];
    };

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(overlaySceneReady)
                                                 name:@"LBOverlaySceneReadyNotification"
                                               object:nil];
    // 启动时绝不创建系统级浮窗 scene：它会把浮窗 scene 抢成 foreground，
    // 导致设置页 UITextField 唤不出原生键盘、底部 Home Indicator 手势失效。
    // 只有用户点「显示悬浮球并切到后台」时才安装浮窗场景。
    return YES;
}

- (void)installFloatingScene {
    if (self.floatingSceneBinder) return;
    __weak typeof(self) weakSelf = self;
    FBSystemShellInitialize(^(id a){
        if (weakSelf.floatingSceneBinder) return;
        weakSelf.floatingSceneBinder = [weakSelf createFloatingSceneWithIdentifier:LBFloatingSceneIdentifier];
    });
}

- (void)overlaySceneReady {
    // 浮窗 scene 连接完成后才显示球并把主 app 挂起到后台。
    [self.ballController revealBall];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self suspendMainApp];
    });
}

- (void)suspendMainApp {
    UIApplication *app = [UIApplication sharedApplication];
    SEL sel = NSSelectorFromString(@"suspend");
    if ([app respondsToSelector:sel]) {
        ((void (*)(id, SEL))objc_msgSend)(app, sel);
    }
    // 某些 iOS 版本首次调用未立即生效，短暂延迟后补一次。
    if (app.applicationState != UIApplicationStateBackground) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (app.applicationState != UIApplicationStateBackground
                && [app respondsToSelector:sel]) {
                ((void (*)(id, SEL))objc_msgSend)(app, sel);
            }
        });
    }
}

#pragma mark - UISceneSession lifecycle
- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
}

- (void)application:(UIApplication *)application didDiscardSceneSessions:(NSSet<UISceneSession *> *)sceneSessions {
}

@end
