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

enum { kLBSampleGrid = 24 };

@implementation FrameGrabber

#pragma mark - Public entry

+ (void)grabFrameWithCompletion:(void (^)(NSData * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
    // 整个抓帧过程全部在本进程内静默完成：
    // 不注入系统截屏键、不写相册、不删相册、不弹任何系统/应用提示。
    dispatch_async(dispatch_get_main_queue(), ^{
        NSData *jpeg = nil;
        NSString *method = nil;

        // 1) QuartzCore 渲染服务器直接截取显示器画面（跨 App，最接近所见即所得）
        jpeg = [self tryRenderServerCapture];
        if (jpeg) method = @"render-server";

        // 2) UIKit 私有 _UICreateScreenUIImage()
        if (!jpeg) {
            jpeg = [self tryUICreateScreenUIImage];
            if (jpeg) method = @"ui-screen-image";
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
            if (completion) completion(jpeg, method, nil);
            return;
        }
        NSLog(@"[LocalBuildBall] 静默抓帧失败：所有私有截屏通道均不可用");
        NSError *err = [NSError errorWithDomain:@"LocalBuildBall.FrameGrabber" code:1
                                       userInfo:@{NSLocalizedDescriptionKey: @"静默抓帧失败"}];
        if (completion) completion(nil, nil, err);
    });
}

#pragma mark - Path 1: CARenderServerCaptureDisplay (QuartzCore)

+ (nullable NSData *)tryRenderServerCapture {
    static LBCARenderServerCaptureDisplayFn captureFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *quartzCore = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY);
        captureFn = (LBCARenderServerCaptureDisplayFn)dlsym(quartzCore ? quartzCore : RTLD_DEFAULT, "CARenderServerCaptureDisplay");
    });
    if (!captureFn) return nil;

    for (NSString *displayName in @[@"LCD", @"Main"]) {
        CGImageRef cgImage = NULL;
        @try {
            cgImage = captureFn(0, (__bridge CFStringRef)displayName, NULL);
        } @catch (NSException *exception) {
            cgImage = NULL;
        }
        if (!cgImage) continue;
        NSData *jpeg = [self jpegDataFromCGImage:cgImage];
        CGImageRelease(cgImage);
        if (jpeg) return jpeg;
    }
    return nil;
}

#pragma mark - Path 2: _UICreateScreenUIImage (UIKit private C function)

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
    if (!fn) return nil;

    @try {
        UIImage *image = fn(); // NS_RETURNS_RETAINED
        if (!image || !image.CGImage) return nil;
        if (![self isMeaningfulCGImage:image.CGImage]) return nil;
        NSData *data = UIImageJPEGRepresentation(image, 0.88);
        return data.length > 0 ? data : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

#pragma mark - Path 3: +[UIWindow createScreenIOSurface]

+ (nullable NSData *)tryScreenIOSurface {
    SEL selector = NSSelectorFromString(@"createScreenIOSurface");
    if (![UIWindow respondsToSelector:selector]) return nil;
    LBUICreateCGImageFromIOSurfaceFn cgFn = [self createCGImageFromIOSurfaceFn];
    if (!cgFn) return nil;

    IOSurfaceRef surface = NULL;
    @try {
        IOSurfaceRef (*call)(id, SEL) = (IOSurfaceRef (*)(id, SEL))objc_msgSend;
        surface = call([UIWindow class], selector); // +1，需 CFRelease
    } @catch (NSException *exception) {
        surface = NULL;
    }
    if (!surface) return nil;
    CGImageRef cgImage = cgFn(surface);
    CFRelease(surface);
    if (!cgImage) return nil;
    NSData *jpeg = [self jpegDataFromCGImage:cgImage];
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
    if (!handle) return nil;

    LBIOGetMainDisplayFn getMain = (LBIOGetMainDisplayFn)dlsym(handle, "IOMobileFramebufferGetMainDisplay");
    LBIOOpenByNameFn openByName = (LBIOOpenByNameFn)dlsym(handle, "IOMobileFramebufferOpenByName");
    LBIOGetLayerDefaultSurfaceFn getSurface = (LBIOGetLayerDefaultSurfaceFn)dlsym(handle, "IOMobileFramebufferGetLayerDefaultSurface");
    LBUICreateCGImageFromIOSurfaceFn cgFn = [self createCGImageFromIOSurfaceFn];
    if (!getSurface || !cgFn) return nil;

    void *fb = NULL;
    @try {
        if (getMain) getMain(&fb);
        if (!fb && openByName) openByName(CFSTR("primary"), &fb);
    } @catch (NSException *exception) {
        fb = NULL;
    }
    if (!fb) return nil;

    IOSurfaceRef surface = NULL;
    @try {
        getSurface(fb, 0, &surface);
    } @catch (NSException *exception) {
        surface = NULL;
    }
    if (!surface) return nil;
    CGImageRef cgImage = cgFn(surface);
    if (!cgImage) return nil;
    NSData *jpeg = [self jpegDataFromCGImage:cgImage];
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

    unsigned char px[kLBSampleGrid * kLBSampleGrid];
    memset(px, 0, sizeof(px));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    if (!cs) return NO;
    CGContextRef ctx = CGBitmapContextCreate(px, kLBSampleGrid, kLBSampleGrid, 8, kLBSampleGrid, cs, kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ctx) return NO;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, kLBSampleGrid, kLBSampleGrid), cgImage);
    CGContextRelease(ctx);

    const int count = kLBSampleGrid * kLBSampleGrid;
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

+ (nullable NSData *)jpegDataFromCGImage:(CGImageRef)cgImage {
    if (![self isMeaningfulCGImage:cgImage]) return nil;
    UIImage *image = [UIImage imageWithCGImage:cgImage
                                         scale:UIScreen.mainScreen.scale
                                   orientation:UIImageOrientationUp];
    if (!image) return nil;
    NSData *data = UIImageJPEGRepresentation(image, 0.88);
    return data.length > 0 ? data : nil;
}

@end
