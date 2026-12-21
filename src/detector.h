#import <Foundation/Foundation.h>
#import <float.h>

typedef NS_ENUM(NSInteger, TouchEvent) {
  TouchEventNone,
  TouchEventPrompt,
  TouchEventConfirm,
  TouchEventTimeout,
  TouchEventDismiss,
};

@interface TouchDetector : NSObject

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithFIDOCheck:(BOOL (^)(uint64_t deviceID))check;

// Use the same monotonic clock for messages and timers. Pass nil when the
// deadline arrives without a message. DBL_MAX means no timer is needed.
- (TouchEvent)updateWithMessage:(NSString *)message atTime:(NSTimeInterval)now;
- (TouchEvent)updateWithReport:(const uint8_t *)report
                        length:(NSUInteger)length
                        device:(uintptr_t)device
                        atTime:(NSTimeInterval)now;
- (TouchEvent)removeDevice:(uintptr_t)device atTime:(NSTimeInterval)now;
@property(readonly, nonatomic) NSTimeInterval nextDeadline;

@end
