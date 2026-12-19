#import <AudioToolbox/AudioToolbox.h>
#import <Cocoa/Cocoa.h>
#import <CryptoTokenKit/CryptoTokenKit.h>
#import <QuartzCore/QuartzCore.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <mach-o/dyld.h>
#import <math.h>
#import <signal.h>
#import <stdarg.h>
#import <sys/file.h>
#import <unistd.h>

#ifndef YKNOTCH_VERSION
#define YKNOTCH_VERSION "0.3.0"
#endif

static const NSTimeInterval kFallbackHideDelay = 2.2;
static const NSTimeInterval kShowDuration = 0.24;
static const NSTimeInterval kConfirmDuration = 0.52;
static const NSTimeInterval kTimeoutDuration = 0.65;
static const NSTimeInterval kHideDuration = 0.18;

static NSString *ResolveSoundPath(NSString *filename) {
  NSFileManager *fm = [NSFileManager defaultManager];

#ifdef YKNOTCH_SOUNDS_DIR
  NSString *compiled = [@YKNOTCH_SOUNDS_DIR stringByAppendingPathComponent:filename];
  if ([fm fileExistsAtPath:compiled]) {
    return compiled;
  }
#endif

  uint32_t size = 0;
  _NSGetExecutablePath(NULL, &size);
  if (size > 0) {
    char *buf = malloc(size);
    if (buf && _NSGetExecutablePath(buf, &size) == 0) {
      NSString *exe = [[NSString stringWithUTF8String:buf]
          stringByResolvingSymlinksInPath];
      NSString *binDir = [exe stringByDeletingLastPathComponent];
      NSString *prefix = [binDir stringByDeletingLastPathComponent];
      NSString *sharePath = [[prefix stringByAppendingPathComponent:@"share/yknotch"]
          stringByAppendingPathComponent:filename];
      if ([fm fileExistsAtPath:sharePath]) {
        free(buf);
        return sharePath;
      }
      NSString *localPath = [[binDir stringByAppendingPathComponent:@"sounds"]
          stringByAppendingPathComponent:filename];
      if ([fm fileExistsAtPath:localPath]) {
        free(buf);
        return localPath;
      }
    }
    free(buf);
  }

  NSString *cwdPath = [@"sounds" stringByAppendingPathComponent:filename];
  if ([fm fileExistsAtPath:cwdPath]) {
    return cwdPath;
  }
  return nil;
}

static const CGFloat kEarRadius = 6.0;
static const CGFloat kBottomRadius = 11.0;
static const CGFloat kWingWidth = 42.0;
static const NSInteger kDotCount = 3;
static const CGFloat kDotSize = 4.5;
static const CGFloat kDotGap = 4.5;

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

static CATransform3D CenteredScaleTransform(CGSize size, CGFloat scale) {
  CGFloat cx = size.width / 2.0;
  CGFloat cy = size.height / 2.0;
  CATransform3D t = CATransform3DMakeTranslation(cx, cy, 0);
  t = CATransform3DScale(t, scale, scale, 1.0);
  t = CATransform3DTranslate(t, -cx, -cy, 0);
  return t;
}

static CGPathRef CreateNotchPath(CGFloat width, CGFloat height, CGFloat xOffset,
                                 CGFloat earR, CGFloat bottomR) {
  CGMutablePathRef path = CGPathCreateMutable();
  CGFloat left = xOffset;
  CGFloat right = xOffset + width;

  CGPathMoveToPoint(path, NULL, left, height);
  // Top-left concave ear
  CGPathAddArc(path, NULL, left, height - earR, earR, M_PI_2, 0, true);
  // Left edge
  CGPathAddLineToPoint(path, NULL, left + earR, bottomR);
  // Bottom-left convex corner
  CGPathAddArc(path, NULL, left + earR + bottomR, bottomR, bottomR, M_PI,
               3.0 * M_PI_2, false);
  // Bottom edge
  CGPathAddLineToPoint(path, NULL, right - earR - bottomR, 0);
  // Bottom-right convex corner
  CGPathAddArc(path, NULL, right - earR - bottomR, bottomR, bottomR,
               3.0 * M_PI_2, 0, false);
  // Right edge
  CGPathAddLineToPoint(path, NULL, right - earR, height - earR);
  // Top-right concave ear
  CGPathAddArc(path, NULL, right, height - earR, earR, M_PI, M_PI_2, true);
  CGPathCloseSubpath(path);
  return path;
}

@interface TouchHUDPanel : NSPanel
@end

@implementation TouchHUDPanel
- (BOOL)canBecomeKeyWindow {
  return NO;
}
- (BOOL)canBecomeMainWindow {
  return NO;
}
@end

@interface YubiKeyTouchHUD : NSObject <NSApplicationDelegate>
@property(strong, nonatomic) TouchHUDPanel *panel;
@property(strong, nonatomic) NSView *rootView;

// Notch-mode layers & views
@property(strong, nonatomic) NSView *notchContainer;
@property(strong, nonatomic) CAShapeLayer *notchShape;
@property(strong, nonatomic) NSImageView *leftIcon;
@property(strong, nonatomic) NSView *dotsContainer;
@property(strong, nonatomic) NSMutableArray<CALayer *> *dotLayers;
@property(strong, nonatomic) NSImageView *checkIcon;

// Non-notch fallback pill
@property(strong, nonatomic) NSView *pillView;
@property(strong, nonatomic) NSImageView *pillIcon;
@property(strong, nonatomic) NSTextField *pillLabel;
@property(strong, nonatomic) NSStackView *pillStack;

@property(strong, nonatomic) NSTimer *hideTimer;
@property(strong, nonatomic) NSTask *logTask;
@property(assign, nonatomic) HUDState state;
@property(assign, nonatomic) BOOL usingNotchMode;
@property(assign, nonatomic) CGFloat currentNotchWidth;
@property(assign, nonatomic) CGFloat currentTotalWidth;
@property(assign, nonatomic) CGFloat currentNotchHeight;
@property(assign, nonatomic) BOOL testMode;
@property(assign, nonatomic) BOOL testTimeout;
@property(assign, nonatomic) BOOL silent;
@property(assign, nonatomic) NSTimeInterval testDuration;
@property(assign, nonatomic) NSUInteger animationToken;
@property(assign, nonatomic) SystemSoundID promptSoundID;
@property(assign, nonatomic) SystemSoundID confirmSoundID;
@property(assign, nonatomic) SystemSoundID timeoutSoundID;
@end

@implementation YubiKeyTouchHUD

- (NSColor *)accentColor {
  return [NSColor colorWithRed:0.19 green:0.82 blue:0.35 alpha:1.0];
}

- (NSColor *)timeoutColor {
  return [NSColor colorWithRed:1.0 green:0.27 blue:0.23 alpha:1.0];
}

- (NSScreen *)targetScreen {
  NSPoint mouse = [NSEvent mouseLocation];
  for (NSScreen *screen in [NSScreen screens]) {
    if (NSPointInRect(mouse, screen.frame)) {
      return screen;
    }
  }
  return [NSScreen mainScreen] ?: [[NSScreen screens] firstObject];
}

- (NSImage *)touchSymbolWithSize:(CGFloat)size {
  NSImage *symbol = [NSImage imageWithSystemSymbolName:@"touchid"
                              accessibilityDescription:@"Touch YubiKey"];
  NSImageSymbolConfiguration *cfg =
      [NSImageSymbolConfiguration configurationWithPointSize:size
                                                      weight:NSFontWeightMedium];
  return [symbol imageWithSymbolConfiguration:cfg];
}

- (NSImage *)checkmarkSymbolWithSize:(CGFloat)size {
  NSImage *symbol = [NSImage imageWithSystemSymbolName:@"checkmark"
                              accessibilityDescription:@"YubiKey Touched"];
  NSImageSymbolConfiguration *cfg =
      [NSImageSymbolConfiguration configurationWithPointSize:size
                                                      weight:NSFontWeightBold];
  return [symbol imageWithSymbolConfiguration:cfg];
}

- (NSImage *)timeoutSymbolWithSize:(CGFloat)size {
  NSImage *symbol = [NSImage imageWithSystemSymbolName:@"xmark"
                              accessibilityDescription:@"YubiKey Touch Timed Out"];
  NSImageSymbolConfiguration *cfg =
      [NSImageSymbolConfiguration configurationWithPointSize:size
                                                      weight:NSFontWeightBold];
  return [symbol imageWithSymbolConfiguration:cfg];
}

- (void)setupPanel {
  self.panel = [[TouchHUDPanel alloc]
      initWithContentRect:NSMakeRect(0, 0, 300, 38)
                styleMask:NSWindowStyleMaskBorderless |
                          NSWindowStyleMaskNonactivatingPanel
                  backing:NSBackingStoreBuffered
                    defer:NO];
  self.panel.level = NSStatusWindowLevel + 1;
  self.panel.backgroundColor = [NSColor clearColor];
  self.panel.opaque = NO;
  self.panel.hasShadow = NO;
  self.panel.ignoresMouseEvents = YES;
  self.panel.hidesOnDeactivate = NO;
  self.panel.collectionBehavior =
      NSWindowCollectionBehaviorCanJoinAllSpaces |
      NSWindowCollectionBehaviorFullScreenAuxiliary |
      NSWindowCollectionBehaviorStationary |
      NSWindowCollectionBehaviorIgnoresCycle;

  self.rootView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 38)];
  self.rootView.wantsLayer = YES;
  self.panel.contentView = self.rootView;

  // Notch mode elements
  self.notchContainer = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 38)];
  self.notchContainer.wantsLayer = YES;
  self.notchContainer.layer.backgroundColor = [NSColor blackColor].CGColor;
  self.notchShape = [CAShapeLayer layer];
  self.notchShape.fillColor = [NSColor blackColor].CGColor;
  self.notchContainer.layer.mask = self.notchShape;
  [self.rootView addSubview:self.notchContainer];

  self.leftIcon = [NSImageView imageViewWithImage:[self touchSymbolWithSize:15]];
  self.leftIcon.contentTintColor = [self accentColor];
  self.leftIcon.wantsLayer = YES;
  [self.notchContainer addSubview:self.leftIcon];

  self.dotsContainer = [[NSView alloc] initWithFrame:NSZeroRect];
  self.dotsContainer.wantsLayer = YES;
  [self.notchContainer addSubview:self.dotsContainer];

  self.dotLayers = [NSMutableArray arrayWithCapacity:kDotCount];
  for (NSInteger i = 0; i < kDotCount; i++) {
    CALayer *dot = [CALayer layer];
    dot.backgroundColor = [self accentColor].CGColor;
    dot.cornerRadius = kDotSize / 2.0;
    dot.frame = CGRectMake(i * (kDotSize + kDotGap), 0, kDotSize, kDotSize);
    [self.dotsContainer.layer addSublayer:dot];
    [self.dotLayers addObject:dot];
  }

  self.checkIcon =
      [NSImageView imageViewWithImage:[self checkmarkSymbolWithSize:13]];
  self.checkIcon.contentTintColor = [self accentColor];
  self.checkIcon.wantsLayer = YES;
  self.checkIcon.alphaValue = 0.0;
  [self.notchContainer addSubview:self.checkIcon];

  // Non-notch fallback pill elements
  self.pillView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 196, 36)];
  self.pillView.wantsLayer = YES;
  self.pillView.layer.backgroundColor =
      [NSColor colorWithWhite:0.08 alpha:0.92].CGColor;
  self.pillView.layer.cornerRadius = 18.0;
  self.pillView.layer.borderWidth = 1.0;
  self.pillView.layer.borderColor =
      [NSColor colorWithWhite:1.0 alpha:0.14].CGColor;
  [self.rootView addSubview:self.pillView];

  self.pillIcon = [NSImageView imageViewWithImage:[self touchSymbolWithSize:15]];
  self.pillIcon.contentTintColor = [self accentColor];
  self.pillIcon.wantsLayer = YES;

  self.pillLabel = [NSTextField labelWithString:@"Touch YubiKey"];
  self.pillLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
  self.pillLabel.textColor = [NSColor colorWithWhite:1.0 alpha:0.95];

  self.pillStack =
      [NSStackView stackViewWithViews:@[ self.pillIcon, self.pillLabel ]];
  self.pillStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
  self.pillStack.alignment = NSLayoutAttributeCenterY;
  self.pillStack.spacing = 8.0;
  [self.pillView addSubview:self.pillStack];

  if (!self.silent) {
    NSString *promptPath = ResolveSoundPath(@"prompt.wav");
    if (promptPath) {
      AudioServicesCreateSystemSoundID(
          (__bridge CFURLRef)[NSURL fileURLWithPath:promptPath],
          &_promptSoundID);
    }

    NSString *confirmPath = ResolveSoundPath(@"confirm.wav");
    if (confirmPath) {
      AudioServicesCreateSystemSoundID(
          (__bridge CFURLRef)[NSURL fileURLWithPath:confirmPath],
          &_confirmSoundID);
    }

    NSString *timeoutPath = ResolveSoundPath(@"timeout.wav");
    if (timeoutPath) {
      AudioServicesCreateSystemSoundID(
          (__bridge CFURLRef)[NSURL fileURLWithPath:timeoutPath],
          &_timeoutSoundID);
    }
  }
}

- (void)resetNotchElementsForWaiting {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  [self.leftIcon.layer removeAllAnimations];
  self.leftIcon.contentTintColor = [self accentColor];
  self.leftIcon.layer.opacity = 1.0;
  self.leftIcon.layer.transform = CATransform3DIdentity;
  self.leftIcon.layer.shadowOpacity = 0.0;

  [self.checkIcon.layer removeAllAnimations];
  self.checkIcon.image = [self checkmarkSymbolWithSize:13];
  self.checkIcon.contentTintColor = [self accentColor];
  self.checkIcon.layer.transform = CATransform3DIdentity;
  self.checkIcon.alphaValue = 0.0;

  for (NSInteger i = 0; i < (NSInteger)self.dotLayers.count; i++) {
    CALayer *dot = self.dotLayers[i];
    [dot removeAllAnimations];
    dot.opacity = 1.0;
    dot.transform = CATransform3DIdentity;
    dot.frame = CGRectMake(i * (kDotSize + kDotGap), 0, kDotSize, kDotSize);
  }
  [CATransaction commit];
}

- (void)startAnimations {
  if (self.usingNotchMode) {
    [self resetNotchElementsForWaiting];

    CABasicAnimation *pulse =
        [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @1.0;
    pulse.toValue = @0.38;
    pulse.duration = 0.68;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    pulse.timingFunction = [CAMediaTimingFunction
        functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.leftIcon.layer addAnimation:pulse forKey:@"pulse"];

    CFTimeInterval now = CACurrentMediaTime();
    for (NSInteger i = 0; i < (NSInteger)self.dotLayers.count; i++) {
      CALayer *dot = self.dotLayers[i];

      CABasicAnimation *dotOpacity =
          [CABasicAnimation animationWithKeyPath:@"opacity"];
      dotOpacity.fromValue = @0.22;
      dotOpacity.toValue = @1.0;

      CABasicAnimation *dotScale =
          [CABasicAnimation animationWithKeyPath:@"transform.scale"];
      dotScale.fromValue = @0.85;
      dotScale.toValue = @1.12;

      CAAnimationGroup *group = [CAAnimationGroup animation];
      group.animations = @[ dotOpacity, dotScale ];
      group.duration = 0.52;
      group.autoreverses = YES;
      group.repeatCount = HUGE_VALF;
      group.beginTime = now + i * 0.14;
      group.timingFunction = [CAMediaTimingFunction
          functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      [dot addAnimation:group forKey:@"wave"];
    }
  } else {
    self.pillIcon.image = [self touchSymbolWithSize:15];
    self.pillIcon.contentTintColor = [self accentColor];
    self.pillLabel.stringValue = @"Touch YubiKey";
    CABasicAnimation *pulse =
        [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @1.0;
    pulse.toValue = @0.3;
    pulse.duration = 0.65;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    pulse.timingFunction = [CAMediaTimingFunction
        functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.pillIcon.layer addAnimation:pulse forKey:@"pulse"];
  }
}

- (void)stopAnimations {
  [self.leftIcon.layer removeAllAnimations];
  [self.checkIcon.layer removeAllAnimations];
  for (CALayer *dot in self.dotLayers) {
    [dot removeAllAnimations];
  }
  [self.pillIcon.layer removeAllAnimations];
}

- (void)configureForScreen:(NSScreen *)screen {
  NSRect sf = screen.frame;
  BOOL hasNotch = NO;
  CGFloat notchHeight = 0;
  CGFloat notchWidth = 200.0;

  if (@available(macOS 12.0, *)) {
    notchHeight = screen.safeAreaInsets.top;
    if (notchHeight > 0) {
      hasNotch = YES;
      NSRect leftArea = screen.auxiliaryTopLeftArea;
      NSRect rightArea = screen.auxiliaryTopRightArea;
      if (!NSIsEmptyRect(leftArea) && !NSIsEmptyRect(rightArea)) {
        notchWidth = NSMinX(rightArea) - NSMaxX(leftArea);
      }
    }
  }

  self.usingNotchMode = hasNotch;

  if (hasNotch) {
    CGFloat totalWidth = notchWidth + 2.0 * (kWingWidth + kEarRadius);
    CGFloat x = round(NSMidX(sf) - totalWidth / 2.0);
    CGFloat y = NSMaxY(sf) - notchHeight;

    self.currentNotchWidth = notchWidth;
    self.currentTotalWidth = totalWidth;
    self.currentNotchHeight = notchHeight;

    self.panel.hasShadow = NO;
    [self.panel setFrame:NSMakeRect(x, y, totalWidth, notchHeight) display:NO];
    self.rootView.frame = NSMakeRect(0, 0, totalWidth, notchHeight);
    self.notchContainer.frame = NSMakeRect(0, 0, totalWidth, notchHeight);
    self.notchShape.frame = CGRectMake(0, 0, totalWidth, notchHeight);

    self.notchContainer.hidden = NO;
    self.pillView.hidden = YES;

    // Position left icon centered in the left wing
    NSSize iconSize = NSMakeSize(20, 20);
    CGFloat leftWingCenterX = kEarRadius + kWingWidth / 2.0;
    self.leftIcon.frame = NSMakeRect(
        round(leftWingCenterX - iconSize.width / 2.0),
        round((notchHeight - iconSize.height) / 2.0),
        iconSize.width,
        iconSize.height);

    // Position right 3 dots and confirm checkmark centered in the right wing
    CGFloat dotsWidth = kDotCount * kDotSize + (kDotCount - 1) * kDotGap;
    CGFloat rightWingCenterX = totalWidth - kEarRadius - kWingWidth / 2.0;
    self.dotsContainer.frame = NSMakeRect(
        round(rightWingCenterX - dotsWidth / 2.0),
        round((notchHeight - kDotSize) / 2.0),
        dotsWidth,
        kDotSize);

    NSSize checkSize = NSMakeSize(18, 18);
    self.checkIcon.frame = NSMakeRect(
        round(rightWingCenterX - checkSize.width / 2.0),
        round((notchHeight - checkSize.height) / 2.0),
        checkSize.width,
        checkSize.height);
  } else {
    CGFloat width = 196.0;
    CGFloat height = 36.0;
    CGFloat x = round(NSMidX(sf) - width / 2.0);
    CGFloat y = NSMaxY(screen.visibleFrame) - height - 10.0;

    self.panel.hasShadow = YES;
    [self.panel setFrame:NSMakeRect(x, y, width, height) display:NO];
    self.rootView.frame = NSMakeRect(0, 0, width, height);
    self.pillView.frame = NSMakeRect(0, 0, width, height);

    self.notchContainer.hidden = YES;
    self.pillView.hidden = NO;

    [self.pillStack layoutSubtreeIfNeeded];
    NSSize stackSize = self.pillStack.fittingSize;
    self.pillStack.frame = NSMakeRect(
        round((width - stackSize.width) / 2.0),
        round((height - stackSize.height) / 2.0),
        stackSize.width,
        stackSize.height);
  }
}

- (void)showHUD {
  if (self.state == HUDStateWaiting) {
    return;
  }

  BOOL wasEnding = (self.state == HUDStateEnding);
  self.state = HUDStateWaiting;
  self.animationToken++;

  if (wasEnding) {
    if (self.promptSoundID != 0) {
      AudioServicesPlaySystemSound(self.promptSoundID);
    }
    [self startAnimations];
    self.leftIcon.alphaValue = 1.0;
    self.dotsContainer.alphaValue = 1.0;
    if (self.usingNotchMode) {
      CGPathRef expandedPath = CreateNotchPath(
          self.currentTotalWidth, self.currentNotchHeight, 0, kEarRadius, kBottomRadius);
      CGPathRef dippedPath = CreateNotchPath(
          self.currentTotalWidth - 16.0, self.currentNotchHeight, 8.0, kEarRadius, kBottomRadius);
      CAKeyframeAnimation *bump = [CAKeyframeAnimation animationWithKeyPath:@"path"];
      bump.values = @[
        (__bridge id)expandedPath,
        (__bridge id)dippedPath,
        (__bridge id)expandedPath,
      ];
      bump.keyTimes = @[ @0.0, @0.35, @1.0 ];
      bump.duration = 0.24;
      bump.timingFunction =
          [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      self.notchShape.path = expandedPath;
      [self.notchShape addAnimation:bump forKey:@"retrigger"];
      CGPathRelease(expandedPath);
      CGPathRelease(dippedPath);
    } else {
      CABasicAnimation *bump = [CABasicAnimation animationWithKeyPath:@"transform"];
      bump.fromValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
      bump.toValue = [NSValue
          valueWithCATransform3D:CenteredScaleTransform(
                                     self.pillView.layer.bounds.size, 0.96)];
      bump.duration = 0.12;
      bump.autoreverses = YES;
      bump.timingFunction =
          [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      [self.pillView.layer addAnimation:bump forKey:@"retrigger"];
    }
    return;
  }

  NSScreen *screen = [self targetScreen];
  if (!screen) {
    self.state = HUDStateHidden;
    return;
  }

  [self configureForScreen:screen];

  if (self.promptSoundID != 0) {
    AudioServicesPlaySystemSound(self.promptSoundID);
  }

  if (self.usingNotchMode) {
    CGFloat collapsedW = self.currentNotchWidth + 2.0 * kEarRadius;
    CGFloat collapsedX = (self.currentTotalWidth - collapsedW) / 2.0;
    CGPathRef collapsedPath = CreateNotchPath(
        collapsedW, self.currentNotchHeight, collapsedX, kEarRadius, kBottomRadius);
    CGPathRef expandedPath = CreateNotchPath(
        self.currentTotalWidth, self.currentNotchHeight, 0, kEarRadius, kBottomRadius);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.notchShape.path = collapsedPath;
    self.leftIcon.alphaValue = 0.0;
    self.dotsContainer.alphaValue = 0.0;
    self.checkIcon.alphaValue = 0.0;
    self.panel.alphaValue = 1.0;
    [CATransaction commit];

    [self.panel orderFrontRegardless];
    [self startAnimations];

    CABasicAnimation *pathAnim = [CABasicAnimation animationWithKeyPath:@"path"];
    pathAnim.fromValue = (__bridge id)collapsedPath;
    pathAnim.toValue = (__bridge id)expandedPath;
    pathAnim.duration = kShowDuration;
    pathAnim.timingFunction =
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    self.notchShape.path = expandedPath;
    [self.notchShape addAnimation:pathAnim forKey:@"expand"];

    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext *ctx) {
          ctx.duration = kShowDuration;
          ctx.timingFunction = [CAMediaTimingFunction
              functionWithName:kCAMediaTimingFunctionEaseOut];
          [[self.leftIcon animator] setAlphaValue:1.0];
          [[self.dotsContainer animator] setAlphaValue:1.0];
        }
        completionHandler:nil];

    CGPathRelease(collapsedPath);
    CGPathRelease(expandedPath);
  } else {
    NSRect target = self.panel.frame;
    NSRect hidden = NSOffsetRect(target, 0, 12.0);
    [self.panel setFrame:hidden display:NO];
    self.panel.alphaValue = 0.0;
    [self.panel orderFrontRegardless];
    [self startAnimations];

    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext *ctx) {
          ctx.duration = kShowDuration;
          ctx.timingFunction = [CAMediaTimingFunction
              functionWithName:kCAMediaTimingFunctionEaseOut];
          [[self.panel animator] setFrame:target display:YES];
          [[self.panel animator] setAlphaValue:1.0];
        }
        completionHandler:nil];
  }
}

- (void)playEndAnimation:(HUDDismissMode)mode {
  [self stopAnimations];

  BOOL isTimeout = (mode == HUDDismissTimeout);
  SystemSoundID soundID = isTimeout ? self.timeoutSoundID : self.confirmSoundID;
  if (soundID != 0) {
    AudioServicesPlaySystemSound(soundID);
  }

  if (self.usingNotchMode) {
    // Collapse the 3 dots into center and fade out
    CGFloat centerX = NSWidth(self.dotsContainer.bounds) / 2.0;
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.18];
    [CATransaction setAnimationTimingFunction:
                       [CAMediaTimingFunction
                           functionWithName:kCAMediaTimingFunctionEaseIn]];
    for (CALayer *dot in self.dotLayers) {
      dot.position = CGPointMake(centerX, dot.position.y);
      dot.transform = CATransform3DMakeScale(0.3, 0.3, 1.0);
      dot.opacity = 0.0;
    }
    [CATransaction commit];

    NSColor *tint = isTimeout ? [self timeoutColor] : [self accentColor];
    CALayer *leftLayer = self.leftIcon.layer;
    self.leftIcon.contentTintColor = tint;
    leftLayer.opacity = isTimeout ? 0.85 : 1.0;
    leftLayer.shadowColor = tint.CGColor;
    leftLayer.shadowOffset = CGSizeZero;
    leftLayer.shadowRadius = 5.0;
    leftLayer.shadowOpacity = isTimeout ? 0.65 : 0.8;

    if (!isTimeout) {
      CABasicAnimation *leftBump =
          [CABasicAnimation animationWithKeyPath:@"transform"];
      leftBump.fromValue =
          [NSValue valueWithCATransform3D:CATransform3DIdentity];
      leftBump.toValue =
          [NSValue valueWithCATransform3D:CenteredScaleTransform(
                                              leftLayer.bounds.size, 1.12)];
      leftBump.duration = 0.16;
      leftBump.autoreverses = YES;
      leftBump.timingFunction = [CAMediaTimingFunction
          functionWithName:kCAMediaTimingFunctionEaseOut];
      [leftLayer addAnimation:leftBump forKey:@"confirmBump"];
    }

    // Pop the checkmark (or red xmark) in at the right wing center
    CALayer *checkLayer = self.checkIcon.layer;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.checkIcon.image = isTimeout ? [self timeoutSymbolWithSize:12]
                                     : [self checkmarkSymbolWithSize:13];
    self.checkIcon.contentTintColor = tint;
    self.checkIcon.alphaValue = 1.0;
    checkLayer.transform = CATransform3DIdentity;
    [CATransaction commit];

    CASpringAnimation *checkScale =
        [CASpringAnimation animationWithKeyPath:@"transform"];
    checkScale.fromValue =
        [NSValue valueWithCATransform3D:CenteredScaleTransform(
                                            checkLayer.bounds.size, 0.35)];
    checkScale.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
    checkScale.damping = 14.0;
    checkScale.stiffness = 280.0;
    checkScale.mass = 0.8;
    checkScale.duration = checkScale.settlingDuration;

    CABasicAnimation *checkFade =
        [CABasicAnimation animationWithKeyPath:@"opacity"];
    checkFade.fromValue = @0.0;
    checkFade.toValue = @1.0;
    checkFade.duration = 0.16;

    [checkLayer addAnimation:checkScale forKey:@"endScale"];
    [checkLayer addAnimation:checkFade forKey:@"endFade"];

    if (isTimeout) {
      CAKeyframeAnimation *shake =
          [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
      shake.values = @[ @0, @(-3.0), @(3.0), @(-2.0), @(2.0), @0 ];
      shake.duration = 0.28;
      shake.beginTime = CACurrentMediaTime() + 0.06;
      shake.timingFunction = [CAMediaTimingFunction
          functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      [checkLayer addAnimation:shake forKey:@"timeoutShake"];
    }
  } else {
    self.pillIcon.image = isTimeout ? [self timeoutSymbolWithSize:15]
                                    : [self checkmarkSymbolWithSize:15];
    self.pillIcon.contentTintColor =
        isTimeout ? [self timeoutColor] : [self accentColor];
    self.pillIcon.layer.opacity = 1.0;
    self.pillLabel.stringValue =
        isTimeout ? @"Touch Timed Out" : @"YubiKey Touched";
  }
}

- (void)collapseHUDWithToken:(NSUInteger)token
                  completion:(void (^)(void))completion {
  if (self.animationToken != token || self.state == HUDStateHidden) {
    return;
  }
  self.state = HUDStateHidden;

  if (self.usingNotchMode) {
    CGFloat collapsedW = self.currentNotchWidth + 2.0 * kEarRadius;
    CGFloat collapsedX = (self.currentTotalWidth - collapsedW) / 2.0;
    CGPathRef expandedPath = CreateNotchPath(
        self.currentTotalWidth, self.currentNotchHeight, 0, kEarRadius, kBottomRadius);
    CGPathRef collapsedPath = CreateNotchPath(
        collapsedW, self.currentNotchHeight, collapsedX, kEarRadius, kBottomRadius);

    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
      if (self.animationToken == token && self.state == HUDStateHidden) {
        [self stopAnimations];
        [self.panel orderOut:nil];
      }
      if (completion) {
        completion();
      }
    }];

    CABasicAnimation *pathAnim = [CABasicAnimation animationWithKeyPath:@"path"];
    pathAnim.fromValue = (__bridge id)expandedPath;
    pathAnim.toValue = (__bridge id)collapsedPath;
    pathAnim.duration = kHideDuration;
    pathAnim.timingFunction =
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
    self.notchShape.path = collapsedPath;
    [self.notchShape addAnimation:pathAnim forKey:@"collapse"];
    [CATransaction commit];

    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext *ctx) {
          ctx.duration = kHideDuration * 0.7;
          ctx.timingFunction = [CAMediaTimingFunction
              functionWithName:kCAMediaTimingFunctionEaseIn];
          [[self.leftIcon animator] setAlphaValue:0.0];
          [[self.dotsContainer animator] setAlphaValue:0.0];
          [[self.checkIcon animator] setAlphaValue:0.0];
        }
        completionHandler:nil];

    CGPathRelease(expandedPath);
    CGPathRelease(collapsedPath);
  } else {
    NSRect hidden = NSOffsetRect(self.panel.frame, 0, 12.0);
    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext *ctx) {
          ctx.duration = kHideDuration;
          ctx.timingFunction = [CAMediaTimingFunction
              functionWithName:kCAMediaTimingFunctionEaseIn];
          [[self.panel animator] setFrame:hidden display:YES];
          [[self.panel animator] setAlphaValue:0.0];
        }
        completionHandler:^{
          if (self.animationToken == token && self.state == HUDStateHidden) {
            [self stopAnimations];
            [self.panel orderOut:nil];
          }
          if (completion) {
            completion();
          }
        }];
  }
}

- (void)dismissWithMode:(HUDDismissMode)mode
             completion:(void (^)(void))completion {
  if (self.state != HUDStateWaiting) {
    if (completion) {
      completion();
    }
    return;
  }

  NSUInteger token = ++self.animationToken;
  if (mode == HUDDismissQuiet) {
    [self collapseHUDWithToken:token completion:completion];
    return;
  }

  self.state = HUDStateEnding;
  [self playEndAnimation:mode];

  NSTimeInterval hold =
      (mode == HUDDismissTimeout) ? kTimeoutDuration : kConfirmDuration;
  dispatch_after(
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)),
      dispatch_get_main_queue(), ^{
        [self collapseHUDWithToken:token completion:completion];
      });
}

- (void)heartbeat {
  [self.hideTimer invalidate];
  [self showHUD];
  self.hideTimer =
      [NSTimer scheduledTimerWithTimeInterval:kFallbackHideDelay
                                      repeats:NO
                                        block:^(NSTimer *t) {
                                          (void)t;
                                          [self dismissWithMode:HUDDismissQuiet
                                                     completion:nil];
                                        }];
}

- (void)handleLogMessage:(NSString *)message {
  if ([message isEqualToString:@"Time extension received"]) {
    [self heartbeat];
  } else if ([message hasPrefix:@"received "]) {
    if (self.state == HUDStateWaiting) {
      [self.hideTimer invalidate];
      // OpenPGP error APDU (e.g. 69 85 touch timeout) has only 2 status bytes
      BOOL isErrorOnly = [message containsString:@"dwLength: 2 "];
      [self dismissWithMode:(isErrorOnly ? HUDDismissTimeout
                                         : HUDDismissConfirm)
                 completion:nil];
    }
  } else if ([message hasPrefix:@"Reached 'Receive message' timeout"]) {
    if (self.state == HUDStateWaiting) {
      [self.hideTimer invalidate];
      [self dismissWithMode:HUDDismissTimeout completion:nil];
    }
  }
}

- (void)startLogStream {
  NSPipe *pipe = [NSPipe pipe];
  self.logTask = [[NSTask alloc] init];
  self.logTask.executableURL = [NSURL fileURLWithPath:@"/usr/bin/log"];
  NSString *predicate =
      @"process == \"usbsmartcardreaderd\" AND ("
      @"eventMessage == \"Time extension received\" OR "
      @"eventMessage BEGINSWITH \"received \" OR "
      @"eventMessage BEGINSWITH \"Reached 'Receive message' timeout\")";
  self.logTask.arguments = @[
    @"stream",
    @"--level",
    @"debug",
    @"--style",
    @"ndjson",
    @"--predicate",
    predicate
  ];
  self.logTask.standardOutput = pipe;
  self.logTask.standardError = [NSFileHandle fileHandleWithNullDevice];

  NSError *error = nil;
  if (![self.logTask launchAndReturnError:&error]) {
    fprintf(stderr, "yknotch: failed to launch log stream: %s\n",
            error.localizedDescription.UTF8String);
    exit(1);
  }

  int fd = dup(pipe.fileHandleForReading.fileDescriptor);
  [pipe.fileHandleForReading closeFile];

  dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
    FILE *fp = fdopen(fd, "r");
    if (!fp) {
      close(fd);
      dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp terminate:nil];
      });
      return;
    }

    char buf[4096];
    while (fgets(buf, sizeof(buf), fp) != NULL) {
      if (buf[0] != '{') {
        continue;
      }
      @autoreleasepool {
        NSData *data = [NSData dataWithBytes:buf length:strlen(buf)];
        NSDictionary *json =
            [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([json isKindOfClass:[NSDictionary class]]) {
          NSString *msg = json[@"eventMessage"];
          if ([msg isKindOfClass:[NSString class]]) {
            dispatch_async(dispatch_get_main_queue(), ^{
              [self handleLogMessage:msg];
            });
          }
        }
      }
    }

    fclose(fp);
    dispatch_async(dispatch_get_main_queue(), ^{
      [NSApp terminate:nil];
    });
  });
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
  [self setupPanel];

  if (self.testMode) {
    [self showHUD];
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)(self.testDuration * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
          [self dismissWithMode:(self.testTimeout ? HUDDismissTimeout
                                                  : HUDDismissConfirm)
                     completion:^{
                       [NSApp terminate:nil];
                     }];
        });
  } else {
    [self startLogStream];
  }
}

- (void)applicationWillTerminate:(NSNotification *)notification {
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

static int AcquireDaemonLock(pid_t *existingPid) {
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

static BOOL IsDaemonRunning(pid_t *pidOut) {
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

static int CheckDaemonStatus(void) {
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

typedef struct {
  const char *shortFlag;
  const char *longFlag;
  const char *description;
} OptionSpec;

typedef struct {
  const char *name;
  const char *args;
  const char *description;
  const OptionSpec *options;
  size_t optionCount;
} CommandSpec;

static const OptionSpec kGlobalOptions[] = {
    {"-h", "--help", "Print this help and exit"},
    {"-V", "--version", "Print version and exit"},
};

static const OptionSpec kRunOptions[] = {
    {NULL, "--silent", "Disable sound effects"},
};

static const OptionSpec kPreviewOptions[] = {
    {NULL, "--silent", "Disable sound effects"},
};

static const CommandSpec kCommands[] = {
    {"run", NULL, "Listen for YubiKey touch prompts", kRunOptions,
     sizeof(kRunOptions) / sizeof(kRunOptions[0])},
    {"preview", "[confirm|timeout]",
     "Preview the notch HUD animation (default confirm, 3s)", kPreviewOptions,
     sizeof(kPreviewOptions) / sizeof(kPreviewOptions[0])},
    {"status", NULL, "Check if yknotch is running", NULL, 0},
    {"doctor", NULL, "Check daemon, smartcard, and log stream health", NULL, 0},
    {"completion", "<bash|zsh|fish>", "Generate shell completion script", NULL,
     0},
    {"version", NULL, "Print version and exit", NULL, 0},
    {"help", "[command]", "Print help and exit", NULL, 0},
};

static const size_t kCommandCount = sizeof(kCommands) / sizeof(kCommands[0]);
static const size_t kGlobalOptionCount =
    sizeof(kGlobalOptions) / sizeof(kGlobalOptions[0]);

static BOOL UseColor(FILE *stream) {
  if (!isatty(fileno(stream))) {
    return NO;
  }
  const char *noColor = getenv("NO_COLOR");
  if (noColor && noColor[0] != '\0') {
    return NO;
  }
  const char *term = getenv("TERM");
  if (term && strcmp(term, "dumb") == 0) {
    return NO;
  }
  return YES;
}

static int RunDoctor(void) {
  BOOL color = UseColor(stdout);
  const char *ok = color ? "\033[32m✓\033[0m" : "[ok]";
  const char *warn = color ? "\033[33m!\033[0m" : "[warn]";
  const char *fail = color ? "\033[31m✗\033[0m" : "[fail]";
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
    printf("%s daemon: not running (start with 'yknotch run' or your service manager)\n",
           warn);
  }

  // 2. Smartcard (CCID)
  TKSmartCardSlotManager *mgr = [TKSmartCardSlotManager defaultManager];
  NSArray<NSString *> *slots = mgr.slotNames;
  if (slots.count > 0) {
    NSString *joined = [slots componentsJoinedByString:@", "];
    printf("%s smartcard: %s\n", ok, joined.UTF8String);
  } else {
    printf("%s smartcard: no CCID reader detected (plug in your YubiKey)\n",
           warn);
  }

  // 3. Log stream
  NSTask *task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/log"];
  task.arguments = @[
    @"stream",
    @"--level",
    @"debug",
    @"--style",
    @"ndjson",
    @"--predicate",
    @"process == \"usbsmartcardreaderd\""
  ];
  task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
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
  BOOL hasPrompt = ResolveSoundPath(@"prompt.wav") != nil;
  BOOL hasConfirm = ResolveSoundPath(@"confirm.wav") != nil;
  BOOL hasTimeout = ResolveSoundPath(@"timeout.wav") != nil;
  if (hasPrompt && hasConfirm && hasTimeout) {
    printf("%s sounds: found\n", ok);
  } else {
    printf("%s sounds: missing audio files (HUD will run silently)\n", warn);
  }

  return failed ? 1 : 0;
}

static const CommandSpec *FindCommand(const char *name) {
  for (size_t i = 0; i < kCommandCount; i++) {
    if (strcmp(kCommands[i].name, name) == 0) {
      return &kCommands[i];
    }
  }
  return NULL;
}

static void PrintOptionLine(const OptionSpec *opt, BOOL color) {
  const char *c = color ? "\033[36m" : "";
  const char *r = color ? "\033[0m" : "";
  char label[48];
  if (opt->shortFlag) {
    snprintf(label, sizeof(label), "%s, %s", opt->shortFlag, opt->longFlag);
  } else {
    snprintf(label, sizeof(label), "%s", opt->longFlag);
  }
  printf("  %s%-28s%s %s\n", c, label, r, opt->description);
}

static void PrintUsage(void) {
  BOOL color = UseColor(stdout);
  const char *b = color ? "\033[1m" : "";
  const char *d = color ? "\033[2m" : "";
  const char *c = color ? "\033[36m" : "";
  const char *r = color ? "\033[0m" : "";

  printf("%sUsage:%s %syknotch%s %s<command> [options]%s\n\n%sCommands:%s\n", b,
         r, c, r, d, r, b, r);
  for (size_t i = 0; i < kCommandCount; i++) {
    printf("  %s%-10s%s %s%-17s%s %s\n", c, kCommands[i].name, r, d,
           kCommands[i].args ? kCommands[i].args : "", r,
           kCommands[i].description);
  }
  printf("\n%sOptions:%s\n", b, r);
  for (size_t i = 0; i < kGlobalOptionCount; i++) {
    PrintOptionLine(&kGlobalOptions[i], color);
  }
  printf("\n%sRun 'yknotch <command> --help' for command options.%s\n", d, r);
}

static void PrintCommandUsage(const CommandSpec *spec) {
  BOOL color = UseColor(stdout);
  const char *b = color ? "\033[1m" : "";
  const char *d = color ? "\033[2m" : "";
  const char *c = color ? "\033[36m" : "";
  const char *r = color ? "\033[0m" : "";

  printf("%sUsage:%s %syknotch %s%s", b, r, c, spec->name, r);
  if (spec->optionCount > 0) {
    printf(" %s[options]%s", d, r);
  }
  if (spec->args) {
    printf(" %s%s%s", d, spec->args, r);
  }
  if (strcmp(spec->name, "preview") == 0) {
    printf(" %s[seconds]%s", d, r);
  }
  printf("\n\n%s.\n", spec->description);
  if (spec->optionCount > 0) {
    printf("\n%sOptions:%s\n", b, r);
    for (size_t i = 0; i < spec->optionCount; i++) {
      PrintOptionLine(&spec->options[i], color);
    }
    PrintOptionLine(&kGlobalOptions[0], color);
  }
}

static void PrintZshCompletion(void) {
  printf("#compdef yknotch\n\n"
         "_yknotch() {\n"
         "  local -a commands\n"
         "  commands=(\n");
  for (size_t i = 0; i < kCommandCount; i++) {
    printf("    '%s:%s'\n", kCommands[i].name, kCommands[i].description);
  }
  printf("  )\n\n"
         "  _arguments -C \\\n");
  for (size_t i = 0; i < kGlobalOptionCount; i++) {
    const OptionSpec *opt = &kGlobalOptions[i];
    printf("    '(%s %s)'{%s,%s}'[%s]' \\\n", opt->shortFlag, opt->longFlag,
           opt->shortFlag, opt->longFlag, opt->description);
  }
  printf("    '1:command:->command' \\\n"
         "    '*::arg:->args'\n\n"
         "  case \"$state\" in\n"
         "    command)\n"
         "      _describe -t commands 'yknotch command' commands\n"
         "      ;;\n"
         "    args)\n"
         "      case \"$words[1]\" in\n");
  for (size_t i = 0; i < kCommandCount; i++) {
    const CommandSpec *cmd = &kCommands[i];
    if (strcmp(cmd->name, "help") == 0) {
      printf("        help)\n"
             "          _describe -t commands 'yknotch command' commands\n"
             "          ;;\n");
      continue;
    }
    if (strcmp(cmd->name, "completion") == 0) {
      printf("        completion)\n"
             "          _arguments \\\n"
             "            '(-h --help)'{-h,--help}'[Print this help and exit]' \\\n"
             "            '1:shell:(bash zsh fish)'\n"
             "          ;;\n");
      continue;
    }
    if (cmd->optionCount == 0 && strcmp(cmd->name, "preview") != 0) {
      continue;
    }
    printf("        %s)\n"
           "          _arguments \\\n",
           cmd->name);
    for (size_t j = 0; j < cmd->optionCount; j++) {
      printf("            '%s[%s]' \\\n", cmd->options[j].longFlag,
             cmd->options[j].description);
    }
    if (strcmp(cmd->name, "preview") == 0) {
      printf("            '(-h --help)'{-h,--help}'[Print this help and exit]' \\\n"
             "            '1:outcome:(confirm timeout)' \\\n"
             "            '2:seconds:'\n");
    } else {
      printf("            '(-h --help)'{-h,--help}'[Print this help and exit]'\n");
    }
    printf("          ;;\n");
  }
  printf("        *)\n"
         "          _arguments \\\n"
         "            '(-h --help)'{-h,--help}'[Print this help and exit]'\n"
         "          ;;\n"
         "      esac\n"
         "      ;;\n"
         "  esac\n"
         "}\n\n"
         "_yknotch \"$@\"\n");
}

static void PrintBashCompletion(void) {
  printf("_yknotch() {\n"
         "  local cur cmd\n"
         "  COMPREPLY=()\n"
         "  cur=\"${COMP_WORDS[COMP_CWORD]}\"\n\n"
         "  if [[ $COMP_CWORD -eq 1 ]]; then\n"
         "    COMPREPLY=( $(compgen -W \"");
  for (size_t i = 0; i < kCommandCount; i++) {
    printf("%s%s", i == 0 ? "" : " ", kCommands[i].name);
  }
  for (size_t i = 0; i < kGlobalOptionCount; i++) {
    printf(" %s %s", kGlobalOptions[i].shortFlag, kGlobalOptions[i].longFlag);
  }
  printf("\" -- \"$cur\") )\n"
         "    return 0\n"
         "  fi\n\n"
         "  cmd=\"${COMP_WORDS[1]}\"\n"
         "  case \"$cmd\" in\n");
  for (size_t i = 0; i < kCommandCount; i++) {
    const CommandSpec *cmd = &kCommands[i];
    if (strcmp(cmd->name, "help") == 0) {
      printf("    help)\n"
             "      COMPREPLY=( $(compgen -W \"");
      for (size_t j = 0; j < kCommandCount; j++) {
        printf("%s%s", j == 0 ? "" : " ", kCommands[j].name);
      }
      printf("\" -- \"$cur\") )\n"
             "      ;;\n");
      continue;
    }
    if (strcmp(cmd->name, "completion") == 0) {
      printf("    completion)\n"
             "      COMPREPLY=( $(compgen -W \"bash zsh fish -h --help\" -- \"$cur\") )\n"
             "      ;;\n");
      continue;
    }
    if (strcmp(cmd->name, "preview") == 0) {
      printf("    preview)\n"
             "      COMPREPLY=( $(compgen -W \"confirm timeout --silent -h --help\" -- \"$cur\") )\n"
             "      ;;\n");
      continue;
    }
    if (cmd->optionCount == 0) {
      continue;
    }
    printf("    %s)\n"
           "      COMPREPLY=( $(compgen -W \"",
           cmd->name);
    for (size_t j = 0; j < cmd->optionCount; j++) {
      printf("%s ", cmd->options[j].longFlag);
    }
    printf("-h --help\" -- \"$cur\") )\n"
           "      ;;\n");
  }
  printf("    *)\n"
         "      COMPREPLY=( $(compgen -W \"-h --help\" -- \"$cur\") )\n"
         "      ;;\n"
         "  esac\n"
         "}\n\n"
         "complete -F _yknotch yknotch\n");
}

static void PrintFishCompletion(void) {
  printf("complete -c yknotch -f\n");
  for (size_t i = 0; i < kGlobalOptionCount; i++) {
    const OptionSpec *opt = &kGlobalOptions[i];
    printf("complete -c yknotch -n \"__fish_use_subcommand\" -s %c -l %s -d \"%s\"\n",
           opt->shortFlag[1], opt->longFlag + 2, opt->description);
  }
  for (size_t i = 0; i < kCommandCount; i++) {
    printf("complete -c yknotch -n \"__fish_use_subcommand\" -a \"%s\" -d \"%s\"\n",
           kCommands[i].name, kCommands[i].description);
  }
  for (size_t i = 0; i < kCommandCount; i++) {
    const CommandSpec *cmd = &kCommands[i];
    for (size_t j = 0; j < cmd->optionCount; j++) {
      printf("complete -c yknotch -n \"__fish_seen_subcommand_from %s\" -l %s -d \"%s\"\n",
             cmd->name, cmd->options[j].longFlag + 2,
             cmd->options[j].description);
    }
    if (strcmp(cmd->name, "preview") == 0) {
      printf("complete -c yknotch -n \"__fish_seen_subcommand_from preview\" -a \"confirm timeout\"\n");
    } else if (strcmp(cmd->name, "completion") == 0) {
      printf("complete -c yknotch -n \"__fish_seen_subcommand_from completion\" -a \"bash zsh fish\"\n");
    } else if (strcmp(cmd->name, "help") == 0) {
      printf("complete -c yknotch -n \"__fish_seen_subcommand_from help\" -a \"");
      for (size_t j = 0; j < kCommandCount; j++) {
        printf("%s%s", j == 0 ? "" : " ", kCommands[j].name);
      }
      printf("\"\n");
    }
  }
}

static int UsageError(const char *helpCmd, const char *fmt, ...)
    __attribute__((format(printf, 2, 3)));
static int UsageError(const char *helpCmd, const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vfprintf(stderr, fmt, ap);
  va_end(ap);
  fprintf(stderr, "\nTry '%s --help' for more information.\n", helpCmd);
  return 2;
}

int main(int argc, const char *argv[]) {
  signal(SIGPIPE, SIG_IGN);
  @autoreleasepool {
    if (argc < 2) {
      PrintUsage();
      return 0;
    }

    const char *cmd = argv[1];
    if (strcmp(cmd, "-h") == 0 || strcmp(cmd, "--help") == 0) {
      PrintUsage();
      return 0;
    }
    if (strcmp(cmd, "help") == 0) {
      if (argc == 2) {
        PrintUsage();
        return 0;
      }
      if (argc > 3) {
        return UsageError("yknotch", "yknotch help: unexpected argument: %s",
                          argv[3]);
      }
      const CommandSpec *spec = FindCommand(argv[2]);
      if (!spec) {
        return UsageError("yknotch", "yknotch: unknown command: %s", argv[2]);
      }
      PrintCommandUsage(spec);
      return 0;
    }
    if (strcmp(cmd, "-V") == 0 || strcmp(cmd, "--version") == 0 ||
        strcmp(cmd, "version") == 0) {
      printf("yknotch %s\n", YKNOTCH_VERSION);
      return 0;
    }
    if (strcmp(cmd, "completion") == 0) {
      if (argc < 3) {
        return UsageError("yknotch completion",
                          "yknotch completion: missing shell (expected bash, zsh, or fish)");
      }
      if (strcmp(argv[2], "-h") == 0 || strcmp(argv[2], "--help") == 0) {
        PrintCommandUsage(FindCommand("completion"));
        return 0;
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
                        "yknotch completion: unsupported shell: %s (expected bash, zsh, or fish)",
                        argv[2]);
    }
    if (strcmp(cmd, "status") == 0) {
      if (argc > 2) {
        if (strcmp(argv[2], "-h") == 0 || strcmp(argv[2], "--help") == 0) {
          PrintCommandUsage(FindCommand("status"));
          return 0;
        }
        return UsageError("yknotch status",
                          "yknotch status: unexpected argument: %s", argv[2]);
      }
      return CheckDaemonStatus();
    }
    if (strcmp(cmd, "doctor") == 0) {
      if (argc > 2) {
        if (strcmp(argv[2], "-h") == 0 || strcmp(argv[2], "--help") == 0) {
          PrintCommandUsage(FindCommand("doctor"));
          return 0;
        }
        return UsageError("yknotch doctor",
                          "yknotch doctor: unexpected argument: %s", argv[2]);
      }
      return RunDoctor();
    }

    YubiKeyTouchHUD *delegate = [[YubiKeyTouchHUD alloc] init];
    int lockFd = -1;

    if (strcmp(cmd, "run") == 0) {
      for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
          PrintCommandUsage(FindCommand("run"));
          return 0;
        } else if (strcmp(argv[i], "--silent") == 0) {
          delegate.silent = YES;
        } else {
          return UsageError("yknotch run", "yknotch run: unknown option: %s",
                            argv[i]);
        }
      }

      pid_t existingPid = 0;
      lockFd = AcquireDaemonLock(&existingPid);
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

      if (isatty(STDERR_FILENO)) {
        fprintf(stderr,
                "yknotch: listening for YubiKey touch prompts (Ctrl+C to stop)\n");
      }
    } else if (strcmp(cmd, "preview") == 0) {
      delegate.testMode = YES;
      delegate.testDuration = 3.0;
      BOOL hasOutcome = NO;
      BOOL hasDuration = NO;

      for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
          PrintCommandUsage(FindCommand("preview"));
          return 0;
        } else if (strcmp(argv[i], "--silent") == 0) {
          delegate.silent = YES;
        } else if (argv[i][0] == '-') {
          return UsageError("yknotch preview",
                            "yknotch preview: unknown option: %s", argv[i]);
        } else if (!hasOutcome && (strcmp(argv[i], "confirm") == 0 ||
                                   strcmp(argv[i], "timeout") == 0)) {
          delegate.testTimeout = (strcmp(argv[i], "timeout") == 0);
          hasOutcome = YES;
        } else if (!hasDuration) {
          char *end = NULL;
          double d = strtod(argv[i], &end);
          if (end == argv[i] || *end != '\0' || !isfinite(d) || d <= 0) {
            return UsageError(
                "yknotch preview",
                "yknotch preview: invalid argument: %s (expected confirm, timeout, or positive seconds)",
                argv[i]);
          }
          delegate.testDuration = d;
          hasDuration = YES;
        } else {
          return UsageError("yknotch preview",
                            "yknotch preview: unexpected argument: %s", argv[i]);
        }
      }
    } else {
      return UsageError("yknotch", "yknotch: unknown command: %s", cmd);
    }

    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyProhibited];

    signal(SIGTERM, SIG_IGN);
    signal(SIGINT, SIG_IGN);
    dispatch_source_t termSrc = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(termSrc, ^{
      [app terminate:nil];
    });
    dispatch_resume(termSrc);

    dispatch_source_t intSrc = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(intSrc, ^{
      [app terminate:nil];
    });
    dispatch_resume(intSrc);

    app.delegate = delegate;
    [app run];

    if (lockFd >= 0) {
      close(lockFd);
    }
  }
  return 0;
}
