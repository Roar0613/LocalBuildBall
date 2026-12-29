//
//  main.m
//  LocalBuildBall
//
//  Created by 十三哥 on 2026/1/27.
//

#import <UIKit/UIKit.h>
#import <string.h>
#import "AppDelegate.h"

// root 自拉起模式：FrameGrabber 用 TrollStore persona 方式把本程序以 uid 0 再 spawn 一次，
// 带 --lb-root-helper 参数时在 main 里直接走抓屏分支（不进入 UIApplicationMain）。
// 独立 helper 二进制会被 AMFI SIGKILL（TrollStore 只给主程序打可信签名），自拉起则一定被认可。
extern int LBCaptureHelperMain(int argc, char *argv[]);

int main(int argc, char * argv[]) {
    if (argc >= 4 && strcmp(argv[1], "--lb-root-helper") == 0) {
        return LBCaptureHelperMain(argc, argv);
    }
    NSString * appDelegateClassName;
    @autoreleasepool {
        // Setup code that might create autoreleased objects goes here.
        appDelegateClassName = NSStringFromClass([AppDelegate class]);
    }
    return UIApplicationMain(argc, argv, nil, appDelegateClassName);
}
