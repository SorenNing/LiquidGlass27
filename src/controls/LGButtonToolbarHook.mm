#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "LGHookUtils.h"
#import "../config/LGConfig.h"
#import "../render/LGGlassSurfaceView.h"

static const void *kLGToolbarSurfaceKey = &kLGToolbarSurfaceKey;
static const void *kLGButtonSurfaceKey = &kLGButtonSurfaceKey;

static IMP orig_toolbar_layoutSubviews = NULL;
static IMP orig_button_layoutSubviews = NULL;
static IMP orig_button_touchesBegan = NULL;
static IMP orig_button_touchesMoved = NULL;
static IMP orig_button_touchesEnded = NULL;
static IMP orig_button_touchesCancelled = NULL;

static BOOL LGIsGlassEligibleButton(UIButton *btn) {
  if (CGRectIsEmpty(btn.bounds)) return NO;
  if (btn.bounds.size.width < 28.0 || btn.bounds.size.height < 28.0) return NO;
  if (btn.bounds.size.width > 340.0 || btn.bounds.size.height > 90.0) return NO;
  // Apply to pill/capsule/bar buttons or buttons with visible background/tinted style
  if (btn.buttonType == UIButtonTypeSystem || btn.backgroundColor != nil || btn.layer.cornerRadius >= 12.0) {
    UIView *sv = btn.superview;
    while (sv) {
      NSString *cls = NSStringFromClass([sv class]);
      if ([cls containsString:@"UIToolbar"] || [cls containsString:@"UINavigationBar"] ||
          [cls containsString:@"_UIButtonBar"]) {
        return YES;
      }
      sv = sv.superview;
    }
  }
  return NO;
}

static void LGEnsureToolbarGlass(UIToolbar *tb) {
  LGConfig *cfg = [LGConfig sharedConfig];
  LGGlassSurfaceView *surface = objc_getAssociatedObject(tb, kLGToolbarSurfaceKey);
  if (!surface) {
    surface = [[LGGlassSurfaceView alloc] initWithFrame:tb.bounds];
    surface.cornerRadiusValue = -1.0;
    surface.interactive = NO;
    [tb insertSubview:surface atIndex:0];
    objc_setAssociatedObject(tb, kLGToolbarSurfaceKey, surface, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  surface.meltSpacing = cfg.groupSpacing;
  for (UIView *sub in tb.subviews) {
    NSString *cls = NSStringFromClass([sub class]);
    if ([cls containsString:@"Background"] || [cls containsString:@"Backdrop"]) {
      sub.alpha = 0.0;
    }
  }
  CGRect pill = CGRectInset(tb.bounds, 12.0, 4.0);
  if (!CGRectIsEmpty(pill)) {
    surface.frame = pill;
    [tb sendSubviewToBack:surface];
  }
}

static void hook_toolbar_layoutSubviews(UIToolbar *self, SEL _cmd) {
  if (orig_toolbar_layoutSubviews) {
    ((void (*)(id, SEL))orig_toolbar_layoutSubviews)(self, _cmd);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableButtonToolbar) return;
  LGEnsureToolbarGlass(self);
}

static void hook_button_layoutSubviews(UIButton *self, SEL _cmd) {
  if (orig_button_layoutSubviews) {
    ((void (*)(id, SEL))orig_button_layoutSubviews)(self, _cmd);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableButtonToolbar) return;
  if (!LGIsGlassEligibleButton(self)) return;

  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGButtonSurfaceKey);
  if (!surface) {
    surface = [[LGGlassSurfaceView alloc] initWithFrame:self.bounds];
    surface.cornerRadiusValue = -1.0;
    surface.interactive = YES;
    [self insertSubview:surface atIndex:0];
    objc_setAssociatedObject(self, kLGButtonSurfaceKey, surface, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  surface.frame = self.bounds;
  [self sendSubviewToBack:surface];
}

static void hook_button_touchesBegan(UIButton *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_button_touchesBegan) {
    ((void (*)(id, SEL, id, id))orig_button_touchesBegan)(self, _cmd, touches, event);
  }
  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGButtonSurfaceKey);
  if (surface) {
    CGPoint pt = [[touches anyObject] locationInView:surface];
    [surface handlePressBeganAtPoint:pt isMouse:NO];
  }
}

static void hook_button_touchesMoved(UIButton *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_button_touchesMoved) {
    ((void (*)(id, SEL, id, id))orig_button_touchesMoved)(self, _cmd, touches, event);
  }
  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGButtonSurfaceKey);
  if (surface) {
    CGPoint pt = [[touches anyObject] locationInView:surface];
    [surface handlePressMovedToPoint:pt];
  }
}

static void hook_button_touchesEnded(UIButton *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_button_touchesEnded) {
    ((void (*)(id, SEL, id, id))orig_button_touchesEnded)(self, _cmd, touches, event);
  }
  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGButtonSurfaceKey);
  if (surface) [surface handlePressEnded];
}

static void hook_button_touchesCancelled(UIButton *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_button_touchesCancelled) {
    ((void (*)(id, SEL, id, id))orig_button_touchesCancelled)(self, _cmd, touches, event);
  }
  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGButtonSurfaceKey);
  if (surface) [surface handlePressEnded];
}

void LGInstallButtonToolbarHooks(void) {
  static BOOL gDoneBtnTb = NO;
  if (gDoneBtnTb) return;
  gDoneBtnTb = YES;

  LG27HookMessage([UIToolbar class], @selector(layoutSubviews), (IMP)hook_toolbar_layoutSubviews, &orig_toolbar_layoutSubviews);

  Class btnCls = [UIButton class];
  LG27HookMessage(btnCls, @selector(layoutSubviews), (IMP)hook_button_layoutSubviews, &orig_button_layoutSubviews);
  LG27HookMessage(btnCls, @selector(touchesBegan:withEvent:), (IMP)hook_button_touchesBegan, &orig_button_touchesBegan);
  LG27HookMessage(btnCls, @selector(touchesMoved:withEvent:), (IMP)hook_button_touchesMoved, &orig_button_touchesMoved);
  LG27HookMessage(btnCls, @selector(touchesEnded:withEvent:), (IMP)hook_button_touchesEnded, &orig_button_touchesEnded);
  LG27HookMessage(btnCls, @selector(touchesCancelled:withEvent:), (IMP)hook_button_touchesCancelled, &orig_button_touchesCancelled);
}
