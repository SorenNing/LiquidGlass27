#pragma once
#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

void LGDockModuleInstall(void);
void LGDockModuleRefreshAll(void);
void LGDockModuleHandleBackboardStateChange(void);
void LGDockModuleScanExistingWindows(void);

#ifdef __cplusplus
}
#endif
