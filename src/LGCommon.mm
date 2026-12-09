#import "LGCommon.h"
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <os/lock.h>
#import <dlfcn.h>
#import <notify.h>
#include <stdio.h>
#include <string.h>

@implementation LGBackdropLock
- (void)setOriginalBackgroundColor:(CGColorRef)color {
    if (_originalBackgroundColor == color) return;
    if (_originalBackgroundColor) CGColorRelease(_originalBackgroundColor);
    _originalBackgroundColor = color ? CGColorRetain(color) : NULL;
}
- (void)dealloc {
    if (_originalBackgroundColor) {
        CGColorRelease(_originalBackgroundColor);
        _originalBackgroundColor = NULL;
    }
}
@end

static char kLGBackdropLockKey;
static int gLGReadyToken = -1;
static BOOL gLGReadyChecked = NO;
static uint64_t gLGReadyCached = LG_READY_OFF;
static BOOL gLGPrefsLoaded = NO;
static LGGlassPrefs gLGPrefsCached;
static int gLGSlotTokens[LG_MAX_SLOTS];
static uint64_t gLGSlotPacked[LG_MAX_SLOTS];
static BOOL gLGSlotTokensInit = NO;

static NSMutableArray<void (^)(const LGGlassPrefs *)> *gLGPrefsListeners = nil;
static NSMutableArray<dispatch_block_t> *gLGReadyListeners = nil;
static NSMutableArray<dispatch_block_t> *gLGLockListeners = nil;

typedef void (*LGMSHookMessageExFn)(Class, SEL, IMP, IMP *);
static LGMSHookMessageExFn gLGMSHook = NULL;

static IMP gLGOrigFilters = NULL;
static IMP gLGOrigEnabled = NULL;
static IMP gLGOrigScale = NULL;
static IMP gLGOrigIgnoresScreenClip = NULL;
static IMP gLGOrigMarginWidth = NULL;
static IMP gLGOrigZoom = NULL;
static IMP gLGOrigAllowsInPlace = NULL;
static IMP gLGOrigReducesBitDepth = NULL;
static IMP gLGOrigGroupName = NULL;
static IMP gLGOrigGroupNamespace = NULL;
static IMP gLGOrigUsesGlobalGroupNamespace = NULL;
static IMP gLGOrigBackgroundColor = NULL;
static IMP gLGOrigCompositingFilter = NULL;

static void LGResolveMSHook(void);
static void LGRefreshReadyFromNotify(void);

Class LGBackdropLayerClass(void) {
    static Class cls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"CABackdropLayer"); });
    return cls;
}

Class LGFilterClass(void) {
    static Class cls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"CAFilter"); });
    return cls;
}

Class LGMaterialClass(void) {
    static Class cls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"MTMaterialView"); });
    return cls;
}

SEL LGFilterWithTypeSelector(void) {
    static SEL sel = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sel = sel_registerName("filterWithType:"); });
    return sel;
}

SEL LGGroupNameSelector(void) {
    static SEL sel = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sel = sel_registerName("groupName"); });
    return sel;
}

SEL LGTypeSelector(void) {
    static SEL sel = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sel = sel_registerName("type"); });
    return sel;
}

static void LGRefreshReadyFromNotify(void) {
    if (gLGReadyToken < 0) {
        int token = -1;
        if (notify_register_check(LG_BACKBOARD_READY_STATE, &token) == NOTIFY_STATUS_OK) {
            gLGReadyToken = token;
        }
    }
    if (gLGReadyToken >= 0) {
        uint64_t val = LG_READY_OFF;
        if (notify_get_state(gLGReadyToken, &val) == NOTIFY_STATUS_OK) {
            gLGReadyCached = val;
            gLGReadyChecked = YES;
        } else {
            gLGReadyCached = LG_READY_OFF;
            gLGReadyChecked = NO;
        }
    }
}

uint64_t LGBackboardReadyState(void) {
#ifdef LG_TESTING
    return LG_READY_IDENTITY_HOOKED;
#else
    static CFAbsoluteTime gLGReadyLastCheck = 0.0;
    if (!gLGReadyChecked || gLGReadyCached == LG_READY_OFF) {
        LGRefreshReadyFromNotify();
        gLGReadyLastCheck = CFAbsoluteTimeGetCurrent();
        return gLGReadyCached;
    }
    if (gLGReadyToken >= 0) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - gLGReadyLastCheck >= 0.25) {
            gLGReadyLastCheck = now;
            int changed = 0;
            if (notify_check(gLGReadyToken, &changed) == NOTIFY_STATUS_OK && changed != 0) {
                LGRefreshReadyFromNotify();
            }
        }
    }
    return gLGReadyCached;
#endif
}

BOOL LGBackboardIsReady(void) {
    return LGBackboardReadyState() != LG_READY_OFF;
}

BOOL LGBackboardIsProbeMode(void) {
    return LGBackboardReadyState() == LG_READY_PROBE_FALLBACK;
}

void LGHandleBackboardStateChange(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LGRefreshReadyFromNotify();
        NSArray<dispatch_block_t> *copy = [gLGReadyListeners copy];
        for (dispatch_block_t block in copy) {
            block();
        }
    });
}

LGGlassPrefs LGCurrentPrefs(void) {
    if (!gLGPrefsLoaded) {
        gLGPrefsCached = LGLoadPrefs();
        gLGPrefsLoaded = YES;
    }
    return gLGPrefsCached;
}

LGGlassPrefs LGReloadPrefsFromDisk(void) {
    gLGPrefsCached = LGLoadPrefs();
    gLGPrefsLoaded = YES;
    return gLGPrefsCached;
}

BOOL LGNotificationModuleEnabled(void) {
    return LGCurrentPrefs().enableNotification != 0;
}

BOOL LGFolderModuleEnabled(void) {
    return LGCurrentPrefs().enableFolder != 0;
}

BOOL LGDockModuleEnabled(void) {
    return LGCurrentPrefs().enableDock != 0;
}

void LGRegisterPrefsListener(void (^listener)(const LGGlassPrefs *prefs)) {
    if (!listener) return;
    if (!gLGPrefsListeners) gLGPrefsListeners = [NSMutableArray array];
    [gLGPrefsListeners addObject:[listener copy]];
}

void LGRegisterReadyListener(dispatch_block_t listener) {
    if (!listener) return;
    if (!gLGReadyListeners) gLGReadyListeners = [NSMutableArray array];
    [gLGReadyListeners addObject:[listener copy]];
}

void LGRegisterLockCompleteListener(dispatch_block_t listener) {
    if (!listener) return;
    if (!gLGLockListeners) gLGLockListeners = [NSMutableArray array];
    [gLGLockListeners addObject:[listener copy]];
}

static void LGPrefsDarwinCallback(__unused CFNotificationCenterRef center,
                                  __unused void *observer,
                                  __unused CFStringRef name,
                                  __unused const void *object,
                                  __unused CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LGGlassPrefs p = LGReloadPrefsFromDisk();
        NSArray *copy = [gLGPrefsListeners copy];
        for (void (^block)(const LGGlassPrefs *) in copy) {
            block(&p);
        }
    });
}

static void LGBackboardDarwinCallback(__unused CFNotificationCenterRef center,
                                      __unused void *observer,
                                      __unused CFStringRef name,
                                      __unused const void *object,
                                      __unused CFDictionaryRef info) {
    LGHandleBackboardStateChange();
}

static void LGLockCompleteDarwinCallback(__unused CFNotificationCenterRef center,
                                         __unused void *observer,
                                         __unused CFStringRef name,
                                         __unused const void *object,
                                         __unused CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSArray<dispatch_block_t> *copy = [gLGLockListeners copy];
        for (dispatch_block_t block in copy) {
            block();
        }
    });
}

void LGCommonStartRuntime(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LGInstallUnifiedBackdropLayerHooks();
        LGReloadPrefsFromDisk();
        LGRefreshReadyFromNotify();
        CFNotificationCenterRef darwin = CFNotificationCenterGetDarwinNotifyCenter();
        CFNotificationCenterAddObserver(darwin, NULL, LGPrefsDarwinCallback,
                                        CFSTR(LG_PREFS_CHANGED_NOTIFY), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(darwin, NULL, LGBackboardDarwinCallback,
                                        CFSTR(LG_BACKBOARD_READY_NOTIFY), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(darwin, NULL, LGBackboardDarwinCallback,
                                        CFSTR(LG_BACKBOARD_SAFEMODE_NOTIFY), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(darwin, NULL, LGLockCompleteDarwinCallback,
                                        CFSTR("com.apple.springboard.lockcomplete"), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    });
}

static os_unfair_lock gLGSlotPublishLock = OS_UNFAIR_LOCK_INIT;

void LGPublishGeometrySlot(uint32_t slot, uint64_t packed) {
    if (slot >= LG_MAX_SLOTS) return;
    os_unfair_lock_lock(&gLGSlotPublishLock);
    if (!gLGSlotTokensInit) {
        for (uint32_t i = 0; i < LG_MAX_SLOTS; ++i) {
            gLGSlotTokens[i] = -1;
            gLGSlotPacked[i] = 0ULL;
        }
        gLGSlotTokensInit = YES;
    }
    if (gLGSlotTokens[slot] >= 0 && gLGSlotPacked[slot] == packed) {
        os_unfair_lock_unlock(&gLGSlotPublishLock);
        return;
    }
    if (gLGSlotTokens[slot] < 0) {
        char name[128];
        snprintf(name, sizeof(name), LG_STATE_SLOT_PREFIX "%u", slot);
        int token = -1;
        if (notify_register_check(name, &token) == NOTIFY_STATUS_OK) {
            gLGSlotTokens[slot] = token;
        }
    }
    if (gLGSlotTokens[slot] >= 0) {
        notify_set_state(gLGSlotTokens[slot], packed);
        char name[128];
        snprintf(name, sizeof(name), LG_STATE_SLOT_PREFIX "%u", slot);
        notify_post(name);
        gLGSlotPacked[slot] = packed;
    }
    os_unfair_lock_unlock(&gLGSlotPublishLock);
}

void LGAttachBackdropLock(CALayer *layer, LGBackdropLock *lock) {
    if (!layer) return;
    objc_setAssociatedObject(layer, &kLGBackdropLockKey, lock, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

LGBackdropLock *LGBackdropLockForLayer(CALayer *layer) {
    if (!layer) return nil;
    id obj = objc_getAssociatedObject(layer, &kLGBackdropLockKey);
    return [obj isKindOfClass:LGBackdropLock.class] ? (LGBackdropLock *)obj : nil;
}

static void LGSetFiltersHook(CALayer *layer, SEL cmd, NSArray *filters) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer && lock.cachedFilter) {
        if (lock.recordOriginals && NSThread.isMainThread) {
            if (!(filters.count == 1 && filters.firstObject == lock.cachedFilter)) {
                lock.originalFilters = filters ? [filters copy] : nil;
            }
        }
        if (gLGOrigFilters) ((void (*)(id, SEL, id))gLGOrigFilters)(layer, cmd, @[lock.cachedFilter]);
        return;
    }
    if (gLGOrigFilters) ((void (*)(id, SEL, id))gLGOrigFilters)(layer, cmd, filters);
}

static void LGSetEnabledHook(CALayer *layer, SEL cmd, BOOL enabled) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer) {
        if (lock.recordOriginals && NSThread.isMainThread && !enabled) {
            lock.originalEnabled = @(enabled);
        }
        if (gLGOrigEnabled) ((void (*)(id, SEL, BOOL))gLGOrigEnabled)(layer, cmd, YES);
        return;
    }
    if (gLGOrigEnabled) ((void (*)(id, SEL, BOOL))gLGOrigEnabled)(layer, cmd, enabled);
}

static void LGSetScaleHook(CALayer *layer, SEL cmd, double scale) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer) {
        double target = lock.targetScale > 0.0 ? lock.targetScale : 1.0;
        if (lock.recordOriginals && NSThread.isMainThread && fabs(scale - target) > 0.01) {
            lock.originalScale = @(scale);
        }
        if (gLGOrigScale) ((void (*)(id, SEL, double))gLGOrigScale)(layer, cmd, target);
        return;
    }
    if (gLGOrigScale) ((void (*)(id, SEL, double))gLGOrigScale)(layer, cmd, scale);
}

static void LGSetIgnoresScreenClipHook(CALayer *layer, SEL cmd, BOOL ignores) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer) {
        if (lock.recordOriginals && NSThread.isMainThread && ignores) {
            lock.originalConfiguration[@"ignoresScreenClip"] = @(ignores);
        }
        if (gLGOrigIgnoresScreenClip) ((void (*)(id, SEL, BOOL))gLGOrigIgnoresScreenClip)(layer, cmd, NO);
        return;
    }
    if (gLGOrigIgnoresScreenClip) ((void (*)(id, SEL, BOOL))gLGOrigIgnoresScreenClip)(layer, cmd, ignores);
}

static void LGSetMarginWidthHook(CALayer *layer, SEL cmd, double width) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer) {
        if (lock.recordOriginals && NSThread.isMainThread && width != 0.0) {
            lock.originalConfiguration[@"marginWidth"] = @(width);
        }
        if (gLGOrigMarginWidth) ((void (*)(id, SEL, double))gLGOrigMarginWidth)(layer, cmd, 0.0);
        return;
    }
    if (gLGOrigMarginWidth) ((void (*)(id, SEL, double))gLGOrigMarginWidth)(layer, cmd, width);
}

static void LGSetZoomHook(CALayer *layer, SEL cmd, double zoom) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer) {
        if (lock.recordOriginals && NSThread.isMainThread && zoom != 0.0) {
            lock.originalConfiguration[@"zoom"] = @(zoom);
        }
        if (gLGOrigZoom) ((void (*)(id, SEL, double))gLGOrigZoom)(layer, cmd, 0.0);
        return;
    }
    if (gLGOrigZoom) ((void (*)(id, SEL, double))gLGOrigZoom)(layer, cmd, zoom);
}

static void LGSetAllowsInPlaceHook(CALayer *layer, SEL cmd, BOOL allows) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer) {
        if (lock.recordOriginals && NSThread.isMainThread && allows) {
            lock.originalConfiguration[@"allowsInPlaceFiltering"] = @(allows);
        }
        if (gLGOrigAllowsInPlace) ((void (*)(id, SEL, BOOL))gLGOrigAllowsInPlace)(layer, cmd, NO);
        return;
    }
    if (gLGOrigAllowsInPlace) ((void (*)(id, SEL, BOOL))gLGOrigAllowsInPlace)(layer, cmd, allows);
}

static void LGSetReducesBitDepthHook(CALayer *layer, SEL cmd, BOOL reduces) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer) {
        BOOL target = lock.targetReducesBitDepth;
        if (lock.recordOriginals && NSThread.isMainThread && reduces != target) {
            lock.originalConfiguration[@"reducesCaptureBitDepth"] = @(reduces);
        }
        if (gLGOrigReducesBitDepth) ((void (*)(id, SEL, BOOL))gLGOrigReducesBitDepth)(layer, cmd, target);
        return;
    }
    if (gLGOrigReducesBitDepth) ((void (*)(id, SEL, BOOL))gLGOrigReducesBitDepth)(layer, cmd, reduces);
}

static void LGSetGroupNameHook(CALayer *layer, SEL cmd, NSString *groupName) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer && lock.groupName) {
        if (lock.recordOriginals && NSThread.isMainThread &&
            (!groupName || ![groupName isEqualToString:lock.groupName])) {
            lock.originalConfiguration[@"groupName"] = groupName ? [groupName copy] : NSNull.null;
        }
        if (gLGOrigGroupName) ((void (*)(id, SEL, id))gLGOrigGroupName)(layer, cmd, lock.groupName);
        return;
    }
    if (gLGOrigGroupName) ((void (*)(id, SEL, id))gLGOrigGroupName)(layer, cmd, groupName);
}

static void LGSetGroupNamespaceHook(CALayer *layer, SEL cmd, NSString *ns) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer && lock.groupNamespace) {
        if (lock.recordOriginals && NSThread.isMainThread &&
            (!ns || ![ns isEqualToString:lock.groupNamespace])) {
            lock.originalConfiguration[@"groupNamespace"] = ns ? [ns copy] : NSNull.null;
        }
        if (gLGOrigGroupNamespace) ((void (*)(id, SEL, id))gLGOrigGroupNamespace)(layer, cmd, lock.groupNamespace);
        return;
    }
    if (gLGOrigGroupNamespace) ((void (*)(id, SEL, id))gLGOrigGroupNamespace)(layer, cmd, ns);
}

static void LGSetUsesGlobalGroupNamespaceHook(CALayer *layer, SEL cmd, BOOL usesGlobal) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer) {
        if (lock.recordOriginals && NSThread.isMainThread && usesGlobal) {
            lock.originalConfiguration[@"usesGlobalGroupNamespace"] = @(usesGlobal);
        }
        if (gLGOrigUsesGlobalGroupNamespace) {
            ((void (*)(id, SEL, BOOL))gLGOrigUsesGlobalGroupNamespace)(layer, cmd, NO);
        }
        return;
    }
    if (gLGOrigUsesGlobalGroupNamespace) {
        ((void (*)(id, SEL, BOOL))gLGOrigUsesGlobalGroupNamespace)(layer, cmd, usesGlobal);
    }
}

static void LGSetBackgroundColorHook(CALayer *layer, SEL cmd, CGColorRef color) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer && lock.suppressVisualStyling) {
        if (NSThread.isMainThread) lock.originalBackgroundColor = color;
        if (gLGOrigBackgroundColor) ((void (*)(id, SEL, CGColorRef))gLGOrigBackgroundColor)(layer, cmd, NULL);
        return;
    }
    if (gLGOrigBackgroundColor) ((void (*)(id, SEL, CGColorRef))gLGOrigBackgroundColor)(layer, cmd, color);
}

static void LGSetCompositingFilterHook(CALayer *layer, SEL cmd, id filter) {
    LGBackdropLock *lock = LGBackdropLockForLayer(layer);
    if (lock.active && !lock.applying && lock.layer == layer && lock.suppressVisualStyling) {
        if (NSThread.isMainThread) lock.originalCompositingFilter = filter;
        if (gLGOrigCompositingFilter) ((void (*)(id, SEL, id))gLGOrigCompositingFilter)(layer, cmd, nil);
        return;
    }
    if (gLGOrigCompositingFilter) ((void (*)(id, SEL, id))gLGOrigCompositingFilter)(layer, cmd, filter);
}

static void LGInstallBackdropSetter(Class cls, SEL selector, const char *acceptedTypes,
                                    IMP replacement, IMP *originalOut) {
    if (!cls || cls == CALayer.class || !replacement || !originalOut || *originalOut) return;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != 3) return;
    char type[32];
    method_getReturnType(method, type, sizeof(type));
    if (strcmp(type, "v") != 0) return;
    method_getArgumentType(method, 2, type, sizeof(type));
    if (!strchr(acceptedTypes, type[0])) return;
    IMP prior = method_getImplementation(method);
    if (!prior || prior == replacement) return;
    class_addMethod(cls, selector, prior, method_getTypeEncoding(method));
    unsigned count = 0;
    Method *owned = class_copyMethodList(cls, &count);
    Method local = NULL;
    for (unsigned i = 0; i < count; ++i) {
        if (method_getName(owned[i]) == selector) { local = owned[i]; break; }
    }
    free(owned);
    if (!local) return;
    *originalOut = method_setImplementation(local, replacement);
}

void LGInstallUnifiedBackdropLayerHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = LGBackdropLayerClass();
        if (!cls || cls == CALayer.class) return;
        LGInstallBackdropSetter(cls, @selector(setFilters:), "@", (IMP)LGSetFiltersHook, &gLGOrigFilters);
        LGInstallBackdropSetter(cls, @selector(setEnabled:), "Bc", (IMP)LGSetEnabledHook, &gLGOrigEnabled);
        LGInstallBackdropSetter(cls, @selector(setScale:), "d", (IMP)LGSetScaleHook, &gLGOrigScale);
        LGInstallBackdropSetter(cls, sel_registerName("setIgnoresScreenClip:"), "Bc",
                                (IMP)LGSetIgnoresScreenClipHook, &gLGOrigIgnoresScreenClip);
        LGInstallBackdropSetter(cls, sel_registerName("setMarginWidth:"), "d",
                                (IMP)LGSetMarginWidthHook, &gLGOrigMarginWidth);
        LGInstallBackdropSetter(cls, sel_registerName("setZoom:"), "d",
                                (IMP)LGSetZoomHook, &gLGOrigZoom);
        LGInstallBackdropSetter(cls, sel_registerName("setAllowsInPlaceFiltering:"), "Bc",
                                (IMP)LGSetAllowsInPlaceHook, &gLGOrigAllowsInPlace);
        LGInstallBackdropSetter(cls, sel_registerName("setReducesCaptureBitDepth:"), "Bc",
                                (IMP)LGSetReducesBitDepthHook, &gLGOrigReducesBitDepth);
        LGInstallBackdropSetter(cls, sel_registerName("setGroupName:"), "@",
                                (IMP)LGSetGroupNameHook, &gLGOrigGroupName);
        LGInstallBackdropSetter(cls, sel_registerName("setGroupNamespace:"), "@",
                                (IMP)LGSetGroupNamespaceHook, &gLGOrigGroupNamespace);
        LGInstallBackdropSetter(cls, sel_registerName("setUsesGlobalGroupNamespace:"), "Bc",
                                (IMP)LGSetUsesGlobalGroupNamespaceHook, &gLGOrigUsesGlobalGroupNamespace);
        LGInstallBackdropSetter(cls, @selector(setBackgroundColor:), "^",
                                (IMP)LGSetBackgroundColorHook, &gLGOrigBackgroundColor);
        LGInstallBackdropSetter(cls, @selector(setCompositingFilter:), "@",
                                (IMP)LGSetCompositingFilterHook, &gLGOrigCompositingFilter);
    });
}

static void LGResolveMSHook(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLGMSHook = (LGMSHookMessageExFn)dlsym(RTLD_DEFAULT, "MSHookMessageEx");
        if (gLGMSHook) return;
        const char *(*jbrootFn)(const char *) = (const char *(*)(const char *))dlsym(RTLD_DEFAULT, "jbroot");
        const char *paths[] = {
            "/usr/lib/libellekit.dylib",
            "/usr/lib/libsubstrate.dylib",
            "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            "/var/jb/usr/lib/libellekit.dylib",
            "/var/jb/usr/lib/libsubstrate.dylib",
        };
        for (const char *p : paths) {
            const char *resolved = jbrootFn ? jbrootFn(p) : p;
            if (!resolved) continue;
            void *h = dlopen(resolved, RTLD_NOW | RTLD_LOCAL);
            if (h) gLGMSHook = (LGMSHookMessageExFn)dlsym(h, "MSHookMessageEx");
            if (gLGMSHook) return;
        }
    });
}

void LGInstallMethodHook(Class cls, SEL sel, IMP replacement, IMP *original) {
    if (!cls || !sel || !replacement || !original || *original) return;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    IMP prior = method_getImplementation(method);
    if (!prior || prior == replacement) return;
    const char *types = method_getTypeEncoding(method);
    if (!types) return;
    LGResolveMSHook();
    class_addMethod(cls, sel, prior, types);
    if (gLGMSHook) {
        gLGMSHook(cls, sel, replacement, original);
    } else {
        *original = method_setImplementation(class_getInstanceMethod(cls, sel), replacement);
    }
}

void LGInstallTypedMethodHook(Class cls, SEL sel, unsigned argCount,
                              const char *retAllowed, const char *arg2Allowed,
                              IMP replacement, IMP *original) {
    if (!cls || !sel || !replacement || !original || *original) return;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method || method_getNumberOfArguments(method) != argCount) return;
    if (retAllowed) {
        char rtype[32] = {};
        method_getReturnType(method, rtype, sizeof(rtype));
        if (!strchr(retAllowed, rtype[0])) return;
    }
    if (arg2Allowed && argCount >= 3) {
        char atype[32] = {};
        method_getArgumentType(method, 2, atype, sizeof(atype));
        if (!strchr(arg2Allowed, atype[0])) return;
    }
    LGInstallMethodHook(cls, sel, replacement, original);
}
