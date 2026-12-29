#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Owns the global floating ball, its action menu (抓取当前帧 / 退出) and the
/// website pairing confirm panel. Captures are silent: no result card or popups.
@interface BuildBallController : NSObject

@property (nonatomic, strong, readonly) UIView *containerView;
@property (nonatomic, copy, nullable) void (^onHidden)(void);
@property (nonatomic, copy, nullable) void (^onRevealed)(void);

- (void)attachToWindow:(UIWindow *)window;
- (void)hideBall;
- (void)revealBall;
- (BOOL)isHidden;
/// 屏幕旋转 / 宿主视图 bounds 变化后按新尺寸重新摆放并夹紧球的位置
- (void)handleOrientationChange;

/// 在悬浮窗内弹出「网站请求进入房间」确认面板，用户点允许/拒绝后回调。
- (void)showPairRequest:(NSString *)requestId completion:(void (^)(BOOL approve))completion;
- (void)dismissPairRequest;

@end

NS_ASSUME_NONNULL_END
