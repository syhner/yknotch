#import "../src/hud.h"

#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>

static const int kW = 640;
static const int kH = 152;
static const int kScale = 2;
static const int kFPS = 60;
static const CGFloat kNotchW = 185.0;
static const CGFloat kNotchH = 32.0;

static const CGFloat kScreenTop = 120;
static const CGFloat kNotchY = kScreenTop - kNotchH;

static NSColor *Color(int rgb) {
  return [NSColor colorWithSRGBRed:(rgb >> 16) / 255.0
                             green:((rgb >> 8) & 255) / 255.0
                              blue:(rgb & 255) / 255.0
                             alpha:1];
}

static void DrawIcon(NSString *name, CGFloat x, CGFloat width) {
  NSImage *image = [[NSImage imageWithSystemSymbolName:name
                              accessibilityDescription:nil]
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration
                                       configurationWithPaletteColors:@[
                                         NSColor.whiteColor
                                       ]]];
  CGFloat height = width * image.size.height / image.size.width;
  [image drawInRect:NSMakeRect(x - width / 2, kNotchY + (kNotchH - height) / 2,
                               width, height)];
}

static void DrawLabel(NSString *text, CGFloat x, NSFontWeight weight) {
  [text drawAtPoint:NSMakePoint(x, kNotchY + 8)
      withAttributes:@{
        NSFontAttributeName : [NSFont systemFontOfSize:14 weight:weight],
        NSForegroundColorAttributeName : NSColor.whiteColor
      }];
}

static void DrawCenteredText(NSString *text, CGFloat y, NSFont *font) {
  NSDictionary *attributes = @{
    NSFontAttributeName : font,
    NSForegroundColorAttributeName : NSColor.whiteColor
  };
  CGFloat width = [text sizeWithAttributes:attributes].width;
  [text drawAtPoint:NSMakePoint((kW - width) / 2, y) withAttributes:attributes];
}

static void DrawBackdrop(CGContextRef ctx, BOOL social) {
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext =
      [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];

  // Top edge of the lid, metal rim and black bezel.
  [Color(0x111119) setFill];
  NSRectFill(NSMakeRect(0, 0, kW, kH));
  [Color(0x565761) setFill];
  NSRectFill(NSMakeRect(0, 0, kW, 134));
  [Color(0xd2d3db) setFill];
  NSRectFill(NSMakeRect(0, 0, kW, 133.4));
  [Color(0x737580) setFill];
  NSRectFill(NSMakeRect(0, 0, kW, 132.5));
  [Color(0x26262b) setFill];
  NSRectFill(NSMakeRect(0, 0, kW, 131.5));
  [NSColor.blackColor setFill];
  NSRectFill(NSMakeRect(0, 0, kW, 130.6));

  CGContextSaveGState(ctx);
  // Extend the wallpaper below the menu bar for the social card.
  if (social) {
    CGContextTranslateCTM(ctx, 0, kScreenTop);
    CGContextScaleCTM(ctx, 1, (kW / 2.0 - kH + kScreenTop) / kScreenTop);
    CGContextTranslateCTM(ctx, 0, -kScreenTop);
  }
  NSRect screen = NSMakeRect(0, 0, kW, kScreenTop);
  [[[NSGradient alloc] initWithStartingColor:Color(0x817ae1)
                                 endingColor:Color(0x62c5ee)] drawInRect:screen
                                                                   angle:0];
  [[[NSGradient alloc]
      initWithStartingColor:Color(0x101955)
                endingColor:[Color(0x172562) colorWithAlphaComponent:0]]
      drawInRect:screen
           angle:90];
  NSBezierPath *wave = [NSBezierPath bezierPath];
  [wave moveToPoint:NSMakePoint(0, 80.4)];
  [wave curveToPoint:NSMakePoint(281, -4)
       controlPoint1:NSMakePoint(72, 9)
       controlPoint2:NSMakePoint(126, 11.5)];
  [wave lineToPoint:NSMakePoint(0, -4)];
  [wave closePath];
  [[[NSGradient alloc]
      initWithStartingColor:Color(0xb4a5ff)
                endingColor:Color(0x6651df)] drawInBezierPath:wave angle:-84];
  [wave removeAllPoints];
  [wave moveToPoint:NSMakePoint(kW, 88.7)];
  [wave curveToPoint:NSMakePoint(336, -3.2)
       controlPoint1:NSMakePoint(532, 12)
       controlPoint2:NSMakePoint(455, 9.6)];
  [wave lineToPoint:NSMakePoint(kW, -3.2)];
  [wave closePath];
  [[[NSGradient alloc]
      initWithStartingColor:Color(0x75dbff)
                endingColor:Color(0x1747bd)] drawInBezierPath:wave angle:-90];

  CGContextRestoreGState(ctx);
  if (social) {
    DrawCenteredText(@"yknotch", -58,
                     [NSFont systemFontOfSize:64 weight:NSFontWeightBold]);
    DrawCenteredText(@"Never miss a YubiKey touch prompt again", -94,
                     [NSFont systemFontOfSize:19 weight:NSFontWeightRegular]);
  }

  [[NSColor.blackColor colorWithAlphaComponent:.12] setFill];
  NSRectFillUsingOperation(NSMakeRect(0, kNotchY, kW, kNotchH),
                           NSCompositingOperationSourceOver);
  DrawIcon(@"apple.logo", 20, 15.5);
  DrawLabel(@"Finder", 47, NSFontWeightBold);
  DrawLabel(@"File", 111, NSFontWeightRegular);
  DrawIcon(@"switch.2", 475, 18);
  DrawLabel(@"Tue Apr 1  9:41 AM", 505, NSFontWeightRegular);
  [NSGraphicsContext restoreGraphicsState];

  // Physical black center notch (always present behind the HUD)
  CGFloat physW = kNotchW + 2.0 * kEarRadius;
  CGFloat physX = round((kW - physW) / 2.0);
  CGContextSaveGState(ctx);
  CGContextTranslateCTM(ctx, physX, kNotchY);
  CGPathRef notchPath =
      CreateNotchPath(physW, kNotchH, 0, kEarRadius, kBottomRadius);
  CGContextAddPath(ctx, notchPath);
  CGContextSetRGBFillColor(ctx, 0.0, 0.0, 0.0, 1.0);
  CGContextFillPath(ctx);
  CGPathRelease(notchPath);
  CGContextRestoreGState(ctx);
}

@interface DemoRecorder : NSObject <NSApplicationDelegate>
@property(strong, nonatomic) YubiKeyTouchHUD *hud;
@property(assign, nonatomic) FILE *outFile;
@property(copy, nonatomic) NSString *socialPath;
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

  BOOL social = self.socialPath != nil;
  if (social && f != 52) {
    self.frameCount++;
    return;
  }
  int pw = kW * kScale;
  int ph = (social ? kW / 2 : kH) * kScale;
  size_t bytesPerRow = (size_t)pw * 4;
  void *data = calloc((size_t)ph, bytesPerRow);
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(data, pw, ph, 8, bytesPerRow, cs,
                                           kCGImageAlphaPremultipliedFirst |
                                               kCGBitmapByteOrder32Little);
  CGColorSpaceRelease(cs);

  CGContextScaleCTM(ctx, kScale, kScale);
  CGContextTranslateCTM(ctx, 0, ph / kScale - kH);
  DrawBackdrop(ctx, social);

  if (self.hud.panel.isVisible) {
    CGFloat hudX = round((kW - self.hud.currentTotalWidth) / 2.0);
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, hudX, kNotchY);
    CALayer *pres =
        self.hud.rootView.layer.presentationLayer ?: self.hud.rootView.layer;
    [pres renderInContext:ctx];
    CGContextRestoreGState(ctx);
  }

  if (social) {
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithCGImage:image];
    CGImageRelease(image);
    NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG
                                       properties:@{}];
    if (![png writeToFile:self.socialPath atomically:YES]) {
      fprintf(stderr, "Could not write social preview\n");
      exit(1);
    }
  } else {
    fwrite(data, 1, (size_t)ph * bytesPerRow, self.outFile);
  }
  CGContextRelease(ctx);
  free(data);

  self.frameCount++;
  if (self.frameCount >= self.totalFrames) {
    [self.timer invalidate];
    if (self.outFile)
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

  self.totalFrames = self.socialPath ? 53 : 414; // 6.9s at 60fps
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
    fprintf(stderr, "usage: render-demo <out.bgra> | --social <out.png>\n");
    return 1;
  }
  @autoreleasepool {
    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
    DemoRecorder *rec = [[DemoRecorder alloc] init];
    if (argc == 3 && strcmp(argv[1], "--social") == 0) {
      rec.socialPath = @(argv[2]);
    } else if (!(rec.outFile = fopen(argv[1], "wb"))) {
      perror("fopen");
      return 1;
    }
    app.delegate = rec;
    [app run];
  }
  return 0;
}
