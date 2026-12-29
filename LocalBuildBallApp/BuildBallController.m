#import "BuildBallController.h"
#import "FrameGrabber.h"
#import "ServerClient.h"

static CGFloat const kBallSize = 58.0;
static CGFloat const kMenuWidth = 154.0;
static CGFloat const kCardWidth = 292.0;
static CGFloat const kCardHeight = 372.0;
static CGFloat const kPairWidth = 306.0;
static CGFloat const kPairHeight = 176.0;
static NSTimeInterval const kLongPressHideSeconds = 1.0;

#pragma mark - Container that lets empty areas pass touches through

// 容器只负责摆放子视图；空白处 hitTest 必须返回 nil，
// 否则浮窗会把整个屏幕的触摸都吞掉，下层游戏/桌面会点不动（用户感知就是“卡死”）。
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
@property (nonatomic, assign) CGPoint touchOrigin;
@property (nonatomic, assign) CGPoint centerOrigin;
@property (nonatomic, strong, nullable) NSTimer *longTimer;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIView *spinner;
@property (nonatomic, copy) void (^onTap)(void);
@property (nonatomic, copy) void (^onLongPress)(void);
- (void)setBusy:(BOOL)busy;
@end

@implementation BuildBallView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.cornerRadius = frame.size.width / 2.0;
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.35;
        self.layer.shadowRadius = 10;
        self.layer.shadowOffset = CGSizeMake(0, 3);

        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
        blur.frame = self.bounds;
        blur.layer.cornerRadius = self.layer.cornerRadius;
        blur.clipsToBounds = YES;
        [self addSubview:blur];

        UIView *ring = [[UIView alloc] initWithFrame:CGRectInset(self.bounds, 2.5, 2.5)];
        ring.layer.cornerRadius = ring.frame.size.width / 2.0;
        ring.layer.borderWidth = 1.5;
        ring.layer.borderColor = [UIColor colorWithRed:0.20 green:0.78 blue:1.0 alpha:0.9].CGColor;
        [self addSubview:ring];

        _titleLabel = [[UILabel alloc] initWithFrame:self.bounds];
        _titleLabel.text = @"装";
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.font = [UIFont boldSystemFontOfSize:24];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        [self addSubview:_titleLabel];

        _spinner = [[UIView alloc] initWithFrame:CGRectMake(kBallSize - 16, 2, 12, 12)];
        _spinner.backgroundColor = [UIColor systemGreenColor];
        _spinner.layer.cornerRadius = 6;
        _spinner.hidden = YES;
        [self addSubview:_spinner];
    }
    return self;
}

- (void)setBusy:(BOOL)busy {
    self.spinner.hidden = !busy;
    self.titleLabel.text = busy ? @"抓" : @"装";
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

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    UITouch *t = touches.anyObject;
    self.touchOrigin = [t locationInView:self.superview];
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
    CGPoint p = [t locationInView:self.superview];
    CGFloat dx = p.x - self.touchOrigin.x;
    CGFloat dy = p.y - self.touchOrigin.y;
    if (!self.dragging && hypot(dx, dy) > 8.0) {
        self.dragging = YES;
        [self.longTimer invalidate];
        self.longTimer = nil;
    }
    if (self.dragging) {
        CGPoint center = CGPointMake(self.centerOrigin.x + dx, self.centerOrigin.y + dy);
        CGFloat half = kBallSize / 2.0 + 4.0;
        CGSize bounds = self.superview.bounds.size;
        center.x = MIN(MAX(center.x, half), bounds.width - half);
        center.y = MIN(MAX(center.y, half), bounds.height - half);
        self.center = center;
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self.longTimer invalidate];
    self.longTimer = nil;
    if (self.dragging) {
        [[NSUserDefaults standardUserDefaults] setObject:NSStringFromCGPoint(self.center) forKey:@"LBBallCenter"];
        [[NSUserDefaults standardUserDefaults] synchronize];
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
@property (nonatomic, strong) UIView *pairPanel;
@property (nonatomic, strong) UILabel *pairMessage;
@property (nonatomic, copy, nullable) NSString *pairRequestId;
@property (nonatomic, copy, nullable) void (^pairCompletion)(BOOL approve);
@property (nonatomic, assign) BOOL ballHidden;
@property (nonatomic, assign) BOOL busy;
@end

@implementation BuildBallController

- (instancetype)init {
    self = [super init];
    if (self) {
        _container = [[BallContainerView alloc] initWithFrame:UIScreen.mainScreen.bounds];
        _container.backgroundColor = [UIColor clearColor];
        _container.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self buildBall];
        [self buildMenu];
        [self buildCard];
        [self buildPairPanel];
    }
    return self;
}

- (UIView *)containerView { return self.container; }
- (BOOL)isHidden { return self.ballHidden; }

- (void)attachToWindow:(UIWindow *)window {
    [window addSubview:self.container];
    self.container.frame = window.bounds;
    [self restorePosition];
}

- (void)restorePosition {
    CGSize size = self.container.bounds.size;
    CGPoint defaultCenter = CGPointMake(size.width - 46.0, size.height * 0.62);
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"LBBallCenter"];
    CGPoint center = saved ? CGPointFromString(saved) : defaultCenter;
    center.x = MIN(MAX(center.x, kBallSize / 2 + 4), size.width - kBallSize / 2 - 4);
    center.y = MIN(MAX(center.y, kBallSize / 2 + 4), size.height - kBallSize / 2 - 4);
    self.ball.center = center;
    [self layoutMenu];
    [self layoutCard];
    [self layoutPairPanel];
}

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

- (void)layoutPairPanel {
    CGSize bounds = self.container.bounds.size;
    CGFloat x = (bounds.width - kPairWidth) / 2.0;
    CGFloat y = (bounds.height - kPairHeight) / 2.0 - 12.0;
    x = MIN(MAX(x, 8), MAX(8, bounds.width - kPairWidth - 8));
    y = MIN(MAX(y, 8), MAX(8, bounds.height - kPairHeight - 8));
    self.pairPanel.frame = CGRectMake(x, y, kPairWidth, kPairHeight);
}

- (void)showPairRequest:(NSString *)requestId completion:(void (^)(BOOL))completion {
    self.pairRequestId = requestId;
    self.pairCompletion = completion;
    self.pairMessage.text = [NSString stringWithFormat:@"房间码 %@\n是否允许该网站查看本机抓取的对局数据？", [ServerClient roomDisplayCode]];
    [self layoutPairPanel];
    self.pairPanel.hidden = NO;
    [self.container bringSubviewToFront:self.pairPanel];
}

- (void)dismissPairRequest {
    self.pairPanel.hidden = YES;
    self.pairRequestId = nil;
    self.pairCompletion = nil;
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
    if (!requestId) return;
    if (completion) completion(approve);
}

- (void)buildBall {
    self.ball = [[BuildBallView alloc] initWithFrame:CGRectMake(0, 0, kBallSize, kBallSize)];
    __weak typeof(self) weak = self;
    self.ball.onTap = ^{ [weak toggleMenu]; };
    self.ball.onLongPress = ^{ [weak hideBall]; };
    [self.container addSubview:self.ball];
}

- (void)buildMenu {
    self.menu = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kMenuWidth, 106)];
    self.menu.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.92];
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
    self.card.backgroundColor = [UIColor colorWithWhite:0.07 alpha:0.94];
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
    [self.card addSubview:self.cardLabel];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 38, kCardWidth, kCardHeight - 46)];
    [self.cardLabel removeFromSuperview];
    [scroll addSubview:self.cardLabel];
    scroll.contentSize = CGSizeMake(kCardWidth - 28, MAX(self.cardLabel.frame.size.height + 8, kCardHeight - 52));
    [self.card addSubview:scroll];

    [self.container addSubview:self.card];
}

- (void)layoutMenu {
    CGSize bounds = self.container.bounds.size;
    CGFloat x = self.ball.center.x - kMenuWidth - kBallSize / 2 - 10;
    if (x < 8) x = self.ball.center.x + kBallSize / 2 + 10;
    x = MIN(MAX(x, 8), bounds.width - kMenuWidth - 8);
    CGFloat y = self.ball.center.y - 53;
    y = MIN(MAX(y, 8), bounds.height - 106 - 8);
    self.menu.frame = CGRectMake(x, y, kMenuWidth, 106);
}

- (void)layoutCard {
    CGSize bounds = self.container.bounds.size;
    CGFloat x = self.ball.center.x - kCardWidth - kBallSize / 2 - 12;
    if (x < 8) x = self.ball.center.x + kBallSize / 2 + 12;
    x = MIN(MAX(x, 8), bounds.width - kCardWidth - 8);
    CGFloat y = self.ball.center.y - kCardHeight / 2;
    y = MIN(MAX(y, 8), bounds.height - kCardHeight - 8);
    self.card.frame = CGRectMake(x, y, kCardWidth, kCardHeight);
}

- (void)toggleMenu {
    self.card.hidden = YES;
    self.menu.hidden = !self.menu.hidden;
    if (!self.menu.hidden) [self layoutMenu];
}

- (void)closeCard {
    self.card.hidden = YES;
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
    [self layoutMenu];
    [self layoutCard];
    if (self.onRevealed) self.onRevealed();
}

- (void)quitTapped {
    exit(0);
}

- (void)captureTapped {
    if (self.busy) return;
    self.busy = YES;
    self.menu.hidden = YES;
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
    [self layoutCard];
    self.card.hidden = NO;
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
