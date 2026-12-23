#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "LGHookUtils.h"
#import "../config/LGConfig.h"
#import "../render/LGGlassSurfaceView.h"
#import "../render/LGLensController.h"

static const void *kLGSegSurfaceKey = &kLGSegSurfaceKey;
static const void *kLGSegLensKey = &kLGSegLensKey;

static IMP orig_seg_layoutSubviews = NULL;
static IMP orig_seg_touchesBegan = NULL;
static IMP orig_seg_touchesMoved = NULL;
static IMP orig_seg_touchesEnded = NULL;
static IMP orig_seg_touchesCancelled = NULL;

static void LGEnsureSegmentedGlass(UISegmentedControl *seg) {
  LGGlassSurfaceView *surface = objc_getAssociatedObject(seg, kLGSegSurfaceKey);
  if (!surface) {
    surface = [[LGGlassSurfaceView alloc] initWithFrame:seg.bounds];
    surface.cornerRadiusValue = -1.0;
    [seg insertSubview:surface atIndex:0];
    objc_setAssociatedObject(seg, kLGSegSurfaceKey, surface, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  surface.frame = seg.bounds;
  [seg sendSubviewToBack:surface];

  LGLensController *lens = objc_getAssociatedObject(seg, kLGSegLensKey);
  if (!lens) {
    lens = [[LGLensController alloc] initWithKind:LGLensKindLens controlView:seg pillView:nil];
    objc_setAssociatedObject(seg, kLGSegLensKey, lens, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
}

static void LGUpdateSegmentedLensPlacement(UISegmentedControl *seg, CGPoint *touchPt) {
  LGLensController *lens = objc_getAssociatedObject(seg, kLGSegLensKey);
  if (!lens || seg.numberOfSegments == 0) return;

  CGRect b = seg.bounds;
  CGFloat segW = b.size.width / (CGFloat)seg.numberOfSegments;
  NSInteger idx = MAX(0, MIN((NSInteger)seg.numberOfSegments - 1, seg.selectedSegmentIndex));
  CGFloat cx = touchPt ? MAX(segW * 0.5, MIN(b.size.width - segW * 0.5, touchPt->x))
                       : (idx + 0.5) * segW;
  CGFloat restW = MAX(24.0, segW - 8.0);
  CGFloat restH = MAX(20.0, b.size.height - 8.0);
  // Exact measured.md: grows by 24 x 16 when lifted into lens
  [lens placeAtCenter:CGPointMake(cx, CGRectGetMidY(b))
             restSize:CGSizeMake(restW, restH)
           liftedSize:CGSizeMake(restW + 24.0, restH + 16.0)];
}

static void hook_seg_layoutSubviews(UISegmentedControl *self, SEL _cmd) {
  if (orig_seg_layoutSubviews) {
    ((void (*)(id, SEL))orig_seg_layoutSubviews)(self, _cmd);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableSegmented) return;
  LGEnsureSegmentedGlass(self);
  LGUpdateSegmentedLensPlacement(self, NULL);
}

static void hook_seg_touchesBegan(UISegmentedControl *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_seg_touchesBegan) {
    ((void (*)(id, SEL, id, id))orig_seg_touchesBegan)(self, _cmd, touches, event);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableSegmented) return;
  LGEnsureSegmentedGlass(self);
  CGPoint pt = [[touches anyObject] locationInView:self];
  LGUpdateSegmentedLensPlacement(self, &pt);
  LGLensController *lens = objc_getAssociatedObject(self, kLGSegLensKey);
  [lens lift];
}

static void hook_seg_touchesMoved(UISegmentedControl *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_seg_touchesMoved) {
    ((void (*)(id, SEL, id, id))orig_seg_touchesMoved)(self, _cmd, touches, event);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableSegmented) return;
  CGPoint pt = [[touches anyObject] locationInView:self];
  LGUpdateSegmentedLensPlacement(self, &pt);
}

static void hook_seg_touchesEnded(UISegmentedControl *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_seg_touchesEnded) {
    ((void (*)(id, SEL, id, id))orig_seg_touchesEnded)(self, _cmd, touches, event);
  }
  LGLensController *lens = objc_getAssociatedObject(self, kLGSegLensKey);
  if (lens) {
    LGUpdateSegmentedLensPlacement(self, NULL);
    [lens lower];
  }
}

static void hook_seg_touchesCancelled(UISegmentedControl *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_seg_touchesCancelled) {
    ((void (*)(id, SEL, id, id))orig_seg_touchesCancelled)(self, _cmd, touches, event);
  }
  LGLensController *lens = objc_getAssociatedObject(self, kLGSegLensKey);
  if (lens) {
    LGUpdateSegmentedLensPlacement(self, NULL);
    [lens lower];
  }
}

void LGInstallSegmentedHooks(void) {
  static BOOL gDoneSeg = NO;
  if (gDoneSeg) return;
  gDoneSeg = YES;
  Class cls = [UISegmentedControl class];
  LG27HookMessage(cls, @selector(layoutSubviews), (IMP)hook_seg_layoutSubviews, &orig_seg_layoutSubviews);
  LG27HookMessage(cls, @selector(touchesBegan:withEvent:), (IMP)hook_seg_touchesBegan, &orig_seg_touchesBegan);
  LG27HookMessage(cls, @selector(touchesMoved:withEvent:), (IMP)hook_seg_touchesMoved, &orig_seg_touchesMoved);
  LG27HookMessage(cls, @selector(touchesEnded:withEvent:), (IMP)hook_seg_touchesEnded, &orig_seg_touchesEnded);
  LG27HookMessage(cls, @selector(touchesCancelled:withEvent:), (IMP)hook_seg_touchesCancelled, &orig_seg_touchesCancelled);
}
