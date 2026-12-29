// capture-helper.m — root 截屏助手
// 由 LocalBuildBall 通过 TrollStore persona 方式以 uid 0 拉起。
// App 进程内的 UIKit 截屏（_UICreateScreenUIImage / createScreenIOSurface）
// 在后台只能拿到本进程的透明悬浮窗（真机诊断：黑帧被拒），
// root 进程才能拿到完整合成画面（icli / TrollVNC / DiCoy 均在 root 上下文截屏）。
//
// 用法: capture-helper <jpeg-out-path> <log-out-path>
// 成功: 写 JPEG（chmod 0666 供 mobile 用户读取）+ 日志，退出码 0
// 失败: 写日志（各通道原因），退出码 1

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <sys/stat.h>

typedef struct __IOSurface *IOSurfaceRef;
typedef UIImage *NS_RETURNS_RETAINED (*LBUICreateScreenUIImageFn)(void);
typedef CGImageRef (*LBUICreateCGImageFromIOSurfaceFn)(IOSurfaceRef surface);
typedef CGImageRef (*LBCARenderServerCaptureDisplayFn)(uint32_t serverPort, CFStringRef displayName, CFDictionaryRef options);
typedef int32_t (*LBIOGetMainDisplayFn)(void **outFb);
typedef int32_t (*LBIOOpenByNameFn)(CFStringRef name, void **outFb);
typedef int32_t (*LBIOGetLayerDefaultSurfaceFn)(void *fb, int layer, IOSurfaceRef *outSurface);

static NSMutableString *gLog;

static void LBLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void LBLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!gLog) gLog = [NSMutableString new];
    [gLog appendFormat:@"%@\n", line];
}

/// 只拒绝真正的死帧（纯黑/纯白/完全均匀）：sd < 1.2。
/// 游戏加载页等偏暗画面不能误拒（上一版 sd>=4 造成真机"空白帧被拒"误报）。
static BOOL LBMeaningful(CGImageRef img, double *outSd, double *outMean) {
    if (!img) return NO;
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    if (w < 320 || h < 320) return NO;
    unsigned char px[24 * 24];
    memset(px, 0, sizeof(px));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    if (!cs) return NO;
    CGContextRef ctx = CGBitmapContextCreate(px, 24, 24, 8, 24, cs, kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ctx) return NO;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, 24, 24), img);
    CGContextRelease(ctx);
    double sum = 0;
    for (int i = 0; i < 24 * 24; i++) sum += px[i];
    double mean = sum / (24 * 24);
    double var = 0;
    for (int i = 0; i < 24 * 24; i++) { double d = px[i] - mean; var += d * d; }
    double sd = sqrt(var / (24 * 24));
    if (outSd) *outSd = sd;
    if (outMean) *outMean = mean;
    return sd >= 1.2 && mean > 1.0 && mean < 254.0;
}

/// 重绘进 RGBA 位图（压缩到最长边 maxSide）后写 JPEG。
/// 直接对显示缓冲区原始 CGImage 编码在 iOS 17 上可能得到 0 字节（icli issue #15）。
static BOOL LBWriteJPEG(CGImageRef img, NSString *path, CGFloat maxSide, NSString **info) {
    if (!img || !info) return NO;
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    CGFloat f = 1.0;
    CGFloat longEdge = MAX(w, h);
    if (longEdge > maxSide) f = maxSide / longEdge;
    size_t tw = MAX(1, (size_t)round(w * f));
    size_t th = MAX(1, (size_t)round(h * f));

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, tw, th, 8, 0, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) { *info = @"位图上下文创建失败"; return NO; }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, tw, th), img);
    CGImageRef scaled = CGBitmapContextCreateImage(ctx);

    CFURLRef url = (__bridge CFURLRef)[NSURL fileURLWithPath:path];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL(url, CFSTR("public.jpeg"), 1, NULL);
    BOOL ok = NO;
    if (dest) {
        NSDictionary *opts = @{ (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @0.85 };
        CGImageDestinationAddImage(dest, scaled, (__bridge CFDictionaryRef)opts);
        ok = CGImageDestinationFinalize(dest);
        CFRelease(dest);
    } else {
        *info = @"JPEG destination 创建失败";
    }
    if (ok) {
        *info = [NSString stringWithFormat:@"%zux%zu → %lux%lu",
                 (size_t)w, (size_t)h, (unsigned long)tw, (unsigned long)th];
    }
    if (scaled) CGImageRelease(scaled);
    CGContextRelease(ctx);
    return ok;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        if (argc < 3) return 2;
        NSString *jpegPath = [NSString stringWithUTF8String:argv[1]];
        NSString *logPath = [NSString stringWithUTF8String:argv[2]];
        gLog = [NSMutableString new];

        __block NSData *jpeg = nil;
        NSString *method = nil;

        // 1) _UICreateScreenUIImage（root 上下文，icli 在 iOS 17.1.1 实测有效）
        LBUICreateScreenUIImageFn screenFn = (LBUICreateScreenUIImageFn)dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
        if (!screenFn) {
            void *ui = dlopen("/System/Library/PrivateFrameworks/UIKitCore.framework/UIKitCore", RTLD_LAZY);
            if (ui) screenFn = (LBUICreateScreenUIImageFn)dlsym(ui, "_UICreateScreenUIImage");
        }
        if (screenFn) {
            @try {
                UIImage *img = screenFn();
                double sd = 0, mean = 0;
                if (!img || !img.CGImage) {
                    LBLog(@"ui-screen: 返回空图");
                } else if (!LBMeaningful(img.CGImage, &sd, &mean)) {
                    LBLog(@"ui-screen: 死帧 sd=%.2f mean=%.2f", sd, mean);
                } else {
                    NSString *info = @"";
                    if (LBWriteJPEG(img.CGImage, jpegPath, 2048.0, &info)) {
                        jpeg = [NSData dataWithContentsOfFile:jpegPath];
                        method = @"ui-screen";
                        LBLog(@"ui-screen: OK %@ sd=%.2f", info, sd);
                    } else {
                        LBLog(@"ui-screen: 编码失败 %@", info);
                    }
                }
            } @catch (NSException *e) {
                LBLog(@"ui-screen: 异常 %@", e.name);
            }
        } else {
            LBLog(@"ui-screen: 符号未找到");
        }

        // 2) CARenderServerCaptureDisplay
        if (!jpeg) {
            void *qc = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY);
            LBCARenderServerCaptureDisplayFn cap = (LBCARenderServerCaptureDisplayFn)dlsym(qc ?: RTLD_DEFAULT, "CARenderServerCaptureDisplay");
            if (cap) {
                for (NSString *name in @[@"LCD", @"Main"]) {
                    @try {
                        CGImageRef cg = cap(0, (__bridge CFStringRef)name, NULL);
                        if (!cg) continue;
                        double sd = 0, mean = 0;
                        if (!LBMeaningful(cg, &sd, &mean)) { CGImageRelease(cg); LBLog(@"render-server(%@): 死帧 sd=%.2f", name, sd); continue; }
                        NSString *info = @"";
                        BOOL ok = LBWriteJPEG(cg, jpegPath, 2048.0, &info);
                        CGImageRelease(cg);
                        if (ok) { jpeg = [NSData dataWithContentsOfFile:jpegPath]; method = @"render-server"; LBLog(@"render-server(%@): OK %@", name, info); break; }
                        LBLog(@"render-server(%@): 编码失败 %@", name, info);
                    } @catch (NSException *e) {
                        LBLog(@"render-server(%@): 异常 %@", name, e.name);
                    }
                }
                if (!jpeg) LBLog(@"render-server: 无可用画面");
            } else {
                LBLog(@"render-server: 符号未找到");
            }
        }

        // 3) +[UIWindow createScreenIOSurface]
        if (!jpeg) {
            SEL sel = NSSelectorFromString(@"createScreenIOSurface");
            LBUICreateCGImageFromIOSurfaceFn cgFn = (LBUICreateCGImageFromIOSurfaceFn)dlsym(RTLD_DEFAULT, "UICreateCGImageFromIOSurface");
            if (![UIWindow respondsToSelector:sel] || !cgFn) {
                LBLog(@"screen-iosurface: 接口不存在");
            } else {
                @try {
                    IOSurfaceRef (*call)(id, SEL) = (IOSurfaceRef (*)(id, SEL))objc_msgSend;
                    IOSurfaceRef surface = call([UIWindow class], sel);
                    if (!surface) {
                        LBLog(@"screen-iosurface: surface 为空");
                    } else {
                        CGImageRef cg = cgFn(surface);
                        CFRelease(surface);
                        if (!cg) {
                            LBLog(@"screen-iosurface: CGImage 转换失败");
                        } else {
                            double sd = 0, mean = 0;
                            if (!LBMeaningful(cg, &sd, &mean)) {
                                LBLog(@"screen-iosurface: 死帧 sd=%.2f mean=%.2f", sd, mean);
                            } else {
                                NSString *info = @"";
                                if (LBWriteJPEG(cg, jpegPath, 2048.0, &info)) {
                                    jpeg = [NSData dataWithContentsOfFile:jpegPath];
                                    method = @"screen-iosurface";
                                    LBLog(@"screen-iosurface: OK %@", info);
                                } else {
                                    LBLog(@"screen-iosurface: 编码失败 %@", info);
                                }
                            }
                            CGImageRelease(cg);
                        }
                    }
                } @catch (NSException *e) {
                    LBLog(@"screen-iosurface: 异常 %@", e.name);
                }
            }
        }

        // 4) IOMobileFramebuffer
        if (!jpeg) {
            void *handle = dlopen("/System/Library/PrivateFrameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY);
            if (!handle) handle = dlopen("/System/Library/Frameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY);
            LBIOGetLayerDefaultSurfaceFn getSurface = handle ? (LBIOGetLayerDefaultSurfaceFn)dlsym(handle, "IOMobileFramebufferGetLayerDefaultSurface") : NULL;
            LBUICreateCGImageFromIOSurfaceFn cgFn = (LBUICreateCGImageFromIOSurfaceFn)dlsym(RTLD_DEFAULT, "UICreateCGImageFromIOSurface");
            LBIOGetMainDisplayFn getMain = handle ? (LBIOGetMainDisplayFn)dlsym(handle, "IOMobileFramebufferGetMainDisplay") : NULL;
            LBIOOpenByNameFn openByName = handle ? (LBIOOpenByNameFn)dlsym(handle, "IOMobileFramebufferOpenByName") : NULL;
            if (!handle || !getSurface || !cgFn) {
                LBLog(@"framebuffer: 框架/符号未找到");
            } else {
                void *fb = NULL;
                if (getMain) getMain(&fb);
                if (!fb && openByName) openByName(CFSTR("primary"), &fb);
                if (!fb) {
                    LBLog(@"framebuffer: 显示器打开失败");
                } else {
                    IOSurfaceRef surface = NULL;
                    getSurface(fb, 0, &surface);
                    if (!surface) {
                        LBLog(@"framebuffer: surface 获取失败");
                    } else {
                        CGImageRef cg = cgFn(surface);
                        if (!cg) {
                            LBLog(@"framebuffer: CGImage 转换失败");
                        } else {
                            double sd = 0, mean = 0;
                            if (!LBMeaningful(cg, &sd, &mean)) {
                                LBLog(@"framebuffer: 死帧 sd=%.2f mean=%.2f", sd, mean);
                            } else {
                                NSString *info = @"";
                                if (LBWriteJPEG(cg, jpegPath, 2048.0, &info)) {
                                    jpeg = [NSData dataWithContentsOfFile:jpegPath];
                                    method = @"framebuffer";
                                    LBLog(@"framebuffer: OK %@", info);
                                } else {
                                    LBLog(@"framebuffer: 编码失败 %@", info);
                                }
                            }
                            CGImageRelease(cg);
                        }
                    }
                }
            }
        }

        if (jpeg.length > 0) {
            chmod([jpegPath UTF8String], 0666);
            [gLog appendFormat:@"FINAL method=%@ bytes=%lu", method ?: @"?", (unsigned long)jpeg.length];
            [gLog writeToFile:logPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            return 0;
        }
        [gLog writeToFile:logPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return 1;
    }
}
