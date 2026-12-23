#import "LGBackdropCapture.h"
#import "LGMetalRenderer.h"
#include <vector>

@implementation LGBackdropCapture

static BOOL LGIsRecursionGuarded(void) {
  static NSString *const kKey = @"LG27CaptureInProgress";
  return [[NSThread currentThread].threadDictionary[kKey] boolValue];
}

static void LGSetRecursionGuard(BOOL active) {
  static NSString *const kKey = @"LG27CaptureInProgress";
  [NSThread currentThread].threadDictionary[kKey] = @(active);
}

+ (nullable id<MTLTexture>)ensureTexture:(nullable id<MTLTexture>)existing
                                   width:(NSUInteger)width
                                  height:(NSUInteger)height {
  if (width == 0 || height == 0) return nil;
  if (existing && existing.width == width && existing.height == height) {
    return existing;
  }
  return [[LGMetalRenderer sharedRenderer] createMipmappedTextureWithWidth:width height:height];
}

+ (nullable id<MTLTexture>)captureBackdropInWindow:(UIWindow *)window
                                        windowRect:(CGRect)windowRect
                                           density:(CGFloat)density
                                      hidingViews:(NSArray<UIView *> *)hiddenViews
                                    reusingTexture:(nullable id<MTLTexture>)existingTexture
                                       outDarkness:(nullable CGFloat *)outDarkness {
  if (!window || CGRectIsEmpty(windowRect) || density <= 0.0 || LGIsRecursionGuarded()) {
    return nil;
  }

  NSUInteger texW = (NSUInteger)MAX(1.0, ceil(windowRect.size.width * density));
  NSUInteger texH = (NSUInteger)MAX(1.0, ceil(windowRect.size.height * density));
  id<MTLTexture> tex = [self ensureTexture:existingTexture width:texW height:texH];
  if (!tex) return nil;

  LGSetRecursionGuard(YES);

  std::vector<BOOL> prevHidden;
  prevHidden.reserve(hiddenViews.count);
  for (UIView *v in hiddenViews) {
    prevHidden.push_back(v.hidden);
    v.hidden = YES;
  }

  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  NSUInteger bytesPerRow = texW * 4;
  std::vector<uint8_t> pixels(bytesPerRow * texH, 0);

  CGContextRef ctx = CGBitmapContextCreate(
      pixels.data(),
      texW,
      texH,
      8,
      bytesPerRow,
      cs,
      kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
  CGColorSpaceRelease(cs);

  if (ctx) {
    // Flip Y for UIKit top-left coordinates -> Metal texture top-left coordinates.
    CGContextTranslateCTM(ctx, 0.0, (CGFloat)texH);
    CGContextScaleCTM(ctx, density, -density);
    CGContextTranslateCTM(ctx, -windowRect.origin.x, -windowRect.origin.y);

    // Fill window background color first in case root layer is transparent.
    if (window.backgroundColor) {
      CGContextSetFillColorWithColor(ctx, window.backgroundColor.CGColor);
      CGContextFillRect(ctx, windowRect);
    }

    CALayer *targetLayer = window.layer.presentationLayer ?: window.layer;
    [targetLayer renderInContext:ctx];
    CGContextRelease(ctx);
  }

  for (NSUInteger i = 0; i < hiddenViews.count; ++i) {
    hiddenViews[i].hidden = prevHidden[i];
  }

  LGSetRecursionGuard(NO);

  [tex replaceRegion:MTLRegionMake2D(0, 0, texW, texH)
         mipmapLevel:0
           withBytes:pixels.data()
         bytesPerRow:bytesPerRow];

  if (outDarkness) {
    // Sample a sparse 4x4 grid to compute perceived backdrop darkness (0 = light, 1 = dark).
    double lumaSum = 0.0;
    int samples = 0;
    NSUInteger stepX = MAX(1UL, texW / 4);
    NSUInteger stepY = MAX(1UL, texH / 4);
    for (NSUInteger y = stepY / 2; y < texH; y += stepY) {
      for (NSUInteger x = stepX / 2; x < texW; x += stepX) {
        size_t idx = (y * texW + x) * 4;
        double b = pixels[idx + 0] / 255.0;
        double g = pixels[idx + 1] / 255.0;
        double r = pixels[idx + 2] / 255.0;
        lumaSum += 0.2126 * r + 0.7152 * g + 0.0722 * b;
        samples++;
      }
    }
    double avgLuma = (samples > 0) ? (lumaSum / samples) : 0.5;
    *outDarkness = (CGFloat)(1.0 - MIN(1.0, MAX(0.0, avgLuma)));
  }

  return tex;
}

+ (nullable id<MTLTexture>)captureContentOfView:(UIView *)view
                                     boundsRect:(CGRect)boundsRect
                                        density:(CGFloat)density
                                 reusingTexture:(nullable id<MTLTexture>)existingTexture {
  if (!view || CGRectIsEmpty(boundsRect) || density <= 0.0 || LGIsRecursionGuarded()) {
    return nil;
  }

  NSUInteger texW = (NSUInteger)MAX(1.0, ceil(boundsRect.size.width * density));
  NSUInteger texH = (NSUInteger)MAX(1.0, ceil(boundsRect.size.height * density));
  id<MTLTexture> tex = [self ensureTexture:existingTexture width:texW height:texH];
  if (!tex) return nil;

  LGSetRecursionGuard(YES);

  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  NSUInteger bytesPerRow = texW * 4;
  std::vector<uint8_t> pixels(bytesPerRow * texH, 0);

  CGContextRef ctx = CGBitmapContextCreate(
      pixels.data(),
      texW,
      texH,
      8,
      bytesPerRow,
      cs,
      kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
  CGColorSpaceRelease(cs);

  if (ctx) {
    CGContextTranslateCTM(ctx, 0.0, (CGFloat)texH);
    CGContextScaleCTM(ctx, density, -density);
    CGContextTranslateCTM(ctx, -boundsRect.origin.x, -boundsRect.origin.y);
    [view.layer renderInContext:ctx];
    CGContextRelease(ctx);
  }

  LGSetRecursionGuard(NO);

  [tex replaceRegion:MTLRegionMake2D(0, 0, texW, texH)
         mipmapLevel:0
           withBytes:pixels.data()
         bytesPerRow:bytesPerRow];
  return tex;
}

@end
