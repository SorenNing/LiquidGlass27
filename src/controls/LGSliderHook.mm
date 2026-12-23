#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "LGHookUtils.h"
#import "../config/LGConfig.h"
#import "../render/LGLensController.h"

static const void *kLGSliderLensKey = &kLGSliderLensKey;

static IMP orig_slider_layoutSubviews = NULL;
static IMP orig_slider_beginTracking = NULL;
static IMP orig_slider_continueTracking = NULL;
static IMP orig_slider_endTracking = NULL;
static IMP orig_slider_cancelTracking = NULL;

static LGLensController *LGEnsureSliderLens(UISlider *slider) {
  LGLensController *ctrl = objc_getAssociatedObject(slider, kLGSliderLensKey);
  if (!ctrl) {
    UIView *thumb = [slider valueForKey:@"_thumbView"];
    ctrl = [[LGLensController alloc] initWithKind:LGLensKindThumb controlView:slider pillView:thumb];
    objc_setAssociatedObject(slider, kLGSliderLensKey, ctrl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return ctrl;
}

static void LGUpdateSliderLensPlacement(UISlider *slider, LGLensController *ctrl) {
  CGRect trackRect = [slider trackRectForBounds:slider.bounds];
  CGRect thumbRect = [slider thumbRectForBounds:slider.bounds trackRect:trackRect value:slider.value];
  CGPoint center = CGPointMake(CGRectGetMidX(thumbRect), CGRectGetMidY(thumbRect));
  // Exact measured.md dimensions: 37x24 -> 57.35x37.2
  [ctrl placeAtCenter:center
             restSize:CGSizeMake(37.0, 24.0)
           liftedSize:CGSizeMake(57.35, 37.2)];
}

static void hook_slider_layoutSubviews(UISlider *self, SEL _cmd) {
  if (orig_slider_layoutSubviews) {
    ((void (*)(id, SEL))orig_slider_layoutSubviews)(self, _cmd);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableSlider) return;
  LGLensController *ctrl = LGEnsureSliderLens(self);
  LGUpdateSliderLensPlacement(self, ctrl);
}

static BOOL hook_slider_beginTracking(UISlider *self, SEL _cmd, UITouch *touch, UIEvent *event) {
  BOOL res = orig_slider_beginTracking ? ((BOOL (*)(id, SEL, id, id))orig_slider_beginTracking)(self, _cmd, touch, event) : YES;
  LGConfig *cfg = [LGConfig sharedConfig];
  if (res && cfg.enabled && cfg.enableSlider) {
    LGLensController *ctrl = LGEnsureSliderLens(self);
    LGUpdateSliderLensPlacement(self, ctrl);
    [ctrl lift];
  }
  return res;
}

static BOOL hook_slider_continueTracking(UISlider *self, SEL _cmd, UITouch *touch, UIEvent *event) {
  BOOL res = orig_slider_continueTracking ? ((BOOL (*)(id, SEL, id, id))orig_slider_continueTracking)(self, _cmd, touch, event) : YES;
  LGConfig *cfg = [LGConfig sharedConfig];
  if (cfg.enabled && cfg.enableSlider) {
    LGLensController *ctrl = LGEnsureSliderLens(self);
    LGUpdateSliderLensPlacement(self, ctrl);
  }
  return res;
}

static void hook_slider_endTracking(UISlider *self, SEL _cmd, UITouch *touch, UIEvent *event) {
  if (orig_slider_endTracking) {
    ((void (*)(id, SEL, id, id))orig_slider_endTracking)(self, _cmd, touch, event);
  }
  LGLensController *ctrl = objc_getAssociatedObject(self, kLGSliderLensKey);
  if (ctrl) {
    LGUpdateSliderLensPlacement(self, ctrl);
    [ctrl lower];
  }
}

static void hook_slider_cancelTracking(UISlider *self, SEL _cmd, UIEvent *event) {
  if (orig_slider_cancelTracking) {
    ((void (*)(id, SEL, id))orig_slider_cancelTracking)(self, _cmd, event);
  }
  LGLensController *ctrl = objc_getAssociatedObject(self, kLGSliderLensKey);
  if (ctrl) {
    LGUpdateSliderLensPlacement(self, ctrl);
    [ctrl lower];
  }
}

void LGInstallSliderHooks(void) {
  static BOOL gDoneSlider = NO;
  if (gDoneSlider) return;
  gDoneSlider = YES;
  Class cls = [UISlider class];
  LG27HookMessage(cls, @selector(layoutSubviews), (IMP)hook_slider_layoutSubviews, &orig_slider_layoutSubviews);
  LG27HookMessage(cls, @selector(beginTrackingWithTouch:withEvent:), (IMP)hook_slider_beginTracking, &orig_slider_beginTracking);
  LG27HookMessage(cls, @selector(continueTrackingWithTouch:withEvent:), (IMP)hook_slider_continueTracking, &orig_slider_continueTracking);
  LG27HookMessage(cls, @selector(endTrackingWithTouch:withEvent:), (IMP)hook_slider_endTracking, &orig_slider_endTracking);
  LG27HookMessage(cls, @selector(cancelTrackingWithEvent:), (IMP)hook_slider_cancelTracking, &orig_slider_cancelTracking);
}
