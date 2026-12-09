#pragma once
#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

void LGInstallNotificationActionGlassHooks(void);
void LGRestoreAllNotificationActionGlass(void);
void LGRefreshNotificationActionView(UIView *control);

#ifdef __cplusplus
}
#endif
