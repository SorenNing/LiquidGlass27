#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "LGHookUtils.h"
#import "../config/LGConfig.h"
#import "../render/LGGlassSurfaceView.h"
#import "../render/LGLensController.h"
#import "../render/LGMetalRenderer.h"

static const void *kLGTabBarSurfaceKey = &kLGTabBarSurfaceKey;
static const void *kLGTabBarLensKey = &kLGTabBarLensKey;

static IMP orig_tabbar_layoutSubviews = NULL;
static IMP orig_tabbar_touchesBegan = NULL;
static IMP orig_tabbar_touchesMoved = NULL;
static IMP orig_tabbar_touchesEnded = NULL;
static IMP orig_tabbar_touchesCancelled = NULL;

static void LGEnsureTabBarGlass(UITabBar *bar) {
  if (![LGMetalRenderer sharedRenderer].isReady) return;
  LGConfig *cfg = [LGConfig sharedConfig];
  LGGlassSurfaceView *surface = objc_getAssociatedObject(bar, kLGTabBarSurfaceKey);
  if (!surface) {
    surface = [[LGGlassSurfaceView alloc] initWithFrame:bar.bounds];
    surface.cornerRadiusValue = -1.0; // capsule
    surface.interactive = YES;
    [bar insertSubview:surface atIndex:0];
    objc_setAssociatedObject(bar, kLGTabBarSurfaceKey, surface, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  surface.meltSpacing = cfg.groupSpacing;

  // Hide default opaque background so our Metal liquid glass shows cleanly
  for (UIView *sub in bar.subviews) {
    NSString *clsName = NSStringFromClass([sub class]);
    if ([clsName containsString:@"Background"] || [clsName containsString:@"Backdrop"]) {
      sub.alpha = 0.0;
    }
  }

  // Float pill geometry + GlassGroup multi-shape merge if there are separated accessory buttons
  CGRect b = bar.bounds;
  CGFloat barH = MIN(62.0, b.size.height - 6.0);
  CGRect pillRect = CGRectInset(CGRectMake(0, 0, b.size.width, barH), 14.0, 0.0);
  surface.frame = pillRect;
  [bar sendSubviewToBack:surface];

  LGShapeSpec mainShape{
      CGRectMake(0, 0, pillRect.size.width, pillRect.size.height),
      pillRect.size.height * 0.5,
      pillRect.size.height * 0.5,
      pillRect.size.height * 0.5,
      pillRect.size.height * 0.5,
  };
  [surface setCustomShapes:&mainShape count:1];

  LGLensController *lens = objc_getAssociatedObject(bar, kLGTabBarLensKey);
  if (!lens) {
    lens = [[LGLensController alloc] initWithKind:LGLensKindLens controlView:bar pillView:nil];
    objc_setAssociatedObject(bar, kLGTabBarLensKey, lens, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
}

static void LGUpdateTabBarLensPlacement(UITabBar *bar, CGPoint *touchPt) {
  LGLensController *lens = objc_getAssociatedObject(bar, kLGTabBarLensKey);
  NSUInteger count = bar.items.count;
  if (!lens || count == 0) return;

  CGRect b = bar.bounds;
  CGFloat itemW = (b.size.width - 28.0) / (CGFloat)count;
  NSInteger idx = 0;
  if (bar.selectedItem) {
    NSUInteger found = [bar.items indexOfObject:bar.selectedItem];
    if (found != NSNotFound) idx = (NSInteger)found;
  }
  CGFloat cx = touchPt ? MAX(14.0 + itemW * 0.5, MIN(b.size.width - 14.0 - itemW * 0.5, touchPt->x))
                       : (14.0 + (idx + 0.5) * itemW);
  CGFloat cy = MIN(62.0, b.size.height - 6.0) * 0.5;
  CGFloat restW = MAX(48.0, itemW - 8.0);
  CGFloat restH = MAX(40.0, MIN(54.0, b.size.height - 12.0));
  // Exact measured.md: Tab lens grows by 16 x 16
  [lens placeAtCenter:CGPointMake(cx, cy)
             restSize:CGSizeMake(restW, restH)
           liftedSize:CGSizeMake(restW + 16.0, restH + 16.0)];
}

static void hook_tabbar_layoutSubviews(UITabBar *self, SEL _cmd) {
  if (orig_tabbar_layoutSubviews) {
    ((void (*)(id, SEL))orig_tabbar_layoutSubviews)(self, _cmd);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableTabBar) return;
  LGEnsureTabBarGlass(self);
  LGUpdateTabBarLensPlacement(self, NULL);
}

static void hook_tabbar_touchesBegan(UITabBar *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_tabbar_touchesBegan) {
    ((void (*)(id, SEL, id, id))orig_tabbar_touchesBegan)(self, _cmd, touches, event);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableTabBar) return;
  LGEnsureTabBarGlass(self);
  CGPoint pt = [[touches anyObject] locationInView:self];
  LGUpdateTabBarLensPlacement(self, &pt);
  LGLensController *lens = objc_getAssociatedObject(self, kLGTabBarLensKey);
  [lens lift];
  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGTabBarSurfaceKey);
  [surface handlePressBeganAtPoint:[self convertPoint:pt toView:surface] isMouse:NO];
}

static void hook_tabbar_touchesMoved(UITabBar *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_tabbar_touchesMoved) {
    ((void (*)(id, SEL, id, id))orig_tabbar_touchesMoved)(self, _cmd, touches, event);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableTabBar) return;
  CGPoint pt = [[touches anyObject] locationInView:self];
  LGUpdateTabBarLensPlacement(self, &pt);
  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGTabBarSurfaceKey);
  [surface handlePressMovedToPoint:[self convertPoint:pt toView:surface]];
}

static void hook_tabbar_touchesEnded(UITabBar *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_tabbar_touchesEnded) {
    ((void (*)(id, SEL, id, id))orig_tabbar_touchesEnded)(self, _cmd, touches, event);
  }
  LGLensController *lens = objc_getAssociatedObject(self, kLGTabBarLensKey);
  if (lens) {
    LGUpdateTabBarLensPlacement(self, NULL);
    [lens lower];
  }
  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGTabBarSurfaceKey);
  [surface handlePressEnded];
}

static void hook_tabbar_touchesCancelled(UITabBar *self, SEL _cmd, NSSet<UITouch *> *touches, UIEvent *event) {
  if (orig_tabbar_touchesCancelled) {
    ((void (*)(id, SEL, id, id))orig_tabbar_touchesCancelled)(self, _cmd, touches, event);
  }
  LGLensController *lens = objc_getAssociatedObject(self, kLGTabBarLensKey);
  if (lens) {
    LGUpdateTabBarLensPlacement(self, NULL);
    [lens lower];
  }
  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGTabBarSurfaceKey);
  [surface handlePressEnded];
}

void LGInstallTabBarHooks(void) {
  static BOOL gDoneTabBar = NO;
  if (gDoneTabBar) return;
  gDoneTabBar = YES;
  Class cls = [UITabBar class];
  LG27HookMessage(cls, @selector(layoutSubviews), (IMP)hook_tabbar_layoutSubviews, &orig_tabbar_layoutSubviews);
  LG27HookMessage(cls, @selector(touchesBegan:withEvent:), (IMP)hook_tabbar_touchesBegan, &orig_tabbar_touchesBegan);
  LG27HookMessage(cls, @selector(touchesMoved:withEvent:), (IMP)hook_tabbar_touchesMoved, &orig_tabbar_touchesMoved);
  LG27HookMessage(cls, @selector(touchesEnded:withEvent:), (IMP)hook_tabbar_touchesEnded, &orig_tabbar_touchesEnded);
  LG27HookMessage(cls, @selector(touchesCancelled:withEvent:), (IMP)hook_tabbar_touchesCancelled, &orig_tabbar_touchesCancelled);
}
