//
//  AppDelegate.m
//  LocalBuildBall
//  Based on lixuqiang888/IOSFullScreenOverlayWindow-TrollStore (SysView)
//  and fushanhuang/edgevolume / FrontboardAppLauncher (global FBScene overlay)
//
#import "AppDelegate.h"
#import "UIKitPrivate.h"
#import "Window.h"
#import "ViewController.h"
#import "ServerClient.h"
#import <objc/message.h>
#import <dlfcn.h>

NSString *const LBFloatingSceneIdentifier = @"localbuild.ball";

// Informal AVFoundation protocols so no framework link / header is required.
@interface NSObject (LBKeepAliveAudio)
- (BOOL)setCategory:(NSString *)category error:(NSError **)error;
- (BOOL)setCategory:(NSString *)category withOptions:(NSUInteger)options error:(NSError **)error;
- (BOOL)setActive:(BOOL)active error:(NSError **)error;
- (id)initWithData:(NSData *)data error:(NSError **)error;
- (void)setNumberOfLoops:(NSInteger)loops;
- (void)setVolume:(float)volume;
- (BOOL)prepareToPlay;
- (BOOL)play;
- (void)pause;
- (BOOL)isPlaying;
@end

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
@property (nonatomic, strong, nullable) NSTimer *pairTimer;
@property (nonatomic, copy, nullable) NSString *activePairRequestId;
@property (nonatomic, copy, nullable) NSString *handledPairRequestId;
@property (nonatomic, strong, nullable) NSTimer *keepAliveWatchdog;
@property (nonatomic, strong, nullable) NSTimer *heartbeatTimer;
@property (nonatomic, assign) BOOL keepAliveWanted;
@property (nonatomic, copy, nullable) NSString *sceneCreateError;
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
    // 浮窗 scene 铺满整屏（不再扣底部 28pt）：球要能拖到屏幕任意边缘；
    // 空白区域由 BallContainerView / OverlayTouchWindow 的 hitTest 穿透，不影响 Home 手势。
    CGRect refBounds = [UIScreen.mainScreen _referenceBounds];
    settings.frame = CGRectMake(0, 0, refBounds.size.width, refBounds.size.height);
    settings.level = 1;
    settings.foreground = YES;
    settings.interfaceOrientation = UIInterfaceOrientationPortrait;
    settings.deviceOrientationEventsEnabled = YES;
    settings.interruptionPolicy = 0;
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
        AppDelegate *strong = weakSelf;
        if (!strong) return;
        // 长按隐藏时连窗口一起隐藏：此时窗口不拦截任何触摸，三连击监听接管唤回
        strong.overlayWindowIsTouch.hidden = YES;
        [strong.tapMonitor start];
    };
    self.ballController.onRevealed = ^{
        AppDelegate *strong = weakSelf;
        if (!strong) return;
        // 只有真正显示悬浮球时才显示悬浮窗；必须 makeKeyAndVisible，否则 FBScene 窗口收不到触摸
        UIWindow *overlay = strong.overlayWindowIsTouch;
        if (overlay) [overlay makeKeyAndVisible];
        [strong.tapMonitor stop];
    };
    self.tapMonitor.onTripleTap = ^{
        [weakSelf.ballController revealBall];
    };

    [self installAudioSessionObservers];
    // 启动即开启静音保活：这样「回桌面」之后进程不会被系统挂起，悬浮球始终可点。
    [self startKeepAlive];

    // 系统 Shell 注册必须在 didFinishLaunching 阶段完成（与参考项目一致）。
    // 浮窗 scene 在 Shell 回调里直接创建：主线程同步等待本进程 UIScene 连接会死锁。
    // 参照 edgevolume：悬浮场景启动即建好，用户点按钮不需要再等场景连接。
    FBSystemShellInitialize(^(id a){
        AppDelegate *strong = weakSelf;
        if (!strong) return;
        UIRootWindowScenePresentationBinder *binder = nil;
        @try {
            binder = [strong createFloatingSceneWithIdentifier:LBFloatingSceneIdentifier];
        } @catch (NSException *exception) {
            strong.sceneCreateError = exception.reason ?: @"scene_create_exception";
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            AppDelegate *s = weakSelf;
            if (!s) return;
            if (binder && !s.floatingSceneBinder) s.floatingSceneBinder = binder;
            s.shellReady = YES;
            [[NSNotificationCenter defaultCenter] postNotificationName:@"LBOverlayStatusChangedNotification" object:nil];
        });
    });
    [self startPairingWatch];
    // 房间生命周期：App 存活期间持续心跳；退出时主动关闭房间，网页端自动回到房间码配对界面
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleQuitRequested:)
                                                 name:@"LBQuitRequestedNotification"
                                               object:nil];
    [self startRoomHeartbeat];
    return YES;
}

#pragma mark - Room heartbeat / close

- (void)startRoomHeartbeat {
    [ServerClient heartbeatRoomWithCompletion:nil];
    if (self.heartbeatTimer) return;
    __weak typeof(self) weakSelf = self;
    self.heartbeatTimer = [NSTimer scheduledTimerWithTimeInterval:2.5 repeats:YES block:^(NSTimer * _Nonnull timer) {
        AppDelegate *strong = weakSelf;
        if (!strong) return;
        [ServerClient heartbeatRoomWithCompletion:nil];
    }];
    self.heartbeatTimer.tolerance = 0.5;
}

- (void)stopRoomHeartbeat {
    [self.heartbeatTimer invalidate];
    self.heartbeatTimer = nil;
}

- (void)handleQuitRequested:(NSNotification *)note {
    [self stopRoomHeartbeat];
    // 通知服务器立即销毁房间（配对状态 + 对局数据），最多等 1 秒后退出进程
    [ServerClient closeRoomWithCompletion:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        exit(0);
    });
}

- (void)applicationWillTerminate:(UIApplication *)application {
    [self stopRoomHeartbeat];
    [ServerClient closeRoomWithCompletion:nil];
}

#pragma mark - Floating ball lifecycle

- (void)overlaySceneDidConnect:(UIWindow *)overlayWindow {
    self.overlayWindowIsTouch = overlayWindow;
    self.overlaySceneConnected = YES;
    // 初始保持隐藏：用户点「显示悬浮球并切到后台」后才显示悬浮球，避免设置页阶段就出现球
    overlayWindow.hidden = YES;
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LBOverlayStatusChangedNotification" object:nil];
    if (self.pendingReveal) {
        self.pendingReveal = NO;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf requestShowFloatingBall];
        });
    }
}

- (void)requestShowFloatingBall {
    // 用户明确点击按钮后才显示悬浮窗与悬浮球，然后请 SpringBoard 回桌面
    [self startKeepAlive];
    UIWindow *overlay = self.overlayWindowIsTouch;
    if (!overlay) {
        // 悬浮场景还没连接好：记下来，连接完成回调里自动补执行
        self.pendingReveal = YES;
        return;
    }
    // 与参考实现 edgevolume 一致：可触摸的悬浮窗必须 makeKeyAndVisible 才能接收触摸
    [overlay makeKeyAndVisible];
    [self.ballController revealBall];
    [self returnToHomeScreen];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LBOverlayStatusChangedNotification" object:nil];
}

- (void)returnToHomeScreen {
    // 不使用私有 -[UIApplication suspend]：它在 iPadOS 17 上会同步等待 SpringBoard 回执，
    // 一旦回执异常主线程就被卡死（表现为「点按钮后 App 卡死」）。
    // 改为请 SpringBoard 自己激活主屏幕，本 App 由系统正常切到后台，悬浮场景保留。
    dispatch_async(dispatch_get_main_queue(), ^{
        [self launchSpringBoard];
    });
}

- (void)launchSpringBoard {
    UIApplication *app = [UIApplication sharedApplication];
    // 首选：-[UIApplication launchApplicationWithIdentifier:suspended:]
    // 需要 com.apple.springboard.launchapplications 权限（entitlements 已包含）。
    SEL sel = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
    if ([app respondsToSelector:sel]) {
        @try {
            ((void (*)(id, SEL, NSString *, BOOL))objc_msgSend)(app, sel, @"com.apple.springboard", NO);
            return;
        } @catch (NSException *exception) {
        }
    }
    // 次选：SpringBoardServices 的 SBSLaunchApplicationWithIdentifier
    void *handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    if (!handle) return;
    typedef int (*SBSLaunchFn)(CFStringRef, Boolean);
    SBSLaunchFn launch = (SBSLaunchFn)dlsym(handle, "SBSLaunchApplicationWithIdentifier");
    if (launch) {
        @try {
            launch(CFSTR("com.apple.springboard"), false);
        } @catch (NSException *exception) {
        }
    }
}

- (NSString *)overlayDiagnosticText {
    if (self.overlaySceneConnected) {
        if (self.overlayWindowIsTouch.hidden) {
            return @"悬浮球已就绪（点击下方绿色按钮后才会显示）";
        }
        return @"悬浮球已显示在其他应用之上";
    }
    if (self.sceneCreateError.length) {
        return [NSString stringWithFormat:@"悬浮场景创建失败：%@\n请确认用巨魔安装且 entitlements 完整", self.sceneCreateError];
    }
    if (self.shellReady) return @"悬浮场景已创建，等待系统连接…";
    return @"正在注册系统 Shell…";
}

#pragma mark - Room pairing (website asks, iPad confirms)

- (void)startPairingWatch {
    __weak typeof(self) weakSelf = self;
    self.pairTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer * _Nonnull timer) {
        [weakSelf pollPairing];
    }];
}

- (void)pollPairing {
    if (self.activePairRequestId.length) return;
    __weak typeof(self) weakSelf = self;
    [ServerClient fetchPendingPairing:^(NSDictionary *request, NSError *error) {
        AppDelegate *strong = weakSelf;
        if (!strong || error || ![request isKindOfClass:NSDictionary.class]) return;
        NSString *requestId = request[@"request_id"];
        if (![requestId isKindOfClass:NSString.class] || !requestId.length) return;
        if ([requestId isEqualToString:strong.handledPairRequestId ?: @""]) return;
        [strong presentPairRequest:requestId];
    }];
}

- (void)presentPairRequest:(NSString *)requestId {
    self.activePairRequestId = requestId;
    __weak typeof(self) weakSelf = self;
    void (^decide)(BOOL) = ^(BOOL approve) {
        AppDelegate *strong = weakSelf;
        if (!strong) return;
        [ServerClient decidePairing:requestId approve:approve completion:^(BOOL ok) {
            strong.handledPairRequestId = requestId;
            strong.activePairRequestId = nil;
        }];
    };

    // App 在后台（悬浮球模式，屏幕上是游戏/桌面）：用悬浮场景里的确认面板
    if (self.overlaySceneConnected && UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        [self.ballController showPairRequest:requestId completion:decide];
        return;
    }

    // 前台设置页：用系统弹窗确认（只找主界面窗口，避免弹到悬浮窗上）
    UIWindow *keyWindow = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if ([window.rootViewController isKindOfClass:ViewController.class]) { keyWindow = window; break; }
        }
        if (keyWindow) break;
    }
    UIViewController *presenter = keyWindow.rootViewController;
    if (!presenter || presenter.presentedViewController) {
        self.activePairRequestId = nil;
        return;
    }
    NSString *message = [NSString stringWithFormat:@"房间码 %@\n是否允许该网站查看本机抓取的对局数据？", [ServerClient roomDisplayCode]];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"网站请求进入房间"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"拒绝" style:UIAlertActionStyleCancel handler:^(UIAlertAction * _Nonnull action) {
        decide(NO);
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"允许" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        decide(YES);
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Silent audio keep-alive (runtime-loaded, no AVFoundation link)

- (void)installAudioSessionObservers {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(handleAudioInterruption:) name:@"AVAudioSessionInterruptionNotification" object:nil];
    [nc addObserver:self selector:@selector(handleAudioRouteChange:) name:@"AVAudioSessionRouteChangeNotification" object:nil];
    [nc addObserver:self selector:@selector(handleAudioMediaServicesLost:) name:@"AVAudioSessionMediaServicesWereLostNotification" object:nil];
    [nc addObserver:self selector:@selector(handleAudioSecondaryHint:) name:@"AVAudioSessionSilenceSecondaryAudioHintNotification" object:nil];
    [nc addObserver:self selector:@selector(handleAppWillEnterForeground:) name:UIApplicationWillEnterForegroundNotification object:nil];
}

- (void)startKeepAlive {
    self.keepAliveWanted = YES;
    [self activateKeepAliveSession];
    if (!self.keepAliveWatchdog) {
        __weak typeof(self) weakSelf = self;
        self.keepAliveWatchdog = [NSTimer scheduledTimerWithTimeInterval:20.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
            [weakSelf restoreKeepAliveIfNeeded];
        }];
    }
}

- (void)activateKeepAliveSession {
    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_NOW);
    id session = [NSClassFromString(@"AVAudioSession") performSelector:@selector(sharedInstance)];
    if (!session) return;

    // 先停再建：被其他 App 抢占后直接 setCategory 可能失败。
    if ([session respondsToSelector:@selector(setActive:error:)]) {
        [session setActive:NO error:nil];
    }
    // MixWithOthers(1)：游戏播放声音时不会打断本会话；否则会话被抢占 -> 进程失去后台资格 -> 球冻住。
    if ([session respondsToSelector:@selector(setCategory:withOptions:error:)]) {
        [session setCategory:@"AVAudioSessionCategoryPlayback" withOptions:1 error:nil];
    } else if ([session respondsToSelector:@selector(setCategory:error:)]) {
        [session setCategory:@"AVAudioSessionCategoryPlayback" error:nil];
    }
    if ([session respondsToSelector:@selector(setActive:error:)]) {
        [session setActive:YES error:nil];
    }

    if (!self.keepAlivePlayer) {
        // 0.2 秒 8kHz / 16bit / 单声道静音 WAV，循环播放保证后台浮窗仍可响应触摸。
        NSMutableData *wav = [NSMutableData dataWithLength:44 + 3200];
        unsigned char *p = (unsigned char *)wav.mutableBytes;
        memcpy(p, "RIFF", 4);
        uint32_t riffLen = 36 + 3200; memcpy(p + 4, &riffLen, 4);
        memcpy(p + 8, "WAVEfmt ", 8);
        uint32_t fmtLen = 16; memcpy(p + 16, &fmtLen, 4);
        uint16_t audioFormat = 1, channels = 1;
        uint32_t sampleRate = 8000, byteRate = 16000;
        uint16_t blockAlign = 2, bitsPerSample = 16;
        memcpy(p + 20, &audioFormat, 2); memcpy(p + 22, &channels, 2);
        memcpy(p + 24, &sampleRate, 4); memcpy(p + 28, &byteRate, 4);
        memcpy(p + 32, &blockAlign, 2); memcpy(p + 34, &bitsPerSample, 2);
        memcpy(p + 36, "data", 4);
        uint32_t dataLen = 3200; memcpy(p + 40, &dataLen, 4);

        Class playerClass = NSClassFromString(@"AVAudioPlayer");
        id player = [[playerClass alloc] initWithData:wav error:nil];
        if (player) {
            [player setNumberOfLoops:-1];
            [player setVolume:0.0];
            [player prepareToPlay];
            self.keepAlivePlayer = player;
        }
    }
    if (self.keepAlivePlayer) {
        [self.keepAlivePlayer play];
    }
}

- (void)restoreKeepAliveIfNeeded {
    if (!self.keepAliveWanted) return;
    if (self.keepAlivePlayer && [self.keepAlivePlayer isPlaying]) return;
    [self activateKeepAliveSession];
}

- (void)handleAudioInterruption:(NSNotification *)note {
    NSDictionary *info = note.userInfo;
    NSNumber *typeValue = info[@"AVAudioSessionInterruptionTypeKey"];
    NSUInteger type = [typeValue isKindOfClass:NSNumber.class] ? typeValue.unsignedIntegerValue : 0;
    if (type == 1) return; // began：继续保持播放资格，等 ended 恢复
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf restoreKeepAliveIfNeeded];
    });
}

- (void)handleAudioRouteChange:(NSNotification *)note {
    if (!self.keepAliveWanted) return;
    if (self.keepAlivePlayer && ![self.keepAlivePlayer isPlaying]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf restoreKeepAliveIfNeeded];
        });
    }
}

- (void)handleAudioMediaServicesLost:(NSNotification *)note {
    if (self.keepAlivePlayer) [self.keepAlivePlayer pause];
}

- (void)handleAudioSecondaryHint:(NSNotification *)note {
    if (self.keepAliveWanted && self.keepAlivePlayer) {
        [self.keepAlivePlayer play];
    }
}

- (void)handleAppWillEnterForeground:(NSNotification *)note {
    [self restoreKeepAliveIfNeeded];
}

#pragma mark - UISceneSession lifecycle

- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
}

- (void)application:(UIApplication *)application didDiscardSceneSessions:(NSSet<UISceneSession *> *)sceneSessions {
}

@end
