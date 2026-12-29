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

@end

NS_ASSUME_NONNULL_END
