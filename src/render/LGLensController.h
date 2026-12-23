#pragma once

#import <UIKit/UIKit.h>
#import "LGGlassSurfaceView.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LGLensKind) {
  LGLensKindLens = 1,   // Segmented / Tab selection
  LGLensKindKnob = 2,   // Switch thumb (37x24 -> 58x38.33)
  LGLensKindThumb = 3,  // Slider thumb (37x24 -> 57.35x37.2)
};

@interface LGLensController : NSObject

@property (nonatomic, strong, readonly) LGGlassSurfaceView *lensSurface;
@property (nonatomic, assign, readonly) BOOL isLifted;

- (instancetype)initWithKind:(LGLensKind)kind
                 controlView:(UIView *)control
                    pillView:(nullable UIView *)pill;

- (void)placeAtCenter:(CGPoint)center
             restSize:(CGSize)restSize
           liftedSize:(CGSize)liftedSize;

- (void)lift;
- (void)lower;
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
