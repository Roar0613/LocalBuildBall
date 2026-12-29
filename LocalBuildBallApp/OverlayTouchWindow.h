#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Fullscreen overlay window that only accepts touches on its visible ball/menu/card
/// subviews; all other touches fall through to the game underneath.
@interface OverlayTouchWindow : UIWindow
@end

NS_ASSUME_NONNULL_END
