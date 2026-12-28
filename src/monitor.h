#import "detector.h"
#import <sys/types.h>

@interface TouchMonitor : NSObject

@property(assign, nonatomic) BOOL webAuthn;
@property(copy, nonatomic) void (^onEvent)(TouchEvent event);
@property(copy, nonatomic) void (^onExit)(void);

- (BOOL)startWithError:(NSError **)error;
- (void)stop;

@end

int AcquireDaemonLock(pid_t *existingPid);
BOOL IsDaemonRunning(pid_t *pidOut);
int CheckDaemonStatus(void);
int RunDoctor(BOOL useColor);
