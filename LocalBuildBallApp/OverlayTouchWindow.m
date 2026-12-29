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
    // 底部 28pt 直接放行给 SpringBoard 的 Home Indicator 手势。
    if (point.y > self.bounds.size.height - 28.0) return nil;
    UIView *hit = [super hitTest:point withEvent:event];
    // 窗口自身 / 根视图空白区域一律返回 nil：让事件继续透传到下层的游戏或桌面。
    // 否则整个浮窗 scene 会把全屏触摸吞掉，表现为“进游戏后屏幕点不动/像卡死”。
    if (!hit || hit == self || hit == self.rootViewController.view) return nil;
    for (UIView *v = hit; v && v != self; v = v.superview) {
        if (v.hidden || v.alpha < 0.05) return nil;
    }
    return hit;
}

@end
