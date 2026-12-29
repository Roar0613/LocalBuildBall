#import "FrameGrabber.h"
#import "IOHIDPrivate.h"
#import <Photos/Photos.h>
#import <UIKit/UIKit.h>

typedef struct __IOSurface *IOSurfaceRef;
extern CGImageRef UICreateCGImageFromIOSurface(IOSurfaceRef surface);

@implementation FrameGrabber

+ (void)grabFrameWithCompletion:(void (^)(NSData * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
    NSData *silent = [self trySilentCapture];
    if (silent) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(silent, @"silent-private", nil); });
        return;
    }
    NSData *surface = [self tryIOSurfaceCapture];
    if (surface) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(surface, @"iosurface", nil); });
        return;
    }
    [self trySystemScreenshotCapture:completion];
}

#pragma mark - Path 1: SpringBoard private screenshot provider (silent)

+ (nullable NSData *)trySilentCapture {
    Class provider = NSClassFromString(@"_SBMainScreenScreenshotProvider");
    if (!provider) return nil;
    id inst = [[provider alloc] init];
    if (!inst || ![inst respondsToSelector:@selector(captureScreenshot)]) return nil;
    id result = [inst performSelector:@selector(captureScreenshot)];
    UIImage *image = nil;
    if ([result isKindOfClass:UIImage.class]) image = result;
    else if (result && [result respondsToSelector:@selector(cgImage)]) {
        CGImageRef cg = (__bridge CGImageRef)[result performSelector:@selector(cgImage)];
        if (cg) image = [UIImage imageWithCGImage:cg];
    }
    return [self jpegFromMeaningfulImage:image];
}

#pragma mark - Path 2: createScreenIOSurface (silent, may be blank on iOS 14+)

+ (nullable NSData *)tryIOSurfaceCapture {
    Class windowClass = [UIWindow class];
    if (![windowClass respondsToSelector:@selector(createScreenIOSurface)]) return nil;
    IOSurfaceRef surface = (__bridge IOSurfaceRef)[windowClass performSelector:@selector(createScreenIOSurface)];
    if (!surface) return nil;
    CGImageRef cg = UICreateCGImageFromIOSurface(surface);
    CFRelease(surface);
    if (!cg) return nil;
    UIImage *image = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return [self jpegFromMeaningfulImage:image];
}

#pragma mark - Path 3: HID screenshot chord + newest PhotoKit screenshot

+ (void)trySystemScreenshotCapture:(void (^)(NSData * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
    PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatus];
    if (status == PHAuthorizationStatusNotDetermined) {
        [PHPhotoLibrary requestAuthorization:^(PHAuthorizationStatus granted) {
            if (granted == PHAuthorizationStatusAuthorized || granted == PHAuthorizationStatusLimited) {
                [self triggerAndPollScreenshot:completion];
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(nil, nil, [NSError errorWithDomain:@"LocalBuildBall" code:3
                                                         userInfo:@{NSLocalizedDescriptionKey: @"需要相册权限才能读取系统截屏"}]);
                });
            }
        }];
        return;
    }
    if (status != PHAuthorizationStatusAuthorized && status != PHAuthorizationStatusLimited) {
        completion(nil, nil, [NSError errorWithDomain:@"LocalBuildBall" code:3
                                             userInfo:@{NSLocalizedDescriptionKey: @"相册权限被拒绝"}]);
        return;
    }
    [self triggerAndPollScreenshot:completion];
}

+ (void)triggerAndPollScreenshot:(void (^)(NSData * _Nullable, NSString * _Nullable, NSError * _Nullable))completion {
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
                                                     userInfo:@{NSLocalizedDescriptionKey: @"未能获取系统截屏，请检查设备是否静音/是否允许截屏"}]);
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
        NSData *jpeg = [self jpegFromMeaningfulImage:[UIImage imageWithData:imageData]];
        // Keep the photo library clean: delete the temporary screenshot we just generated.
        [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
            [PHAssetChangeRequest deleteAssets:@[fresh]];
        } completionHandler:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (jpeg) completion(jpeg, @"hid-screenshot-photokit", nil);
            else completion(nil, nil, [NSError errorWithDomain:@"LocalBuildBall" code:5
                                                      userInfo:@{NSLocalizedDescriptionKey: @"截屏为空白帧"}]);
        });
    }];
}

#pragma mark - Blank-frame rejection

+ (nullable NSData *)jpegFromMeaningfulImage:(nullable UIImage *)image {
    if (!image || !image.CGImage) return nil;
    // Downsample to 8x8 grayscale and measure variance to reject blank/white surfaces.
    unsigned char px[64];
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(px, 8, 8, 8, 8, cs, kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;
    CGContextDrawImage(ctx, CGRectMake(0, 0, 8, 8), image.CGImage);
    CGContextRelease(ctx);
    double sum = 0;
    for (int i = 0; i < 64; i++) sum += px[i];
    double mean = sum / 64.0;
    double var = 0;
    for (int i = 0; i < 64; i++) var += (px[i] - mean) * (px[i] - mean);
    if (sqrt(var / 64.0) < 3.0) return nil;
    return UIImageJPEGRepresentation(image, 0.72);
}

@end
