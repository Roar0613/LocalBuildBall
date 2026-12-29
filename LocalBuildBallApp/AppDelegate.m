//
//  AppDelegate.m
//  LocalBuildBall
//  Based on lixuqiang888/IOSFullScreenOverlayWindow-TrollStore (SysView)
//
#import "AppDelegate.h"
#import "UIKitPrivate.h"
#import "Window.h"
#import "ServerClient.h"
#import <objc/message.h>
#import <dlfcn.h>

NSString *const LBFloatingSceneIdentifier = @"localbuild.ball";

// Informal AVFoundation protocol so no framework link / header is required.
@interface NSObject (LBKeepAliveAudio)
- (BOOL)setCategory:(NSString *)category error:(NSError **)error;
- (BOOL)setActive:(BOOL)active error:(NSError **)error;
- (id)initWithData:(NSData *)data error:(NSError **)error;
- (void)setNumberOfLoops:(NSInteger)loops;
- (void)setVolume:(float)volume;
- (BOOL)prepareToPlay;
- (BOOL)play;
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
    // 浮窗 scene 本身不覆盖底部 28pt，让系统 Home Indicator 上滑手势始终可达 SpringBoard。
    CGRect refBounds = [UIScreen.mainScreen _referenceBounds];
    settings.frame = CGRectMake(0, 0, refBounds.size.width, MAX(1.0, refBounds.size.height - 28.0));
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
    // 系统 Shell 注册必须在 didFinishLaunching 阶段完成（与参考项目一致）。
    // 之前挪到用户点击后再调用，FrontBoard 回调时机过晚导致进程直接崩溃。
    // 这里只注册 Shell、不创建任何浮窗 scene，因此设置页键盘与底部手势不受影响。
    FBSystemShellInitialize(^(id a){
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.shellReady = YES;
            if (weakSelf.pendingInstall) {
                weakSelf.pendingInstall = NO;
                [weakSelf installFloatingScene];
            }
        });
    });
    [self startPairingWatch];
    return YES;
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

    // 已进入悬浮球模式（主 app 被挂起）：在系统级浮窗里弹确认面板
    if (self.floatingSceneBinder && self.overlayWindowIsTouch) {
        [self.ballController showPairRequest:requestId completion:decide];
        return;
    }

    // 前台设置页：用系统弹窗确认
    UIWindow *keyWindow = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive || ![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) { keyWindow = window; break; }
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

- (void)installFloatingScene {
    if (self.floatingSceneBinder) {
        [self.ballController revealBall];
        [self startKeepAlive];
        return;
    }
    if (!self.shellReady) {
        self.pendingInstall = YES;
        return;
    }
    @try {
        self.floatingSceneBinder = [self createFloatingSceneWithIdentifier:LBFloatingSceneIdentifier];
    } @catch (NSException *exception) {
        self.pendingInstall = NO;
        // 创建失败只停留在设置页，绝不 suspend/exit，避免表现为“闪退”。
    }
}

- (void)overlaySceneReady {
    // 浮窗 scene 连接完成后才显示球并把主 app 切到后台。
    [self.ballController revealBall];
    [self startKeepAlive];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.65 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf suspendMainApp];
    });
}

- (void)suspendMainApp {
    UIApplication *app = [UIApplication sharedApplication];
    SEL sel = NSSelectorFromString(@"suspend");
    if (![app respondsToSelector:sel]) return;
    @try {
        ((void (*)(id, SEL))objc_msgSend)(app, sel);
    } @catch (NSException *exception) {
        // 吞掉私有 API 异常，避免把“切后台”变成闪退。
    }
}

#pragma mark - Silent audio keep-alive (runtime-loaded, no AVFoundation link)

- (void)startKeepAlive {
    if (self.keepAlivePlayer) return;
    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_NOW);
    id session = [NSClassFromString(@"AVAudioSession") performSelector:@selector(sharedInstance)];
    if ([session respondsToSelector:@selector(setCategory:error:)]) {
        [session setCategory:@"AVAudioSessionCategoryPlayback" error:nil];
    }
    if ([session respondsToSelector:@selector(setActive:error:)]) {
        [session setActive:YES error:nil];
    }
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
    if (!player) return;
    [player setNumberOfLoops:-1];
    [player setVolume:0.0];
    [player prepareToPlay];
    [player play];
    self.keepAlivePlayer = player;
}

#pragma mark - UISceneSession lifecycle
- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
}

- (void)application:(UIApplication *)application didDiscardSceneSessions:(NSSet<UISceneSession *> *)sceneSessions {
}

@end
