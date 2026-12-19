#import <Cocoa/Cocoa.h>

extern const CGFloat kEarRadius;
extern const CGFloat kBottomRadius;

typedef NS_ENUM(NSInteger, HUDState) {
  HUDStateHidden = 0,
  HUDStateWaiting,
  HUDStateEnding,
};

typedef NS_ENUM(NSInteger, HUDDismissMode) {
  HUDDismissQuiet = 0,
  HUDDismissConfirm,
  HUDDismissTimeout,
};

CGPathRef CreateNotchPath(CGFloat width, CGFloat height, CGFloat xOffset,
                          CGFloat earR, CGFloat bottomR);
BOOL AllSoundsAvailable(void);

@interface YubiKeyTouchHUD : NSObject

@property(assign, nonatomic) BOOL silent;
@property(readonly, assign, nonatomic) HUDState state;
@property(readonly, strong, nonatomic) NSPanel *panel;
@property(readonly, strong, nonatomic) NSView *rootView;
@property(readonly, assign, nonatomic) CGFloat currentTotalWidth;

- (void)setup;
- (void)configureNotchWithWidth:(CGFloat)notchWidth
                         height:(CGFloat)notchHeight
                         origin:(NSPoint)origin;
- (void)show;
- (void)showInNotchWithWidth:(CGFloat)notchWidth
                      height:(CGFloat)notchHeight
                      origin:(NSPoint)origin;
- (void)heartbeat;
- (void)dismissWithMode:(HUDDismissMode)mode
             completion:(void (^)(void))completion;

@end
