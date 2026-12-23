#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "LGHookUtils.h"
#import "../config/LGConfig.h"
#import "../render/LGMetalRenderer.h"
#import "../render/LGBackdropCapture.h"

// Progressive Blur overlay view (ported from frost.frag + GlassProgressiveBlur)
@interface LGProgressiveBlurView : UIView
@property (nonatomic, assign) int side; // 1 = top, 3 = bottom
@property (nonatomic, strong) CAMetalLayer *metalLayer;
@property (nonatomic, strong, nullable) id<MTLTexture> backdropTex;
- (void)refreshFrost;
@end

@implementation LGProgressiveBlurView

- (instancetype)initWithFrame:(CGRect)frame side:(int)side {
  self = [super initWithFrame:frame];
  if (self) {
    _side = side;
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;
    _metalLayer = [CAMetalLayer layer];
    _metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _metalLayer.framebufferOnly = NO;
    _metalLayer.opaque = NO;
    [self.layer addSublayer:_metalLayer];
  }
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  [self refreshFrost];
}

- (void)refreshFrost {
  LGMetalRenderer *renderer = [LGMetalRenderer sharedRenderer];
  if (!renderer.isReady || !self.window || CGRectIsEmpty(self.bounds)) return;

  CGFloat scale = self.window.screen.scale ?: [UIScreen mainScreen].scale;
  _metalLayer.contentsScale = scale;
  _metalLayer.frame = self.bounds;
  _metalLayer.drawableSize = CGSizeMake(ceil(self.bounds.size.width * scale),
                                        ceil(self.bounds.size.height * scale));

  CGRect winRect = [self convertRect:self.bounds toView:self.window];
  _backdropTex = [LGBackdropCapture captureBackdropInWindow:self.window
                                                 windowRect:winRect
                                                    density:scale
                                               hidingViews:@[self]
                                             reusingTexture:_backdropTex
                                                outDarkness:nil];
  if (!_backdropTex) return;

  id<CAMetalDrawable> drawable = [_metalLayer nextDrawable];
  if (!drawable) return;

  id<MTLCommandBuffer> cmd = [renderer.commandQueue commandBuffer];
  if (!cmd) return;

  [renderer generate13TapBlurPyramidForTexture:_backdropTex commandBuffer:cmd];

  LGFrostUniforms u{};
  float pw = (float)(self.bounds.size.width * scale);
  float ph = (float)(self.bounds.size.height * scale);
  u.box = {0.0f, 0.0f, pw, ph};
  u.clip = {pw * 0.5f, ph * 0.5f, pw * 0.5f, ph * 0.5f};
  u.clipRadius = 0.0f;
  u.opacity = 1.0f;
  u.blur = 48.0f;
  u.side = _side;
  u.colorMatrix[0] = {1.0f, 0.0f, 0.0f, 0.0f};
  u.colorMatrix[1] = {0.0f, 1.0f, 0.0f, 0.0f};
  u.colorMatrix[2] = {0.0f, 0.0f, 1.0f, 0.0f};

  [renderer renderFrostWithUniforms:&u backdrop:_backdropTex toDrawable:drawable commandBuffer:cmd];
  [cmd presentDrawable:drawable];
  [cmd commit];
}

@end

static const void *kLGNavProgressiveKey = &kLGNavProgressiveKey;
static IMP orig_navbar_layoutSubviews = NULL;

static void hook_navbar_layoutSubviews(UINavigationBar *self, SEL _cmd) {
  if (orig_navbar_layoutSubviews) {
    ((void (*)(id, SEL))orig_navbar_layoutSubviews)(self, _cmd);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableProgressiveBlur) return;

  LGProgressiveBlurView *blurView = objc_getAssociatedObject(self, kLGNavProgressiveKey);
  if (!blurView) {
    blurView = [[LGProgressiveBlurView alloc] initWithFrame:self.bounds side:1];
    [self insertSubview:blurView atIndex:0];
    objc_setAssociatedObject(self, kLGNavProgressiveKey, blurView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  CGFloat topInset = self.window ? self.window.safeAreaInsets.top : 0.0;
  CGRect frame = CGRectMake(0, -topInset, self.bounds.size.width, self.bounds.size.height + topInset + 20.0);
  if (!CGRectEqualToRect(blurView.frame, frame)) {
    blurView.frame = frame;
  }
  [self sendSubviewToBack:blurView];
  dispatch_async(dispatch_get_main_queue(), ^{
    [blurView refreshFrost];
  });
}

void LGInstallProgressiveBlurHooks(void) {
  static BOOL gDoneFrost = NO;
  if (gDoneFrost) return;
  gDoneFrost = YES;
  LG27HookMessage([UINavigationBar class], @selector(layoutSubviews), (IMP)hook_navbar_layoutSubviews, &orig_navbar_layoutSubviews);
}
