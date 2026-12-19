#define main yknotch_main
#include "../src/yknotch.m"
#undef main

static const int kW = 640;
static const int kH = 104;
static const int kScale = 2;
static const int kFPS = 60;
static const CGFloat kNotchW = 188.0;
static const CGFloat kNotchH = 38.0;

static void DrawBackdrop(CGContextRef ctx, CGFloat w, CGFloat h) {
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();

  // Subtle dark macOS wallpaper gradient
  CGFloat colors[] = {
      0.08, 0.12, 0.19, 1.0,
      0.13, 0.21, 0.31, 1.0,
      0.08, 0.14, 0.19, 1.0,
  };
  CGFloat locs[] = {0.0, 0.5, 1.0};
  CGGradientRef grad =
      CGGradientCreateWithColorComponents(cs, colors, locs, 3);
  CGContextDrawLinearGradient(ctx, grad, CGPointMake(0, h), CGPointMake(w, 0),
                              0);
  CGGradientRelease(grad);

  // Translucent menu bar strip at top (AppKit bottom-left origin -> y = h - 38)
  CGContextSetRGBFillColor(ctx, 0.06, 0.08, 0.11, 0.45);
  CGContextFillRect(ctx, CGRectMake(0, h - kNotchH, w, kNotchH));

  // Subtle menu bar divider
  CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 0.07);
  CGContextFillRect(ctx, CGRectMake(0, h - kNotchH, w, 0.5));

  // Physical black center notch (always present behind the HUD)
  CGFloat physW = kNotchW + 2.0 * kEarRadius;
  CGFloat physX = round((w - physW) / 2.0);
  CGContextSaveGState(ctx);
  CGContextTranslateCTM(ctx, physX, h - kNotchH);
  CGPathRef notchPath =
      CreateNotchPath(physW, kNotchH, 0, kEarRadius, kBottomRadius);
  CGContextAddPath(ctx, notchPath);
  CGContextSetRGBFillColor(ctx, 0.0, 0.0, 0.0, 1.0);
  CGContextFillPath(ctx);
  CGPathRelease(notchPath);
  CGContextRestoreGState(ctx);

  CGColorSpaceRelease(cs);
}

@interface DemoRecorder : NSObject <NSApplicationDelegate>
@property(strong, nonatomic) YubiKeyTouchHUD *hud;
@property(assign, nonatomic) FILE *outFile;
@property(assign, nonatomic) int frameCount;
@property(assign, nonatomic) int totalFrames;
@property(strong, nonatomic) NSTimer *timer;
@end

@implementation DemoRecorder

- (void)configureFixedNotch {
  CGFloat totalWidth = kNotchW + 2.0 * (kWingWidth + kEarRadius);
  self.hud.usingNotchMode = YES;
  self.hud.currentNotchWidth = kNotchW;
  self.hud.currentTotalWidth = totalWidth;
  self.hud.currentNotchHeight = kNotchH;

  self.hud.panel.hasShadow = NO;
  [self.hud.panel setFrame:NSMakeRect(-4000, -4000, totalWidth, kNotchH)
                   display:NO];
  self.hud.rootView.frame = NSMakeRect(0, 0, totalWidth, kNotchH);
  self.hud.notchContainer.frame = NSMakeRect(0, 0, totalWidth, kNotchH);
  self.hud.notchShape.frame = CGRectMake(0, 0, totalWidth, kNotchH);

  self.hud.notchContainer.hidden = NO;
  self.hud.pillView.hidden = YES;

  NSSize iconSize = NSMakeSize(20, 20);
  CGFloat leftWingCenterX = kEarRadius + kWingWidth / 2.0;
  self.hud.leftIcon.frame = NSMakeRect(
      round(leftWingCenterX - iconSize.width / 2.0),
      round((kNotchH - iconSize.height) / 2.0), iconSize.width,
      iconSize.height);

  CGFloat dotsWidth = kDotCount * kDotSize + (kDotCount - 1) * kDotGap;
  CGFloat rightWingCenterX = totalWidth - kEarRadius - kWingWidth / 2.0;
  self.hud.dotsContainer.frame = NSMakeRect(
      round(rightWingCenterX - dotsWidth / 2.0),
      round((kNotchH - kDotSize) / 2.0), dotsWidth, kDotSize);

  NSSize checkSize = NSMakeSize(18, 18);
  self.hud.checkIcon.frame = NSMakeRect(
      round(rightWingCenterX - checkSize.width / 2.0),
      round((kNotchH - checkSize.height) / 2.0), checkSize.width,
      checkSize.height);
}

- (void)showFixedHUD {
  self.hud.state = HUDStateWaiting;
  self.hud.animationToken++;
  [self configureFixedNotch];

  CGFloat collapsedW = kNotchW + 2.0 * kEarRadius;
  CGFloat collapsedX = (self.hud.currentTotalWidth - collapsedW) / 2.0;
  CGPathRef collapsedPath =
      CreateNotchPath(collapsedW, kNotchH, collapsedX, kEarRadius, kBottomRadius);
  CGPathRef expandedPath = CreateNotchPath(
      self.hud.currentTotalWidth, kNotchH, 0, kEarRadius, kBottomRadius);

  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  self.hud.notchShape.path = collapsedPath;
  self.hud.leftIcon.alphaValue = 0.0;
  self.hud.dotsContainer.alphaValue = 0.0;
  self.hud.checkIcon.alphaValue = 0.0;
  self.hud.panel.alphaValue = 1.0;
  [CATransaction commit];

  [self.hud.panel orderFrontRegardless];
  [self.hud startAnimations];

  CABasicAnimation *pathAnim = [CABasicAnimation animationWithKeyPath:@"path"];
  pathAnim.fromValue = (__bridge id)collapsedPath;
  pathAnim.toValue = (__bridge id)expandedPath;
  pathAnim.duration = kShowDuration;
  pathAnim.timingFunction =
      [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  self.hud.notchShape.path = expandedPath;
  [self.hud.notchShape addAnimation:pathAnim forKey:@"expand"];

  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = kShowDuration;
        ctx.timingFunction = [CAMediaTimingFunction
            functionWithName:kCAMediaTimingFunctionEaseOut];
        [[self.hud.leftIcon animator] setAlphaValue:1.0];
        [[self.hud.dotsContainer animator] setAlphaValue:1.0];
      }
      completionHandler:nil];

  CGPathRelease(collapsedPath);
  CGPathRelease(expandedPath);
}

- (void)captureFrame {
  int f = self.frameCount;

  // Timeline (60fps):
  // f=27  (0.45s): showHUD #1 (prompt)
  // f=159 (2.65s): confirm
  // f=234 (3.90s): showHUD #2 (prompt)
  // f=336 (5.60s): timeout
  // f=414 (6.90s): done
  if (f == 27) {
    [self showFixedHUD];
  } else if (f == 159) {
    [self.hud dismissWithMode:HUDDismissConfirm completion:nil];
  } else if (f == 234) {
    [self showFixedHUD];
  } else if (f == 336) {
    [self.hud dismissWithMode:HUDDismissTimeout completion:nil];
  }

  [CATransaction flush];
  [self.hud.panel displayIfNeeded];

  int pw = kW * kScale;
  int ph = kH * kScale;
  size_t bytesPerRow = (size_t)pw * 4;
  void *data = calloc((size_t)ph, bytesPerRow);
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  CGContextRef ctx = CGBitmapContextCreate(
      data, pw, ph, 8, bytesPerRow, cs,
      kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
  CGColorSpaceRelease(cs);

  CGContextScaleCTM(ctx, kScale, kScale);
  DrawBackdrop(ctx, kW, kH);

  if (self.hud.panel.isVisible) {
    CGFloat hudX = round((kW - self.hud.currentTotalWidth) / 2.0);
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, hudX, kH - kNotchH);
    CALayer *pres = self.hud.rootView.layer.presentationLayer
                        ?: self.hud.rootView.layer;
    [pres renderInContext:ctx];
    CGContextRestoreGState(ctx);
  }

  fwrite(data, 1, (size_t)ph * bytesPerRow, self.outFile);
  CGContextRelease(ctx);
  free(data);

  self.frameCount++;
  if (self.frameCount >= self.totalFrames) {
    [self.timer invalidate];
    fclose(self.outFile);
    [NSApp terminate:nil];
  }
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
  (void)notification;
  self.hud = [[YubiKeyTouchHUD alloc] init];
  self.hud.silent = YES;
  [self.hud setupPanel];
  [self configureFixedNotch];

  self.totalFrames = 414; // 6.9s at 60fps
  self.timer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / kFPS)
                                               repeats:YES
                                                 block:^(NSTimer *t) {
                                                   (void)t;
                                                   [self captureFrame];
                                                 }];
}

@end

int main(int argc, const char *argv[]) {
  if (argc < 2) {
    fprintf(stderr, "usage: render-demo <out.bgra>\n");
    return 1;
  }
  @autoreleasepool {
    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
    DemoRecorder *rec = [[DemoRecorder alloc] init];
    rec.outFile = fopen(argv[1], "wb");
    if (!rec.outFile) {
      perror("fopen");
      return 1;
    }
    app.delegate = rec;
    [app run];
  }
  return 0;
}
