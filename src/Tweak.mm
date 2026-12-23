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
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"unknown";
    LG27DiagLog(@"ctor-enter bundle=%@", bid);
    [LGConfig sharedConfig];
    [LGMetalRenderer sharedRenderer];

    LGInstallSwitchHooks();
    LGInstallSliderHooks();
    LGInstallSegmentedHooks();
    LGInstallTabBarHooks();
    LGInstallButtonToolbarHooks();
    LGInstallMenuHooks();
    LGInstallProgressiveBlurHooks();
    LG27DiagLog(@"hooks-installed ready=%d", [LGMetalRenderer sharedRenderer].isReady);
  }
}
