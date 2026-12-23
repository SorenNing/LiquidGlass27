#pragma once

#import <UIKit/UIKit.h>
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

@interface LGBackdropCapture : NSObject

+ (nullable id<MTLTexture>)captureBackdropInWindow:(UIWindow *)window
                                        windowRect:(CGRect)windowRect
                                           density:(CGFloat)density
                                      hidingViews:(NSArray<UIView *> *)hiddenViews
                                    reusingTexture:(nullable id<MTLTexture>)existingTexture
                                       outDarkness:(nullable CGFloat *)outDarkness;

+ (nullable id<MTLTexture>)captureContentOfView:(UIView *)view
                                     boundsRect:(CGRect)boundsRect
                                        density:(CGFloat)density
                                 reusingTexture:(nullable id<MTLTexture>)existingTexture;

@end

NS_ASSUME_NONNULL_END
