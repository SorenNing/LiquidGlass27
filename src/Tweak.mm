#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "config/LGConfig.h"
#import "render/LGMetalRenderer.h"

extern void LGInstallSwitchHooks(void);
extern void LGInstallSliderHooks(void);
extern void LGInstallSegmentedHooks(void);
extern void LGInstallTabBarHooks(void);
extern void LGInstallButtonToolbarHooks(void);
extern void LGInstallMenuHooks(void);
extern void LGInstallProgressiveBlurHooks(void);

__attribute__((constructor))
static void LG27Initialize(void) {
  @autoreleasepool {
    [LGConfig sharedConfig];
    [LGMetalRenderer sharedRenderer];

    LGInstallSwitchHooks();
    LGInstallSliderHooks();
    LGInstallSegmentedHooks();
    LGInstallTabBarHooks();
    LGInstallButtonToolbarHooks();
    LGInstallMenuHooks();
    LGInstallProgressiveBlurHooks();
  }
}
