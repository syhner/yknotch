#import "monitor.h"

#import "hud.h"

#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDManager.h>
#import <IOKit/hid/IOHIDUsageTables.h>
#import <PCSC/winscard.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/file.h>
#import <unistd.h>

static NSString *const kLogPredicate =
    @"(process == \"usbsmartcardreaderd\" AND ("
    @"eventMessage == \"Time extension received\" OR "
    @"eventMessage BEGINSWITH \"received \" OR "
    @"eventMessage BEGINSWITH \"Reached 'Receive message' timeout\")) OR "
    @"(processImagePath == \"/kernel\" AND senderImagePath ENDSWITH \"IOHIDFamily\" AND ("
    @"eventMessage BEGINSWITH \"AppleUserUSBHostHIDDevice:\" AND "
    @"(eventMessage CONTAINS \" open by \" OR eventMessage CONTAINS \" close by \") OR "
    @"eventMessage BEGINSWITH \"IOHIDLibUserClient:\" AND "
    @"(eventMessage ENDSWITH \" startQueue\" OR eventMessage ENDSWITH \" stopQueue\")))";

static NSDictionary *YubiKeyFIDOProperties(void) {
  return @{
    @kIOHIDTransportKey : @"USB",
    @kIOHIDVendorIDKey : @0x1050,
    @kIOHIDPrimaryUsagePageKey : @(kHIDPage_FIDO),
    @kIOHIDPrimaryUsageKey : @(kHIDUsage_FIDO_U2FDevice),
  };
}

static BOOL MatchesYubiKeyFIDO(CFMutableDictionaryRef match CF_CONSUMED) {
  if (!match) {
    return NO;
  }
  CFDictionarySetValue(match, CFSTR(kIOPropertyMatchKey),
                       (__bridge CFDictionaryRef)YubiKeyFIDOProperties());
  io_service_t device = IOServiceGetMatchingService(MACH_PORT_NULL, match);
  if (!device) {
    return NO;
  }
  IOObjectRelease(device);
  return YES;
}

static NSTask *CreateLogStreamTask(id standardOutput) {
  NSTask *task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/log"];
  task.arguments = @[
    @"stream",
    @"--level",
    @"debug",
    @"--style",
    @"ndjson",
    @"--predicate",
    kLogPredicate,
  ];
  task.standardOutput = standardOutput;
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  return task;
}

@interface TouchMonitor ()
@property(strong, nonatomic) NSTask *logTask;
@property(strong, nonatomic) TouchDetector *detector;
@property(strong, nonatomic) NSTimer *timer;
@property(assign, nonatomic) BOOL stopped;
- (void)deliverEvent:(TouchEvent)event;
@end

static void FIDOReport(void *context, IOReturn result, void *sender,
                       IOHIDReportType type, uint32_t reportID, uint8_t *report,
                       CFIndex length) {
  TouchMonitor *monitor = (__bridge TouchMonitor *)context;
  if (monitor.stopped || result != kIOReturnSuccess ||
      type != kIOHIDReportTypeInput || reportID != 0 || !report) {
    return;
  }
  NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
  TouchEvent event = [monitor.detector updateWithReport:report
                                                length:length
                                                device:(uintptr_t)sender
                                                atTime:now];
  [monitor deliverEvent:event];
}

static void FIDORemoved(void *context, IOReturn result, void *sender,
                        IOHIDDeviceRef device) {
  (void)result;
  (void)sender;
  TouchMonitor *monitor = (__bridge TouchMonitor *)context;
  if (!monitor.stopped) {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    TouchEvent event = [monitor.detector removeDevice:(uintptr_t)device
                                              atTime:now];
    [monitor deliverEvent:event];
  }
}

@implementation TouchMonitor {
  IOHIDManagerRef _hidManager;
}

- (void)handleLogMessage:(NSString *)message {
  NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
  [self deliverEvent:[self.detector updateWithMessage:message atTime:now]];
}

- (void)deliverEvent:(TouchEvent)event {
  if (event != TouchEventNone && self.onEvent) {
    self.onEvent(event);
  }

  [self.timer invalidate];
  self.timer = nil;
  if (self.detector.nextDeadline != DBL_MAX) {
    __weak TouchMonitor *weakSelf = self;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    self.timer = [NSTimer
        scheduledTimerWithTimeInterval:self.detector.nextDeadline - now
                               repeats:NO
                                 block:^(NSTimer *timer) {
                                   (void)timer;
                                   [weakSelf handleLogMessage:nil];
                                 }];
  }
}

- (void)startFIDO {
  _hidManager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
  if (!_hidManager) {
    fprintf(stderr, "yknotch: could not create FIDO HID manager\n");
    return;
  }
  IOHIDManagerSetDeviceMatching(_hidManager,
                               (__bridge CFDictionaryRef)YubiKeyFIDOProperties());
  IOHIDManagerRegisterInputReportCallback(_hidManager, FIDOReport,
                                         (__bridge void *)self);
  IOHIDManagerRegisterDeviceRemovalCallback(_hidManager, FIDORemoved,
                                           (__bridge void *)self);
  IOHIDManagerScheduleWithRunLoop(_hidManager, CFRunLoopGetMain(),
                                 kCFRunLoopDefaultMode);
  IOReturn result = IOHIDManagerOpen(_hidManager, kIOHIDOptionsTypeNone);
  if (result != kIOReturnSuccess) {
    fprintf(stderr, "yknotch: could not open all FIDO devices (0x%x)\n", result);
  }
}

- (BOOL)startWithError:(NSError **)error {
  self.detector = [[TouchDetector alloc]
      initWithFIDOCheck:^BOOL(uint64_t deviceID) {
        return MatchesYubiKeyFIDO(IORegistryEntryIDMatching(deviceID));
      }];
  NSPipe *pipe = [NSPipe pipe];
  self.logTask = CreateLogStreamTask(pipe);

  if (![self.logTask launchAndReturnError:error]) {
    self.logTask = nil;
    return NO;
  }

  [self startFIDO];
  int fd = dup(pipe.fileHandleForReading.fileDescriptor);
  [pipe.fileHandleForReading closeFile];

  dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0),
                 ^{
                   FILE *fp = fdopen(fd, "r");
                   if (!fp) {
                     close(fd);
                     dispatch_async(dispatch_get_main_queue(), ^{
                       if (!self.stopped && self.onExit) {
                         self.onExit();
                       }
                     });
                     return;
                   }

                   char *line = NULL;
                   size_t cap = 0;
                   ssize_t len = 0;
                   while ((len = getline(&line, &cap, fp)) > 0) {
                     if (line[0] != '{') {
                       continue;
                     }
                     @autoreleasepool {
                       NSData *data =
                           [NSData dataWithBytes:line length:(NSUInteger)len];
                       NSDictionary *json = [NSJSONSerialization
                           JSONObjectWithData:data
                                      options:0
                                        error:nil];
                       if ([json isKindOfClass:[NSDictionary class]]) {
                         NSString *msg = json[@"eventMessage"];
                         if ([msg isKindOfClass:[NSString class]]) {
                           dispatch_async(dispatch_get_main_queue(), ^{
                             if (!self.stopped) {
                               [self handleLogMessage:msg];
                             }
                           });
                         }
                       }
                     }
                   }

                   free(line);
                   fclose(fp);
                   dispatch_async(dispatch_get_main_queue(), ^{
                     if (!self.stopped && self.onExit) {
                       self.onExit();
                     }
                   });
                 });
  return YES;
}

- (void)stop {
  self.stopped = YES;
  [self.timer invalidate];
  if (_hidManager) {
    IOHIDManagerUnscheduleFromRunLoop(_hidManager, CFRunLoopGetMain(),
                                     kCFRunLoopDefaultMode);
    IOHIDManagerClose(_hidManager, kIOHIDOptionsTypeNone);
    CFRelease(_hidManager);
    _hidManager = NULL;
  }
  if (self.logTask.isRunning) {
    [self.logTask terminate];
  }
}

@end

static void GetLockPath(char *buf, size_t size) {
  char tmp[PATH_MAX];
  size_t len = confstr(_CS_DARWIN_USER_TEMP_DIR, tmp, sizeof(tmp));
  if (len > 0 && len < sizeof(tmp)) {
    snprintf(buf, size, "%syknotch.lock", tmp);
  } else {
    snprintf(buf, size, "/tmp/yknotch-%u.lock", (unsigned)getuid());
  }
}

static pid_t ReadLockPid(int fd) {
  char buf[32];
  ssize_t n = pread(fd, buf, sizeof(buf) - 1, 0);
  if (n <= 0) {
    return 0;
  }
  buf[n] = '\0';
  long pid = strtol(buf, NULL, 10);
  return (pid > 0) ? (pid_t)pid : 0;
}

int AcquireDaemonLock(pid_t *existingPid) {
  char path[PATH_MAX];
  GetLockPath(path, sizeof(path));

  int fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  if (fd < 0) {
    fprintf(stderr, "yknotch: failed to open lockfile %s: %s\n", path,
            strerror(errno));
    return -2;
  }

  if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
    if (errno == EWOULDBLOCK) {
      if (existingPid) {
        *existingPid = ReadLockPid(fd);
      }
      close(fd);
      return -1;
    }
    fprintf(stderr, "yknotch: failed to lock %s: %s\n", path, strerror(errno));
    close(fd);
    return -2;
  }

  if (ftruncate(fd, 0) == 0) {
    char pidBuf[32];
    int n = snprintf(pidBuf, sizeof(pidBuf), "%ld\n", (long)getpid());
    if (n > 0) {
      (void)pwrite(fd, pidBuf, (size_t)n, 0);
    }
  }
  return fd;
}

BOOL IsDaemonRunning(pid_t *pidOut) {
  char path[PATH_MAX];
  GetLockPath(path, sizeof(path));

  int fd = open(path, O_RDONLY | O_CLOEXEC);
  if (fd < 0) {
    return NO;
  }

  if (flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK) {
    if (pidOut) {
      *pidOut = ReadLockPid(fd);
    }
    close(fd);
    return YES;
  }

  flock(fd, LOCK_UN);
  close(fd);
  return NO;
}

int CheckDaemonStatus(void) {
  pid_t pid = 0;
  if (IsDaemonRunning(&pid)) {
    if (pid > 0) {
      printf("yknotch: running (pid %ld)\n", (long)pid);
    } else {
      printf("yknotch: running\n");
    }
    return 0;
  }
  printf("yknotch: not running\n");
  return 1;
}

int RunDoctor(BOOL useColor) {
  const char *ok = useColor ? "\033[32m✓\033[0m" : "[ok]";
  const char *warn = useColor ? "\033[33m!\033[0m" : "[warn]";
  const char *fail = useColor ? "\033[31m✗\033[0m" : "[fail]";
  BOOL failed = NO;

  // 1. Daemon
  pid_t pid = 0;
  if (IsDaemonRunning(&pid)) {
    if (pid > 0) {
      printf("%s daemon: running (pid %ld)\n", ok, (long)pid);
    } else {
      printf("%s daemon: running\n", ok);
    }
  } else {
    printf(
        "%s daemon: not running (start with 'yknotch run' or your service "
        "manager)\n",
        warn);
  }

  // 2. Smartcard (CCID via PC/SC)
  SCARDCONTEXT scCtx = 0;
  int32_t scRc = SCardEstablishContext(SCARD_SCOPE_SYSTEM, NULL, NULL, &scCtx);
  if (scRc != SCARD_S_SUCCESS) {
    printf("%s smartcard: failed to query PC/SC (0x%x)\n", warn,
           (unsigned)scRc);
  } else {
    uint32_t readersLen = 0;
    scRc = SCardListReaders(scCtx, NULL, NULL, &readersLen);
    if (scRc == SCARD_S_SUCCESS && readersLen > 1) {
      char *readers = calloc(1, (size_t)readersLen + 2);
      if (readers &&
          SCardListReaders(scCtx, NULL, readers, &readersLen) ==
              SCARD_S_SUCCESS) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (const char *p = readers; *p != '\0'; p += strlen(p) + 1) {
          NSString *name = [NSString stringWithUTF8String:p];
          if (name) {
            [names addObject:name];
          }
        }
        if (names.count > 0) {
          printf("%s smartcard: %s\n", ok,
                 [names componentsJoinedByString:@", "].UTF8String);
        } else {
          printf("%s smartcard: no CCID reader detected\n", warn);
        }
      } else {
        printf("%s smartcard: no CCID reader detected\n", warn);
      }
      free(readers);
    } else {
      printf("%s smartcard: no CCID reader detected\n", warn);
    }
    SCardReleaseContext(scCtx);
  }

  // 3. USB FIDO interface
  if (MatchesYubiKeyFIDO(IOServiceMatching(kIOHIDDeviceKey))) {
    printf("%s FIDO2: Yubico USB interface detected\n", ok);
  } else {
    printf("%s FIDO2: no Yubico USB interface detected\n", warn);
  }

  // 4. Log stream
  NSTask *task = CreateLogStreamTask([NSFileHandle fileHandleWithNullDevice]);
  NSError *err = nil;
  if (![task launchAndReturnError:&err]) {
    printf("%s log stream: failed to launch /usr/bin/log (%s)\n", fail,
           err.localizedDescription.UTF8String);
    failed = YES;
  } else {
    usleep(150000);
    if (task.isRunning) {
      [task terminate];
      [task waitUntilExit];
      printf("%s log stream: accessible (/usr/bin/log)\n", ok);
    } else {
      printf("%s log stream: exited immediately (status %d)\n", fail,
             task.terminationStatus);
      failed = YES;
    }
  }

  // 5. Sounds
  if (AllSoundsAvailable()) {
    printf("%s sounds: found\n", ok);
  } else {
    printf("%s sounds: missing audio files (HUD will run silently)\n", warn);
  }

  return failed ? 1 : 0;
}
