#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FrameGrabber : NSObject

/// Captures the current onscreen frame (including the foreground game).
/// Tries silent private APIs first, then falls back to injecting the system
/// screenshot key chord and reading the newest screenshot asset.
/// Always delivers a JPEG NSData on the main queue.
+ (void)grabFrameWithCompletion:(void (^)(NSData * _Nullable jpeg,
                                          NSString * _Nullable method,
                                          NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
