#import "hud.h"

#import <AudioToolbox/AudioToolbox.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <math.h>

const CGFloat kEarRadius = 6.0;
const CGFloat kBottomRadius = 11.0;

static const NSTimeInterval kFallbackHideDelay = 2.2;
static const NSTimeInterval kShowDuration = 0.24;
static const NSTimeInterval kConfirmDuration = 0.52;
static const NSTimeInterval kTimeoutDuration = 0.65;
static const NSTimeInterval kHideDuration = 0.18;

static const CGFloat kWingWidth = 42.0;
static const NSInteger kDotCount = 3;
static const CGFloat kDotSize = 4.5;
static const CGFloat kDotGap = 4.5;

static NSString *const kSoundPrompt = @"prompt.wav";
static NSString *const kSoundConfirm = @"confirm.wav";
static NSString *const kSoundTimeout = @"timeout.wav";

static NSString *ResolveSoundPath(NSString *filename) {
  NSFileManager *fm = [NSFileManager defaultManager];

#ifdef YKNOTCH_SOUNDS_DIR
  NSString *compiled =
      [@YKNOTCH_SOUNDS_DIR stringByAppendingPathComponent:filename];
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
      NSString *sharePath = [[prefix
          stringByAppendingPathComponent:@"share/yknotch"]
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

static SystemSoundID LoadSystemSound(NSString *filename) {
  NSString *path = ResolveSoundPath(filename);
  if (!path) {
    return 0;
  }
  SystemSoundID soundID = 0;
  AudioServicesCreateSystemSoundID(
      (__bridge CFURLRef)[NSURL fileURLWithPath:path], &soundID);
  return soundID;
}

BOOL AllSoundsAvailable(void) {
  for (NSString *name in @[ kSoundPrompt, kSoundConfirm, kSoundTimeout ]) {
    if (!ResolveSoundPath(name)) {
      return NO;
    }
  }
  return YES;
}

static CATransform3D CenteredScaleTransform(CGSize size, CGFloat scale) {
  CGFloat cx = size.width / 2.0;
  CGFloat cy = size.height / 2.0;
  CATransform3D t = CATransform3DMakeTranslation(cx, cy, 0);
  t = CATransform3DScale(t, scale, scale, 1.0);
  t = CATransform3DTranslate(t, -cx, -cy, 0);
  return t;
}

CGPathRef CreateNotchPath(CGFloat width, CGFloat height, CGFloat xOffset,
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

@interface YubiKeyTouchHUD ()
@property(readwrite, strong, nonatomic) NSPanel *panel;
@property(readwrite, strong, nonatomic) NSView *rootView;
@property(readwrite, assign, nonatomic) HUDState state;
@property(readwrite, assign, nonatomic) CGFloat currentTotalWidth;

// Notch-mode layers & views
@property(strong, nonatomic) NSView *notchContainer;
@property(strong, nonatomic) CAShapeLayer *notchShape;
@property(strong, nonatomic) NSImageView *leftIcon;
@property(strong, nonatomic) NSView *dotsContainer;
@property(strong, nonatomic) NSMutableArray<CALayer *> *dotLayers;
@property(strong, nonatomic) NSImageView *resultIcon;

// Non-notch fallback pill
@property(strong, nonatomic) NSView *pillView;
@property(strong, nonatomic) NSImageView *pillIcon;
@property(strong, nonatomic) NSTextField *pillLabel;
@property(strong, nonatomic) NSStackView *pillStack;

@property(strong, nonatomic) NSTimer *hideTimer;
@property(assign, nonatomic) BOOL usingNotchMode;
@property(assign, nonatomic) CGFloat currentNotchWidth;
@property(assign, nonatomic) CGFloat currentNotchHeight;
@property(assign, nonatomic) NSUInteger animationToken;
@property(assign, nonatomic) SystemSoundID promptSoundID;
@property(assign, nonatomic) SystemSoundID confirmSoundID;
@property(assign, nonatomic) SystemSoundID timeoutSoundID;
@end

@implementation YubiKeyTouchHUD

- (void)dealloc {
  if (_promptSoundID) {
    AudioServicesDisposeSystemSoundID(_promptSoundID);
  }
  if (_confirmSoundID) {
    AudioServicesDisposeSystemSoundID(_confirmSoundID);
  }
  if (_timeoutSoundID) {
    AudioServicesDisposeSystemSoundID(_timeoutSoundID);
  }
}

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

- (NSImage *)symbolNamed:(NSString *)name
             description:(NSString *)description
                    size:(CGFloat)size
                  weight:(NSFontWeight)weight {
  NSImage *symbol = [NSImage imageWithSystemSymbolName:name
                              accessibilityDescription:description];
  NSImageSymbolConfiguration *cfg =
      [NSImageSymbolConfiguration configurationWithPointSize:size
                                                      weight:weight];
  return [symbol imageWithSymbolConfiguration:cfg];
}

- (CGPathRef)createNotchPathExpanded:(BOOL)expanded CF_RETURNS_RETAINED {
  if (expanded) {
    return CreateNotchPath(self.currentTotalWidth, self.currentNotchHeight, 0,
                           kEarRadius, kBottomRadius);
  }
  CGFloat collapsedW = self.currentNotchWidth + 2.0 * kEarRadius;
  CGFloat collapsedX = (self.currentTotalWidth - collapsedW) / 2.0;
  return CreateNotchPath(collapsedW, self.currentNotchHeight, collapsedX,
                         kEarRadius, kBottomRadius);
}

- (void)setup {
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
  self.notchContainer =
      [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 38)];
  self.notchContainer.wantsLayer = YES;
  self.notchContainer.layer.backgroundColor = [NSColor blackColor].CGColor;
  self.notchShape = [CAShapeLayer layer];
  self.notchShape.fillColor = [NSColor blackColor].CGColor;
  self.notchContainer.layer.mask = self.notchShape;
  [self.rootView addSubview:self.notchContainer];

  NSImage *touchImage = [self symbolNamed:@"touchid"
                              description:@"Touch YubiKey"
                                     size:15
                                   weight:NSFontWeightMedium];
  self.leftIcon = [NSImageView imageViewWithImage:touchImage];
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

  NSImage *checkImage = [self symbolNamed:@"checkmark"
                              description:@"YubiKey Touched"
                                     size:13
                                   weight:NSFontWeightBold];
  self.resultIcon = [NSImageView imageViewWithImage:checkImage];
  self.resultIcon.contentTintColor = [self accentColor];
  self.resultIcon.wantsLayer = YES;
  self.resultIcon.alphaValue = 0.0;
  [self.notchContainer addSubview:self.resultIcon];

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

  self.pillIcon = [NSImageView imageViewWithImage:touchImage];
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
  [NSLayoutConstraint activateConstraints:@[
    [self.pillStack.centerXAnchor
        constraintEqualToAnchor:self.pillView.centerXAnchor],
    [self.pillStack.centerYAnchor
        constraintEqualToAnchor:self.pillView.centerYAnchor],
  ]];

  if (!self.silent) {
    self.promptSoundID = LoadSystemSound(kSoundPrompt);
    self.confirmSoundID = LoadSystemSound(kSoundConfirm);
    self.timeoutSoundID = LoadSystemSound(kSoundTimeout);
  }
}

- (void)resetNotchElementsForWaiting {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  [self.leftIcon.layer removeAllAnimations];
  self.leftIcon.contentTintColor = [self accentColor];
  self.leftIcon.alphaValue = 1.0;
  self.leftIcon.layer.transform = CATransform3DIdentity;
  self.leftIcon.layer.shadowOpacity = 0.0;

  [self.resultIcon.layer removeAllAnimations];
  self.resultIcon.image = [self symbolNamed:@"checkmark"
                                description:@"YubiKey Touched"
                                       size:13
                                     weight:NSFontWeightBold];
  self.resultIcon.contentTintColor = [self accentColor];
  self.resultIcon.layer.transform = CATransform3DIdentity;
  self.resultIcon.alphaValue = 0.0;

  for (NSInteger i = 0; i < (NSInteger)self.dotLayers.count; i++) {
    CALayer *dot = self.dotLayers[i];
    [dot removeAllAnimations];
    dot.opacity = 1.0;
    dot.transform = CATransform3DIdentity;
    dot.frame = CGRectMake(i * (kDotSize + kDotGap), 0, kDotSize, kDotSize);
  }
  [CATransaction commit];
}

- (void)startAnimationsWithPulseDelay:(NSTimeInterval)pulseDelay {
  if (self.usingNotchMode) {
    [self resetNotchElementsForWaiting];

    CABasicAnimation *pulse =
        [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @1.0;
    pulse.toValue = @0.38;
    pulse.duration = 0.68;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    if (pulseDelay > 0) {
      pulse.beginTime = CACurrentMediaTime() + pulseDelay;
    }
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
      group.fillMode = kCAFillModeBackwards;
      group.timingFunction = [CAMediaTimingFunction
          functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      [dot addAnimation:group forKey:@"wave"];
    }
  } else {
    self.pillIcon.image = [self symbolNamed:@"touchid"
                                description:@"Touch YubiKey"
                                       size:15
                                     weight:NSFontWeightMedium];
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
  [self.resultIcon.layer removeAllAnimations];
  for (CALayer *dot in self.dotLayers) {
    [dot removeAllAnimations];
  }
  [self.pillIcon.layer removeAllAnimations];
}

- (void)configureNotchWithWidth:(CGFloat)notchWidth
                         height:(CGFloat)notchHeight
                         origin:(NSPoint)origin {
  CGFloat totalWidth = notchWidth + 2.0 * (kWingWidth + kEarRadius);
  self.usingNotchMode = YES;
  self.currentNotchWidth = notchWidth;
  self.currentTotalWidth = totalWidth;
  self.currentNotchHeight = notchHeight;

  self.panel.hasShadow = NO;
  [self.panel setFrame:NSMakeRect(origin.x, origin.y, totalWidth, notchHeight)
               display:NO];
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

  // Position right 3 dots and result icon centered in the right wing
  CGFloat dotsWidth = kDotCount * kDotSize + (kDotCount - 1) * kDotGap;
  CGFloat rightWingCenterX = totalWidth - kEarRadius - kWingWidth / 2.0;
  self.dotsContainer.frame = NSMakeRect(
      round(rightWingCenterX - dotsWidth / 2.0),
      round((notchHeight - kDotSize) / 2.0),
      dotsWidth,
      kDotSize);

  NSSize resultSize = NSMakeSize(18, 18);
  self.resultIcon.frame = NSMakeRect(
      round(rightWingCenterX - resultSize.width / 2.0),
      round((notchHeight - resultSize.height) / 2.0),
      resultSize.width,
      resultSize.height);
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

  if (hasNotch) {
    CGFloat totalWidth = notchWidth + 2.0 * (kWingWidth + kEarRadius);
    CGFloat x = round(NSMidX(sf) - totalWidth / 2.0);
    CGFloat y = NSMaxY(sf) - notchHeight;
    [self configureNotchWithWidth:notchWidth
                           height:notchHeight
                           origin:NSMakePoint(x, y)];
  } else {
    self.usingNotchMode = NO;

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
  }
}

- (void)animateNotchExpand {
  CGPathRef collapsedPath = [self createNotchPathExpanded:NO];
  CGPathRef expandedPath = [self createNotchPathExpanded:YES];

  [self startAnimationsWithPulseDelay:kShowDuration];

  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  [self.notchShape removeAnimationForKey:@"path"];
  self.notchShape.path = collapsedPath;
  self.leftIcon.alphaValue = 0.0;
  self.dotsContainer.alphaValue = 0.0;
  self.resultIcon.alphaValue = 0.0;
  self.panel.alphaValue = 1.0;
  [CATransaction commit];

  [self.panel orderFrontRegardless];

  CABasicAnimation *pathAnim = [CABasicAnimation animationWithKeyPath:@"path"];
  pathAnim.fromValue = (__bridge id)collapsedPath;
  pathAnim.toValue = (__bridge id)expandedPath;
  pathAnim.duration = kShowDuration;
  pathAnim.timingFunction =
      [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  self.notchShape.path = expandedPath;
  [self.notchShape addAnimation:pathAnim forKey:@"path"];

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
}

- (void)showInNotchWithWidth:(CGFloat)notchWidth
                      height:(CGFloat)notchHeight
                      origin:(NSPoint)origin {
  self.state = HUDStateWaiting;
  self.animationToken++;
  [self configureNotchWithWidth:notchWidth height:notchHeight origin:origin];
  if (self.promptSoundID != 0) {
    AudioServicesPlaySystemSound(self.promptSoundID);
  }
  [self animateNotchExpand];
}

- (void)show {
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
    [self startAnimationsWithPulseDelay:0];
    self.leftIcon.alphaValue = 1.0;
    self.dotsContainer.alphaValue = 1.0;
    if (self.usingNotchMode) {
      CGPathRef expandedPath = [self createNotchPathExpanded:YES];
      CGPathRef dippedPath =
          CreateNotchPath(self.currentTotalWidth - 16.0,
                          self.currentNotchHeight, 8.0, kEarRadius,
                          kBottomRadius);
      CAKeyframeAnimation *bump =
          [CAKeyframeAnimation animationWithKeyPath:@"path"];
      bump.values = @[
        (__bridge id)expandedPath,
        (__bridge id)dippedPath,
        (__bridge id)expandedPath,
      ];
      bump.keyTimes = @[ @0.0, @0.35, @1.0 ];
      bump.duration = 0.24;
      bump.timingFunction = [CAMediaTimingFunction
          functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      self.notchShape.path = expandedPath;
      [self.notchShape addAnimation:bump forKey:@"path"];
      CGPathRelease(expandedPath);
      CGPathRelease(dippedPath);
    } else {
      CABasicAnimation *bump =
          [CABasicAnimation animationWithKeyPath:@"transform"];
      bump.fromValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
      bump.toValue = [NSValue
          valueWithCATransform3D:CenteredScaleTransform(
                                     self.pillView.layer.bounds.size, 0.96)];
      bump.duration = 0.12;
      bump.autoreverses = YES;
      bump.timingFunction = [CAMediaTimingFunction
          functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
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
    [self animateNotchExpand];
  } else {
    NSRect target = self.panel.frame;
    NSRect hidden = NSOffsetRect(target, 0, 12.0);
    [self.panel setFrame:hidden display:NO];
    self.panel.alphaValue = 0.0;
    [self.panel orderFrontRegardless];
    [self startAnimationsWithPulseDelay:0];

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
    self.leftIcon.alphaValue = isTimeout ? 0.85 : 1.0;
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
    CALayer *resultLayer = self.resultIcon.layer;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.resultIcon.image =
        isTimeout ? [self symbolNamed:@"xmark"
                          description:@"YubiKey Touch Timed Out"
                                 size:12
                               weight:NSFontWeightBold]
                  : [self symbolNamed:@"checkmark"
                          description:@"YubiKey Touched"
                                 size:13
                               weight:NSFontWeightBold];
    self.resultIcon.contentTintColor = tint;
    self.resultIcon.alphaValue = 1.0;
    resultLayer.transform = CATransform3DIdentity;
    [CATransaction commit];

    CASpringAnimation *resultScale =
        [CASpringAnimation animationWithKeyPath:@"transform"];
    resultScale.fromValue =
        [NSValue valueWithCATransform3D:CenteredScaleTransform(
                                            resultLayer.bounds.size, 0.35)];
    resultScale.toValue =
        [NSValue valueWithCATransform3D:CATransform3DIdentity];
    resultScale.damping = 14.0;
    resultScale.stiffness = 280.0;
    resultScale.mass = 0.8;
    resultScale.duration = resultScale.settlingDuration;

    CABasicAnimation *resultFade =
        [CABasicAnimation animationWithKeyPath:@"opacity"];
    resultFade.fromValue = @0.0;
    resultFade.toValue = @1.0;
    resultFade.duration = 0.16;

    [resultLayer addAnimation:resultScale forKey:@"endScale"];
    [resultLayer addAnimation:resultFade forKey:@"endFade"];

    if (isTimeout) {
      CAKeyframeAnimation *shake =
          [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
      shake.values = @[ @0, @(-3.0), @(3.0), @(-2.0), @(2.0), @0 ];
      shake.duration = 0.28;
      shake.beginTime = CACurrentMediaTime() + 0.06;
      shake.timingFunction = [CAMediaTimingFunction
          functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      [resultLayer addAnimation:shake forKey:@"timeoutShake"];
    }
  } else {
    self.pillIcon.image =
        isTimeout ? [self symbolNamed:@"xmark"
                          description:@"YubiKey Touch Timed Out"
                                 size:15
                               weight:NSFontWeightBold]
                  : [self symbolNamed:@"checkmark"
                          description:@"YubiKey Touched"
                                 size:15
                               weight:NSFontWeightBold];
    self.pillIcon.contentTintColor =
        isTimeout ? [self timeoutColor] : [self accentColor];
    self.pillIcon.layer.opacity = 1.0;
    self.pillLabel.stringValue =
        isTimeout ? @"Touch Timed Out" : @"YubiKey Touched";
  }
}

- (void)collapseWithToken:(NSUInteger)token
               completion:(void (^)(void))completion {
  if (self.animationToken != token || self.state == HUDStateHidden) {
    return;
  }
  self.state = HUDStateHidden;

  if (self.usingNotchMode) {
    CGPathRef expandedPath = [self createNotchPathExpanded:YES];
    CGPathRef collapsedPath = [self createNotchPathExpanded:NO];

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
    [self.notchShape addAnimation:pathAnim forKey:@"path"];
    [CATransaction commit];

    [NSAnimationContext
        runAnimationGroup:^(NSAnimationContext *ctx) {
          ctx.duration = kHideDuration * 0.7;
          ctx.timingFunction = [CAMediaTimingFunction
              functionWithName:kCAMediaTimingFunctionEaseIn];
          [[self.leftIcon animator] setAlphaValue:0.0];
          [[self.dotsContainer animator] setAlphaValue:0.0];
          [[self.resultIcon animator] setAlphaValue:0.0];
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

  [self.hideTimer invalidate];
  self.hideTimer = nil;

  NSUInteger token = ++self.animationToken;
  if (mode == HUDDismissQuiet) {
    [self stopAnimations];
    [self collapseWithToken:token completion:completion];
    return;
  }

  self.state = HUDStateEnding;
  [self playEndAnimation:mode];

  NSTimeInterval hold =
      (mode == HUDDismissTimeout) ? kTimeoutDuration : kConfirmDuration;
  dispatch_after(
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)),
      dispatch_get_main_queue(), ^{
        [self collapseWithToken:token completion:completion];
      });
}

- (void)heartbeat {
  [self.hideTimer invalidate];
  [self show];
  self.hideTimer =
      [NSTimer scheduledTimerWithTimeInterval:kFallbackHideDelay
                                      repeats:NO
                                        block:^(NSTimer *t) {
                                          (void)t;
                                          [self dismissWithMode:HUDDismissQuiet
                                                     completion:nil];
                                        }];
}

@end
