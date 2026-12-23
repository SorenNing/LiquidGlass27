#import "LGLensController.h"
#include "../core/LGFlex.h"
#include "../core/LGSpring.h"

static constexpr float kHangSeconds = 0.22f;

@interface LGLensController ()
@property (nonatomic, weak) UIView *controlView;
@property (nonatomic, weak, nullable) UIView *pillView;
@property (nonatomic, assign) LGLensKind kind;
@property (nonatomic, strong, nullable) CADisplayLink *displayLink;
@property (nonatomic, assign) CFTimeInterval lastTimestamp;
@property (nonatomic, assign) CGPoint centerPt;
@property (nonatomic, assign) CGSize restSize;
@property (nonatomic, assign) CGSize liftedSize;
@end

@implementation LGLensController {
  lg27::Spring _sizeSpring;
  lg27::Spring _glassSpring;
  lg27::Drift _drift;
  BOOL _held;
  float _upTime;
}

- (instancetype)initWithKind:(LGLensKind)kind
                 controlView:(UIView *)control
                    pillView:(nullable UIView *)pill {
  self = [super init];
  if (self) {
    _kind = kind;
    _controlView = control;
    _pillView = pill;
    _sizeSpring = lg27::Spring(0.0f, {0.25f, 1.0f});
    _glassSpring = lg27::Spring(0.0f, {0.25f, 1.0f});
    _held = NO;
    _upTime = 0.0f;

    _lensSurface = [[LGGlassSurfaceView alloc] initWithFrame:CGRectZero];
    _lensSurface.liftedKind = (NSInteger)kind;
    _lensSurface.liftProgress = 0.0;
    _lensSurface.cornerRadiusValue = -1.0; // capsule
    _lensSurface.contentSourceView = (kind == LGLensKindLens) ? control : nil;
    _lensSurface.hidden = YES;
    [control addSubview:_lensSurface];
  }
  return self;
}

- (void)dealloc {
  [_displayLink invalidate];
}

- (BOOL)isLifted {
  return _held || _glassSpring.value > 0.002f;
}

- (void)placeAtCenter:(CGPoint)center
             restSize:(CGSize)restSize
           liftedSize:(CGSize)liftedSize {
  _centerPt = center;
  _restSize = restSize;
  _liftedSize = liftedSize;
  [self updateFrames];
}

- (void)lift {
  _held = YES;
  _upTime = 0.0f;
  lg27::Timing timing = (_kind == LGLensKindLens) ? lg27::Timing{0.25f, 1.0f}
                                                  : lg27::Timing{0.27f, 0.625f};
  float impulse = (_kind == LGLensKindLens) ? 0.0f : 0.032f;
  _sizeSpring.to(1.0f, timing, impulse);
  _glassSpring.to(1.0f, timing, impulse);
  _lensSurface.hidden = NO;
  [self startDisplayLink];
}

- (void)lower {
  _held = NO;
  [self startDisplayLink];
}

- (void)invalidate {
  [_lensSurface invalidateGlass];
}

- (void)startDisplayLink {
  if (!_controlView.window) return;
  if (!_displayLink) {
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(step:)];
    if (@available(iOS 15.0, *)) {
      _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    }
    [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    _lastTimestamp = 0;
  }
  _displayLink.paused = NO;
}

- (void)updateFrames {
  float amount = _sizeSpring.value;
  float w = lg27::mixf((float)_restSize.width, (float)_liftedSize.width, amount) * _drift.scaleX.value;
  float h = lg27::mixf((float)_restSize.height, (float)_liftedSize.height, amount) * _drift.scaleY.value;
  float x = (float)_centerPt.x + _drift.x.value * _drift.scaleX.value - w * 0.5f;
  float y = (float)_centerPt.y + _drift.y.value * _drift.scaleY.value - h * 0.5f;

  CGRect box = CGRectMake(x, y, MAX(1.0f, w), MAX(1.0f, h));
  _lensSurface.frame = box;
  _lensSurface.liftProgress = lg27::clampf(_glassSpring.value);
  _lensSurface.hidden = (_glassSpring.value <= 0.002f && !_held);

  if (_pillView) {
    _pillView.alpha = 1.0 - lg27::clampf(_glassSpring.value);
  }
}

- (void)step:(CADisplayLink *)link {
  if (!_controlView || !_controlView.window) {
    _displayLink.paused = YES;
    return;
  }

  CFTimeInterval now = link.timestamp;
  float dt = (_lastTimestamp > 0) ? (float)MIN(0.05, MAX(1.0 / 240.0, now - _lastTimestamp)) : (1.0f / 60.0f);
  _lastTimestamp = now;

  _upTime += dt;
  if (!_held && _sizeSpring.target == 1.0f && _upTime >= kHangSeconds) {
    lg27::Timing downTiming = (_kind == LGLensKindLens) ? lg27::Timing{0.25f, 1.0f}
                                                        : lg27::Timing{0.5f, 0.7f};
    float impulse = (_kind == LGLensKindLens) ? 0.0f : 0.016f;
    _sizeSpring.to(0.0f, downTiming, impulse);
    _glassSpring.to(0.0f, {0.4f, 1.0f}, 0.0f);
  }

  bool wasUp = (_glassSpring.value > 0.0f || _glassSpring.target > 0.0f);
  bool m0 = _sizeSpring.step(dt, 1e-3f);
  bool m1 = _glassSpring.step(dt, 0.002f);
  bool moving = m0 || m1;

  if (wasUp) {
    if (_drift.step(dt)) moving = true;
    float tw = (_sizeSpring.target == 1.0f) ? (float)_liftedSize.width : (float)_restSize.width;
    float th = (_sizeSpring.target == 1.0f) ? (float)_liftedSize.height : (float)_restSize.height;
    lg27::Point drawn{(float)_centerPt.x + _drift.x.value, (float)_centerPt.y + _drift.y.value};
    _drift.follow(drawn, tw, th, _held, dt, UIAccessibilityIsReduceMotionEnabled());
  }

  [self updateFrames];
  [_lensSurface setBackdropNeedsRefresh];

  if (!moving && _sizeSpring.target == 0.0f && !_held) {
    _displayLink.paused = YES;
  }
}

@end
