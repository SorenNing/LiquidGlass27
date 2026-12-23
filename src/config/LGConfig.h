#pragma once

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LGMaterialMode) {
  LGMaterialModeRegular = 0,
  LGMaterialModeClear = 1,
};

typedef NS_ENUM(NSInteger, LGAppearanceMode) {
  LGAppearanceModeAuto = 0,
  LGAppearanceModeLight = 1,
  LGAppearanceModeDark = 2,
};

extern NSNotificationName const LGConfigDidChangeNotification;

@interface LGConfig : NSObject

@property (nonatomic, assign, readonly) BOOL enabled;
@property (nonatomic, assign, readonly) LGMaterialMode materialMode;
@property (nonatomic, assign, readonly) LGAppearanceMode appearanceMode;
@property (nonatomic, assign, readonly) BOOL enableTabBar;
@property (nonatomic, assign, readonly) BOOL enableSwitch;
@property (nonatomic, assign, readonly) BOOL enableSlider;
@property (nonatomic, assign, readonly) BOOL enableSegmented;
@property (nonatomic, assign, readonly) BOOL enableButtonToolbar;
@property (nonatomic, assign, readonly) BOOL enableMenu;
@property (nonatomic, assign, readonly) BOOL enableProgressiveBlur;
@property (nonatomic, assign, readonly) BOOL enableFingerGlow;
@property (nonatomic, assign, readonly) CGFloat groupSpacing;

+ (instancetype)sharedConfig;
+ (NSString *)preferencesPath;
+ (NSString *)resourceBundlePath;
+ (NSString *)diagnosticLogPath;
- (void)reload;

@end

void LG27DiagLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

NS_ASSUME_NONNULL_END
