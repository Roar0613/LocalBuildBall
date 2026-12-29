#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FrameGrabber : NSObject

/// Silently captures the current onscreen frame (including the foreground game)
/// entirely in-process: no system screenshot chord, no Photos library, no files,
/// no permission prompts. Tries private screen-surface APIs in order and returns
/// the first frame that passes the blank-frame check.
/// Always delivers a JPEG NSData on the main queue.
+ (void)grabFrameWithCompletion:(void (^)(NSData * _Nullable jpeg,
                                          NSString * _Nullable method,
                                          NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
