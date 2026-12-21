#import "detector.h"

#import <IOKit/hid/IOHIDKeys.h>

enum {
  CTAPHIDKeepalive = 0xbb,
  CTAPHIDCBOR = 0x90,
  CTAPHIDError = 0xbf,
};

static const NSTimeInterval kHeartbeatSilence = 2.2;
static const NSTimeInterval kFIDOProbeDelay = 1.0;
// A lost stop/close log entry must not leave the HUD visible indefinitely.
static const NSTimeInterval kFIDOStaleAfter = 120.0;

@implementation TouchDetector {
  BOOL (^_isFIDODevice)(uint64_t);
  NSMutableSet<NSNumber *> *_clients;
  NSMutableDictionary<NSNumber *, NSNumber *> *_queueStarts;
  // Keyed by (device, CTAPHID channel). Never retain the input report.
  NSMutableDictionary<NSArray<NSNumber *> *, NSNumber *> *_reportDeadlines;
  NSTimeInterval _cardDeadline;
  BOOL _waiting;
}

- (instancetype)initWithFIDOCheck:(BOOL (^)(uint64_t))check {
  self = [super init];
  if (self) {
    _isFIDODevice = [check copy];
    _clients = [NSMutableSet set];
    _queueStarts = [NSMutableDictionary dictionary];
    _reportDeadlines = [NSMutableDictionary dictionary];
    _nextDeadline = DBL_MAX;
  }
  return self;
}

- (void)handleHIDMessage:(NSString *)message atTime:(NSTimeInterval)now {
  NSScanner *scanner = [NSScanner scannerWithString:message];
  unsigned long long device, client;
  if ([scanner scanString:@"AppleUserUSBHostHIDDevice:" intoString:NULL] &&
      [scanner scanHexLongLong:&device] && device != 0) {
    BOOL open = [scanner scanString:@"open by" intoString:NULL];
    if (!open && ![scanner scanString:@"close by" intoString:NULL]) {
      return;
    }
    if (![scanner scanString:@"IOHIDLibUserClient:" intoString:NULL] ||
        ![scanner scanHexLongLong:&client]) {
      return;
    }
    // Only exclusive opens prevent us from receiving reports. Shared queues
    // include our own listener and can outlive the browser's touch request.
    unsigned int options;
    if (open && [scanner scanString:@"(" intoString:NULL] &&
        [scanner scanHexInt:&options] &&
        [scanner scanString:@")" intoString:NULL] &&
        (options & kIOHIDOptionsTypeSeizeDevice) && _isFIDODevice(device)) {
      [_clients addObject:@(client)];
    } else {
      [_clients removeObject:@(client)];
      [_queueStarts removeObjectForKey:@(client)];
    }
  } else if ([scanner scanString:@"IOHIDLibUserClient:" intoString:NULL] &&
             [scanner scanHexLongLong:&client] &&
             [_clients containsObject:@(client)]) {
    if ([scanner scanString:@"startQueue" intoString:NULL] && scanner.isAtEnd) {
      if (!_queueStarts[@(client)]) {
        _queueStarts[@(client)] = @(now);
      }
    } else if ([scanner scanString:@"stopQueue" intoString:NULL] &&
               scanner.isAtEnd) {
      [_queueStarts removeObjectForKey:@(client)];
    }
  }
}

- (TouchEvent)refreshAtTime:(NSTimeInterval)now ending:(TouchEvent)end {
  BOOL waiting = _cardDeadline > now;
  _nextDeadline = waiting ? _cardDeadline : DBL_MAX;
  for (NSArray *key in _reportDeadlines.allKeys) {
    NSTimeInterval deadline = _reportDeadlines[key].doubleValue;
    if (deadline <= now) {
      [_reportDeadlines removeObjectForKey:key];
    } else {
      waiting = YES;
      _nextDeadline = MIN(_nextDeadline, deadline);
    }
  }

  // Each client must outlast the probe delay independently. A sequence of
  // short device scans should never add up to a prompt.
  for (NSNumber *client in _queueStarts.allKeys) {
    NSTimeInterval start = _queueStarts[client].doubleValue;
    if (now >= start + kFIDOStaleAfter) {
      [_queueStarts removeObjectForKey:client];
    } else if (now < start + kFIDOProbeDelay) {
      _nextDeadline = MIN(_nextDeadline, start + kFIDOProbeDelay);
    } else {
      waiting = YES;
      _nextDeadline = MIN(_nextDeadline, start + kFIDOStaleAfter);
    }
  }

  if (_waiting == waiting) {
    return TouchEventNone;
  }
  _waiting = waiting;
  return waiting ? TouchEventPrompt : end;
}

- (TouchEvent)updateWithMessage:(NSString *)message atTime:(NSTimeInterval)now {
  TouchEvent end = TouchEventDismiss;
  if ([message isEqualToString:@"Time extension received"]) {
    _cardDeadline = now + kHeartbeatSilence;
  } else if (_cardDeadline > now && [message hasPrefix:@"received "]) {
    // A status-only APDU (e.g. 69 85 on touch timeout) has two bytes.
    end = [message containsString:@"dwLength: 2 "] ? TouchEventTimeout
                                                  : TouchEventConfirm;
    _cardDeadline = 0;
  } else if (_cardDeadline > now &&
             [message hasPrefix:@"Reached 'Receive message' timeout"]) {
    end = TouchEventTimeout;
    _cardDeadline = 0;
  } else if (message) {
    [self handleHIDMessage:message atTime:now];
  }
  return [self refreshAtTime:now ending:end];
}

- (TouchEvent)updateWithReport:(const uint8_t *)report
                        length:(NSUInteger)length
                        device:(uintptr_t)device
                        atTime:(NSTimeInterval)now {
  // CTAPHID initial frame: 4-byte channel, command, big-endian size, status.
  if (!report || length != 64) {
    return TouchEventNone;
  }
  uint8_t command = report[4];
  // Ignore continuation frames and unrelated commands.
  if (command != CTAPHIDKeepalive && command != CTAPHIDCBOR &&
      command != CTAPHIDError) {
    return TouchEventNone;
  }
  unsigned size = (report[5] << 8) | report[6];
  uint32_t channel;
  memcpy(&channel, report, sizeof(channel));
  if (!size || !channel || channel == UINT32_MAX) {
    return TouchEventNone;
  }
  NSArray *key = @[ @(device), @(channel) ];
  BOOL pending = _reportDeadlines[key].doubleValue > now;
  uint8_t status = report[7];
  TouchEvent end = TouchEventDismiss;
  if (command == CTAPHIDKeepalive && size == 1) {
    // PROCESSING can extend a wait but only UP_NEEDED can start one.
    if (status == 0x02 || (pending && status == 0x01)) {
      _reportDeadlines[key] = @(now + kHeartbeatSilence);
    }
  } else if (pending && command == CTAPHIDCBOR) {
    [_reportDeadlines removeObjectForKey:key];
    switch (status) {
    case 0x00: // OK
      end = TouchEventConfirm;
      break;
    case 0x27: // OPERATION_DENIED (including WebAuthn touch timeout)
    case 0x2f: // USER_ACTION_TIMEOUT
    case 0x3a: // ACTION_TIMEOUT
      end = TouchEventTimeout;
      break;
    default: // KEEPALIVE_CANCEL (0x2d) and unknown outcomes
      break;
    }
  } else if (pending && command == CTAPHIDError && size == 1) {
    [_reportDeadlines removeObjectForKey:key];
  }
  return [self refreshAtTime:now ending:end];
}

- (TouchEvent)removeDevice:(uintptr_t)device atTime:(NSTimeInterval)now {
  for (NSArray<NSNumber *> *key in _reportDeadlines.allKeys) {
    if (key.firstObject.unsignedLongLongValue == device) {
      [_reportDeadlines removeObjectForKey:key];
    }
  }
  return [self refreshAtTime:now ending:TouchEventDismiss];
}

@end
