#pragma once
#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

void LGInstallNotificationActionGlassHooks(void);
void LGRestoreAllNotificationActionGlass(void);
void LGRefreshNotificationActionView(UIView *control);
void LGRefreshAllTrackedActionGlass(void);

#ifdef __cplusplus
}
#endif
