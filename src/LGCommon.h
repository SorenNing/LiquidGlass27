#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <stdint.h>
#import "LGGlassIPC.h"
#import "LGGlassPrefs.h"

NS_ASSUME_NONNULL_BEGIN

// Unified per-layer CABackdropLayer lock policy shared by Notification & Folder modules.
// Only ONE hook per CABackdropLayer setter is installed in SpringBoard.
@interface LGBackdropLock : NSObject
@property(nonatomic, weak, nullable) CALayer *layer;
@property(nonatomic) BOOL active;
@property(nonatomic) BOOL applying;
@property(nonatomic) BOOL recordOriginals;
@property(nonatomic) BOOL suppressVisualStyling;
@property(nonatomic) double targetScale;
@property(nonatomic) BOOL targetReducesBitDepth;
@property(nonatomic, copy, nullable) NSString *groupName;
@property(nonatomic, copy, nullable) NSString *groupNamespace;
@property(nonatomic, strong, nullable) id cachedFilter;
@property(nonatomic, copy, nullable) NSArray *originalFilters;
@property(nonatomic, strong, nullable) id originalScale;
@property(nonatomic, strong, nullable) id originalEnabled;
@property(nonatomic, strong, nullable) NSMutableDictionary<NSString *, id> *originalConfiguration;
@property(nonatomic) CGColorRef _Nullable originalBackgroundColor;
@property(nonatomic, strong, nullable) id originalCompositingFilter;
@end

#ifdef __cplusplus
extern "C" {
#endif

Class _Nullable LGBackdropLayerClass(void);
Class _Nullable LGFilterClass(void);
Class _Nullable LGMaterialClass(void);
SEL LGFilterWithTypeSelector(void);
SEL LGGroupNameSelector(void);
SEL LGTypeSelector(void);

uint64_t LGBackboardReadyState(void);
BOOL LGBackboardIsReady(void);
BOOL LGBackboardIsProbeMode(void);
void LGHandleBackboardStateChange(void);

LGGlassPrefs LGCurrentPrefs(void);
LGGlassPrefs LGReloadPrefsFromDisk(void);
BOOL LGNotificationModuleEnabled(void);
BOOL LGFolderModuleEnabled(void);
BOOL LGDockModuleEnabled(void);

void LGRegisterPrefsListener(void (^listener)(const LGGlassPrefs *prefs));
void LGRegisterReadyListener(dispatch_block_t listener);
void LGRegisterLockCompleteListener(dispatch_block_t listener);
void LGCommonStartRuntime(void);

void LGPublishGeometrySlot(uint32_t slot, uint64_t packed);
void LGInstallUnifiedBackdropLayerHooks(void);
void LGAttachBackdropLock(CALayer *layer, LGBackdropLock * _Nullable lock);
LGBackdropLock * _Nullable LGBackdropLockForLayer(CALayer * _Nullable layer);

void LGInstallMethodHook(Class _Nullable cls, SEL sel, IMP replacement, IMP _Nullable * _Nullable original);
void LGInstallTypedMethodHook(Class _Nullable cls, SEL sel, unsigned argCount,
                              const char * _Nullable retAllowed,
                              const char * _Nullable arg2Allowed,
                              IMP replacement, IMP _Nullable * _Nullable original);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
