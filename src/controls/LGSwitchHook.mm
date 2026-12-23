#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "LGHookUtils.h"
#import "../config/LGConfig.h"
#import "../render/LGLensController.h"

static const void *kLGSwitchLensKey = &kLGSwitchLensKey;
static const void *kLGSwitchTouchActiveKey = &kLGSwitchTouchActiveKey;

static IMP orig_switch_layoutSubviews = NULL;
static IMP orig_switch_touchesBegan = NULL;
static IMP orig_switch_touchesMoved = NULL;
static IMP orig_switch_touchesEnded = NULL;
static IMP orig_switch_touchesCancelled = NULL;

static UIView *LGFindSwitchThumbView(UISwitch *sw) {
  for (UIView *sub in sw.subviews) {
    for (UIView *inner in sub.subviews) {
      if ([NSStringFromClass([inner class]) containsString:@"Thumb"] ||
          (inner.bounds.size.width >= 20 && inner.bounds.size.width <= 42 &&
           fabs(inner.bounds.size.width - inner.bounds.size.height) < 12.0)) {
        return inner;
      }
    }
  }
  return nil;
}

static LGLensController *LGEnsureSwitchLens(UISwitch *sw) {
  LGLensController *ctrl = objc_getAssociatedObject(sw, kLGSwitchLensKey);
  if (!ctrl) {
    UIView *thumb = LGFindSwitchThumbView(sw);
    ctrl = [[LGLensController alloc] initWithKind:LGLensKindKnob controlView:sw pillView:thumb];
    objc_setAssociatedObject(sw, kLGSwitchLensKey, ctrl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return ctrl;
}

static void LGUpdateSwitchLensPlacement(UISwitch *sw, LGLensController *ctrl, CGPoint *dragPt) {
  CGRect b = sw.bounds;
  if (CGRectIsEmpty(b)) return;
  CGSize restSize = CGSizeMake(37.0, 24.0);
  CGSize liftedSize = CGSizeMake(58.0, 38.33); // Exact measured.md dimensions
  CGFloat pad = 2.0;
  CGFloat minX = pad + restSize.width * 0.5;
  CGFloat maxX = b.size.width - pad - restSize.width * 0.5;
  CGFloat cx = sw.isOn ? maxX : minX;
  if (dragPt) {
    cx = MAX(minX - 6.0, MIN(maxX + 6.0, dragPt->x));
  }
  [ctrl placeAtCenter:CGPointMake(cx, CGRectGetMidY(b))
             restSize:restSize
           liftedSize:liftedSize];
}

static void hook_switch_layoutSubviews(UISwitch *self, SEL _cmd) {
  if (orig_switch_layoutSubviews) {
    ((void (*)(id, SEL))orig_switch_layoutSubviews)(self, _cmd);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableSwitch) return;
  LGLensController *ctrl = LGEnsureSwitchLens(self);
  if (![objc_getAssociatedObject(self, kLGSwitchTouchActiveKey) boolValue]) {
    LGUpdateSwitchLensPlacement(self, ctrl, NULL);
  }
}

static void hook_switch_touchesBegan(UISwitch *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_switch_touchesBegan) {
    ((void (*)(id, SEL, id, id))orig_switch_touchesBegan)(self, _cmd, touches, event);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableSwitch) return;
  objc_setAssociatedObject(self, kLGSwitchTouchActiveKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  LGLensController *ctrl = LGEnsureSwitchLens(self);
  CGPoint pt = [[touches anyObject] locationInView:self];
  LGUpdateSwitchLensPlacement(self, ctrl, &pt);
  [ctrl lift];
}

static void hook_switch_touchesMoved(UISwitch *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_switch_touchesMoved) {
    ((void (*)(id, SEL, id, id))orig_switch_touchesMoved)(self, _cmd, touches, event);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableSwitch) return;
  LGLensController *ctrl = LGEnsureSwitchLens(self);
  CGPoint pt = [[touches anyObject] locationInView:self];
  LGUpdateSwitchLensPlacement(self, ctrl, &pt);
}

static void hook_switch_touchesEnded(UISwitch *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_switch_touchesEnded) {
    ((void (*)(id, SEL, id, id))orig_switch_touchesEnded)(self, _cmd, touches, event);
  }
  objc_setAssociatedObject(self, kLGSwitchTouchActiveKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  LGLensController *ctrl = objc_getAssociatedObject(self, kLGSwitchLensKey);
  if (ctrl) {
    LGUpdateSwitchLensPlacement(self, ctrl, NULL);
    [ctrl lower];
  }
}

static void hook_switch_touchesCancelled(UISwitch *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_switch_touchesCancelled) {
    ((void (*)(id, SEL, id, id))orig_switch_touchesCancelled)(self, _cmd, touches, event);
  }
  objc_setAssociatedObject(self, kLGSwitchTouchActiveKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  LGLensController *ctrl = objc_getAssociatedObject(self, kLGSwitchLensKey);
  if (ctrl) {
    LGUpdateSwitchLensPlacement(self, ctrl, NULL);
    [ctrl lower];
  }
}

void LGInstallSwitchHooks(void) {
  static BOOL gDoneSwitch = NO;
  if (gDoneSwitch) return;
  gDoneSwitch = YES;
  Class cls = [UISwitch class];
  LG27HookMessage(cls, @selector(layoutSubviews), (IMP)hook_switch_layoutSubviews, &orig_switch_layoutSubviews);
  LG27HookMessage(cls, @selector(touchesBegan:withEvent:), (IMP)hook_switch_touchesBegan, &orig_switch_touchesBegan);
  LG27HookMessage(cls, @selector(touchesMoved:withEvent:), (IMP)hook_switch_touchesMoved, &orig_switch_touchesMoved);
  LG27HookMessage(cls, @selector(touchesEnded:withEvent:), (IMP)hook_switch_touchesEnded, &orig_switch_touchesEnded);
  LG27HookMessage(cls, @selector(touchesCancelled:withEvent:), (IMP)hook_switch_touchesCancelled, &orig_switch_touchesCancelled);
}
