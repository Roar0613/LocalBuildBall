//
//  AppDelegate.h
//  LocalBuildBall
//
//  Created by 十三哥 on 2026/1/27.
//  QQ:350722326 WX:shisange2026 git:http://github.com/nongshifu
//

#import <UIKit/UIKit.h>
#import "BuildBallController.h"
#import "TripleTapMonitor.h"

extern NSString *const LBFloatingSceneIdentifier;

@interface AppDelegate : UIResponder <UIApplicationDelegate>
/// 响应触摸的悬浮窗口（仅球/菜单/卡片区域命中，其余穿透）
@property (nonatomic, strong) UIWindow *overlayWindowIsTouch;
/// 全穿透窗口（保留接口）
@property (nonatomic, strong) UIWindow *overlayWindowNoTouch;
/// 悬浮球与交互控制器
@property (nonatomic, strong) BuildBallController *ballController;
/// 隐藏状态下三连击屏幕中心唤回监听
@property (nonatomic, strong) TripleTapMonitor *tapMonitor;
/// 系统级 Shell 是否已注册完成
@property (nonatomic, assign) BOOL shellReady;
/// 主界面（设置页）场景是否已连接
@property (nonatomic, assign) BOOL mainSceneConnected;
/// 系统级悬浮场景（FBScene）是否已连接并建好窗口
@property (nonatomic, assign) BOOL overlaySceneConnected;
/// 用户在悬浮场景就绪前就点了「显示悬浮球」，连接完成后自动补显示
@property (nonatomic, assign) BOOL pendingReveal;
/// 静音循环保活播放器（无 AVFoundation 链接依赖）
@property (nonatomic, strong) id keepAlivePlayer;

/// SceneDelegate 在悬浮场景连接完成时调用
- (void)overlaySceneDidConnect:(UIWindow *)overlayWindow;
/// 设置页按钮：显示悬浮球并切到后台
- (void)requestShowFloatingBall;
/// 让本 App 退到后台/回主屏幕（保持进程与悬浮球存活）
- (void)returnToHomeScreen;
/// 设置页状态文字（排查用）
- (NSString *)overlayDiagnosticText;

@end
