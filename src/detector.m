#import "detector.h"

enum {
  CTAPHIDInit = 0x86,
  CTAPHIDKeepalive = 0xbb,
  CTAPHIDCBOR = 0x90,
  CTAPHIDError = 0xbf,
};

enum {
  CTAP2ErrNoCredentials = 0x2e,
};

static const NSTimeInterval kHeartbeatSilence = 2.2;
static const NSTimeInterval kFIDOProbeDelay = 1.0;
// A lost close notification must not leave the HUD visible indefinitely.
static const NSTimeInterval kFIDOStaleAfter = 120.0;

@implementation TouchDetector {
  NSMutableDictionary<NSNumber *, NSNumber *> *_seizedDevices;
  // Keyed by (device, CTAPHID channel). Never retain the input report.
  NSMutableDictionary<NSArray<NSNumber *> *, NSNumber *> *_reportDeadlines;
  NSMutableDictionary<NSArray<NSNumber *> *, NSNumber *> *_noCredentialChannels;
  NSTimeInterval _cardDeadline;
  BOOL _waiting;
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _seizedDevices = [NSMutableDictionary dictionary];
    _reportDeadlines = [NSMutableDictionary dictionary];
    _noCredentialChannels = [NSMutableDictionary dictionary];
    _nextDeadline = DBL_MAX;
  }
  return self;
}

- (BOOL)isNoCredentialChannel:(NSArray<NSNumber *> *)key
                       atTime:(NSTimeInterval)now {
  NSNumber *recorded = _noCredentialChannels[key];
  if (!recorded) {
    return NO;
  }
  if (now >= recorded.doubleValue + kFIDOStaleAfter) {
    [_noCredentialChannels removeObjectForKey:key];
    return NO;
  }
  return YES;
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

  // Each seized device must outlast the probe delay independently. A sequence
  // of short device scans should never add up to a prompt.
  for (NSNumber *device in _seizedDevices.allKeys) {
    NSTimeInterval start = _seizedDevices[device].doubleValue;
    if (now >= start + kFIDOStaleAfter) {
      [_seizedDevices removeObjectForKey:device];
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
  }
  return [self refreshAtTime:now ending:end];
}

- (TouchEvent)updateDevice:(uintptr_t)device
                    seized:(BOOL)seized
                    atTime:(NSTimeInterval)now {
  if (seized) {
    if (!_seizedDevices[@(device)]) {
      _seizedDevices[@(device)] = @(now);
    }
  } else {
    [_seizedDevices removeObjectForKey:@(device)];
  }
  return [self refreshAtTime:now ending:TouchEventDismiss];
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
  unsigned size = (report[5] << 8) | report[6];
  uint32_t channel;
  memcpy(&channel, report, sizeof(channel));
  // CTAPHID_INIT allocates a fresh channel on the broadcast CID.
  if (command == CTAPHIDInit && channel == UINT32_MAX && size >= 17) {
    uint32_t allocated;
    memcpy(&allocated, report + 15, sizeof(allocated));
    [_noCredentialChannels removeObjectForKey:@[ @(device), @(allocated) ]];
    return TouchEventNone;
  }
  // Ignore continuation frames and unrelated commands.
  if (command != CTAPHIDKeepalive && command != CTAPHIDCBOR &&
      command != CTAPHIDError) {
    return TouchEventNone;
  }
  if (!size || !channel || channel == UINT32_MAX) {
    return TouchEventNone;
  }
  NSArray *key = @[ @(device), @(channel) ];
  BOOL pending = _reportDeadlines[key].doubleValue > now;
  uint8_t status = report[7];
  TouchEvent end = TouchEventDismiss;
  if (command == CTAPHIDKeepalive && size == 1) {
    if ([self isNoCredentialChannel:key atTime:now]) {
      return TouchEventNone;
    }
    // PROCESSING can extend a wait but only UP_NEEDED can start one.
    if (status == 0x02 || (pending && status == 0x01)) {
      _reportDeadlines[key] = @(now + kHeartbeatSilence);
    }
  } else if (command == CTAPHIDCBOR) {
    if (pending) {
      [_reportDeadlines removeObjectForKey:key];
      [_noCredentialChannels removeObjectForKey:key];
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
    } else if (size == 1 && status == CTAP2ErrNoCredentials) {
      // Chromium follows a failed silent preflight with a dummy touch request.
      for (NSArray<NSNumber *> *staleKey in _noCredentialChannels.allKeys) {
        if (now >= _noCredentialChannels[staleKey].doubleValue + kFIDOStaleAfter) {
          [_noCredentialChannels removeObjectForKey:staleKey];
        }
      }
      _noCredentialChannels[key] = @(now);
    } else {
      [_noCredentialChannels removeObjectForKey:key];
    }
  } else if (command == CTAPHIDError && size == 1) {
    [_noCredentialChannels removeObjectForKey:key];
    if (pending) {
      [_reportDeadlines removeObjectForKey:key];
    }
  }
  return [self refreshAtTime:now ending:end];
}

- (TouchEvent)removeDevice:(uintptr_t)device atTime:(NSTimeInterval)now {
  for (NSArray<NSNumber *> *key in _reportDeadlines.allKeys) {
    if (key.firstObject.unsignedLongLongValue == device) {
      [_reportDeadlines removeObjectForKey:key];
    }
  }
  for (NSArray<NSNumber *> *key in _noCredentialChannels.allKeys) {
    if (key.firstObject.unsignedLongLongValue == device) {
      [_noCredentialChannels removeObjectForKey:key];
    }
  }
  [_seizedDevices removeObjectForKey:@(device)];
  return [self refreshAtTime:now ending:TouchEventDismiss];
}

@end
