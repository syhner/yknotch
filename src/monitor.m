#import "monitor.h"

#import "hud.h"

#import <PCSC/winscard.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/file.h>
#import <unistd.h>

static NSString *const kLogProcessPredicate =
    @"process == \"usbsmartcardreaderd\"";

static NSTask *CreateLogStreamTask(NSString *predicate, id standardOutput) {
  NSTask *task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/log"];
  task.arguments = @[
    @"stream",
    @"--level",
    @"debug",
    @"--style",
    @"ndjson",
    @"--predicate",
    predicate,
  ];
  task.standardOutput = standardOutput;
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  return task;
}

@interface TouchMonitor ()
@property(strong, nonatomic) NSTask *logTask;
@property(assign, nonatomic) BOOL stopped;
@end

@implementation TouchMonitor

- (void)handleLogMessage:(NSString *)message {
  if ([message isEqualToString:@"Time extension received"]) {
    if (self.onHeartbeat) {
      self.onHeartbeat();
    }
  } else if ([message hasPrefix:@"received "]) {
    // OpenPGP error APDU (e.g. 69 85 touch timeout) has only 2 status bytes
    BOOL isErrorOnly = [message containsString:@"dwLength: 2 "];
    if (isErrorOnly) {
      if (self.onTimeout) {
        self.onTimeout();
      }
    } else if (self.onConfirm) {
      self.onConfirm();
    }
  } else if ([message hasPrefix:@"Reached 'Receive message' timeout"]) {
    if (self.onTimeout) {
      self.onTimeout();
    }
  }
}

- (BOOL)startWithError:(NSError **)error {
  NSPipe *pipe = [NSPipe pipe];
  NSString *predicate = [NSString
      stringWithFormat:
          @"%@ AND ("
          @"eventMessage == \"Time extension received\" OR "
          @"eventMessage BEGINSWITH \"received \" OR "
          @"eventMessage BEGINSWITH \"Reached 'Receive message' timeout\")",
          kLogProcessPredicate];
  self.logTask = CreateLogStreamTask(predicate, pipe);

  if (![self.logTask launchAndReturnError:error]) {
    self.logTask = nil;
    return NO;
  }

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
          printf(
              "%s smartcard: no CCID reader detected (plug in your YubiKey)\n",
              warn);
        }
      } else {
        printf(
            "%s smartcard: no CCID reader detected (plug in your YubiKey)\n",
            warn);
      }
      free(readers);
    } else {
      printf("%s smartcard: no CCID reader detected (plug in your YubiKey)\n",
             warn);
    }
    SCardReleaseContext(scCtx);
  }

  // 3. Log stream
  NSTask *task = CreateLogStreamTask(kLogProcessPredicate,
                                     [NSFileHandle fileHandleWithNullDevice]);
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

  // 4. Sounds
  if (AllSoundsAvailable()) {
    printf("%s sounds: found\n", ok);
  } else {
    printf("%s sounds: missing audio files (HUD will run silently)\n", warn);
  }

  return failed ? 1 : 0;
}
