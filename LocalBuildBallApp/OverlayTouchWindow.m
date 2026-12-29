#import "OverlayTouchWindow.h"

@implementation OverlayTouchWindow

// 让 UIKit 在 App 退到后台后不要回收悬浮场景（参照 FrontboardAppLauncher / edgevolume）。
- (BOOL)_extendsScreenSceneLifetime {
    return YES;
}

// 允许覆盖系统遮挡检测，配合 FBScene 的 ignoreOcclusionReasons=SystemApp，
// 使浮窗不被桌面/其他 App 的遮挡判定隐藏（参照 edgevolume）。
- (BOOL)_allowsOcclusionDetectionOverride {
    return YES;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.05) return nil;
    UIView *hit = [super hitTest:point withEvent:event];
    // 窗口自身 / 根视图空白区域一律返回 nil。
    // 本窗口平时会被缩成只包住球的小窗（见 BuildBallController relayoutAll），
    // 窗口之外的屏幕区域根本不在窗口范围内，触摸直接交给下层游戏/桌面。
    if (!hit || hit == self || hit == self.rootViewController.view) return nil;
    for (UIView *v = hit; v && v != self; v = v.superview) {
        if (v.hidden || v.alpha < 0.05) return nil;
    }
    return hit;
}

@end
