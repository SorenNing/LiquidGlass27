#import "LGGlassSurfaceView.h"
#import "LGMetalRenderer.h"
#import "LGBackdropCapture.h"
#include "../core/LGRecipe.h"
#include "../core/LGColor.h"
#include "../core/LGFlex.h"
#include <vector>

@interface LGGlassSurfaceView ()
@property (nonatomic, strong) CAMetalLayer *metalLayer;
@property (nonatomic, strong, nullable) CADisplayLink *displayLink;
@property (nonatomic, strong, nullable) id<MTLTexture> backdropTexture;
@property (nonatomic, strong, nullable) id<MTLTexture> contentTexture;
@property (nonatomic, assign) BOOL needsBackdropCapture;
@property (nonatomic, assign) BOOL needsContentCapture;
@property (nonatomic, assign) BOOL needsRedraw;
@property (nonatomic, assign) CFTimeInterval lastTimestamp;
@property (nonatomic, assign) CGFloat backdropDarkness;
@end

@implementation LGGlassSurfaceView {
  lg27::Flex _flex;
  std::vector<LGShapeSpec> _customShapes;
}

- (instancetype)initWithFrame:(CGRect)frame {
  self = [super initWithFrame:frame];
  if (self) {
    _materialOverride = -1;
    _appearanceOverride = -1;
    _cornerRadiusValue = -1.0;
    _meltSpacing = 8.0;
    _softBlur = 0.0;
    _interactive = NO;
    _forceRegular = NO;
    _liftedKind = 0;
    _liftProgress = 0.0;
    _backdropDarkness = 0.5;
    _needsBackdropCapture = YES;
    _needsContentCapture = YES;
    _needsRedraw = YES;

    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;
    self.userInteractionEnabled = NO;

    _metalLayer = [CAMetalLayer layer];
    _metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _metalLayer.framebufferOnly = NO;
    _metalLayer.opaque = NO;
    _metalLayer.presentsWithTransaction = NO;
    [self.layer addSublayer:_metalLayer];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onConfigChanged:)
                                                 name:LGConfigDidChangeNotification
                                               object:nil];
  }
  return self;
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [_displayLink invalidate];
}

- (void)onConfigChanged:(NSNotification *)note {
  [self invalidateGlass];
}

- (void)didMoveToWindow {
  [super didMoveToWindow];
  if (self.window) {
    CGFloat scale = self.window.screen.scale ?: [UIScreen mainScreen].scale;
    _metalLayer.contentsScale = scale;
    [self invalidateGlass];
  } else {
    [self stopDisplayLink];
  }
}

- (void)layoutSubviews {
  [super layoutSubviews];
  [self invalidateGlass];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
  [super traitCollectionDidChange:previousTraitCollection];
  if (@available(iOS 13.0, *)) {
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
      [self invalidateGlass];
    }
  }
}

- (void)setCustomShapes:(const LGShapeSpec *)shapes count:(NSUInteger)count {
  _customShapes.clear();
  if (shapes && count > 0) {
    NSUInteger n = MIN(count, (NSUInteger)LG_MAX_SHAPES);
    _customShapes.assign(shapes, shapes + n);
  }
  [self invalidateGlass];
}

- (void)clearCustomShapes {
  _customShapes.clear();
  [self invalidateGlass];
}

- (void)handlePressBeganAtPoint:(CGPoint)point isMouse:(BOOL)isMouse {
  if (!_interactive) return;
  CGRect b = self.bounds;
  _flex.press({(float)point.x, (float)point.y},
              (float)MAX(1.0, b.size.width),
              (float)MAX(1.0, b.size.height),
              isMouse,
              UIAccessibilityIsReduceMotionEnabled());
  [self ensureDisplayLinkRunning];
}

- (void)handlePressMovedToPoint:(CGPoint)point {
  if (!_interactive) return;
  _flex.move({(float)point.x, (float)point.y}, UIAccessibilityIsReduceMotionEnabled());
  [self ensureDisplayLinkRunning];
}

- (void)handlePressEnded {
  if (!_interactive) return;
  _flex.release();
  [self ensureDisplayLinkRunning];
}

- (void)setBackdropNeedsRefresh {
  _needsBackdropCapture = YES;
  _needsRedraw = YES;
  [self ensureDisplayLinkRunning];
}

- (void)invalidateGlass {
  _needsBackdropCapture = YES;
  _needsContentCapture = YES;
  _needsRedraw = YES;
  [self ensureDisplayLinkRunning];
}

- (void)ensureDisplayLinkRunning {
  if (!self.window || self.hidden || CGRectIsEmpty(self.bounds)) return;
  if (!_displayLink) {
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(stepFrame:)];
    if (@available(iOS 15.0, *)) {
      _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    }
    [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    _lastTimestamp = 0;
  }
  _displayLink.paused = NO;
}

- (void)stopDisplayLink {
  _displayLink.paused = YES;
}

- (BOOL)resolveDarkAppearanceForShorterSide:(CGFloat)side {
  LGConfig *cfg = [LGConfig sharedConfig];
  NSInteger mode = (_appearanceOverride >= 0) ? _appearanceOverride : (NSInteger)cfg.appearanceMode;
  if (mode == LGAppearanceModeLight) return NO;
  if (mode == LGAppearanceModeDark) return YES;

  // Auto: small glass (<= 88pt without tint) follows backdrop brightness; larger follows system trait.
  if (side <= 88.0 && !_glassTintColor) {
    return _backdropDarkness > 0.5;
  }
  if (@available(iOS 13.0, *)) {
    return self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
  }
  return NO;
}

- (lg27::RecipeVector)currentRecipeWithShortSide:(CGFloat)side
                                      pixelRatio:(CGFloat)pixelRatio
                                         outDark:(BOOL *)outDark {
  LGConfig *cfg = [LGConfig sharedConfig];
  BOOL dark = [self resolveDarkAppearanceForShorterSide:side];
  if (outDark) *outDark = dark;

  lg27::RecipeVector recipe{};
  if (_liftedKind > 0) {
    lg27::Material mat = lg27::Material::Lens;
    if (_liftedKind == 2) mat = lg27::Material::Knob;
    else if (_liftedKind == 3) mat = lg27::Material::Thumb;
    auto lifted = lg27::makeRecipe(mat, {(float)side, dark, (float)pixelRatio});
    auto lowered = lg27::loweredRecipe(mat);
    recipe = lg27::mixRecipes(lowered, lifted, (float)MAX(0.0, MIN(1.0, _liftProgress)));
  } else {
    LGMaterialMode mode = _forceRegular ? LGMaterialModeRegular
                        : ((_materialOverride >= 0) ? (LGMaterialMode)_materialOverride : cfg.materialMode);
    lg27::Material mat = (mode == LGMaterialModeClear) ? lg27::Material::Clear : lg27::Material::Regular;
    recipe = lg27::makeRecipe(mat, {(float)side, dark, (float)pixelRatio});
  }

  if (_glassTintColor) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    [_glassTintColor getRed:&r green:&g blue:&b alpha:&a];
    lg27::at(recipe, lg27::RecipeField::TintRed) = (float)r;
    lg27::at(recipe, lg27::RecipeField::TintGreen) = (float)g;
    lg27::at(recipe, lg27::RecipeField::TintBlue) = (float)b;
    lg27::at(recipe, lg27::RecipeField::TintAmount) = (float)a;
  }

  if (cfg.enableFingerGlow && _interactive) {
    auto light = _flex.light();
    if (light.active) {
      lg27::at(recipe, lg27::RecipeField::Glow) = light.amount;
      lg27::at(recipe, lg27::RecipeField::GlowFill) = light.fill;
      lg27::at(recipe, lg27::RecipeField::GlowX) = light.x;
      lg27::at(recipe, lg27::RecipeField::GlowY) = light.y;
      lg27::at(recipe, lg27::RecipeField::GlowRadius) = light.radius;
    }
  }

  return recipe;
}

- (void)stepFrame:(CADisplayLink *)link {
  LGMetalRenderer *renderer = [LGMetalRenderer sharedRenderer];
  if (!renderer.isReady || !self.window || CGRectIsEmpty(self.bounds)) {
    [self stopDisplayLink];
    return;
  }

  CFTimeInterval now = link.timestamp;
  float dt = (_lastTimestamp > 0) ? (float)MIN(0.05, MAX(1.0 / 240.0, now - _lastTimestamp)) : (1.0f / 60.0f);
  _lastTimestamp = now;

  bool animating = _flex.step(dt);
  if (animating) {
    _needsRedraw = YES;
  }

  if (!_needsRedraw && !_needsBackdropCapture && !_needsContentCapture) {
    [self stopDisplayLink];
    return;
  }

  CGRect bounds = self.bounds;
  CGFloat scale = self.window.screen.scale ?: [UIScreen mainScreen].scale;
  CGFloat shortSide = MIN(bounds.size.width, bounds.size.height);

  BOOL dark = NO;
  auto recipe = [self currentRecipeWithShortSide:shortSide pixelRatio:scale outDark:&dark];

  // Expand metalLayer by outset(recipe) so drop shadow & hairline are never clipped.
  CGFloat outset = lg27::recipeOutset(recipe);
  CGRect layerFrame = CGRectInset(bounds, -outset, -outset);
  if (!CGRectEqualToRect(_metalLayer.frame, layerFrame)) {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _metalLayer.frame = layerFrame;
    _metalLayer.drawableSize = CGSizeMake(ceil(layerFrame.size.width * scale),
                                          ceil(layerFrame.size.height * scale));
    [CATransaction commit];
  }

  // Compute backdrop sampling box in window coordinates with texel snapping.
  CGFloat margin = lg27::recipeReach(recipe);
  CGFloat density = lg27::backdropDensity(recipe, (float)scale);
  CGRect winRect = [self convertRect:bounds toView:self.window];
  CGFloat left = floor((winRect.origin.x - margin) * density) / density;
  CGFloat top = floor((winRect.origin.y - margin) * density) / density;
  CGFloat width = ceil(winRect.size.width + 2.0 * margin) + 2.0;
  CGFloat height = ceil(winRect.size.height + 2.0 * margin) + 2.0;
  CGRect captureWinRect = CGRectMake(left, top, width, height);

  if (_needsBackdropCapture || animating) {
    CGFloat detectedDarkness = _backdropDarkness;
    id<MTLTexture> tex = [LGBackdropCapture captureBackdropInWindow:self.window
                                                         windowRect:captureWinRect
                                                            density:density
                                                       hidingViews:@[self]
                                                     reusingTexture:_backdropTexture
                                                        outDarkness:&detectedDarkness];
    if (tex) {
      _backdropTexture = tex;
      _backdropDarkness = detectedDarkness;
      _needsBackdropCapture = NO;
      // Re-resolve dark if auto appearance changed based on new backdrop brightness.
      recipe = [self currentRecipeWithShortSide:shortSide pixelRatio:scale outDark:&dark];
    }
  }

  if (_liftedKind > 0 && _contentSourceView && (_needsContentCapture || animating)) {
    CGRect srcRect = [self convertRect:bounds toView:_contentSourceView];
    _contentTexture = [LGBackdropCapture captureContentOfView:_contentSourceView
                                                   boundsRect:srcRect
                                                      density:scale
                                               reusingTexture:_contentTexture];
    _needsContentCapture = NO;
  }

  if (!_backdropTexture) return;

  id<CAMetalDrawable> drawable = [_metalLayer nextDrawable];
  if (!drawable) return;

  id<MTLCommandBuffer> cmd = [renderer.commandQueue commandBuffer];
  if (!cmd) return;

  if (_needsRedraw || animating) {
    [renderer generate13TapBlurPyramidForTexture:_backdropTexture commandBuffer:cmd];
  }

  LGGlassUniforms u{};
  // gl_FragCoord / in.position.xy in Metal is in drawable pixels (origin top-left of layerFrame).
  // Map drawable pixel (0..W, 0..H) -> surface bounds points (-outset..bounds.W+outset).
  u.fragmentTransform = {1.0f / (float)scale, 1.0f / (float)scale, (float)(-outset), (float)(-outset)};

  // Map surface point (p.x, p.y) -> backdrop UV (0..1)
  CGFloat dx = winRect.origin.x - captureWinRect.origin.x;
  CGFloat dy = winRect.origin.y - captureWinRect.origin.y;
  u.mapTransform = {
      1.0f / (float)captureWinRect.size.width,
      1.0f / (float)captureWinRect.size.height,
      (float)(dx / captureWinRect.size.width),
      (float)(dy / captureWinRect.size.height),
  };

  u.density = (float)density;
  u.pixel = 1.0f / (float)scale;
  u.melt = (float)_meltSpacing;
  u.soft = (float)_softBlur;
  u.hasContent = (_contentTexture != nil) ? 1 : 0;
  u.tintOut = dark ? 0 : 1;

  if (!_customShapes.empty()) {
    u.count = (int)_customShapes.size();
    for (int i = 0; i < u.count; ++i) {
      const LGShapeSpec& s = _customShapes[i];
      float cx = (float)(CGRectGetMidX(s.rect) + _flex.x.value);
      float cy = (float)(CGRectGetMidY(s.rect) + _flex.y.value);
      float hw = (float)(s.rect.size.width * 0.5 * _flex.scaleX.value);
      float hh = (float)(s.rect.size.height * 0.5 * _flex.scaleY.value);
      u.shapes[i] = {cx, cy, hw, hh};
      u.radii[i] = {(float)s.topLeftRadius, (float)s.topRightRadius,
                    (float)s.bottomRightRadius, (float)s.bottomLeftRadius};
    }
  } else {
    u.count = 1;
    float hw = (float)(bounds.size.width * 0.5 * _flex.scaleX.value);
    float hh = (float)(bounds.size.height * 0.5 * _flex.scaleY.value);
    float cx = (float)(bounds.size.width * 0.5 + _flex.x.value);
    float cy = (float)(bounds.size.height * 0.5 + _flex.y.value);
    float rad = (_cornerRadiusValue < 0.0) ? std::min(hw, hh) : (float)_cornerRadiusValue;
    u.shapes[0] = {cx, cy, hw, hh};
    u.radii[0] = {rad, rad, rad, rad};
  }

  for (size_t i = 0; i < LG_RECIPE_LENGTH; ++i) {
    u.recipe[i] = recipe[i];
  }

  auto faceMat = lg27::toneMatrix(
      lg27::at(recipe, lg27::RecipeField::FaceWhite),
      lg27::at(recipe, lg27::RecipeField::FaceBlack),
      lg27::at(recipe, lg27::RecipeField::FaceSaturation),
      lg27::at(recipe, lg27::RecipeField::FaceVeil));
  auto bleedMat = lg27::toneMatrix(
      lg27::at(recipe, lg27::RecipeField::BleedWhite),
      lg27::at(recipe, lg27::RecipeField::BleedBlack),
      lg27::at(recipe, lg27::RecipeField::BleedSaturation),
      0.0f);
  auto tintMat = lg27::tintMatrix(
      lg27::at(recipe, lg27::RecipeField::TintRed),
      lg27::at(recipe, lg27::RecipeField::TintGreen),
      lg27::at(recipe, lg27::RecipeField::TintBlue),
      dark);

  for (int r = 0; r < 3; ++r) {
    u.faceMatrix[r] = {faceMat[r * 4 + 0], faceMat[r * 4 + 1], faceMat[r * 4 + 2], faceMat[r * 4 + 3]};
    u.bleedMatrix[r] = {bleedMat[r * 4 + 0], bleedMat[r * 4 + 1], bleedMat[r * 4 + 2], bleedMat[r * 4 + 3]};
    u.tintMatrix[r] = {tintMat[r * 4 + 0], tintMat[r * 4 + 1], tintMat[r * 4 + 2], tintMat[r * 4 + 3]};
  }

  [renderer renderGlassWithUniforms:&u
                           backdrop:_backdropTexture
                            content:_contentTexture
                         toDrawable:drawable
                      commandBuffer:cmd];
  [cmd presentDrawable:drawable];
  [cmd commit];

  _needsRedraw = NO;
  if (!animating && !_flex.held()) {
    [self stopDisplayLink];
  }
}

@end
