#import "OverlayTouchWindow.h"

@implementation OverlayTouchWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    // 底部安全区直接放行给 SpringBoard 的 Home Indicator 手势。
    if (point.y > self.bounds.size.height - 28.0) return nil;
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit || hit == self || hit == self.rootViewController.view) return nil;
    UIView *v = hit;
    while (v.superview && v.superview != self.rootViewController.view) {
        v = v.superview;
    }
    if (!v || v.hidden || v.alpha < 0.05) return nil;
    return hit;
}

@end
