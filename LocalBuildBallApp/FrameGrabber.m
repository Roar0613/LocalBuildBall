#import "FrameGrabber.h"
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>

typedef struct __IOSurface *IOSurfaceRef;
typedef UIImage * NS_RETURNS_RETAINED (*LBUICreateScreenUIImageFn)(void);
typedef CGImageRef (*LBUICreateCGImageFromIOSurfaceFn)(IOSurfaceRef surface);
typedef CGImageRef (*LBCARenderServerCaptureDisplayFn)(uint32_t serverPort, CFStringRef displayName, CFDictionaryRef options);
typedef int32_t (*LBIOGetMainDisplayFn)(void **outFb);
typedef int32_t (*LBIOOpenByNameFn)(CFStringRef name, void **outFb);
typedef int32_t (*LBIOGetLayerDefaultSurfaceFn)(void *fb, int layer, IOSurfaceRef *outSurface);

// 上传体积控制：iPad 原生整屏 2732x2048 压到最长边 2048 内
static const CGFloat kLBMaxFrameSide = 2048.0;

static NSMutableArray<NSString *> *lbAttempts = nil;

@implementation FrameGrabber

#pragma mark - Diagnostics

+ (void)lbNote:(NSString *)method result:(NSString *)reason {
    if (!lbAttempts) lbAttempts = [NSMutableArray array];
    [lbAttempts addObject:[NSString stringWithFormat:@"%@(%@)", method ?: @"?", reason ?: @"失败"]];
}

+ (void)lbResetAttempts {
    lbAttempts = [NSMutableArray array];
}

+ (NSString *)lbAttemptsText {
    return lbAttempts.count ? [lbAttempts componentsJoinedByString:@" "] : @"无通道可试";
}

+ (NSString *)lbTimestamp {
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"HH:mm:ss";
    });
    return [fmt stringFromDate:[NSDate date]];
}

/// 把最近一次抓取结果持久化，供 App 设置页显示（不打扰游戏、不弹窗）。
+ (void)lbPersistReport:(BOOL)ok method:(NSString *)method bytes:(NSUInteger)bytes detail:(NSString *)detail {
    NSString *text;
    if (ok) {
        text = [NSString stringWithFormat:@"✓ 抓帧成功 通道%@ %luKB", method ?: @"?", (unsigned long)(bytes / 1024)];
    } else {
        text = [NSString stringWithFormat:@"✗ 抓帧失败 %@", detail ?: @"未知原因"];
    }
    [[NSUserDefaults standardUserDefaults] setObject:
        [NSString stringWithFormat:@"%@ %@", [self lbTimestamp], text]
        forKey:@"LBBLastCaptureReport"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

#pragma mark - Public entry

+ (void)grabFrameWithCompletion:(void (^)(NSData * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
    // 整个抓帧过程全部在本进程内静默完成：
    // 不注入系统截屏键、不写相册、不删相册、不弹任何系统/应用提示。
    dispatch_async(dispatch_get_main_queue(), ^{
        [self lbResetAttempts];
        NSData *jpeg = nil;
        NSString *method = nil;

        // 1) UIKit 私有 _UICreateScreenUIImage()：iOS 17 实测能返回有效整屏图（icli issue #15），
        //    但必须重绘编码（见 encodeScreenCGImage），排第一优先。
        jpeg = [self tryUICreateScreenUIImage];
        if (jpeg) method = @"ui-screen-image";

        // 2) QuartzCore 渲染服务器直接截取显示器画面（跨 App，最接近所见即所得）
        if (!jpeg) {
            jpeg = [self tryRenderServerCapture];
            if (jpeg) method = @"render-server";
        }

        // 3) +[UIWindow createScreenIOSurface] + UICreateCGImageFromIOSurface
        if (!jpeg) {
            jpeg = [self tryScreenIOSurface];
            if (jpeg) method = @"screen-iosurface";
        }

        // 4) IOMobileFramebuffer 帧缓冲默认表面
        if (!jpeg) {
            jpeg = [self tryMobileFramebuffer];
            if (jpeg) method = @"mobile-framebuffer";
        }

        if (jpeg.length > 0) {
            NSLog(@"[LocalBuildBall] 静默抓帧成功：%@ (%lu bytes)", method, (unsigned long)jpeg.length);
            [self lbPersistReport:YES method:method bytes:jpeg.length detail:nil];
            if (completion) completion(jpeg, method, nil);
            return;
        }
        NSString *detail = [self lbAttemptsText];
        NSLog(@"[LocalBuildBall] 静默抓帧失败：%@", detail);
        [self lbPersistReport:NO method:nil bytes:0 detail:detail];
        NSError *err = [NSError errorWithDomain:@"LocalBuildBall.FrameGrabber" code:1
                                       userInfo:@{NSLocalizedDescriptionKey: detail}];
        if (completion) completion(nil, nil, err);
    });
}

#pragma mark - Path 1: _UICreateScreenUIImage (UIKit private C function)

+ (nullable NSData *)tryUICreateScreenUIImage {
    static LBUICreateScreenUIImageFn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (LBUICreateScreenUIImageFn)dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
        if (!fn) {
            void *ui = dlopen("/System/Library/PrivateFrameworks/UIKitCore.framework/UIKitCore", RTLD_LAZY);
            if (ui) fn = (LBUICreateScreenUIImageFn)dlsym(ui, "_UICreateScreenUIImage");
        }
    });
    if (!fn) {
        [self lbNote:@"ui-screen" result:@"符号未找到"];
        return nil;
    }
    @try {
        UIImage *image = fn(); // NS_RETURNS_RETAINED
        if (!image || !image.CGImage) {
            [self lbNote:@"ui-screen" result:@"返回空图"];
            return nil;
        }
        NSData *data = [self encodeScreenCGImage:image.CGImage method:@"ui-screen"];
        return data;
    } @catch (NSException *exception) {
        [self lbNote:@"ui-screen" result:[NSString stringWithFormat:@"异常 %@", exception.name]];
        return nil;
    }
}

#pragma mark - Path 2: CARenderServerCaptureDisplay (QuartzCore)

+ (nullable NSData *)tryRenderServerCapture {
    static LBCARenderServerCaptureDisplayFn captureFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *quartzCore = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY);
        captureFn = (LBCARenderServerCaptureDisplayFn)dlsym(quartzCore ? quartzCore : RTLD_DEFAULT, "CARenderServerCaptureDisplay");
    });
    if (!captureFn) {
        [self lbNote:@"render-server" result:@"符号未找到"];
        return nil;
    }

    for (NSString *displayName in @[@"LCD", @"Main"]) {
        CGImageRef cgImage = NULL;
        @try {
            cgImage = captureFn(0, (__bridge CFStringRef)displayName, NULL);
        } @catch (NSException *exception) {
            cgImage = NULL;
        }
        if (!cgImage) continue;
        NSData *jpeg = [self encodeScreenCGImage:cgImage method:@"render-server"];
        CGImageRelease(cgImage);
        if (jpeg) return jpeg;
    }
    [self lbNote:@"render-server" result:@"返回空/空白帧"];
    return nil;
}

#pragma mark - Path 3: +[UIWindow createScreenIOSurface]

+ (nullable NSData *)tryScreenIOSurface {
    SEL selector = NSSelectorFromString(@"createScreenIOSurface");
    if (![UIWindow respondsToSelector:selector]) {
        [self lbNote:@"screen-iosurface" result:@"方法不存在"];
        return nil;
    }
    LBUICreateCGImageFromIOSurfaceFn cgFn = [self createCGImageFromIOSurfaceFn];
    if (!cgFn) {
        [self lbNote:@"screen-iosurface" result:@"UICreateCGImageFromIOSurface 未找到"];
        return nil;
    }

    IOSurfaceRef surface = NULL;
    @try {
        IOSurfaceRef (*call)(id, SEL) = (IOSurfaceRef (*)(id, SEL))objc_msgSend;
        surface = call([UIWindow class], selector); // +1，需 CFRelease
    } @catch (NSException *exception) {
        surface = NULL;
    }
    if (!surface) {
        [self lbNote:@"screen-iosurface" result:@"surface 为空"];
        return nil;
    }
    CGImageRef cgImage = cgFn(surface);
    CFRelease(surface);
    if (!cgImage) {
        [self lbNote:@"screen-iosurface" result:@"CGImage 转换失败"];
        return nil;
    }
    NSData *jpeg = [self encodeScreenCGImage:cgImage method:@"screen-iosurface"];
    CGImageRelease(cgImage);
    return jpeg;
}

#pragma mark - Path 4: IOMobileFramebuffer default surface

+ (nullable NSData *)tryMobileFramebuffer {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY);
        if (!handle) handle = dlopen("/System/Library/Frameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY);
    });
    if (!handle) {
        [self lbNote:@"framebuffer" result:@"框架未找到"];
        return nil;
    }

    LBIOGetMainDisplayFn getMain = (LBIOGetMainDisplayFn)dlsym(handle, "IOMobileFramebufferGetMainDisplay");
    LBIOOpenByNameFn openByName = (LBIOOpenByNameFn)dlsym(handle, "IOMobileFramebufferOpenByName");
    LBIOGetLayerDefaultSurfaceFn getSurface = (LBIOGetLayerDefaultSurfaceFn)dlsym(handle, "IOMobileFramebufferGetLayerDefaultSurface");
    LBUICreateCGImageFromIOSurfaceFn cgFn = [self createCGImageFromIOSurfaceFn];
    if (!getSurface || !cgFn) {
        [self lbNote:@"framebuffer" result:@"符号未找到"];
        return nil;
    }

    void *fb = NULL;
    @try {
        if (getMain) getMain(&fb);
        if (!fb && openByName) openByName(CFSTR("primary"), &fb);
    } @catch (NSException *exception) {
        fb = NULL;
    }
    if (!fb) {
        [self lbNote:@"framebuffer" result:@"显示器打开失败"];
        return nil;
    }

    IOSurfaceRef surface = NULL;
    @try {
        getSurface(fb, 0, &surface);
    } @catch (NSException *exception) {
        surface = NULL;
    }
    if (!surface) {
        [self lbNote:@"framebuffer" result:@"surface 获取失败"];
        return nil;
    }
    CGImageRef cgImage = cgFn(surface);
    if (!cgImage) {
        [self lbNote:@"framebuffer" result:@"CGImage 转换失败"];
        return nil;
    }
    NSData *jpeg = [self encodeScreenCGImage:cgImage method:@"framebuffer"];
    CGImageRelease(cgImage);
    return jpeg;
}

#pragma mark - Helpers

+ (LBUICreateCGImageFromIOSurfaceFn)createCGImageFromIOSurfaceFn {
    static LBUICreateCGImageFromIOSurfaceFn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (LBUICreateCGImageFromIOSurfaceFn)dlsym(RTLD_DEFAULT, "UICreateCGImageFromIOSurface");
        if (!fn) {
            void *ui = dlopen("/System/Library/PrivateFrameworks/UIKitCore.framework/UIKitCore", RTLD_LAZY);
            if (ui) fn = (LBUICreateCGImageFromIOSurfaceFn)dlsym(ui, "UICreateCGImageFromIOSurface");
        }
        if (!fn) {
            void *ui2 = dlopen("/System/Library/Frameworks/UIKit.framework/UIKit", RTLD_LAZY);
            if (ui2) fn = (LBUICreateCGImageFromIOSurfaceFn)dlsym(ui2, "UICreateCGImageFromIOSurface");
        }
    });
    return fn;
}

/// 拒绝空白帧/纯色帧：真实游戏画面在 24x24 灰度下亮度方差远大于阈值。
+ (BOOL)isMeaningfulCGImage:(CGImageRef)cgImage {
    if (!cgImage) return NO;
    size_t width = CGImageGetWidth(cgImage);
    size_t height = CGImageGetHeight(cgImage);
    if (width < 320 || height < 320) return NO;

    unsigned char px[24 * 24];
    memset(px, 0, sizeof(px));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    if (!cs) return NO;
    CGContextRef ctx = CGBitmapContextCreate(px, 24, 24, 8, 24, cs, kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ctx) return NO;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, 24, 24), cgImage);
    CGContextRelease(ctx);

    const int count = 24 * 24;
    double sum = 0;
    for (int i = 0; i < count; i++) sum += px[i];
    double mean = sum / count;
    double var = 0;
    for (int i = 0; i < count; i++) {
        double d = px[i] - mean;
        var += d * d;
    }
    double sd = sqrt(var / count);
    return sd >= 4.0 && mean > 1.0 && mean < 254.0;
}

/// 关键修复：显示缓冲区原始 CGImage 直接 UIImageJPEGRepresentation 在 iOS 17 上返回 nil
/// （icli issue #15 实测：1290x2796 alphaInfo=NoneSkipLast 编码 0 字节）。
/// 必须先重绘进不透明位图上下文再编码；顺带把最长边压到 2048 控制上传体积。
+ (nullable NSData *)encodeScreenCGImage:(CGImageRef)cgImage method:(NSString *)method {
    if (!cgImage) return nil;
    if (![self isMeaningfulCGImage:cgImage]) {
        [self lbNote:method result:@"空白帧被拒"];
        return nil;
    }
    size_t w = CGImageGetWidth(cgImage);
    size_t h = CGImageGetHeight(cgImage);
    CGFloat factor = 1.0;
    CGFloat longEdge = (CGFloat)MAX(w, h);
    if (longEdge > kLBMaxFrameSide) factor = kLBMaxFrameSide / longEdge;
    CGSize target = CGSizeMake(MAX(1.0, round(w * factor)), MAX(1.0, round(h * factor)));

    UIGraphicsBeginImageContextWithOptions(target, YES, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) {
        UIGraphicsEndImageContext();
        [self lbNote:method result:@"位图上下文创建失败"];
        return nil;
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, target.width, target.height), cgImage);
    UIImage *shot = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (!shot) {
        [self lbNote:method result:@"重绘失败"];
        return nil;
    }
    NSData *data = UIImageJPEGRepresentation(shot, 0.85);
    if (data.length == 0) {
        [self lbNote:method result:@"JPEG 编码为空"];
        return nil;
    }
    return data;
}

@end
