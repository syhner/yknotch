#import "cli.h"
#import "hud.h"
#import "monitor.h"

#import <Cocoa/Cocoa.h>
#import <math.h>
#import <signal.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#ifndef YKNOTCH_VERSION
#define YKNOTCH_VERSION "dev"
#endif

static const double kMaxPreviewSeconds = 86400.0;

@interface AppDelegate : NSObject <NSApplicationDelegate>
@property(strong, nonatomic) YubiKeyTouchHUD *hud;
@property(strong, nonatomic) TouchMonitor *monitor;
@property(strong, nonatomic) NSArray *signalSources;
@property(assign, nonatomic) int lockFd;
@property(assign, nonatomic) BOOL enableWebAuthn;
@property(assign, nonatomic) BOOL previewMode;
@property(assign, nonatomic) BOOL previewTimeout;
@property(assign, nonatomic) NSTimeInterval previewDuration;
@end

@implementation AppDelegate

- (instancetype)init {
  self = [super init];
  if (self) {
    _hud = [[YubiKeyTouchHUD alloc] init];
    _lockFd = -1;
  }
  return self;
}

- (void)releaseLock {
  if (self.lockFd >= 0) {
    close(self.lockFd);
    self.lockFd = -1;
  }
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
  (void)notification;
  [self.hud setup];

  if (self.previewMode) {
    [self.hud show];
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)(self.previewDuration * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
          [self.hud dismissWithMode:(self.previewTimeout ? HUDDismissTimeout
                                                         : HUDDismissConfirm)
                         completion:^{
                           [NSApp terminate:nil];
                         }];
        });
    return;
  }

  self.monitor = [[TouchMonitor alloc] init];
  self.monitor.webAuthn = self.enableWebAuthn;
  YubiKeyTouchHUD *hud = self.hud;
  self.monitor.onEvent = ^(TouchEvent event) {
    switch (event) {
    case TouchEventPrompt:
      [hud show];
      break;
    case TouchEventConfirm:
      [hud dismissWithMode:HUDDismissConfirm completion:nil];
      break;
    case TouchEventTimeout:
      [hud dismissWithMode:HUDDismissTimeout completion:nil];
      break;
    case TouchEventDismiss:
      [hud dismissWithMode:HUDDismissQuiet completion:nil];
      break;
    case TouchEventNone:
      break;
    }
  };
  __weak AppDelegate *weakSelf = self;
  self.monitor.onExit = ^{
    fprintf(stderr, "yknotch: log stream exited unexpectedly\n");
    [weakSelf.monitor stop];
    [weakSelf releaseLock];
    exit(1);
  };

  NSError *error = nil;
  if (![self.monitor startWithError:&error]) {
    fprintf(stderr, "yknotch: failed to launch log stream: %s\n",
            error.localizedDescription.UTF8String);
    [self releaseLock];
    exit(1);
  }

  if (isatty(STDERR_FILENO)) {
    fprintf(stderr,
            "yknotch: listening for YubiKey touch prompts (Ctrl+C to stop)\n");
  }
}

- (void)applicationWillTerminate:(NSNotification *)notification {
  (void)notification;
  [self.monitor stop];
  [self releaseLock];
}

@end

static BOOL IsHelpFlag(const char *arg) {
  return strcmp(arg, "-h") == 0 || strcmp(arg, "--help") == 0;
}

static BOOL HasHelpFlag(int start, int argc, const char *argv[]) {
  for (int i = start; i < argc; i++) {
    if (IsHelpFlag(argv[i])) {
      return YES;
    }
  }
  return NO;
}

// Returns -1 if no extra args (proceed), 0 if --help was printed, or 2 on error.
static int CheckNoArgsCommand(const char *cmd, int argc, const char *argv[]) {
  if (HasHelpFlag(2, argc, argv)) {
    PrintCommandUsage(FindCommand(cmd));
    return 0;
  }
  if (argc <= 2) {
    return -1;
  }
  char helpCmd[64];
  snprintf(helpCmd, sizeof(helpCmd), "yknotch %s", cmd);
  return UsageError(helpCmd, "yknotch %s: unexpected argument: %s", cmd,
                    argv[2]);
}

int main(int argc, const char *argv[]) {
  signal(SIGPIPE, SIG_IGN);
  @autoreleasepool {
    if (argc < 2) {
      PrintUsage();
      return 0;
    }

    const char *cmd = argv[1];
    if (IsHelpFlag(cmd)) {
      PrintUsage();
      return 0;
    }
    if (strcmp(cmd, "help") == 0) {
      if (argc == 2) {
        PrintUsage();
        return 0;
      }
      if (HasHelpFlag(2, argc, argv)) {
        PrintCommandUsage(FindCommand("help"));
        return 0;
      }
      if (argc > 3) {
        return UsageError("yknotch help", "yknotch help: unexpected argument: %s",
                          argv[3]);
      }
      const CommandSpec *spec = FindCommand(argv[2]);
      if (!spec) {
        return UsageError("yknotch", "yknotch: unknown command: %s", argv[2]);
      }
      PrintCommandUsage(spec);
      return 0;
    }
    if (strcmp(cmd, "-V") == 0 || strcmp(cmd, "--version") == 0) {
      printf("yknotch %s\n", YKNOTCH_VERSION);
      return 0;
    }
    if (strcmp(cmd, "version") == 0) {
      int check = CheckNoArgsCommand("version", argc, argv);
      if (check >= 0) {
        return check;
      }
      printf("yknotch %s\n", YKNOTCH_VERSION);
      return 0;
    }
    if (strcmp(cmd, "completion") == 0) {
      if (HasHelpFlag(2, argc, argv)) {
        PrintCommandUsage(FindCommand("completion"));
        return 0;
      }
      if (argc < 3) {
        return UsageError(
            "yknotch completion",
            "yknotch completion: missing shell (expected bash, zsh, or fish)");
      }
      if (argc > 3) {
        return UsageError("yknotch completion",
                          "yknotch completion: unexpected argument: %s",
                          argv[3]);
      }
      if (strcmp(argv[2], "zsh") == 0) {
        PrintZshCompletion();
        return 0;
      }
      if (strcmp(argv[2], "bash") == 0) {
        PrintBashCompletion();
        return 0;
      }
      if (strcmp(argv[2], "fish") == 0) {
        PrintFishCompletion();
        return 0;
      }
      return UsageError("yknotch completion",
                        "yknotch completion: unsupported shell: %s (expected "
                        "bash, zsh, or fish)",
                        argv[2]);
    }
    if (strcmp(cmd, "status") == 0) {
      int check = CheckNoArgsCommand("status", argc, argv);
      if (check >= 0) {
        return check;
      }
      return CheckDaemonStatus();
    }
    if (strcmp(cmd, "doctor") == 0) {
      int check = CheckNoArgsCommand("doctor", argc, argv);
      if (check >= 0) {
        return check;
      }
      return RunDoctor(UseColor(stdout));
    }

    NS_VALID_UNTIL_END_OF_SCOPE AppDelegate *delegate =
        [[AppDelegate alloc] init];

    if (strcmp(cmd, "run") == 0) {
      if (HasHelpFlag(2, argc, argv)) {
        PrintCommandUsage(FindCommand("run"));
        return 0;
      }
      for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--silent") == 0) {
          delegate.hud.silent = YES;
        } else if (strcmp(argv[i], "--webauthn") == 0) {
          delegate.enableWebAuthn = YES;
        } else {
          return UsageError("yknotch run", "yknotch run: unknown option: %s",
                            argv[i]);
        }
      }

      pid_t existingPid = 0;
      int lockFd = AcquireDaemonLock(&existingPid);
      if (lockFd == -1) {
        if (existingPid > 0) {
          fprintf(stderr, "yknotch: already running (pid %ld)\n",
                  (long)existingPid);
        } else {
          fprintf(stderr, "yknotch: already running\n");
        }
        return 1;
      }
      if (lockFd < 0) {
        return 1;
      }
      delegate.lockFd = lockFd;
    } else if (strcmp(cmd, "preview") == 0) {
      if (HasHelpFlag(2, argc, argv)) {
        PrintCommandUsage(FindCommand("preview"));
        return 0;
      }
      delegate.previewMode = YES;
      delegate.previewDuration = 3.0;
      BOOL hasOutcome = NO;
      BOOL hasDuration = NO;

      for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--silent") == 0) {
          delegate.hud.silent = YES;
        } else if (argv[i][0] == '-') {
          return UsageError("yknotch preview",
                            "yknotch preview: unknown option: %s", argv[i]);
        } else if (!hasOutcome && (strcmp(argv[i], "confirm") == 0 ||
                                   strcmp(argv[i], "timeout") == 0)) {
          delegate.previewTimeout = (strcmp(argv[i], "timeout") == 0);
          hasOutcome = YES;
        } else if (!hasDuration) {
          char *end = NULL;
          double d = strtod(argv[i], &end);
          if (end == argv[i] || *end != '\0' || !isfinite(d) || d <= 0) {
            return UsageError(
                "yknotch preview",
                "yknotch preview: invalid argument: %s (expected confirm, "
                "timeout, or positive seconds)",
                argv[i]);
          }
          if (d > kMaxPreviewSeconds) {
            return UsageError(
                "yknotch preview",
                "yknotch preview: duration too large: %s (max %.0fs)",
                argv[i], kMaxPreviewSeconds);
          }
          delegate.previewDuration = d;
          hasDuration = YES;
        } else {
          return UsageError("yknotch preview",
                            "yknotch preview: unexpected argument: %s",
                            argv[i]);
        }
      }
    } else {
      return UsageError("yknotch", "yknotch: unknown command: %s", cmd);
    }

    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyProhibited];

    const int sigs[] = {SIGTERM, SIGINT};
    NSMutableArray *signalSources = [NSMutableArray arrayWithCapacity:2];
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) {
      signal(sigs[i], SIG_IGN);
      dispatch_source_t src = dispatch_source_create(
          DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)sigs[i], 0,
          dispatch_get_main_queue());
      dispatch_source_set_event_handler(src, ^{
        [app terminate:nil];
      });
      dispatch_resume(src);
      [signalSources addObject:src];
    }

    delegate.signalSources = signalSources;
    app.delegate = delegate;
    [app run];
  }
  return 0;
}
