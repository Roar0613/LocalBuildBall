// Minimal private IOHID declarations for TrollStore platform-application builds.
// Only used for: (a) global triple-tap-at-center detection while the ball is hidden,
//                (b) injecting the hardware screenshot key chord (Volume+ + Power).
#import <CoreFoundation/CoreFoundation.h>
#import <mach/mach_time.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern void IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef matching);
extern void IOHIDEventSystemClientScheduleWithRunLoop(IOHIDEventSystemClientRef client, CFRunLoopRef runLoop, CFStringRef mode);
extern void IOHIDEventSystemClientUnscheduleWithRunLoop(IOHIDEventSystemClientRef client, CFRunLoopRef runLoop, CFStringRef mode);
// 真实 ABI 为 4 参数回调：(target/context, refcon, service, event)
typedef void (*LBIOHIDEventCallback)(void *target, void *refcon, void *service, IOHIDEventRef event);
extern void IOHIDEventSystemClientRegisterEventCallback(IOHIDEventSystemClientRef client,
                                                        LBIOHIDEventCallback callback,
                                                        void *context,
                                                        void *filter);
extern Boolean IOHIDEventSystemClientDispatchEvent(IOHIDEventSystemClientRef client, IOHIDEventRef event);
extern IOHIDEventRef IOHIDEventCreateKeyboardEvent(CFAllocatorRef allocator, uint64_t timeStamp,
                                                   uint32_t page, uint32_t usage, Boolean isKeyDown, uint8_t state);
extern uint32_t IOHIDEventGetType(IOHIDEventRef event);
extern CFArrayRef IOHIDEventGetChildren(IOHIDEventRef event);
extern float IOHIDEventGetFloatValue(IOHIDEventRef event, uint32_t field);
extern int IOHIDEventGetIntegerValue(IOHIDEventRef event, uint32_t field);
extern uint64_t IOHIDEventGetTimeStamp(IOHIDEventRef event);

// 苹果 IOHIDEventTypes.h：kIOHIDEventTypeDigitizer = 11（不是 14）
enum {
    kLBHIDTypeKeyboard = 3,
    kLBHIDTypeDigitizer = 11,
};

// IOHIDEventFieldBase(type) = type << 16
enum {
    kLBDigitizerFieldX = (kLBHIDTypeDigitizer << 16) + 0,
    kLBDigitizerFieldY = (kLBHIDTypeDigitizer << 16) + 1,
    kLBDigitizerFieldEventMask = (kLBHIDTypeDigitizer << 16) + 7,
    kLBDigitizerFieldTouch = (kLBHIDTypeDigitizer << 16) + 9,
};

enum {
    kLBDigitizerEventRange = 0x00000001,
    kLBDigitizerEventTouch = 0x00000002,
    kLBDigitizerEventPosition = 0x00000004,
};

enum {
    kLBHIDPageGenericDesktop = 0x01,
    kLBHIDPageConsumer = 0x0C,
    kLBUsageSystemPowerDown = 0x81,
    kLBUsageConsumerPower = 0x30,
    kLBUsageVolumeIncrement = 0xE9,
};
