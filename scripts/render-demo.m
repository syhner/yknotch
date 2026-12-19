#import "../src/hud.h"

#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>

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

static const NSPoint kOffscreenOrigin = {-4000, -4000};

- (void)showFixedHUD {
  [self.hud showInNotchWithWidth:kNotchW
                          height:kNotchH
                          origin:kOffscreenOrigin];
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
  [self.hud setup];
  [self.hud configureNotchWithWidth:kNotchW
                             height:kNotchH
                             origin:kOffscreenOrigin];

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
