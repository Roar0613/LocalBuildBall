#import "FrameGrabber.h"
#import "IOHIDPrivate.h"
#import <Photos/Photos.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>
#import <sys/stat.h>
#import <string.h>
#import <stdlib.h>
#import <mach/mach.h>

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

extern char **environ;

#define LB_POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 1

#pragma mark - TrollShot 式 render-server 抓屏（参照 hogan-hong/TrollShot ScreenCapturer.mm 非越狱路线）
// 与 TrollShot ipa（TrollStore）完全一致的静默抓屏链路：
// 自建两个无色彩空间标签的 'BGRA' IOSurface →
// CARenderServerRenderDisplay(0, "LCD", src, 0, 0) 渲入全合成屏 →
// IOSurfaceAcceleratorTransferSurface 把 src 拷到 dst →
// 直接读 dst 的 IOSurfaceGetBaseAddress 字节（不锁、不过 CIContext）→
// CGDataProvider + CGImageCreate(kCGImageAlphaNoneSkipFirst) → CGImage。
// 全程不进相册、不弹删除确认。旧 IOSurfaceLock 直读路径保留为兜底。

typedef IOSurfaceRef (*LBIOSurfaceCreateFn)(CFDictionaryRef);
typedef kern_return_t (*LBIOSurfaceLockFn)(IOSurfaceRef, uint32_t, uint32_t *);
typedef kern_return_t (*LBIOSurfaceUnlockFn)(IOSurfaceRef, uint32_t, uint32_t *);
typedef size_t (*LBIOSurfaceGetSizeFn)(IOSurfaceRef);
typedef size_t (*LBIOSurfaceAlignPropertyFn)(CFStringRef, size_t);
typedef void *(*LBIOSurfaceGetBaseAddressFn)(IOSurfaceRef);
typedef void (*LBCARenderServerRenderDisplayFn)(kern_return_t, CFStringRef, IOSurfaceRef, int, int);
typedef struct __IOSurfaceAccelerator *LBIOSurfaceAcceleratorRef;
typedef kern_return_t (*LBIOSurfaceAcceleratorCreateFn)(CFAllocatorRef, CFDictionaryRef, LBIOSurfaceAcceleratorRef *);
typedef CFRunLoopSourceRef (*LBIOSurfaceAcceleratorGetRunLoopSourceFn)(LBIOSurfaceAcceleratorRef);
typedef kern_return_t (*LBIOSurfaceAcceleratorTransferSurfaceFn)(LBIOSurfaceAcceleratorRef, IOSurfaceRef, IOSurfaceRef,
                                                            void *, void *, void *, void *);

/// TrollShot 同款 surface 属性：'BGRA' + IOSurfaceAlignProperty 行对齐，
/// 绝不带 kIOSurfaceColorSpace（额外的色彩空间标签会引入非预期色彩处理）。
static IOSurfaceRef lbCreateShotSurface(LBIOSurfaceCreateFn create, LBIOSurfaceAlignPropertyFn align,
                                        int width, int height) {
    size_t bytesPerElement = 4;
    size_t bytesPerRow = (size_t)width * bytesPerElement;
    if (align) {
        bytesPerRow = align(CFSTR("IOSurfaceBytesPerRow"), bytesPerRow);
    } else {
        bytesPerRow = (bytesPerRow + 63u) & ~63u; // 64B 对齐兜底
    }
    CFStringRef keys[] = {
        CFSTR("IOSurfaceWidth"), CFSTR("IOSurfaceHeight"),
        CFSTR("IOSurfaceBytesPerElement"), CFSTR("IOSurfaceBytesPerRow"),
        CFSTR("IOSurfacePixelFormat"), CFSTR("IOSurfaceAllocSize"),
    };
    CFTypeRef values[] = {
        (__bridge CFTypeRef)@(width), (__bridge CFTypeRef)@(height),
        (__bridge CFTypeRef)@(bytesPerElement), (__bridge CFTypeRef)@(bytesPerRow),
        (__bridge CFTypeRef)@(0x42475241u), // 'BGRA'（小端内存序 B,G,R,A）
        (__bridge CFTypeRef)@(bytesPerRow * (size_t)height),
    };
    CFDictionaryRef props = CFDictionaryCreate(kCFAllocatorDefault, (const void **)keys, (const void **)values, 6,
                                               &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    IOSurfaceRef surface = props ? create(props) : NULL;
    if (props) CFRelease(props);
    return surface;
}

/// 在 root / unsandboxed 上下文抓一帧全合成显示。返回 +1 的 CGImage（调用方 release）。
static CGImageRef lbRenderServerDisplayCGImage(CGSize pixelSize, NSString **outErr) {
    static LBIOSurfaceCreateFn sCreate = NULL;
    static LBIOSurfaceLockFn sLock = NULL;
    static LBIOSurfaceUnlockFn sUnlock = NULL;
    static LBIOSurfaceGetSizeFn sW = NULL, sH = NULL, sBpr = NULL;
    static LBIOSurfaceGetBaseAddressFn sBase = NULL;
    static LBIOSurfaceAlignPropertyFn sAlign = NULL;
    static LBIOSurfaceAcceleratorCreateFn sAccelCreate = NULL;
    static LBIOSurfaceAcceleratorGetRunLoopSourceFn sAccelRLS = NULL;
    static LBIOSurfaceAcceleratorTransferSurfaceFn sAccelTransfer = NULL;
    static LBCARenderServerRenderDisplayFn sRender = NULL;
    static LBIOSurfaceAcceleratorRef sAccel = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *io = dlopen("/System/Library/Frameworks/IOSurface.framework/IOSurface", RTLD_LAZY);
        void *qc = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY);
        void *h = io ?: RTLD_DEFAULT;
        sCreate = (LBIOSurfaceCreateFn)dlsym(h, "IOSurfaceCreate");
        sLock = (LBIOSurfaceLockFn)dlsym(h, "IOSurfaceLock");
        sUnlock = (LBIOSurfaceUnlockFn)dlsym(h, "IOSurfaceUnlock");
        sW = (LBIOSurfaceGetSizeFn)dlsym(h, "IOSurfaceGetWidth");
        sH = (LBIOSurfaceGetSizeFn)dlsym(h, "IOSurfaceGetHeight");
        sBpr = (LBIOSurfaceGetSizeFn)dlsym(h, "IOSurfaceGetBytesPerRow");
        sBase = (LBIOSurfaceGetBaseAddressFn)dlsym(h, "IOSurfaceGetBaseAddress");
        sAlign = (LBIOSurfaceAlignPropertyFn)dlsym(h, "IOSurfaceAlignProperty");
        sAccelCreate = (LBIOSurfaceAcceleratorCreateFn)dlsym(h, "IOSurfaceAcceleratorCreate");
        sAccelRLS = (LBIOSurfaceAcceleratorGetRunLoopSourceFn)dlsym(h, "IOSurfaceAcceleratorGetRunLoopSource");
        sAccelTransfer = (LBIOSurfaceAcceleratorTransferSurfaceFn)dlsym(h, "IOSurfaceAcceleratorTransferSurface");
        sRender = (LBCARenderServerRenderDisplayFn)dlsym(qc ?: RTLD_DEFAULT, "CARenderServerRenderDisplay");
        if (sAccelCreate) {
            kern_return_t ret = sAccelCreate(kCFAllocatorDefault, NULL, &sAccel);
            if (ret == 0 && sAccel && sAccelRLS) {
                CFRunLoopSourceRef rls = sAccelRLS(sAccel);
                if (rls) CFRunLoopAddSource(CFRunLoopGetMain(), rls, kCFRunLoopCommonModes);
            } else {
                sAccel = NULL;
            }
        }
    });
    if (!sCreate || !sW || !sH || !sBpr || !sBase || !sRender) {
        if (outErr) *outErr = @"IOSurface/CARenderServer 符号未找到";
        return NULL;
    }
    int width = (int)round(pixelSize.width), height = (int)round(pixelSize.height);
    if (width < 320 || height < 320) {
        if (outErr) *outErr = @"屏幕像素尺寸无效";
        return NULL;
    }

    IOSurfaceRef src = lbCreateShotSurface(sCreate, sAlign, width, height);
    if (!src) {
        if (outErr) *outErr = @"IOSurfaceCreate(源) 失败";
        return NULL;
    }
    sRender(0, CFSTR("LCD"), src, 0, 0);

    // 主路径（TrollShot）：accelerator blit 到目标 surface 后直读字节，无需加锁。
    IOSurfaceRef readSurface = NULL;
    LBIOSurfaceAcceleratorRef localAccel = NULL;
    if (sAccelTransfer && sAccel) {
        IOSurfaceRef dst = lbCreateShotSurface(sCreate, sAlign, width, height);
        if (dst) {
            kern_return_t ret = sAccelTransfer(sAccel, src, dst, NULL, NULL, NULL, NULL);
            if (ret == 0) {
                readSurface = dst; // dst 由本函数在结尾释放
            } else {
                CFRelease(dst);
            }
        }
    }
    if (!readSurface && sLock && sUnlock) {
        // 兜底（旧 TrollVNC 路径）：加锁后直读源 surface。
        kern_return_t locked = sLock(src, 0, NULL);
        if (locked != 0) {
            CFRelease(src);
            if (outErr) *outErr = [NSString stringWithFormat:@"IOSurfaceLock 失败 %d", (int)locked];
            return NULL;
        }
        readSurface = src;
        localAccel = (LBIOSurfaceAcceleratorRef)0x1; // 标记：结束时要 unlock + release src
    }
    if (!readSurface) {
        CFRelease(src);
        if (outErr) *outErr = @"IOSurfaceAccelerator 不可用";
        return NULL;
    }

    size_t sw = sW(readSurface), sh = sH(readSurface), row = sBpr(readSurface);
    void *base = sBase(readSurface);
    if (sw < 320 || sh < 320 || row < (size_t)width * 4 || !base) {
        if (localAccel) { sUnlock(src, 0, NULL); }
        if (readSurface != src) CFRelease(readSurface);
        CFRelease(src);
        if (outErr) *outErr = @"surface 尺寸/基地址异常";
        return NULL;
    }

    NSData *pixelData = [NSData dataWithBytes:base length:row * sh];
    if (localAccel) { sUnlock(src, 0, NULL); }
    if (readSurface != src) CFRelease(readSurface);
    CFRelease(src);
    if (pixelData.length < row * sh) {
        if (outErr) *outErr = @"surface 字节读取不完整";
        return NULL;
    }

    // TrollShot 关键点：BGRA 内存序 + alpha 字节值不可靠（恒 223），必须声明
    // kCGImageAlphaNoneSkipFirst 忽略 alpha，让 RGB 字节原样直通——
    // 若声明 PremultipliedFirst，编码环节会按 alpha 做白底合成，整幅画面均匀加白。
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixelData);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGImageRef cgImage = provider ? CGImageCreate(sw, sh, 8, 32, row, cs,
                                                  kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst,
                                                  provider, NULL, false, kCGRenderingIntentDefault)
                                  : NULL;
    CGColorSpaceRelease(cs);
    CGDataProviderRelease(provider);
    if (!cgImage && outErr) *outErr = @"CGImage 生成失败";
    return cgImage;
}

/// 主屏物理像素尺寸（优先 _unjailedReferenceBoundsInPixels，TrollVNC 同款）。
/// 统一返回竖屏方向（合成器按原生方向渲染），识别端会自行做四方向旋转。
static CGSize lbMainScreenPixelSize(void) {
    UIScreen *screen = [UIScreen mainScreen];
    CGSize px = CGSizeZero;
    SEL refSel = NSSelectorFromString(@"_unjailedReferenceBoundsInPixels");
    if ([screen respondsToSelector:refSel]) {
        @try {
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:[screen methodSignatureForSelector:refSel]];
            [inv setTarget:screen];
            [inv setSelector:refSel];
            [inv invoke];
            [inv getReturnValue:&px];
        } @catch (NSException *exception) {
            px = CGSizeZero;
        }
    }
    if (px.width < 320 || px.height < 320) {
        CGFloat scale = screen.scale ?: 1.0;
        px = CGSizeMake(screen.bounds.size.width * scale, screen.bounds.size.height * scale);
    }
    return CGSizeMake(MAX(px.width, px.height), MIN(px.width, px.height));
}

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
    // 抓帧通道顺序：root 自拉起（静默、不落相册）→ 独立助手兜底 →
    // SpringBoard 截屏 provider（静默）→ 进程内诊断通道 →
    // 系统截图键 + 相册（读出图片、上传由调用方执行、读出后立刻删除）。
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self lbResetAttempts];
        NSData *jpeg = nil;
        NSString *method = nil;

        // 0/1) root 自拉起 & 独立助手：唯一能看到前台其他 App 画面的静默通道。
        //    App 进程内的 UIKit 截屏只会拿到本进程的透明悬浮窗（真机诊断：黑帧被拒）。
        NSString *rootMethod = nil;
        jpeg = [self tryRootHelperWithMethod:&rootMethod];
        if (jpeg) method = rootMethod ?: @"root";

        // 2) SpringBoard 截屏 provider（静默，若系统提供）
        if (!jpeg) {
            __block NSData *sbJpeg = nil;
            dispatch_sync(dispatch_get_main_queue(), ^{
                sbJpeg = [self trySBProvider];
            });
            if (sbJpeg) { jpeg = sbJpeg; method = @"sb-provider"; }
        }

        // 3) 进程内静默通道（需要主线程）。优先 TrollShot 同款 render-server：
        //    静默、不进相册、不弹删除确认；UIKit 截屏通常只拿到本进程透明悬浮窗，放最后。
        if (!jpeg) {
            __block NSData *inProcessJpeg = nil;
            __block NSString *inProcessMethod = nil;
            dispatch_sync(dispatch_get_main_queue(), ^{
                inProcessJpeg = [self tryRenderServerCapture];
                if (inProcessJpeg) { inProcessMethod = @"render-server"; return; }
                inProcessJpeg = [self tryScreenIOSurface];
                if (inProcessJpeg) { inProcessMethod = @"screen-iosurface"; return; }
                inProcessJpeg = [self tryUICreateScreenUIImage];
                if (inProcessJpeg) { inProcessMethod = @"ui-screen"; return; }
                inProcessJpeg = [self tryMobileFramebuffer];
                if (inProcessJpeg) inProcessMethod = @"mobile-framebuffer";
            });
            jpeg = inProcessJpeg;
            method = inProcessMethod;
        }

        if (jpeg.length > 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSLog(@"[LocalBuildBall] 静默抓帧成功：%@ (%lu bytes)", method, (unsigned long)jpeg.length);
                [self lbPersistReport:YES method:method bytes:jpeg.length detail:nil];
                if (completion) completion(jpeg, method, nil);
            });
            return;
        }

        // 4) 系统截图通道（异步）：触发系统截屏键 → 从相册读出最新截图 →
        //    交给调用方上传 → 读出后立刻从相册删除（删除时会弹系统确认框，相册框架限制）。
        [self trySystemScreenshotWithCompletion:^(NSData *data, NSString *sysMethod, NSError *sysError) {
            if (data.length > 0) {
                NSLog(@"[LocalBuildBall] 系统截图通道成功：%@ (%lu bytes)", sysMethod, (unsigned long)data.length);
                [self lbPersistReport:YES method:sysMethod bytes:data.length detail:nil];
                if (completion) completion(data, sysMethod, nil);
                return;
            }
            [self lbNote:@"sys-shot" result:sysError.localizedDescription ?: @"失败"];
            NSString *detail = [self lbAttemptsText];
            NSLog(@"[LocalBuildBall] 静默抓帧失败：%@", detail);
            [self lbPersistReport:NO method:nil bytes:0 detail:detail];
            NSError *err = [NSError errorWithDomain:@"LocalBuildBall.FrameGrabber" code:1
                                           userInfo:@{NSLocalizedDescriptionKey: detail}];
            if (completion) completion(nil, nil, err);
        }];
    });
}

#pragma mark - Path 0: root capture (uid 0, sees the real composited screen)

// persona spawn 需要的三个私有接口（参照 opa334/TrollStore Shared/TSUtil.m spawnRoot），
// 在 lbSpawnRootBinary 内 dlsym 解析。
typedef int (*LBPersonaFlagFn)(const posix_spawnattr_t *, uid_t, uint32_t);
typedef int (*LBPersonaUidFn)(const posix_spawnattr_t *, uid_t);

/// 用 persona 方式以 uid 0 spawn binPath（argMode 非空时插在 argv[1]）。
/// 返回原始 wait status（spawn 失败返回负的 errno）。
+ (int)lbSpawnRootBinary:(NSString *)binPath
                 argMode:(nullable NSString *)argMode
                jpegPath:(NSString *)jpegPath
                  logPath:(NSString *)logPath
              pixelWidth:(CGFloat)pixelWidth
             pixelHeight:(CGFloat)pixelHeight {
    LBPersonaFlagFn setPersona = (LBPersonaFlagFn)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_np");
    LBPersonaUidFn setPersonaUid = (LBPersonaUidFn)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_uid_np");
    LBPersonaUidFn setPersonaGid = (LBPersonaUidFn)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_gid_np");
    if (!setPersona || !setPersonaUid || !setPersonaGid) return -2;

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    setPersona(&attr, 99, LB_POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    setPersonaUid(&attr, 0);
    setPersonaGid(&attr, 0);

    NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObject:binPath];
    if (argMode) [args addObject:argMode];
    [args addObject:jpegPath];
    [args addObject:logPath];
    // helper 进程可能没有可用的 UIScreen，把屏幕物理像素尺寸随参数带过去
    [args addObject:[NSString stringWithFormat:@"%.0f", pixelWidth]];
    [args addObject:[NSString stringWithFormat:@"%.0f", pixelHeight]];
    char *argv[10] = {0};
    int i = 0;
    for (NSString *a in args) {
        if (i >= 8) break;
        argv[i++] = (char *)a.UTF8String; // 字符串由 args 数组保活，spawn 同步等待，安全
    }
    argv[i] = NULL;

    pid_t pid = -1;
    int spawnError = posix_spawn(&pid, [binPath UTF8String], NULL, &attr, argv, environ);
    posix_spawnattr_destroy(&attr);
    if (spawnError != 0) return -spawnError;
    int status = 0;
    waitpid(pid, &status, 0);
    return status;
}

+ (NSString *)lbDecodeStatus:(int)status {
    if (status < 0) return [NSString stringWithFormat:@"spawn 失败 errno=%d", -status];
    if (WIFSIGNALED(status)) return [NSString stringWithFormat:@"sig=%d(进程被系统杀死)", WTERMSIG(status)];
    if (WIFEXITED(status)) return [NSString stringWithFormat:@"exit=%d", WEXITSTATUS(status)];
    return [NSString stringWithFormat:@"raw=%d", status];
}

+ (NSString *)lbClampLog:(NSString *)log {
    if (!log.length) return @"无日志";
    NSString *flat = [log stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
    if (flat.length > 320) flat = [[flat substringToIndex:320] stringByAppendingString:@"…"];
    return flat;
}

+ (nullable NSData *)tryRootHelperWithMethod:(NSString ** _Nullable)outMethod {
    NSString *dir = NSTemporaryDirectory();
    NSString *jpegPath = [dir stringByAppendingPathComponent:@"lb_capture.jpg"];
    NSString *logPath = [dir stringByAppendingPathComponent:@"lb_capture.log"];
    NSFileManager *fm = [NSFileManager defaultManager];
    CGSize px = lbMainScreenPixelSize();

    // 首选：把 App 自己的主程序以 root 再拉起一次。
    // 独立的 capture-helper 二进制会被 AMFI SIGKILL（真机诊断 exit=9 且无日志，
    // 因 TrollStore 只给主程序打可信签名），而主程序签名一定被系统认可。
    NSString *selfPath = [[NSBundle mainBundle] executablePath];
    if (selfPath.length > 0) {
        [fm removeItemAtPath:jpegPath error:nil];
        [fm removeItemAtPath:logPath error:nil];
        int status = [self lbSpawnRootBinary:selfPath argMode:@"--lb-root-helper" jpegPath:jpegPath logPath:logPath
                                  pixelWidth:px.width pixelHeight:px.height];
        NSData *jpeg = [NSData dataWithContentsOfFile:jpegPath];
        NSString *log = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:nil] ?: @"";
        [fm removeItemAtPath:jpegPath error:nil];
        [fm removeItemAtPath:logPath error:nil];
        if (jpeg.length > 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0) {
            if (outMethod) *outMethod = @"root-self";
            return jpeg;
        }
        [self lbNote:@"root-self" result:[NSString stringWithFormat:@"%@ %@",
            [self lbDecodeStatus:status], [self lbClampLog:log]]];
    } else {
        [self lbNote:@"root-self" result:@"主程序路径为空"];
    }

    // 兜底：bundle 内的独立 capture-helper（部分系统版本/安装流程下可被签名认可）
    NSString *helperPath = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"capture-helper"];
    if ([fm isExecutableFileAtPath:helperPath]) {
        [fm removeItemAtPath:jpegPath error:nil];
        [fm removeItemAtPath:logPath error:nil];
        int status = [self lbSpawnRootBinary:helperPath argMode:nil jpegPath:jpegPath logPath:logPath
                                  pixelWidth:px.width pixelHeight:px.height];
        NSData *jpeg = [NSData dataWithContentsOfFile:jpegPath];
        NSString *log = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:nil] ?: @"";
        [fm removeItemAtPath:jpegPath error:nil];
        [fm removeItemAtPath:logPath error:nil];
        if (jpeg.length > 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0) {
            if (outMethod) *outMethod = @"root-helper";
            return jpeg;
        }
        [self lbNote:@"root-helper" result:[NSString stringWithFormat:@"%@ %@",
            [self lbDecodeStatus:status], [self lbClampLog:log]]];
    }

    return nil;
}

#pragma mark - Path: SpringBoard screenshot provider (silent, no Photos)

+ (nullable NSData *)trySBProvider {
    Class provider = NSClassFromString(@"_SBMainScreenScreenshotProvider");
    if (!provider) {
        [self lbNote:@"sb-provider" result:@"类不存在"];
        return nil;
    }
    id inst = [[provider alloc] init];
    if (!inst || ![inst respondsToSelector:@selector(captureScreenshot)]) {
        [self lbNote:@"sb-provider" result:@"captureScreenshot 不存在"];
        return nil;
    }
    @try {
        id result = [inst performSelector:@selector(captureScreenshot)];
        UIImage *image = nil;
        if ([result isKindOfClass:[UIImage class]]) {
            image = result;
        } else if (result && [result respondsToSelector:@selector(CGImage)]) {
            CGImageRef cg = (__bridge CGImageRef)[result performSelector:@selector(CGImage)];
            if (cg) image = [UIImage imageWithCGImage:cg];
        }
        if (!image || !image.CGImage) {
            [self lbNote:@"sb-provider" result:@"返回空图"];
            return nil;
        }
        return [self encodeScreenCGImage:image.CGImage method:@"sb-provider"];
    } @catch (NSException *exception) {
        [self lbNote:@"sb-provider" result:[NSString stringWithFormat:@"异常 %@", exception.name]];
        return nil;
    }
}

#pragma mark - Path: system screenshot chord + PhotoKit read + immediate delete

// 触发系统截屏键（音量上 + 电源键），SpringBoard 截屏进相册；
// 从相册读出最新截图交给上传方，读出后立刻从相册删除（删除弹系统确认框是相册框架限制）。
+ (void)trySystemScreenshotWithCompletion:(void (^)(NSData * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
    PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatus];
    if (status == PHAuthorizationStatusNotDetermined) {
        [PHPhotoLibrary requestAuthorization:^(PHAuthorizationStatus granted) {
            if (granted == PHAuthorizationStatusAuthorized || granted == PHAuthorizationStatusLimited) {
                [self triggerAndPollScreenshotWithCompletion:completion];
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(nil, nil, [NSError errorWithDomain:@"LocalBuildBall" code:3
                                                         userInfo:@{NSLocalizedDescriptionKey: @"相册权限被拒"}]);
                });
            }
        }];
        return;
    }
    if (status != PHAuthorizationStatusAuthorized && status != PHAuthorizationStatusLimited) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, nil, [NSError errorWithDomain:@"LocalBuildBall" code:3
                                                 userInfo:@{NSLocalizedDescriptionKey: @"相册权限被拒"}]);
        });
        return;
    }
    [self triggerAndPollScreenshotWithCompletion:completion];
}

+ (void)triggerAndPollScreenshotWithCompletion:(void (^)(NSData * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
    NSDate *before = [NSDate dateWithTimeIntervalSinceNow:-0.5];
    [self sendScreenshotKeyChord];
    [self pollNewestScreenshotAfter:before attempts:14 completion:completion];
}

+ (void)sendScreenshotKeyChord {
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) return;
    uint64_t t = mach_absolute_time();
    IOHIDEventRef volDown = IOHIDEventCreateKeyboardEvent(kCFAllocatorDefault, t,
                                                          kLBHIDPageConsumer, kLBUsageVolumeIncrement, true, 0);
    IOHIDEventRef pwrDown1 = IOHIDEventCreateKeyboardEvent(kCFAllocatorDefault, t,
                                                           kLBHIDPageGenericDesktop, kLBUsageSystemPowerDown, true, 0);
    IOHIDEventRef pwrDown2 = IOHIDEventCreateKeyboardEvent(kCFAllocatorDefault, t,
                                                           kLBHIDPageConsumer, kLBUsageConsumerPower, true, 0);
    if (volDown) IOHIDEventSystemClientDispatchEvent(client, volDown);
    if (pwrDown1) IOHIDEventSystemClientDispatchEvent(client, pwrDown1);
    if (pwrDown2) IOHIDEventSystemClientDispatchEvent(client, pwrDown2);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        uint64_t t2 = mach_absolute_time();
        IOHIDEventRef volUp = IOHIDEventCreateKeyboardEvent(kCFAllocatorDefault, t2,
                                                            kLBHIDPageConsumer, kLBUsageVolumeIncrement, false, 0);
        IOHIDEventRef pwrUp1 = IOHIDEventCreateKeyboardEvent(kCFAllocatorDefault, t2,
                                                             kLBHIDPageGenericDesktop, kLBUsageSystemPowerDown, false, 0);
        IOHIDEventRef pwrUp2 = IOHIDEventCreateKeyboardEvent(kCFAllocatorDefault, t2,
                                                             kLBHIDPageConsumer, kLBUsageConsumerPower, false, 0);
        if (pwrUp1) IOHIDEventSystemClientDispatchEvent(client, pwrUp1);
        if (pwrUp2) IOHIDEventSystemClientDispatchEvent(client, pwrUp2);
        if (volUp) IOHIDEventSystemClientDispatchEvent(client, volUp);
        CFRelease(client);
    });
}

+ (void)pollNewestScreenshotAfter:(NSDate *)after
                         attempts:(NSInteger)attempts
                       completion:(void (^)(NSData * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
    PHFetchOptions *opts = [PHFetchOptions new];
    opts.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"creationDate" ascending:NO]];
    opts.predicate = [NSPredicate predicateWithFormat:@"mediaSubtype & %d != 0", PHAssetMediaSubtypePhotoScreenshot];
    opts.fetchLimit = 3;
    PHFetchResult<PHAsset *> *result = [PHAsset fetchAssetsWithMediaType:PHAssetMediaTypeImage options:opts];
    PHAsset *fresh = nil;
    for (PHAsset *asset in result) {
        if (asset.creationDate && [asset.creationDate compare:after] == NSOrderedDescending) {
            fresh = asset;
            break;
        }
    }
    if (!fresh) {
        if (attempts <= 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, nil, [NSError errorWithDomain:@"LocalBuildBall" code:4
                                                     userInfo:@{NSLocalizedDescriptionKey: @"截屏未出现在相册（检查设备是否允许截屏）"}]);
            });
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [self pollNewestScreenshotAfter:after attempts:attempts - 1 completion:completion];
        });
        return;
    }

    PHImageRequestOptions *req = [PHImageRequestOptions new];
    req.synchronous = YES;
    req.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
    req.resizeMode = PHImageRequestOptionsResizeModeNone;
    [[PHImageManager defaultManager] requestImageDataAndOrientationForAsset:fresh options:req
                                                              resultHandler:^(NSData * _Nullable imageData,
                                                                             NSString * _Nullable dataUTI,
                                                                             CGImagePropertyOrientation orientation,
                                                                             NSDictionary * _Nullable info) {
        UIImage *image = [UIImage imageWithData:imageData];
        NSData *jpeg = image.CGImage ? [self encodeScreenUIImage:image method:@"sys-shot"] : nil;
        // 立即从相册删除这张临时截图（performChanges 会弹一次系统删除确认框）。
        [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
            [PHAssetChangeRequest deleteAssets:@[fresh]];
        } completionHandler:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (jpeg) completion(jpeg, @"sys-shot", nil);
            else completion(nil, nil, [NSError errorWithDomain:@"LocalBuildBall" code:5
                                                      userInfo:@{NSLocalizedDescriptionKey: @"截屏为空白帧"}]);
        });
    }];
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
    // 主路径：TrollVNC 式 CARenderServerRenderDisplay + 自建 IOSurface + CPU 读像素
    NSString *err = nil;
    CGImageRef cgImage = lbRenderServerDisplayCGImage(lbMainScreenPixelSize(), &err);
    if (cgImage) {
        NSData *jpeg = [self encodeScreenCGImage:cgImage method:@"render-server"];
        CGImageRelease(cgImage);
        if (jpeg) return jpeg;
    } else {
        [self lbNote:@"render-server" result:err ?: @"未知失败"];
    }

    // 兜底：旧 CARenderServerCaptureDisplay（返回 CGImage 的老接口，部分系统版本存在）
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

/// 只拒绝真正的死帧（纯黑/纯白/完全均匀）。
/// 游戏加载页等偏暗画面不能误拒（上一版 sd>=4 造成真机"空白帧被拒"误报）。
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
    return sd >= 1.2 && mean > 1.0 && mean < 254.0;
}

/// UIImage 编码（尊重 imageOrientation / EXIF 方向）：用 drawInRect 重绘，
/// 相册截图横屏存放等带方向元数据的素材不会再被转丢方向。
+ (nullable NSData *)encodeScreenUIImage:(UIImage *)image method:(NSString *)method {
    if (!image || !image.CGImage) return nil;
    if (![self isMeaningfulCGImage:image.CGImage]) {
        [self lbNote:method result:@"死帧被拒"];
        return nil;
    }
    CGFloat w = image.size.width * image.scale;
    CGFloat h = image.size.height * image.scale;
    CGFloat factor = 1.0;
    CGFloat longEdge = MAX(w, h);
    if (longEdge > kLBMaxFrameSide) factor = kLBMaxFrameSide / longEdge;
    CGSize target = CGSizeMake(MAX(1.0, round(w * factor)), MAX(1.0, round(h * factor)));
    UIGraphicsBeginImageContextWithOptions(target, YES, 1.0);
    [image drawInRect:CGRectMake(0, 0, target.width, target.height)]; // 自动处理方向与翻转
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

/// 关键修复：显示缓冲区原始 CGImage 直接 UIImageJPEGRepresentation 在 iOS 17 上返回 nil
/// （icli issue #15 实测：1290x2796 alphaInfo=NoneSkipLast 编码 0 字节）。
/// 必须先重绘进不透明位图上下文再编码；顺带把最长边压到 2048 控制上传体积。
+ (nullable NSData *)encodeScreenCGImage:(CGImageRef)cgImage method:(NSString *)method {
    if (!cgImage) return nil;
    if (![self isMeaningfulCGImage:cgImage]) {
        [self lbNote:method result:@"死帧被拒"];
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
    // UIGraphics 上下文的 y 轴朝下，CGContextDrawImage 直接绘制会把画面上下颠倒
    // （真机抓帧整幅倒置的根因）：先翻转变换再绘制。
    CGContextTranslateCTM(ctx, 0, target.height);
    CGContextScaleCTM(ctx, 1.0, -1.0);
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

#pragma mark - Root self-helper mode
// 本程序被 FrameGrabber 用 persona 方式以 uid 0 再次拉起（argv[1] == "--lb-root-helper"）时
// 走这里：root 进程能拿到完整合成画面（icli / TrollVNC / DiCoy 同上下文），
// 不写相册、不触发截屏动画、逐通道落盘日志便于真机诊断。

static NSMutableString *lbHelperLogText = nil;

static void lbHelperLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void lbHelperLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!lbHelperLogText) lbHelperLogText = [NSMutableString new];
    [lbHelperLogText appendFormat:@"%@\n", line];
}

static void lbHelperFlush(NSString *logPath) {
    if (lbHelperLogText && logPath.length) {
        [lbHelperLogText writeToFile:logPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

static BOOL lbHelperMeaningful(CGImageRef img, double *outSd, double *outMean) {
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
    const int count = 24 * 24;
    double sum = 0;
    for (int i = 0; i < count; i++) sum += px[i];
    double mean = sum / count;
    double var = 0;
    for (int i = 0; i < count; i++) { double d = px[i] - mean; var += d * d; }
    double sd = sqrt(var / count);
    if (outSd) *outSd = sd;
    if (outMean) *outMean = mean;
    return sd >= 1.2 && mean > 1.0 && mean < 254.0;
}

/// CG-only JPEG 写盘（先重绘 RGBA 位图再编码，最长边压到 maxSide）
static BOOL lbHelperWriteJPEG(CGImageRef img, NSString *path, CGFloat maxSide, NSString **info) {
    if (!img || !info) return NO;
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    CGFloat f = 1.0;
    CGFloat longEdge = (CGFloat)MAX(w, h);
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
    CGContextRelease(ctx);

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
        *info = [NSString stringWithFormat:@"%zux%zu → %lux%lu", (size_t)w, (size_t)h, (unsigned long)tw, (unsigned long)th];
    }
    if (scaled) CGImageRelease(scaled);
    return ok;
}

typedef UIImage * NS_RETURNS_RETAINED (*LBCaptureScreenUIImageFn)(void);
typedef CGImageRef (*LBCaptureCGImageFromIOSurfaceFn)(IOSurfaceRef surface);
typedef CGImageRef (*LBCaptureCARenderServerFn)(uint32_t serverPort, CFStringRef displayName, CFDictionaryRef options);
typedef int32_t (*LBCaptureIOGetMainDisplayFn)(void **outFb);
typedef int32_t (*LBCaptureIOOpenByNameFn)(CFStringRef name, void **outFb);
typedef int32_t (*LBCaptureIOGetLayerDefaultSurfaceFn)(void *fb, int layer, IOSurfaceRef *outSurface);

int LBCaptureHelperMain(int argc, char *argv[]) {
    @autoreleasepool {
        if (argc < 4) return 2;
        NSString *jpegPath = [NSString stringWithUTF8String:argv[2]];
        NSString *logPath = [NSString stringWithUTF8String:argv[3]];
        lbHelperLogText = [NSMutableString stringWithFormat:@"helper-start uid=%d euid=%d\n", getuid(), geteuid()];
        lbHelperFlush(logPath);
        alarm(25); // 防止任何通道挂死拖住 App（超时表现为 sig=14）

        NSData *jpeg = nil;
        NSString *method = nil;
        LBCaptureCGImageFromIOSurfaceFn cgFn = (LBCaptureCGImageFromIOSurfaceFn)dlsym(RTLD_DEFAULT, "UICreateCGImageFromIOSurface");
        if (!cgFn) {
            void *ui = dlopen("/System/Library/PrivateFrameworks/UIKitCore.framework/UIKitCore", RTLD_LAZY);
            if (ui) cgFn = (LBCaptureCGImageFromIOSurfaceFn)dlsym(ui, "UICreateCGImageFromIOSurface");
        }

        // 1) _UICreateScreenUIImage（root 上下文，icli 在 iOS 17.1.1 实测有效）
        {
            LBCaptureScreenUIImageFn screenFn = (LBCaptureScreenUIImageFn)dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
            if (!screenFn) {
                void *ui = dlopen("/System/Library/PrivateFrameworks/UIKitCore.framework/UIKitCore", RTLD_LAZY);
                if (ui) screenFn = (LBCaptureScreenUIImageFn)dlsym(ui, "_UICreateScreenUIImage");
            }
            if (screenFn) {
                @try {
                    UIImage *img = screenFn();
                    double sd = 0, mean = 0;
                    if (!img || !img.CGImage) {
                        lbHelperLog(@"ui-screen: 返回空图");
                    } else if (!lbHelperMeaningful(img.CGImage, &sd, &mean)) {
                        lbHelperLog(@"ui-screen: 死帧 sd=%.2f mean=%.2f", sd, mean);
                    } else {
                        NSString *info = @"";
                        if (lbHelperWriteJPEG(img.CGImage, jpegPath, 2048.0, &info)) {
                            jpeg = [NSData dataWithContentsOfFile:jpegPath];
                            method = @"ui-screen";
                            lbHelperLog(@"ui-screen: OK %@ sd=%.2f", info, sd);
                        } else {
                            lbHelperLog(@"ui-screen: 编码失败 %@", info);
                        }
                    }
                } @catch (NSException *e) {
                    lbHelperLog(@"ui-screen: 异常 %@", e.name);
                }
            } else {
                lbHelperLog(@"ui-screen: 符号未找到");
            }
            lbHelperFlush(logPath);
        }

        // 2) TrollVNC 式 CARenderServerRenderDisplay + IOSurface（root 上下文主路径）
        if (!jpeg) {
            CGSize px = CGSizeZero;
            if (argc >= 6) px = CGSizeMake(strtod(argv[4], NULL), strtod(argv[5], NULL));
            if (px.width < 320 || px.height < 320) px = lbMainScreenPixelSize(); // 兜底：helper 进程内 UIScreen
            NSString *err = nil;
            CGImageRef cg = px.width >= 320 ? lbRenderServerDisplayCGImage(px, &err) : NULL;
            if (!cg) {
                lbHelperLog(@"render-server-surface: %@", err ?: @"屏幕尺寸无效");
            } else {
                double sd = 0, mean = 0;
                if (!lbHelperMeaningful(cg, &sd, &mean)) {
                    CGImageRelease(cg);
                    lbHelperLog(@"render-server-surface: 死帧 sd=%.2f mean=%.2f", sd, mean);
                } else {
                    NSString *info = @"";
                    if (lbHelperWriteJPEG(cg, jpegPath, 2048.0, &info)) {
                        jpeg = [NSData dataWithContentsOfFile:jpegPath];
                        method = @"render-server";
                        lbHelperLog(@"render-server-surface: OK %@ sd=%.2f", info, sd);
                    } else {
                        lbHelperLog(@"render-server-surface: 编码失败 %@", info);
                    }
                    CGImageRelease(cg);
                }
            }
            lbHelperFlush(logPath);
        }

        // 2b) 旧 CARenderServerCaptureDisplay 兜底
        if (!jpeg) {
            void *qc = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY);
            LBCaptureCARenderServerFn cap = (LBCaptureCARenderServerFn)dlsym(qc ?: RTLD_DEFAULT, "CARenderServerCaptureDisplay");
            if (cap) {
                for (NSString *name in @[@"LCD", @"Main"]) {
                    @try {
                        CGImageRef cg = cap(0, (__bridge CFStringRef)name, NULL);
                        if (!cg) continue;
                        double sd = 0, mean = 0;
                        if (!lbHelperMeaningful(cg, &sd, &mean)) { CGImageRelease(cg); lbHelperLog(@"render-server(%@): 死帧 sd=%.2f", name, sd); continue; }
                        NSString *info = @"";
                        BOOL ok = lbHelperWriteJPEG(cg, jpegPath, 2048.0, &info);
                        CGImageRelease(cg);
                        if (ok) { jpeg = [NSData dataWithContentsOfFile:jpegPath]; method = @"render-server"; lbHelperLog(@"render-server(%@): OK %@", name, info); break; }
                        lbHelperLog(@"render-server(%@): 编码失败 %@", name, info);
                    } @catch (NSException *e) {
                        lbHelperLog(@"render-server(%@): 异常 %@", name, e.name);
                    }
                }
                if (!jpeg) lbHelperLog(@"render-server: 无可用画面");
            } else {
                lbHelperLog(@"render-server: 符号未找到");
            }
            lbHelperFlush(logPath);
        }

        // 3) +[UIWindow createScreenIOSurface]
        if (!jpeg) {
            SEL sel = NSSelectorFromString(@"createScreenIOSurface");
            if (![UIWindow respondsToSelector:sel] || !cgFn) {
                lbHelperLog(@"screen-iosurface: 接口不存在");
            } else {
                @try {
                    IOSurfaceRef (*call)(id, SEL) = (IOSurfaceRef (*)(id, SEL))objc_msgSend;
                    IOSurfaceRef surface = call([UIWindow class], sel);
                    if (!surface) {
                        lbHelperLog(@"screen-iosurface: surface 为空");
                    } else {
                        CGImageRef cg = cgFn(surface);
                        CFRelease(surface);
                        if (!cg) {
                            lbHelperLog(@"screen-iosurface: CGImage 转换失败");
                        } else {
                            double sd = 0, mean = 0;
                            if (!lbHelperMeaningful(cg, &sd, &mean)) {
                                lbHelperLog(@"screen-iosurface: 死帧 sd=%.2f mean=%.2f", sd, mean);
                            } else {
                                NSString *info = @"";
                                if (lbHelperWriteJPEG(cg, jpegPath, 2048.0, &info)) {
                                    jpeg = [NSData dataWithContentsOfFile:jpegPath];
                                    method = @"screen-iosurface";
                                    lbHelperLog(@"screen-iosurface: OK %@", info);
                                } else {
                                    lbHelperLog(@"screen-iosurface: 编码失败 %@", info);
                                }
                            }
                            CGImageRelease(cg);
                        }
                    }
                } @catch (NSException *e) {
                    lbHelperLog(@"screen-iosurface: 异常 %@", e.name);
                }
            }
            lbHelperFlush(logPath);
        }

        // 4) IOMobileFramebuffer
        if (!jpeg) {
            void *handle = dlopen("/System/Library/PrivateFrameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY);
            if (!handle) handle = dlopen("/System/Library/Frameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY);
            LBCaptureIOGetLayerDefaultSurfaceFn getSurface = handle ? (LBCaptureIOGetLayerDefaultSurfaceFn)dlsym(handle, "IOMobileFramebufferGetLayerDefaultSurface") : NULL;
            LBCaptureIOGetMainDisplayFn getMain = handle ? (LBCaptureIOGetMainDisplayFn)dlsym(handle, "IOMobileFramebufferGetMainDisplay") : NULL;
            LBCaptureIOOpenByNameFn openByName = handle ? (LBCaptureIOOpenByNameFn)dlsym(handle, "IOMobileFramebufferOpenByName") : NULL;
            if (!handle || !getSurface || !cgFn) {
                lbHelperLog(@"framebuffer: 框架/符号未找到");
            } else {
                void *fb = NULL;
                if (getMain) getMain(&fb);
                if (!fb && openByName) openByName(CFSTR("primary"), &fb);
                if (!fb) {
                    lbHelperLog(@"framebuffer: 显示器打开失败");
                } else {
                    IOSurfaceRef surface = NULL;
                    getSurface(fb, 0, &surface);
                    if (!surface) {
                        lbHelperLog(@"framebuffer: surface 获取失败");
                    } else {
                        CGImageRef cg = cgFn(surface);
                        if (!cg) {
                            lbHelperLog(@"framebuffer: CGImage 转换失败");
                        } else {
                            double sd = 0, mean = 0;
                            if (!lbHelperMeaningful(cg, &sd, &mean)) {
                                lbHelperLog(@"framebuffer: 死帧 sd=%.2f mean=%.2f", sd, mean);
                            } else {
                                NSString *info = @"";
                                if (lbHelperWriteJPEG(cg, jpegPath, 2048.0, &info)) {
                                    jpeg = [NSData dataWithContentsOfFile:jpegPath];
                                    method = @"framebuffer";
                                    lbHelperLog(@"framebuffer: OK %@", info);
                                } else {
                                    lbHelperLog(@"framebuffer: 编码失败 %@", info);
                                }
                            }
                            CGImageRelease(cg);
                        }
                    }
                }
            }
            lbHelperFlush(logPath);
        }

        if (jpeg.length > 0) {
            chmod([jpegPath UTF8String], 0666);
            [lbHelperLogText appendFormat:@"FINAL method=%@ bytes=%lu", method ?: @"?", (unsigned long)jpeg.length];
            lbHelperFlush(logPath);
            return 0;
        }
        [lbHelperLogText appendFormat:@"FINAL failed"];
        lbHelperFlush(logPath);
        return 1;
    }
}
