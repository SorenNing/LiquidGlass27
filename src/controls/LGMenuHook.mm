#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "LGHookUtils.h"
#import "../config/LGConfig.h"
#import "../render/LGGlassSurfaceView.h"
#import "../render/LGMetalRenderer.h"

static const void *kLGMenuSurfaceKey = &kLGMenuSurfaceKey;
static IMP orig_menu_layoutSubviews = NULL;

static void hook_menu_layoutSubviews(UIView *self, SEL _cmd) {
  if (orig_menu_layoutSubviews) {
    ((void (*)(id, SEL))orig_menu_layoutSubviews)(self, _cmd);
  }
  LGConfig *cfg = [LGConfig sharedConfig];
  if (!cfg.enabled || !cfg.enableMenu || ![LGMetalRenderer sharedRenderer].isReady) return;

  LGGlassSurfaceView *surface = objc_getAssociatedObject(self, kLGMenuSurfaceKey);
  if (!surface) {
    surface = [[LGGlassSurfaceView alloc] initWithFrame:self.bounds];
    // Exact measured.md: Menus are always regular to keep text readable
    surface.forceRegular = YES;
    surface.cornerRadiusValue = 20.0;
    surface.interactive = YES;
    [self insertSubview:surface atIndex:0];
    objc_setAssociatedObject(self, kLGMenuSurfaceKey, surface, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }

  for (UIView *sub in self.subviews) {
    NSString *clsName = NSStringFromClass([sub class]);
    if ([clsName containsString:@"Platter"] || [clsName containsString:@"Background"] ||
        [clsName containsString:@"VisualEffect"]) {
      if (sub != surface) {
        sub.alpha = 0.0;
      }
    }
  }

  surface.frame = self.bounds;
  [self sendSubviewToBack:surface];
}

void LGInstallMenuHooks(void) {
  static BOOL gDoneMenu = NO;
  if (gDoneMenu) return;
  gDoneMenu = YES;

  Class cls = NSClassFromString(@"_UIContextMenuContainerView");
  if (!cls) cls = NSClassFromString(@"_UIContextMenuPlatterTransitionView");
  if (cls) {
    LG27HookMessage(cls, @selector(layoutSubviews), (IMP)hook_menu_layoutSubviews, &orig_menu_layoutSubviews);
  }
}
