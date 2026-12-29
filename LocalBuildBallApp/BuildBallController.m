#import "BuildBallController.h"
#import "FrameGrabber.h"
#import "ServerClient.h"

static CGFloat const kBallSize = 58.0;
static CGFloat const kMenuWidth = 154.0;
static CGFloat const kMenuHeight = 106.0;
static CGFloat const kPairWidth = 306.0;
static CGFloat const kPairHeight = 176.0;
static CGFloat const kBallEdgeInset = 2.0;      // 球可贴到屏幕最边缘，只留 2pt 防裁切
static NSTimeInterval const kLongPressHideSeconds = 1.0;
static NSTimeInterval const kCaptureHideDelay = 0.12; // 抓帧前让本球隐藏生效，避免球进入截图

#pragma mark - Container that lets empty areas pass touches through

// 全屏容器，只负责摆放球/菜单/确认面板。
// 空白处 hitTest 返回 nil，系统会继续向下层窗口命中（参考 edgevolume 全屏模式）。
// 容器坐标严格跟随宿主 rootViewController.view 的 bounds：
// 宿主 view 随窗口/屏幕旋转自动改变尺寸（autoresizing），容器在 layoutSubviews 里
// 发现尺寸变化就通知控制器重新夹紧球的位置，因此球在任意方向都能拖到全屏四边。
@interface BallContainerView : UIView
@property (nonatomic, copy, nullable) void (^onBoundsChanged)(CGSize size);
@end

@implementation BallContainerView {
    CGSize _lastLaidOutSize;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    if (size.width < 1 || size.height < 1) return;
    if (CGSizeEqualToSize(size, _lastLaidOutSize)) return;
    _lastLaidOutSize = size;
    if (self.onBoundsChanged) self.onBoundsChanged(size);
}

@end

#pragma mark - Ball view with manual drag / tap / long-press (container coordinates)

@interface BuildBallView : UIView
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) BOOL longPressed;
@property (nonatomic, assign) CGPoint touchOrigin;   // 容器坐标
@property (nonatomic, assign) CGPoint centerOrigin;  // 容器坐标
@property (nonatomic, strong, nullable) NSTimer *longTimer;
@property (nonatomic, strong) UIView *spinner;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, copy) void (^onTap)(void);
@property (nonatomic, copy) void (^onLongPress)(void);
@property (nonatomic, copy) void (^onMove)(CGPoint containerCenter);
@property (nonatomic, copy) void (^onMoveEnd)(void);
- (void)setBusy:(BOOL)busy;
@end

@implementation BuildBallView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        // 球体本身不显示任何文字，只画一个取景框图标
        self.backgroundColor = [UIColor colorWithRed:0.07 green:0.09 blue:0.15 alpha:0.94];
        self.layer.cornerRadius = frame.size.width / 2.0;
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.35;
        self.layer.shadowRadius = 10;
        self.layer.shadowOffset = CGSizeMake(0, 3);

        UIView *ring = [[UIView alloc] initWithFrame:CGRectInset(self.bounds, 2.5, 2.5)];
        ring.userInteractionEnabled = NO;
        ring.layer.cornerRadius = ring.frame.size.width / 2.0;
        ring.layer.borderWidth = 2.0;
        ring.layer.borderColor = [UIColor colorWithRed:0.20 green:0.78 blue:1.0 alpha:0.95].CGColor;
        [self addSubview:ring];

        // 四角取景框（纯图形，无文字）
        CGFloat s = frame.size.width;
        CGFloat inset = s * 0.28;
        CGFloat len = s * 0.14;
        UIBezierPath *path = [UIBezierPath bezierPath];
        [path moveToPoint:CGPointMake(inset, inset + len)];
        [path addLineToPoint:CGPointMake(inset, inset)];
        [path addLineToPoint:CGPointMake(inset + len, inset)];
        [path moveToPoint:CGPointMake(s - inset - len, inset)];
        [path addLineToPoint:CGPointMake(s - inset, inset)];
        [path addLineToPoint:CGPointMake(s - inset, inset + len)];
        [path moveToPoint:CGPointMake(inset, s - inset - len)];
        [path addLineToPoint:CGPointMake(inset, s - inset)];
        [path addLineToPoint:CGPointMake(inset + len, s - inset)];
        [path moveToPoint:CGPointMake(s - inset - len, s - inset)];
        [path addLineToPoint:CGPointMake(s - inset, s - inset)];
        [path addLineToPoint:CGPointMake(s - inset, s - inset - len)];

        CAShapeLayer *frameLayer = [CAShapeLayer layer];
        frameLayer.frame = self.bounds;
        frameLayer.path = path.CGPath;
        frameLayer.fillColor = [UIColor clearColor].CGColor;
        frameLayer.strokeColor = [UIColor whiteColor].CGColor;
        frameLayer.lineWidth = 1.8;
        frameLayer.lineCap = kCALineCapRound;
        frameLayer.lineJoin = kCALineJoinRound;
        [self.layer addSublayer:frameLayer];

        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(s / 2.0 - 3.0, s / 2.0 - 3.0, 6.0, 6.0)];
        dot.userInteractionEnabled = NO;
        dot.backgroundColor = [UIColor whiteColor];
        dot.layer.cornerRadius = 3.0;
        [self addSubview:dot];

        _spinner = [[UIView alloc] initWithFrame:CGRectMake(s - 15.0, 3.0, 12.0, 12.0)];
        _spinner.userInteractionEnabled = NO;
        _spinner.backgroundColor = [UIColor systemGreenColor];
        _spinner.layer.cornerRadius = 6.0;
        _spinner.hidden = YES;
        [self addSubview:_spinner];

        // 抓帧结果点：成功绿 / 失败红，2.5 秒自动消失（无文字、不弹窗）
        _statusDot = [[UIView alloc] initWithFrame:CGRectMake(s - 14.0, s - 14.0, 11.0, 11.0)];
        _statusDot.userInteractionEnabled = NO;
        _statusDot.layer.cornerRadius = 5.5;
        _statusDot.hidden = YES;
        [self addSubview:_statusDot];
    }
    return self;
}

- (void)showResultDot:(BOOL)success {
    self.statusDot.backgroundColor = success ? [UIColor systemGreenColor] : [UIColor systemRedColor];
    self.statusDot.hidden = NO;
    [self bringSubviewToFront:self.statusDot];
    __weak typeof(self) weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        weak.statusDot.hidden = YES;
    });
}

- (void)setBusy:(BOOL)busy {
    self.spinner.hidden = !busy;
    if (busy) {
        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue = @1.0; pulse.toValue = @0.25;
        pulse.duration = 0.45; pulse.repeatCount = HUGE_VALF;
        pulse.autoreverses = YES;
        [self.spinner.layer addAnimation:pulse forKey:@"pulse"];
    } else {
        [self.spinner.layer removeAllAnimations];
    }
}

/// 触摸点换算到容器坐标系（与球的 frame 同一坐标系）
- (CGPoint)containerPointForTouch:(UITouch *)touch {
    UIView *container = self.superview;
    return container ? [touch locationInView:container] : [touch locationInView:nil];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    UITouch *t = touches.anyObject;
    self.touchOrigin = [self containerPointForTouch:t];
    self.centerOrigin = self.center;
    self.dragging = NO;
    self.longPressed = NO;
    [self.longTimer invalidate];
    __weak typeof(self) weak = self;
    self.longTimer = [NSTimer scheduledTimerWithTimeInterval:kLongPressHideSeconds
                                                     repeats:NO block:^(NSTimer * _Nonnull timer) {
        BuildBallView *strong = weak;
        if (!strong || strong.dragging) return;
        strong.longPressed = YES;
        if (strong.onLongPress) strong.onLongPress();
    }];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    UITouch *t = touches.anyObject;
    CGPoint p = [self containerPointForTouch:t];
    CGFloat dx = p.x - self.touchOrigin.x;
    CGFloat dy = p.y - self.touchOrigin.y;
    if (!self.dragging && hypot(dx, dy) > 6.0) {
        self.dragging = YES;
        [self.longTimer invalidate];
        self.longTimer = nil;
    }
    if (self.dragging) {
        CGPoint center = CGPointMake(self.centerOrigin.x + dx, self.centerOrigin.y + dy);
        UIView *container = self.superview;
        CGSize bounds = container ? container.bounds.size : self.window.bounds.size;
        if (bounds.width < 1 || bounds.height < 1) bounds = UIScreen.mainScreen.bounds.size;
        CGFloat half = kBallSize / 2.0 + kBallEdgeInset;
        center.x = MIN(MAX(center.x, half), MAX(half, bounds.width - half));
        center.y = MIN(MAX(center.y, half), MAX(half, bounds.height - half));
        self.center = center;
        if (self.onMove) self.onMove(center);
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self.longTimer invalidate];
    self.longTimer = nil;
    if (self.dragging) {
        if (self.onMoveEnd) self.onMoveEnd();
    } else if (!self.longPressed && self.onTap) {
        self.onTap();
    }
    self.dragging = NO;
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    [self.longTimer invalidate];
    self.longTimer = nil;
    self.dragging = NO;
}

@end

#pragma mark - Controller

@interface BuildBallController ()
@property (nonatomic, strong) BallContainerView *container;
@property (nonatomic, strong) BuildBallView *ball;
@property (nonatomic, strong) UIView *menu;
@property (nonatomic, strong) UIView *pairPanel;
@property (nonatomic, strong) UILabel *pairMessage;
@property (nonatomic, copy, nullable) NSString *pairRequestId;
@property (nonatomic, copy, nullable) void (^pairCompletion)(BOOL approve);
@property (nonatomic, weak, nullable) UIWindow *hostWindow;
@property (nonatomic, assign) CGPoint ballCenter;   // 容器坐标
@property (nonatomic, assign) BOOL ballHidden;
@property (nonatomic, assign) BOOL busy;
@end

@implementation BuildBallController

- (instancetype)init {
    self = [super init];
    if (self) {
        _container = [[BallContainerView alloc] initWithFrame:CGRectZero];
        _container.backgroundColor = [UIColor clearColor];
        _container.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        __weak typeof(self) weakSelf = self;
        _container.onBoundsChanged = ^(CGSize size) {
            [weakSelf handleContainerBoundsChanged:size];
        };
        [self buildBall];
        [self buildMenu];
        [self buildPairPanel];
    }
    return self;
}

- (UIView *)containerView { return self.container; }
- (BOOL)isHidden { return self.ballHidden; }

/// 画布尺寸 = 宿主 rootViewController.view 的当前 bounds。
/// 不能用 windowScene.coordinateSpace.bounds：横屏时它可能仍是竖屏参考尺寸，
/// 导致球被错误夹紧在屏幕右侧之前（“右边拖不过去”的根因）。
- (CGSize)currentCanvasSize {
    UIView *host = self.hostWindow.rootViewController.view ?: self.hostWindow;
    CGSize s = host ? host.bounds.size : CGSizeZero;
    if (s.width < 1 || s.height < 1) {
        UIView *superview = self.container.superview;
        s = superview ? superview.bounds.size : CGSizeZero;
    }
    if (s.width < 1 || s.height < 1) s = UIScreen.mainScreen.bounds.size;
    return s;
}

- (void)attachToWindow:(UIWindow *)window {
    self.hostWindow = window;
    // 关键：挂到 rootViewController.view 内部（与 edgevolume 一致）。
    // 如果直接 addSubview 到 UIWindow，根视图会盖在上面导致 hitTest 全部落到根视图而被穿透，
    // 表现为“球能看见但拖动/点击/长按全部无反应”。
    UIView *host = window.rootViewController.view ?: window;
    host.frame = window.bounds;
    host.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    host.backgroundColor = [UIColor clearColor];
    self.container.frame = host.bounds;
    // 初始不显示悬浮球：只有用户点击设置页「显示悬浮球并切到后台」后才显示
    self.ballHidden = YES;
    self.ball.hidden = YES;
    self.menu.hidden = YES;
    self.pairPanel.hidden = YES;
    [host addSubview:self.container];
    self.container.frame = host.bounds;
    [self restorePosition];
}

#pragma mark - Canvas geometry

- (CGPoint)clampedBallCenter:(CGPoint)center {
    CGFloat half = kBallSize / 2.0 + kBallEdgeInset;
    CGSize size = [self currentCanvasSize];
    center.x = MIN(MAX(center.x, half), MAX(half, size.width - half));
    center.y = MIN(MAX(center.y, half), MAX(half, size.height - half));
    return center;
}

- (void)restorePosition {
    CGSize size = [self currentCanvasSize];
    if (size.width < 1 || size.height < 1) size = UIScreen.mainScreen.bounds.size;
    CGPoint defaultCenter = CGPointMake(size.width - kBallSize / 2.0 - 8.0, size.height * 0.62);
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"LBBallCenter"];
    CGPoint center = saved ? CGPointFromString(saved) : defaultCenter;
    self.ballCenter = [self clampedBallCenter:center];
    [self relayoutAll];
}

- (CGRect)ballRectInCanvas {
    return CGRectMake(self.ballCenter.x - kBallSize / 2.0, self.ballCenter.y - kBallSize / 2.0,
                      kBallSize, kBallSize);
}

- (CGRect)menuRectInCanvas {
    CGSize bounds = [self currentCanvasSize];
    CGFloat x = self.ballCenter.x - kMenuWidth - kBallSize / 2.0 - 10.0;
    if (x < 8) x = self.ballCenter.x + kBallSize / 2.0 + 10.0;
    x = MIN(MAX(x, 8), MAX(8, bounds.width - kMenuWidth - 8));
    CGFloat y = MIN(MAX(self.ballCenter.y - kMenuHeight / 2.0, 8), MAX(8, bounds.height - kMenuHeight - 8));
    return CGRectMake(x, y, kMenuWidth, kMenuHeight);
}

- (CGRect)pairRectInCanvas {
    CGSize bounds = [self currentCanvasSize];
    CGFloat x = (bounds.width - kPairWidth) / 2.0;
    CGFloat y = (bounds.height - kPairHeight) / 2.0 - 12.0;
    x = MIN(MAX(x, 8), MAX(8, bounds.width - kPairWidth - 8));
    y = MIN(MAX(y, 8), MAX(8, bounds.height - kPairHeight - 8));
    return CGRectMake(x, y, kPairWidth, kPairHeight);
}

/// 只摆放子视图；窗口始终全屏，空白区域由 hitTest 穿透。
- (void)relayoutAll {
    if (!self.hostWindow) return;
    UIView *host = self.hostWindow.rootViewController.view ?: self.hostWindow;
    if (host) {
        self.container.frame = host.bounds;
    } else {
        CGSize size = [self currentCanvasSize];
        self.container.frame = CGRectMake(0, 0, size.width, size.height);
    }
    self.ball.frame = [self ballRectInCanvas];
    self.menu.frame = [self menuRectInCanvas];
    self.pairPanel.frame = [self pairRectInCanvas];
}

/// 容器 bounds 变化（旋转 / 屏幕尺寸变化 / 分屏）：立刻按新尺寸重新夹紧并摆放
- (void)handleContainerBoundsChanged:(CGSize)size {
    if (!self.hostWindow) return;
    self.ballCenter = [self clampedBallCenter:self.ballCenter];
    [self relayoutAll];
}

/// 屏幕旋转后按新的屏幕尺寸重新摆放（兼容旧调用）
- (void)handleOrientationChange {
    if (!self.hostWindow) return;
    UIView *host = self.hostWindow.rootViewController.view ?: self.hostWindow;
    if (host) self.container.frame = host.bounds;
    self.ballCenter = [self clampedBallCenter:self.ballCenter];
    [self relayoutAll];
}

- (void)moveBallToCanvasCenter:(CGPoint)center {
    self.ballCenter = [self clampedBallCenter:center];
    [self relayoutAll];
}

#pragma mark - Subview construction

- (void)buildPairPanel {
    self.pairPanel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kPairWidth, kPairHeight)];
    self.pairPanel.backgroundColor = [UIColor colorWithWhite:0.07 alpha:0.97];
    self.pairPanel.layer.cornerRadius = 16;
    self.pairPanel.layer.borderWidth = 1;
    self.pairPanel.layer.borderColor = [UIColor colorWithRed:1.0 green:0.80 blue:0.42 alpha:0.75].CGColor;
    self.pairPanel.hidden = YES;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, kPairWidth - 32, 22)];
    title.text = @"网站请求进入房间";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:15];
    [self.pairPanel addSubview:title];

    self.pairMessage = [[UILabel alloc] initWithFrame:CGRectMake(16, 38, kPairWidth - 32, 54)];
    self.pairMessage.textColor = [UIColor colorWithWhite:0.92 alpha:1];
    self.pairMessage.font = [UIFont systemFontOfSize:12.5];
    self.pairMessage.numberOfLines = 0;
    [self.pairPanel addSubview:self.pairMessage];

    CGFloat buttonWidth = (kPairWidth - 44) / 2.0;
    UIButton *deny = [UIButton buttonWithType:UIButtonTypeSystem];
    deny.frame = CGRectMake(16, kPairHeight - 54, buttonWidth, 38);
    [deny setTitle:@"拒绝" forState:UIControlStateNormal];
    deny.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    deny.backgroundColor = [UIColor colorWithWhite:0.22 alpha:0.95];
    deny.layer.cornerRadius = 9;
    [deny setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [deny addTarget:self action:@selector(pairDenyTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.pairPanel addSubview:deny];

    UIButton *allow = [UIButton buttonWithType:UIButtonTypeSystem];
    allow.frame = CGRectMake(28 + buttonWidth, kPairHeight - 54, buttonWidth, 38);
    [allow setTitle:@"允许" forState:UIControlStateNormal];
    allow.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    allow.backgroundColor = [UIColor systemGreenColor];
    allow.layer.cornerRadius = 9;
    [allow setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [allow addTarget:self action:@selector(pairAllowTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.pairPanel addSubview:allow];

    [self.container addSubview:self.pairPanel];
}

- (void)showPairRequest:(NSString *)requestId completion:(void (^)(BOOL))completion {
    self.pairRequestId = requestId;
    self.pairCompletion = completion;
    self.pairMessage.text = [NSString stringWithFormat:@"房间码 %@\n是否允许该网站查看本机抓取的对局数据？", [ServerClient roomDisplayCode]];
    self.pairPanel.hidden = NO;
    [self.container bringSubviewToFront:self.pairPanel];
    [self relayoutAll];
}

- (void)dismissPairRequest {
    self.pairPanel.hidden = YES;
    self.pairRequestId = nil;
    self.pairCompletion = nil;
    [self relayoutAll];
}

- (void)pairAllowTapped {
    [self answerPair:YES];
}

- (void)pairDenyTapped {
    [self answerPair:NO];
}

- (void)answerPair:(BOOL)approve {
    void (^completion)(BOOL) = self.pairCompletion;
    NSString *requestId = self.pairRequestId;
    self.pairPanel.hidden = YES;
    self.pairRequestId = nil;
    self.pairCompletion = nil;
    [self relayoutAll];
    if (!requestId) return;
    if (completion) completion(approve);
}

- (void)buildBall {
    self.ball = [[BuildBallView alloc] initWithFrame:CGRectMake(0, 0, kBallSize, kBallSize)];
    __weak typeof(self) weak = self;
    self.ball.onTap = ^{ [weak toggleMenu]; };
    self.ball.onLongPress = ^{ [weak hideBall]; };
    self.ball.onMove = ^(CGPoint center) { [weak moveBallToCanvasCenter:center]; };
    self.ball.onMoveEnd = ^{
        BuildBallController *strong = weak;
        if (!strong) return;
        [[NSUserDefaults standardUserDefaults] setObject:NSStringFromCGPoint(strong.ballCenter) forKey:@"LBBallCenter"];
        [[NSUserDefaults standardUserDefaults] synchronize];
    };
    [self.container addSubview:self.ball];
}

- (void)buildMenu {
    self.menu = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kMenuWidth, kMenuHeight)];
    self.menu.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.94];
    self.menu.layer.cornerRadius = 14;
    self.menu.layer.borderWidth = 1;
    self.menu.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.14].CGColor;
    self.menu.hidden = YES;

    UIButton *capture = [UIButton buttonWithType:UIButtonTypeSystem];
    capture.frame = CGRectMake(12, 12, kMenuWidth - 24, 38);
    [capture setTitle:@"抓取当前帧" forState:UIControlStateNormal];
    capture.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    capture.backgroundColor = [UIColor colorWithRed:0.10 green:0.62 blue:1.0 alpha:1];
    capture.layer.cornerRadius = 9;
    [capture setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [capture addTarget:self action:@selector(captureTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.menu addSubview:capture];

    UIButton *quit = [UIButton buttonWithType:UIButtonTypeSystem];
    quit.frame = CGRectMake(12, 58, kMenuWidth - 24, 36);
    [quit setTitle:@"退出" forState:UIControlStateNormal];
    quit.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    quit.backgroundColor = [UIColor colorWithRed:0.72 green:0.18 blue:0.20 alpha:0.95];
    quit.layer.cornerRadius = 9;
    [quit setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [quit addTarget:self action:@selector(quitTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.menu addSubview:quit];

    [self.container addSubview:self.menu];
}

#pragma mark - Ball actions

- (void)toggleMenu {
    self.menu.hidden = !self.menu.hidden;
    [self relayoutAll];
}

- (void)hideBall {
    self.ballHidden = YES;
    self.ball.hidden = YES;
    self.menu.hidden = YES;
    if (self.onHidden) self.onHidden();
}

- (void)revealBall {
    self.ballHidden = NO;
    self.ball.hidden = NO;
    [self restorePosition];
    if (self.onRevealed) self.onRevealed();
}

- (void)quitTapped {
    // 交给 AppDelegate 通知服务器销毁房间后再退出；兜底 1.5 秒后强制结束
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LBQuitRequestedNotification" object:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        exit(0);
    });
}

/// 抓取状态持久化（App 设置页显示最近一次结果），不打扰游戏、不弹窗。
- (void)noteCaptureStatus:(NSString *)text {
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"HH:mm:ss";
    });
    [[NSUserDefaults standardUserDefaults] setObject:
        [NSString stringWithFormat:@"%@ %@", [fmt stringFromDate:[NSDate date]], text]
        forKey:@"LBBLastCaptureStatus"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

/// 静默抓取：不弹卡片、不出文字、不写不删相册；抓到的帧直接上传服务器，
/// 识别与推荐全部在网站/服务端完成。球上只亮一个很小的忙碌圆点，
/// 结束时绿点=成功 / 红点=失败，详情在 App 设置页「最近一次抓取」查看。
- (void)captureTapped {
    if (self.busy) return;
    self.busy = YES;
    self.menu.hidden = YES;
    [self relayoutAll];
    // 抓帧瞬间先把自己的球隐藏，避免球图标混进上传的游戏画面
    self.ball.hidden = YES;
    [self.ball setBusy:YES];

    __weak typeof(self) weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kCaptureHideDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BuildBallController *strong = weak;
        if (!strong) return;
        [FrameGrabber grabFrameWithCompletion:^(NSData *jpeg, NSString *method, NSError *error) {
            BuildBallController *s2 = weak;
            if (!s2) return;
            if (s2.ballHidden) {
                s2.ball.hidden = YES;
            } else {
                // 先恢复球显示，再静默上传（上传过程不阻塞界面、不弹任何信息）
                s2.ball.hidden = NO;
            }
            if (!jpeg || jpeg.length == 0) {
                NSLog(@"[LocalBuildBall] 静默抓帧失败：%@", error.localizedDescription ?: @"unknown");
                s2.busy = NO;
                [s2.ball setBusy:NO];
                [s2.ball showResultDot:NO];
                [s2 noteCaptureStatus:[NSString stringWithFormat:@"✗ 抓帧失败：%@", error.localizedDescription ?: @"未知原因"]];
                return;
            }
            [s2 noteCaptureStatus:[NSString stringWithFormat:@"✓ 已抓帧（%@，%luKB）→ 上传中…",
                                   method ?: @"?", (unsigned long)(jpeg.length / 1024)]];
            [ServerClient analyzeFrame:jpeg completion:^(NSDictionary *json, NSError *srvError) {
                BuildBallController *s3 = weak;
                if (!s3) return;
                s3.busy = NO;
                [s3.ball setBusy:NO];
                if (srvError) {
                    NSLog(@"[LocalBuildBall] 静默上传失败：%@", srvError.localizedDescription ?: @"unknown");
                    [s3.ball showResultDot:NO];
                    [s3 noteCaptureStatus:[NSString stringWithFormat:@"✗ 上传失败：%@（请检查设置页服务器地址、确认房间未被关闭）",
                                           srvError.localizedDescription ?: @"未知"]];
                } else {
                    NSLog(@"[LocalBuildBall] 已静默上传当前帧（%@），结果已写入网站房间", method ?: @"unknown");
                    [s3.ball showResultDot:YES];
                    [s3 noteCaptureStatus:[NSString stringWithFormat:@"✓ 抓帧+上传成功（%@，%luKB）→ 打开网页点「刷新」查看",
                                           method ?: @"?", (unsigned long)(jpeg.length / 1024)]];
                }
            }];
        }];
    });
}

@end
