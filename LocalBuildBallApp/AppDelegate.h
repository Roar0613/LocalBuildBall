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
/// 全穿透窗口
@property (nonatomic, strong) UIWindow *overlayWindowNoTouch;
/// 悬浮球与交互控制器
@property (nonatomic, strong) BuildBallController *ballController;
/// 隐藏状态下三连击屏幕中心唤回监听
@property (nonatomic, strong) TripleTapMonitor *tapMonitor;
/// 系统级 Shell 是否已在启动阶段注册完成
@property (nonatomic, assign) BOOL shellReady;
/// 用户已请求显示悬浮球但 Shell 尚未就绪
@property (nonatomic, assign) BOOL pendingInstall;
/// 静音循环保活播放器（无 AVFoundation 链接依赖）
@property (nonatomic, strong) id keepAlivePlayer;
/// 用户在设置页点击「显示悬浮球」后才创建系统级浮窗场景，避免抢占键盘与手势
- (void)installFloatingScene;
/// 让主应用退到后台，只保留系统级悬浮球（私有 -[UIApplication suspend]）
- (void)suspendMainApp;

@end

