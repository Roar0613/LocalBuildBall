#import "TripleTapMonitor.h"
#import "IOHIDPrivate.h"
#import <UIKit/UIKit.h>

@interface TripleTapMonitor ()
- (void)handleHIDEvent:(IOHIDEventRef)event;
@property (nonatomic, assign) IOHIDEventSystemClientRef client;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *tapTimes;
@property (nonatomic, assign) CFTimeInterval lastAcceptedTap;
@end

static void LBHIDTapCallback(void *context, void *sender, IOHIDEventRef event) {
    TripleTapMonitor *monitor = (__bridge TripleTapMonitor *)context;
    [monitor handleHIDEvent:event];
}

@implementation TripleTapMonitor

- (instancetype)init {
    self = [super init];
    if (self) {
        _tapTimes = [NSMutableArray array];
        _lastAcceptedTap = 0;
    }
    return self;
}

- (void)start {
    if (self.client) return;
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) return;
    self.client = client;
    IOHIDEventSystemClientScheduleWithRunLoop(client, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    IOHIDEventSystemClientRegisterEventCallback(client, LBHIDTapCallback, (__bridge void *)self);
}

- (void)stop {
    if (!self.client) return;
    IOHIDEventSystemClientUnscheduleWithRunLoop(self.client, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    CFRelease(self.client);
    self.client = NULL;
}

- (void)dealloc {
    [self stop];
}

- (void)handleHIDEvent:(IOHIDEventRef)event {
    if (!event) return;
    uint32_t rootType = IOHIDEventGetType(event);
    if (rootType != kLBHIDTypeDigitizer && rootType != kLBHIDTypeTouch) return;

    CFArrayRef children = IOHIDEventGetChildren(event);
    NSArray *events = children && CFArrayGetCount(children) > 0
        ? (__bridge NSArray *)children
        : @[ (__bridge id)event ];

    for (id obj in events) {
        IOHIDEventRef ev = (__bridge IOHIDEventRef)obj;
        uint32_t type = IOHIDEventGetType(ev);
        if (type != kLBHIDTypeDigitizer && type != kLBHIDTypeTouch) continue;

        float x = IOHIDEventGetFloatValue(ev, kLBDigitizerFieldX);
        float y = IOHIDEventGetFloatValue(ev, kLBDigitizerFieldY);
        CGFloat nx = x, ny = y;
        CGSize screen = UIScreen.mainScreen.bounds.size;
        // KIF-style normalized coordinates are 0..1; some IOSurface-based paths report pixel units.
        if (x > 1.5 || y > 1.5) {
            nx = x / MAX(screen.width, 1.0);
            ny = y / MAX(screen.height, 1.0);
        }
        if (nx < 0.34 || nx > 0.66 || ny < 0.34 || ny > 0.66) continue;

        uint32_t mask = (uint32_t)IOHIDEventGetIntegerValue(ev, kLBDigitizerFieldEventMask);
        int touch = IOHIDEventGetIntegerValue(ev, kLBDigitizerFieldTouch);
        BOOL hasTouchField = (mask != 0);
        // Count only finger lifts when the field is available; otherwise throttle by time.
        if (hasTouchField && touch != 0) continue;

        CFTimeInterval now = CFAbsoluteTimeGetCurrent();
        if (now - self.lastAcceptedTap < 0.15) continue;
        self.lastAcceptedTap = now;

        [self.tapTimes addObject:@(now)];
        while (self.tapTimes.count > 3) [self.tapTimes removeObjectAtIndex:0];
        if (self.tapTimes.count == 3) {
            double span = self.tapTimes[2].doubleValue - self.tapTimes[0].doubleValue;
            double g1 = self.tapTimes[1].doubleValue - self.tapTimes[0].doubleValue;
            double g2 = self.tapTimes[2].doubleValue - self.tapTimes[1].doubleValue;
            [self.tapTimes removeAllObjects];
            if (span <= 1.2 && g1 >= 0.08 && g1 <= 0.6 && g2 >= 0.08 && g2 <= 0.6) {
                if (self.onTripleTap) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        self.onTripleTap();
                    });
                }
            }
        }
        break;
    }
}

@end
