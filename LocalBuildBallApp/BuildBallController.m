#import "BuildBallController.h"
#import "FrameGrabber.h"
#import "ServerClient.h"

static CGFloat const kBallSize = 58.0;
static CGFloat const kMenuWidth = 154.0;
static CGFloat const kMenuHeight = 106.0;
static CGFloat const kCardWidth = 292.0;
static CGFloat const kCardHeight = 372.0;
static CGFloat const kPairWidth = 306.0;
static CGFloat const kPairHeight = 176.0;
static CGFloat const kBottomSafe = 28.0;         // 底部 Home Indicator 手势区，球不进入
static NSTimeInterval const kLongPressHideSeconds = 1.0;

#pragma mark - Container that lets empty areas pass touches through

// 全屏容器，只负责摆放球/菜单/卡片/确认面板。
// 空白处 hitTest 返回 nil，系统会继续向下层窗口命中（参考 edgevolume 全屏模式）。
// 悬浮窗始终保持全屏，不再改 window.frame：
// FBScene 窗口的 frame 由系统场景管理，改动后容易与触摸坐标错位，表现为「点不动/拖不动」。
@interface BallContainerView : UIView
@end

@implementation BallContainerView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}
@end

#pragma mark - Ball view with manual drag / tap / long-press

@interface BuildBallView : UIView
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) BOOL longPressed;
@property (nonatomic, assign) CGPoint touchOriginCanvas;
@property (nonatomic, assign) CGPoint centerOriginCanvas;
@property (nonatomic, strong, nullable) NSTimer *longTimer;
/// 球在画布（窗口/屏幕）坐标系中的中心
@property (nonatomic, assign) CGPoint canvasCenter;
/// 画布尺寸（当前屏幕方向下的可用区域）
@property (nonatomic, assign) CGSize canvasSize;
@property (nonatomic, strong) UIView *spinner;
@property (nonatomic, copy) void (^onTap)(void);
@property (nonatomic, copy) void (^onLongPress)(void);
@property (nonatomic, copy) void (^onMove)(CGPoint canvasCenter);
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
    }
    return self;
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

/// 画布坐标 = 窗口原点 + 窗口内坐标
- (CGPoint)canvasPointForTouch:(UITouch *)touch {
    CGPoint p = [touch locationInView:nil];
    CGPoint origin = self.window ? self.window.frame.origin : CGPointZero;
    return CGPointMake(p.x + origin.x, p.y + origin.y);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    UITouch *t = touches.anyObject;
    self.touchOriginCanvas = [self canvasPointForTouch:t];
    self.centerOriginCanvas = self.canvasCenter;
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
    CGPoint p = [self canvasPointForTouch:t];
    CGFloat dx = p.x - self.touchOriginCanvas.x;
    CGFloat dy = p.y - self.touchOriginCanvas.y;
    if (!self.dragging && hypot(dx, dy) > 6.0) {
        self.dragging = YES;
        [self.longTimer invalidate];
        self.longTimer = nil;
    }
    if (self.dragging) {
        CGPoint center = CGPointMake(self.centerOriginCanvas.x + dx, self.centerOriginCanvas.y + dy);
        CGFloat half = kBallSize / 2.0 + 4.0;
        CGSize bounds = self.canvasSize;
        // 画布本身已扣除底部 Home Indicator 区域，球可拖到画布任意位置
        center.x = MIN(MAX(center.x, half), MAX(half, bounds.width - half));
        center.y = MIN(MAX(center.y, half), MAX(half, bounds.height - half));
        self.canvasCenter = center;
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
@property (nonatomic, strong) UIView *container;
@property (nonatomic, strong) BuildBallView *ball;
@property (nonatomic, strong) UIView *menu;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UILabel *cardLabel;
@property (nonatomic, strong) UIScrollView *cardScroll;
@property (nonatomic, strong) UIView *pairPanel;
@property (nonatomic, strong) UILabel *pairMessage;
@property (nonatomic, copy, nullable) NSString *pairRequestId;
@property (nonatomic, copy, nullable) void (^pairCompletion)(BOOL approve);
@property (nonatomic, weak, nullable) UIWindow *hostWindow;
@property (nonatomic, assign) CGSize canvasSize;
@property (nonatomic, assign) CGPoint ballCenter;   // 画布坐标
@property (nonatomic, assign) BOOL ballHidden;
@property (nonatomic, assign) BOOL busy;
@end

@implementation BuildBallController

- (instancetype)init {
    self = [super init];
    if (self) {
        _container = [[BallContainerView alloc] initWithFrame:UIScreen.mainScreen.bounds];
        _container.backgroundColor = [UIColor clearColor];
        _canvasSize = UIScreen.mainScreen.bounds.size;
        [self buildBall];
        [self buildMenu];
        [self buildCard];
        [self buildPairPanel];
    }
    return self;
}

- (UIView *)containerView { return self.container; }
- (BOOL)isHidden { return self.ballHidden; }

- (CGSize)currentCanvasSize {
    UIWindow *win = self.hostWindow;
    if (win.windowScene) {
        CGSize s = win.windowScene.coordinateSpace.bounds.size;
        if (s.width > 1 && s.height > 1) return s;
    }
    if (win) {
        CGSize s = win.bounds.size;
        if (s.width > 1 && s.height > 1) return s;
    }
    CGSize s = UIScreen.mainScreen.bounds.size;
    if (s.width > 1 && s.height > 1) return s;
    return self.canvasSize;
}

- (void)attachToWindow:(UIWindow *)window {
    self.hostWindow = window;
    // 关键：挂到 rootViewController.view 内部（与 edgevolume 一致）。
    // 如果直接 addSubview 到 UIWindow，根视图会盖在上面导致 hitTest 全部落到根视图而被穿透，
    // 表现为“球能看见但拖动/点击/长按全部无反应”。
    UIView *host = window.rootViewController.view ?: window;
    if (window.rootViewController) {
        host.frame = window.bounds;
        host.backgroundColor = [UIColor clearColor];
    }
    self.canvasSize = [self currentCanvasSize];
    self.container.frame = CGRectMake(0, 0, self.canvasSize.width, self.canvasSize.height);
    // 初始不显示悬浮球：只有用户点击设置页「显示悬浮球并切到后台」后才显示
    self.ballHidden = YES;
    self.ball.hidden = YES;
    self.menu.hidden = YES;
    self.card.hidden = YES;
    self.pairPanel.hidden = YES;
    [host addSubview:self.container];
    [self restorePosition];
}

#pragma mark - Canvas geometry

- (CGPoint)clampedBallCenter:(CGPoint)center {
    CGFloat half = kBallSize / 2.0 + 4.0;
    CGSize size = self.canvasSize;
    center.x = MIN(MAX(center.x, half), MAX(half, size.width - half));
    center.y = MIN(MAX(center.y, half), MAX(half, size.height - half));
    return center;
}

- (void)restorePosition {
    CGSize size = self.canvasSize;
    if (size.width < 1 || size.height < 1) size = UIScreen.mainScreen.bounds.size;
    CGPoint defaultCenter = CGPointMake(size.width - 46.0, size.height * 0.62);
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
    CGSize bounds = self.canvasSize;
    CGFloat x = self.ballCenter.x - kMenuWidth - kBallSize / 2.0 - 10.0;
    if (x < 8) x = self.ballCenter.x + kBallSize / 2.0 + 10.0;
    x = MIN(MAX(x, 8), MAX(8, bounds.width - kMenuWidth - 8));
    CGFloat y = MIN(MAX(self.ballCenter.y - kMenuHeight / 2.0, 8), MAX(8, bounds.height - kMenuHeight - 8));
    return CGRectMake(x, y, kMenuWidth, kMenuHeight);
}

- (CGRect)cardRectInCanvas {
    CGSize bounds = self.canvasSize;
    CGFloat x = self.ballCenter.x - kCardWidth - kBallSize / 2.0 - 12.0;
    if (x < 8) x = self.ballCenter.x + kBallSize / 2.0 + 12.0;
    x = MIN(MAX(x, 8), MAX(8, bounds.width - kCardWidth - 8));
    CGFloat y = MIN(MAX(self.ballCenter.y - kCardHeight / 2.0, 8), MAX(8, bounds.height - kCardHeight - 8));
    return CGRectMake(x, y, kCardWidth, kCardHeight);
}

- (CGRect)pairRectInCanvas {
    CGSize bounds = self.canvasSize;
    CGFloat x = (bounds.width - kPairWidth) / 2.0;
    CGFloat y = (bounds.height - kPairHeight) / 2.0 - 12.0;
    x = MIN(MAX(x, 8), MAX(8, bounds.width - kPairWidth - 8));
    y = MIN(MAX(y, 8), MAX(8, bounds.height - kPairHeight - 8));
    return CGRectMake(x, y, kPairWidth, kPairHeight);
}

/// 只摆放子视图；窗口始终全屏，空白区域由 hitTest 穿透。
- (void)relayoutAll {
    if (!self.hostWindow) return;
    self.container.frame = CGRectMake(0, 0, self.canvasSize.width, self.canvasSize.height);
    self.ball.canvasSize = self.canvasSize;
    self.ball.canvasCenter = self.ballCenter;
    self.ball.frame = [self ballRectInCanvas];
    self.menu.frame = [self menuRectInCanvas];
    self.card.frame = [self cardRectInCanvas];
    self.pairPanel.frame = [self pairRectInCanvas];
}

/// 屏幕旋转后按新的屏幕尺寸重新摆放（球的坐标按新画布夹紧）
- (void)handleOrientationChange {
    self.canvasSize = [self currentCanvasSize];
    self.ballCenter = [self clampedBallCenter:self.ballCenter];
    [self relayoutAll];
}

- (void)moveBallToCanvasCenter:(CGPoint)center {
    self.ballCenter = [self clampedBallCenter:center];
    self.ball.canvasCenter = self.ballCenter;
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
    self.ball.canvasSize = self.canvasSize;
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

- (void)buildCard {
    self.card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kCardWidth, kCardHeight)];
    self.card.backgroundColor = [UIColor colorWithWhite:0.07 alpha:0.95];
    self.card.layer.cornerRadius = 16;
    self.card.layer.borderWidth = 1;
    self.card.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.14].CGColor;
    self.card.hidden = YES;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(14, 10, kCardWidth - 60, 24)];
    title.text = @"整帧自动分析";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:15];
    [self.card addSubview:title];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(kCardWidth - 42, 8, 32, 28);
    [close setTitle:@"✕" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor lightGrayColor] forState:UIControlStateNormal];
    [close addTarget:self action:@selector(closeCard) forControlEvents:UIControlEventTouchUpInside];
    [self.card addSubview:close];

    self.cardLabel = [[UILabel alloc] initWithFrame:CGRectMake(14, 40, kCardWidth - 28, kCardHeight - 52)];
    self.cardLabel.textColor = [UIColor colorWithWhite:0.94 alpha:1];
    self.cardLabel.font = [UIFont systemFontOfSize:12.5];
    self.cardLabel.numberOfLines = 0;
    [self.cardLabel sizeToFit];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 38, kCardWidth, kCardHeight - 46)];
    [scroll addSubview:self.cardLabel];
    scroll.contentSize = CGSizeMake(kCardWidth - 28, MAX(self.cardLabel.frame.size.height + 8, kCardHeight - 52));
    [self.card addSubview:scroll];
    self.cardScroll = scroll;

    [self.container addSubview:self.card];
}

#pragma mark - Ball actions

- (void)toggleMenu {
    self.card.hidden = YES;
    self.menu.hidden = !self.menu.hidden;
    [self relayoutAll];
}

- (void)closeCard {
    self.card.hidden = YES;
    [self relayoutAll];
}

- (void)hideBall {
    self.ballHidden = YES;
    self.ball.hidden = YES;
    self.menu.hidden = YES;
    self.card.hidden = YES;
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

- (void)captureTapped {
    if (self.busy) return;
    self.busy = YES;
    self.menu.hidden = YES;
    [self relayoutAll];
    [self.ball setBusy:YES];
    __weak typeof(self) weak = self;
    [FrameGrabber grabFrameWithCompletion:^(NSData *jpeg, NSString *method, NSError *error) {
        if (error || !jpeg) {
            [weak showText:[NSString stringWithFormat:@"抓帧失败\n%@\n\n当前服务器：%@",
                            error.localizedDescription ?: @"未知错误", [ServerClient baseURL]]];
            return;
        }
        [ServerClient analyzeFrame:jpeg completion:^(NSDictionary *json, NSError *srvError) {
            if (srvError || !json) {
                [weak showText:[NSString stringWithFormat:@"服务器分析失败\n%@\n\n请确认电脑已运行后端：\n%@",
                                srvError.localizedDescription ?: @"未知错误", [ServerClient baseURL]]];
                return;
            }
            [weak showAnalysis:json method:method];
        }];
    }];
}

- (void)showText:(NSString *)text {
    self.busy = NO;
    [self.ball setBusy:NO];
    self.cardLabel.text = text;
    [self.cardLabel sizeToFit];
    self.cardScroll.contentSize = CGSizeMake(kCardWidth - 28, MAX(self.cardLabel.frame.size.height + 8, kCardHeight - 52));
    self.cardScroll.contentOffset = CGPointZero;
    self.card.hidden = NO;
    [self.container bringSubviewToFront:self.card];
    [self relayoutAll];
}

- (NSArray<NSString *> *)namesFromEntries:(id)entries {
    if (![entries isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (id entry in entries) {
        if ([entry isKindOfClass:NSDictionary.class]) {
            NSString *name = entry[@"name"];
            if ([name isKindOfClass:NSString.class]) [names addObject:name];
        } else if ([entry isKindOfClass:NSString.class]) {
            [names addObject:entry];
        }
    }
    return names;
}

- (void)showAnalysis:(NSDictionary *)json method:(NSString *)method {
    NSMutableString *text = [NSMutableString string];
    NSArray<NSString *> *allies = [self namesFromEntries:json[@"ally_heroes"]];
    NSArray<NSString *> *enemies = [self namesFromEntries:json[@"enemy_heroes"]];
    NSArray<NSString *> *allyItems = [self namesFromEntries:json[@"ally_items"]];
    NSArray<NSString *> *enemyItems = [self namesFromEntries:json[@"enemy_items"]];
    [text appendFormat:@"抓帧通道：%@\n", method ?: @"unknown"];
    [text appendFormat:@"我方英雄：%@\n", allies.count ? [allies componentsJoinedByString:@"、"] : @"未识别"];
    [text appendFormat:@"敌方英雄：%@\n", enemies.count ? [enemies componentsJoinedByString:@"、"] : @"未识别"];
    [text appendFormat:@"我方装备：%@\n", allyItems.count ? [allyItems componentsJoinedByString:@"、"] : @"未识别"];
    [text appendFormat:@"敌方装备：%@\n\n", enemyItems.count ? [enemyItems componentsJoinedByString:@"、"] : @"未识别"];

    NSDictionary *rec = json[@"recommendation"];
    if ([rec isKindOfClass:NSDictionary.class]) {
        NSArray *needs = rec[@"priority_needs"];
        if ([needs isKindOfClass:NSArray.class]) {
            NSMutableArray *labels = [NSMutableArray array];
            for (id n in needs) {
                [labels addObject:[n isKindOfClass:NSDictionary.class] ? (n[@"need"] ?: n[@"name"] ?: @"?") : [n description]];
            }
            [text appendFormat:@"优先需求：%@\n", [labels componentsJoinedByString:@" > "]];
        }
        NSArray *plan = rec[@"purchase_plan"];
        if ([plan isKindOfClass:NSArray.class]) {
            [text appendString:@"建议出装：\n"];
            for (id entry in plan) {
                if ([entry isKindOfClass:NSDictionary.class]) {
                    id price = entry[@"item_price"] ?: entry[@"price"] ?: @"?";
                    [text appendFormat:@"  • %@ (%@)\n", entry[@"item_name"] ?: @"?", price];
                }
            }
        }
    }
    NSDictionary *disclosure = json[@"disclosure"];
    if ([disclosure isKindOfClass:NSDictionary.class]) {
        [text appendFormat:@"\n边界：%@", disclosure[@"note"] ?: @"识别需真机校准"];
    }
    [self showText:text];
}

@end
