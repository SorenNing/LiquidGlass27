#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import "LGCommon.h"
#import "LGNotificationHooks.h"
#import "LGFolderModule.h"
#import "LGDockModule.h"

#ifndef LG_TESTING
static BOOL LGIsSpringBoardProcess(void) {
    NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
    return [bundle isEqualToString:@"com.apple.springboard"] ||
           (!bundle.length && [NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]);
}

__attribute__((constructor)) static void LGTweakEntryInit(void) {
    @autoreleasepool {
        if (@available(iOS 17.0, *)) {
            if (!LGIsSpringBoardProcess()) return;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                LGCommonStartRuntime();
                // Install hooks synchronously on main thread (matching standalone Folder 27 0.1.16)
                // so SBHLibraryCategoryPodBackgroundView +layerClass swaps before App Library instantiation.
                if (NSThread.isMainThread) {
                    LGNotificationModuleInstall();
                    LGFolderModuleInstall();
                    LGDockModuleInstall();
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    LGNotificationModuleInstall();
                    LGFolderModuleInstall();
                    LGDockModuleInstall();
                    LGFolderModuleScanExistingWindows();
                    LGDockModuleScanExistingWindows();
                    LGNotificationModuleRefreshAll();
                });
                [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                    object:nil
                    queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
                        LGFolderModuleScanExistingWindows();
                        LGDockModuleScanExistingWindows();
                        LGNotificationModuleRefreshAll();
                    }];
                [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil
                    queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
                        LGFolderModuleRefreshAll();
                        LGDockModuleRefreshAll();
                        LGNotificationModuleRefreshAll();
                    }];
            });
        }
    }
}
#endif
