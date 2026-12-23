#pragma once

#import <UIKit/UIKit.h>
#import "../config/LGConfig.h"

NS_ASSUME_NONNULL_BEGIN

typedef struct {
  CGRect rect;         // In surfaceView's bounds coordinate space (points)
  CGFloat topLeftRadius;
  CGFloat topRightRadius;
  CGFloat bottomRightRadius;
  CGFloat bottomLeftRadius;
} LGShapeSpec;

@interface LGGlassSurfaceView : UIView

// Material: -1 = follow global LGConfig (Regular or Clear), else explicit LGMaterialMode / lifted state.
@property (nonatomic, assign) NSInteger materialOverride;
// Appearance: -1 = follow global LGConfig (Auto/Light/Dark), else explicit LGAppearanceMode.
@property (nonatomic, assign) NSInteger appearanceOverride;

@property (nonatomic, strong, nullable) UIColor *glassTintColor;
@property (nonatomic, assign) CGFloat cornerRadiusValue; // -1 = capsule
@property (nonatomic, assign) CGFloat meltSpacing;       // GlassGroup uMelt (default 8pt)
@property (nonatomic, assign) CGFloat softBlur;          // Menu distance field blur uSoft
@property (nonatomic, assign) BOOL interactive;          // Enable Flex press/drag/glow
@property (nonatomic, assign) BOOL forceRegular;         // True for menus (readable text)

// Lifted lens support (0.0 = lowered/inactive, 1.0 = full lifted lens)
@property (nonatomic, assign) NSInteger liftedKind;      // 0 = none, 1 = lens, 2 = knob, 3 = thumb
@property (nonatomic, assign) CGFloat liftProgress;
@property (nonatomic, weak, nullable) UIView *contentSourceView;

// Detected darkness (0..1) of backdrop when appearance is Auto
@property (nonatomic, assign, readonly) CGFloat backdropDarkness;

- (void)setCustomShapes:(const LGShapeSpec *)shapes count:(NSUInteger)count;
- (void)clearCustomShapes;

// Touch forwarding for interactive controls
- (void)handlePressBeganAtPoint:(CGPoint)point isMouse:(BOOL)isMouse;
- (void)handlePressMovedToPoint:(CGPoint)point;
- (void)handlePressEnded;

// Force immediate backdrop re-capture & redraw
- (void)invalidateGlass;
- (void)setBackdropNeedsRefresh;

@end

NS_ASSUME_NONNULL_END
