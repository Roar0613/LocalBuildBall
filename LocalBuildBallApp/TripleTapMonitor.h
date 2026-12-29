#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Watches global digitizer events via private HID client (no touch interception).
/// Fires when the user triple-taps the center of the screen, used to restore a hidden ball.
@interface TripleTapMonitor : NSObject
@property (nonatomic, copy, nullable) void (^onTripleTap)(void);
- (void)start;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
