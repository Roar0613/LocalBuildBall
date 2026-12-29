#import "TripleTapMonitor.h"
#import "IOHIDPrivate.h"
#import <UIKit/UIKit.h>

@interface TripleTapMonitor ()
- (void)handleHIDEvent:(IOHIDEventRef)event;
@property (nonatomic, assign) IOHIDEventSystemClientRef client;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *tapTimes;
@property (nonatomic, assign) CFTimeInterval lastAcceptedTap;
@property (nonatomic, assign) CGPoint lastPoint;
@property (nonatomic, assign) BOOL hasLastPoint;
@end

static void LBHIDTapCallback(void *context, void *sender, void *service, IOHIDEventRef event) {
    TripleTapMonitor *monitor = (__bridge TripleTapMonitor *)context;
    [monitor handleHIDEvent:event];
}

@implementation TripleTapMonitor

- (instancetype)init {
    self = [super init];
    if (self) {
        _tapTimes = [NSMutableArray array];
        _lastAcceptedTap = 0;
        _hasLastPoint = NO;
    }
    return self;
}

- (void)start {
    if (self.client) return;
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) return;
    IOHIDEventSystemClientSetMatching(client, NULL);
    self.client = client;
    IOHIDEventSystemClientScheduleWithRunLoop(client, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    IOHIDEventSystemClientRegisterEventCallback(client, LBHIDTapCallback, (__bridge void *)self, NULL);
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
    if (rootType != kLBHIDTypeDigitizer) return;

    CFArrayRef children = IOHIDEventGetChildren(event);
    NSArray *events = children && CFArrayGetCount(children) > 0
        ? (__bridge NSArray *)children
        : @[ (__bridge id)event ];

    CGSize screen = UIScreen.mainScreen.bounds.size;

    for (id obj in events) {
        IOHIDEventRef ev = (__bridge IOHIDEventRef)obj;
        if (IOHIDEventGetType(ev) != kLBHIDTypeDigitizer) continue;

        float x = IOHIDEventGetFloatValue(ev, kLBDigitizerFieldX);
        float y = IOHIDEventGetFloatValue(ev, kLBDigitizerFieldY);
        CGPoint point = self.lastPoint;
        if (x != 0.0f || y != 0.0f) {
            CGFloat nx = x, ny = y;
            // 多数系统上报 0..1 归一化坐标；个别路径上报像素/点，做一次兼容换算
            if (x > 1.5f || y > 1.5f) {
                nx = x / MAX(screen.width, 1.0);
                ny = y / MAX(screen.height, 1.0);
            }
            point = CGPointMake(nx, ny);
            self.lastPoint = point;
            self.hasLastPoint = YES;
        } else if (!self.hasLastPoint) {
            continue;
        }

        int touch = IOHIDEventGetIntegerValue(ev, kLBDigitizerFieldTouch);
        if (touch != 0) continue; // 只统计手指抬起

        // 屏幕正中心约 1/3 区域
        if (point.x < 0.34 || point.x > 0.66 || point.y < 0.34 || point.y > 0.66) continue;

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
                void (^block)(void) = self.onTripleTap;
                if (block) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        block();
                    });
                }
            }
        }
        break;
    }
}

@end
