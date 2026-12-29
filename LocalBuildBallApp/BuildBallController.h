#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Owns the global floating ball, its action menu (Capture / Quit), the result card,
/// and the hide / triple-tap-to-restore lifecycle.
@interface BuildBallController : NSObject

@property (nonatomic, strong, readonly) UIView *containerView;
@property (nonatomic, copy, nullable) void (^onHidden)(void);
@property (nonatomic, copy, nullable) void (^onRevealed)(void);

- (void)attachToWindow:(UIWindow *)window;
- (void)hideBall;
- (void)revealBall;
- (BOOL)isHidden;
/// 屏幕旋转后按新尺寸重新摆放（悬浮窗为“小窗模式”，需要跟着重算位置）
- (void)handleOrientationChange;

/// 在悬浮窗内弹出「网站请求进入房间」确认面板，用户点允许/拒绝后回调。
- (void)showPairRequest:(NSString *)requestId completion:(void (^)(BOOL approve))completion;
- (void)dismissPairRequest;

@end

NS_ASSUME_NONNULL_END
