#pragma once
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// Native iOS 17 lock-screen wallpaper legibility style:
// 0 = unknown, 1 = light content (white text on dark wallpaper), 2 = dark content (black text on light wallpaper).
NSInteger LGWallpaperLegibilityStyle(void);
BOOL LGUpdateWallpaperLegibilityFromSettings(id _Nullable legibilitySettings);
void LGRegisterLegibilityChangeCallback(dispatch_block_t _Nullable callback);
void LGApplyWallpaperContrastToView(UIView * _Nullable view, BOOL allowDarkOverride);
void LGRestoreWallpaperContrastForView(UIView * _Nullable view);
void LGNotificationReloadAllPlatterPrefs(void);

#ifdef __cplusplus
}
#endif

@interface LGNotificationPlatterView : UIView
@property(nonatomic) CGFloat glassCornerRadius;
@property(nonatomic) BOOL continuousCapsule;
@property(nonatomic) NSUInteger notificationStackDepth;
@property(nonatomic) BOOL viewportCulled;
- (void)lg_setRearStackCutoutRect:(CGRect)cutoutRect cornerRadius:(CGFloat)cornerRadius;
- (void)lg_refreshGeometry;
- (void)lg_deactivate;
@end

NS_ASSUME_NONNULL_END
