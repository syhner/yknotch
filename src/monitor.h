#import <Foundation/Foundation.h>
#import <sys/types.h>

@interface TouchMonitor : NSObject

@property(copy, nonatomic) void (^onHeartbeat)(void);
@property(copy, nonatomic) void (^onConfirm)(void);
@property(copy, nonatomic) void (^onTimeout)(void);
@property(copy, nonatomic) void (^onExit)(void);

- (BOOL)startWithError:(NSError **)error;
- (void)stop;

@end

int AcquireDaemonLock(pid_t *existingPid);
BOOL IsDaemonRunning(pid_t *pidOut);
int CheckDaemonStatus(void);
int RunDoctor(BOOL useColor);
