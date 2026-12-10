#import "LGFolderModule.h"
#import "LGCommon.h"
#import "LGGlassIPC.h"
#import "LGGlassSlots.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <unistd.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool gLGFolderUsedSlots[LG_FOLDER_SLOT_COUNT] = {};
static uint8_t gLGFolderRefreshVariant = 0;
static char kLGFolderBindingKey, kLGFolderLifecycleKey, kLGFolderMaterialBindingKey;

@class LGFolderBinding;
@class LGFolderLifecycle;
@class LGSmallFolderBackdropView;

static Class LGSmallFolderClass(void);
static Class LGAdditionalItemsIndicatorClass(void);
static Class LGLibraryPodClass(void);
static SEL LGContinuousCornerRadiusSel(void);
static SEL LGBackgroundViewSel(void);
static SEL LGSetBackgroundViewSel(void);
static BOOL LGIsSmallFolderView(UIView *view);
static BOOL LGIsLibraryPodView(UIView *view);
static BOOL LGFolderSignature(Method method, unsigned count);
static NSHashTable<UIView *> *LGSeenFolders(void);
static LGFolderLifecycle *LGFolderLifecycleFor(UIView *view);
static BOOL LGFolderNativeUpdating(UIView *owner);
static void LGFolderRefresh(UIView *view);
static void LGFolderRefreshBody(UIView *view);
static void LGFolderRestore(LGFolderBinding *binding);
static BOOL LGFolderApply(LGFolderBinding *binding, NSString *name, BOOL probe);
static void LGFolderInstallLibraryLayerClass(void);
static void LGFolderInstallLibraryStylingHook(void);
static void LGFolderInstallAllHooks(void);

static Class LGSmallFolderClass(void) {
    static Class cls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"SBFolderIconImageView"); });
    return cls;
}

static Class LGAdditionalItemsIndicatorClass(void) {
    static Class cls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"SBHLibraryAdditionalItemsIndicatorIconImageView"); });
    return cls;
}

static Class LGLibraryPodClass(void) {
    static Class cls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"SBHLibraryCategoryPodBackgroundView"); });
    return cls;
}

static SEL LGContinuousCornerRadiusSel(void) {
    static SEL sel = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sel = sel_registerName("continuousCornerRadius"); });
    return sel;
}

static SEL LGBackgroundViewSel(void) {
    static SEL sel = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sel = sel_registerName("backgroundView"); });
    return sel;
}

static SEL LGSetBackgroundViewSel(void) {
    static SEL sel = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sel = sel_registerName("setBackgroundView:"); });
    return sel;
}

static BOOL LGIsSmallFolderView(UIView *view) {
    Class smallCls = LGSmallFolderClass();
    if (!view || !smallCls || ![view isKindOfClass:smallCls]) return NO;
    Class indicatorCls = LGAdditionalItemsIndicatorClass();
    if (indicatorCls && [view isKindOfClass:indicatorCls]) return NO;
    return YES;
}

static BOOL LGIsLibraryPodView(UIView *view) {
    Class cls = LGLibraryPodClass();
    return view && cls && [view isKindOfClass:cls];
}

// Pure CABackdropLayer background view installed via SBFolderIconImageView -setBackgroundView:
// so desktop small folders never merge into MTMaterialView shared capture groups.
@interface LGSmallFolderBackdropView : UIView
@end
@implementation LGSmallFolderBackdropView
+ (Class)layerClass { return LGBackdropLayerClass() ?: CALayer.class; }
@end

@interface LGFolderBinding : NSObject
@property(nonatomic) uint32_t localSlot; // [0 .. 511]
@property(nonatomic) uint32_t globalSlot; // LG_FOLDER_SLOT_BASE + localSlot
@property(nonatomic) uint64_t packed;
@property(nonatomic) uint64_t cachedReadyState;
@property(nonatomic) uint8_t cachedRefreshVariant;
@property(nonatomic) CGFloat cachedWidth;
@property(nonatomic) CGFloat cachedHeight;
@property(nonatomic) BOOL cachedDark;
@property(nonatomic) float cachedShadowOpacity;
@property(nonatomic) BOOL active;
@property(nonatomic) BOOL needsConfigSync;
@property(nonatomic) BOOL backdropIsMaterialRoot;
@property(nonatomic) BOOL suppressVisualStyling;
@property(nonatomic) BOOL probe;
@property(nonatomic, weak) UIView *owner;
@property(nonatomic, weak) UIView *material;
@property(nonatomic, weak) CALayer *backdrop;
@property(nonatomic, strong) LGBackdropLock *lock;
@property(nonatomic, copy) NSString *filterName;
@property(nonatomic, copy) NSString *groupName;
@property(nonatomic, strong) id cachedFilter;
@end

@implementation LGFolderBinding
- (void)dealloc {
    uint32_t localSlot = self.localSlot;
    uint32_t globalSlot = self.globalSlot;
    BOOL hadPacked = (self.packed != 0ULL);
    void (^cleanup)(void) = ^{
        if (hadPacked) {
            LGPublishGeometrySlot(globalSlot, 0ULL);
        }
        LGSlotRelease(gLGFolderUsedSlots, LG_FOLDER_SLOT_COUNT, localSlot);
    };
    if (NSThread.isMainThread) cleanup();
    else dispatch_async(dispatch_get_main_queue(), cleanup);
}
@end

@interface LGFolderWeakRef : NSObject
@property(nonatomic, weak) LGFolderBinding *binding;
@end
@implementation LGFolderWeakRef
@end

@interface LGFolderLifecycle : NSObject
@property(nonatomic) BOOL refreshing;
@property(nonatomic) NSUInteger nativeDepth;
@property(nonatomic) NSUInteger retryAttempts;
@property(nonatomic) BOOL retryScheduled;
@property(nonatomic) NSUInteger previousGeneration;
@property(nonatomic, strong) LGFolderBinding *previousBinding;
@property(nonatomic, strong) LGSmallFolderBackdropView *ownedSmallBackdropView;
@property(nonatomic) CGFloat savedSmallCornerRadius;
@property(nonatomic, weak) CALayer *shadowHost;
@property(nonatomic, strong) CALayer *shadowBaseline;
@property(nonatomic) CGRect shadowRect;
@property(nonatomic) CGFloat shadowCorner;
@end
@implementation LGFolderLifecycle
@end

static NSHashTable<UIView *> *LGSeenFolders(void) {
    static NSHashTable *seen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = [NSHashTable weakObjectsHashTable]; });
    return seen;
}

static LGFolderLifecycle *LGFolderLifecycleFor(UIView *view) {
    LGFolderLifecycle *state = objc_getAssociatedObject(view, &kLGFolderLifecycleKey);
    if (!state && view) {
        state = [LGFolderLifecycle new];
        objc_setAssociatedObject(view, &kLGFolderLifecycleKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

static BOOL LGFolderNativeUpdating(UIView *owner) {
    LGFolderLifecycle *state = owner ? objc_getAssociatedObject(owner, &kLGFolderLifecycleKey) : nil;
    return state && state.nativeDepth > 0;
}

static LGFolderBinding *LGFolderAssociatedBinding(id object, const void *key) {
    if (!object) return nil;
    id raw = objc_getAssociatedObject(object, key);
    return [raw isKindOfClass:LGFolderWeakRef.class] ? ((LGFolderWeakRef *)raw).binding : nil;
}

static void LGFolderSetWeakBinding(id object, const void *key, LGFolderBinding *binding) {
    if (!object) return;
    LGFolderWeakRef *box = nil;
    if (binding) {
        box = [LGFolderWeakRef new];
        box.binding = binding;
    }
    objc_setAssociatedObject(object, key, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static id LGFolderValue(CALayer *layer, NSString *key) {
    @try { return [layer valueForKey:key]; }
    @catch (__unused NSException *ex) { return nil; }
}

static void LGFolderSetIfChanged(CALayer *layer, NSString *key, id value) {
    @try {
        id current = [layer valueForKey:key];
        if (current == value || (current && value && [current isEqual:value])) return;
        [layer setValue:value forKey:key];
    } @catch (__unused NSException *ex) {}
}

static NSMutableDictionary<NSString *, id> *LGFolderCopyConfiguration(CALayer *layer) {
    NSMutableDictionary<NSString *, id> *saved = [NSMutableDictionary dictionary];
    NSArray<NSString *> *keys = @[
        @"enabled", @"scale", @"ignoresScreenClip", @"marginWidth", @"zoom",
        @"allowsInPlaceFiltering", @"reducesCaptureBitDepth", @"zoomEnabled",
        @"usesGlobalGroupNamespace", @"layerUsesCoreImageFilters",
        @"windowServerAware", @"groupName", @"groupNamespace"
    ];
    for (NSString *k in keys) {
        id v = LGFolderValue(layer, k);
        saved[k] = v ?: NSNull.null;
    }
    return saved;
}

static void LGFolderRestoreConfiguration(CALayer *layer, NSDictionary<NSString *, id> *saved) {
    if (!layer || !saved) return;
    for (NSString *k in saved) {
        id v = saved[k];
        @try { [layer setValue:(v == NSNull.null ? nil : v) forKey:k]; }
        @catch (__unused NSException *ex) {}
    }
}

static BOOL LGFolderApply(LGFolderBinding *binding, NSString *name, BOOL probe) {
    CALayer *layer = binding.backdrop;
    LGBackdropLock *lock = binding.lock;
    if (!layer || !lock || !name.length) return NO;

    if (binding.active && !binding.needsConfigSync && binding.probe == probe &&
        binding.cachedFilter && [binding.filterName isEqualToString:name]) {
        NSArray *existingFilters = layer.filters;
        BOOL filterIntact = existingFilters.count == 1 && existingFilters.firstObject == binding.cachedFilter;
        BOOL stylingIntact = !binding.suppressVisualStyling ||
            (layer.backgroundColor == NULL && layer.compositingFilter == nil);
        BOOL groupIntact = YES;
        SEL groupSel = LGGroupNameSelector();
        if ([layer respondsToSelector:groupSel]) {
            id currentGroup = ((id (*)(id, SEL))objc_msgSend)(layer, groupSel);
            groupIntact = [currentGroup isKindOfClass:NSString.class] &&
                          [currentGroup isEqualToString:binding.groupName];
        }
        if (filterIntact && stylingIntact && groupIntact) return YES;
        if (!groupIntact) binding.needsConfigSync = YES;
    }

    lock.applying = YES;
    BOOL success = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try {
        if (binding.needsConfigSync) {
            double targetScale = (lock.targetScale > 0.0) ? lock.targetScale : 0.5;
            LGFolderSetIfChanged(layer, @"enabled", @YES);
            // Full 10-bit BGRA10_XR capture (reducesCaptureBitDepth=@NO eliminates 5-bit BGR5A1 banding);
            // 0.667x (128x128 Retina @2x) for small folders and 0.5x (1.5 px/pt) for large folders /
            // App Library pods, paired with zero-ghosting single-pass 9-tap Gaussian.
            LGFolderSetIfChanged(layer, @"scale", @(targetScale));
            LGFolderSetIfChanged(layer, @"ignoresScreenClip", @NO);
            LGFolderSetIfChanged(layer, @"marginWidth", @0.0);
            LGFolderSetIfChanged(layer, @"zoom", @0.0);
            LGFolderSetIfChanged(layer, @"allowsInPlaceFiltering", @NO);
            LGFolderSetIfChanged(layer, @"reducesCaptureBitDepth", @NO);
            LGFolderSetIfChanged(layer, @"zoomEnabled", @NO);
            LGFolderSetIfChanged(layer, @"usesGlobalGroupNamespace", @NO);
            LGFolderSetIfChanged(layer, @"layerUsesCoreImageFilters", @NO);
            LGFolderSetIfChanged(layer, @"windowServerAware", @NO);
            LGFolderSetIfChanged(layer, @"groupNamespace", @"com.ning.liquidglass27.folder");
            LGFolderSetIfChanged(layer, @"groupName", binding.groupName);
            binding.needsConfigSync = NO;
        }
        if (binding.suppressVisualStyling) {
            if (layer.backgroundColor != NULL) layer.backgroundColor = NULL;
            if (layer.compositingFilter != nil) layer.compositingFilter = nil;
        }
        NSArray *filters = layer.filters;
        id current = filters.count == 1 ? filters.firstObject : nil;
        SEL typeSel = LGTypeSelector();
        BOOL matches = binding.probe == probe &&
            ((binding.cachedFilter && current == binding.cachedFilter) ||
             ([current respondsToSelector:typeSel] &&
              [((id (*)(id, SEL))objc_msgSend)(current, typeSel) isEqualToString:name]));
        if (!matches) {
            Class filterCls = LGFilterClass();
            SEL factory = LGFilterWithTypeSelector();
            id filter = [filterCls respondsToSelector:factory]
                ? ((id (*)(id, SEL, id))objc_msgSend)(filterCls, factory, name)
                : nil;
            if (filter) {
                if (probe) [filter setValue:@0.01 forKey:@"inputRadius"];
                layer.filters = @[filter];
                binding.cachedFilter = filter;
                matches = YES;
            }
        } else if (!binding.cachedFilter && current) {
            binding.cachedFilter = current;
        }
        if (matches) {
            binding.filterName = name;
            binding.probe = probe;
            binding.active = YES;
            binding.needsConfigSync = NO;
            lock.cachedFilter = binding.cachedFilter;
            lock.active = YES;
            success = YES;
        }
    } @catch (__unused NSException *ex) {
        success = NO;
    } @finally {
        [CATransaction commit];
        lock.applying = NO;
    }
    return success;
}

static UIView *LGFolderDirectMaterial(UIView *view) {
    Class matCls = LGMaterialClass();
    if (!view || !matCls) return nil;
    UIView *found = nil;
    for (UIView *child in view.subviews) {
        if ([child isKindOfClass:matCls]) {
            if (found) return nil;
            found = child;
        }
    }
    return found;
}

static CGFloat LGFolderNativeRadius(UIView *target, UIView *material) {
    CGFloat radius = material.layer.cornerRadius;
    for (CALayer *child in material.layer.sublayers) {
        if (child.cornerRadius > radius) radius = child.cornerRadius;
    }
    for (UIView *v = target; v && v != target.superview.superview; v = v.superview) {
        if (v.layer.cornerRadius <= 0 || !v.clipsToBounds) continue;
        CGRect r = [v convertRect:v.bounds toView:material];
        if (fabs(r.origin.x) <= 1.0 && fabs(r.origin.y) <= 1.0 &&
            fabs(r.size.width - material.bounds.size.width) <= 1.0 &&
            fabs(r.size.height - material.bounds.size.height) <= 1.0) {
            CGFloat scale = v.bounds.size.width > 0 ? (r.size.width / v.bounds.size.width) : 1.0;
            radius = MAX(radius, v.layer.cornerRadius * scale);
        }
    }
    return MIN(radius, MIN(material.bounds.size.width, material.bounds.size.height) * 0.5);
}

static CALayer *LGFolderNativeBackdrop(UIView *material) {
    Class backdrop = LGBackdropLayerClass();
    if (!material || !backdrop) return nil;
    CALayer *__unsafe_unretained queue[64];
    unsigned depths[64];
    unsigned head = 0, tail = 1;
    queue[0] = material.layer;
    depths[0] = 0;
    CALayer *found = nil;
    while (head < tail) {
        CALayer *layer = queue[head];
        unsigned depth = depths[head++];
        if ([layer isKindOfClass:backdrop]) {
            if (found) return nil;
            found = layer;
            continue;
        }
        NSArray<CALayer *> *children = layer.sublayers;
        if (depth >= 6 && children.count) return nil;
        for (CALayer *child in children) {
            if (tail >= 64) return nil;
            queue[tail] = child;
            depths[tail++] = depth + 1;
        }
    }
    return found;
}

static BOOL LGSmallFolderSupportsBackgroundView(Class cls) {
    static Class cachedCls = Nil;
    static BOOL cachedSupported = NO;
    if (cls == cachedCls) return cachedSupported;
    Method getM = class_getInstanceMethod(cls, LGBackgroundViewSel());
    Method setM = class_getInstanceMethod(cls, LGSetBackgroundViewSel());
    BOOL ok = NO;
    if (getM && setM && LGFolderSignature(setM, 3) && method_getNumberOfArguments(getM) == 2) {
        char rtype[32];
        method_getReturnType(getM, rtype, sizeof(rtype));
        ok = (rtype[0] == '@');
    }
    cachedCls = cls;
    cachedSupported = ok;
    return ok;
}

static CGFloat LGSmallFolderRadius(UIView *view, UIView *material, LGFolderLifecycle *lifecycle) {
    CGFloat radius = material ? LGFolderNativeRadius(view, material) : 0.0;
    if (radius <= 0.0 && view) {
        static Class cachedRadCls = Nil;
        static BOOL cachedRadDouble = NO;
        SEL radSel = LGContinuousCornerRadiusSel();
        if (view.class != cachedRadCls) {
            Method m = class_getInstanceMethod(view.class, radSel);
            BOOL ok = NO;
            if (m && method_getNumberOfArguments(m) == 2) {
                char rtype[32];
                method_getReturnType(m, rtype, sizeof(rtype));
                ok = (rtype[0] == 'd');
            }
            cachedRadCls = view.class;
            cachedRadDouble = ok;
        }
        if (cachedRadDouble) {
            double r = ((double (*)(id, SEL))objc_msgSend)(view, radSel);
            if (isfinite(r) && r > 0.0) radius = (CGFloat)r;
        }
    }
    if (radius <= 0.0 && lifecycle && lifecycle.savedSmallCornerRadius > 0.0) {
        radius = lifecycle.savedSmallCornerRadius;
    }
    if (radius > 0.0 && lifecycle) lifecycle.savedSmallCornerRadius = radius;
    return radius;
}

static UIView *LGEnsureSmallFolderBackdrop(UIView *view, LGFolderLifecycle *lifecycle) {
    if (!LGIsSmallFolderView(view) || !lifecycle) return nil;
    if (!LGSmallFolderSupportsBackgroundView(view.class)) {
        return LGFolderDirectMaterial(view);
    }
    SEL bgGet = LGBackgroundViewSel();
    SEL bgSet = LGSetBackgroundViewSel();
    UIView *currentBg = ((id (*)(id, SEL))objc_msgSend)(view, bgGet);
    if ([currentBg isKindOfClass:LGSmallFolderBackdropView.class]) {
        CGFloat r = (lifecycle.savedSmallCornerRadius > 0.0 && currentBg == lifecycle.ownedSmallBackdropView)
            ? lifecycle.savedSmallCornerRadius
            : LGSmallFolderRadius(view, nil, lifecycle);
        if (r > 0.0 && fabs(currentBg.layer.cornerRadius - r) > 0.01) currentBg.layer.cornerRadius = r;
        if (!currentBg.layer.masksToBounds) currentBg.layer.masksToBounds = YES;
        if (currentBg.layer.cornerCurve != kCACornerCurveContinuous &&
            ![currentBg.layer.cornerCurve isEqualToString:kCACornerCurveContinuous]) {
            currentBg.layer.cornerCurve = kCACornerCurveContinuous;
        }
        if (CGRectIsEmpty(currentBg.bounds) && !CGRectIsEmpty(view.bounds)) {
            currentBg.frame = view.bounds;
        }
        return currentBg;
    }
    Class matCls = LGMaterialClass();
    if (!matCls || !currentBg || ![currentBg isKindOfClass:matCls]) {
        return nil;
    }
    CGFloat nativeRadius = LGSmallFolderRadius(view, currentBg, lifecycle);
    LGSmallFolderBackdropView *pure = lifecycle.ownedSmallBackdropView;
    if (!pure) {
        pure = [LGSmallFolderBackdropView new];
        pure.userInteractionEnabled = NO;
        pure.opaque = NO;
        pure.backgroundColor = nil;
        pure.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        pure.clipsToBounds = YES;
        pure.layer.masksToBounds = YES;
        pure.layer.cornerCurve = kCACornerCurveContinuous;
        lifecycle.ownedSmallBackdropView = pure;
    }
    CGRect targetBounds = !CGRectIsEmpty(currentBg.bounds) ? currentBg.bounds : view.bounds;
    if (!CGRectIsEmpty(targetBounds)) pure.frame = targetBounds;
    if (nativeRadius > 0.0) pure.layer.cornerRadius = nativeRadius;
    ++lifecycle.nativeDepth;
    @try { ((void (*)(id, SEL, id))objc_msgSend)(view, bgSet, pure); }
    @finally { --lifecycle.nativeDepth; }
    UIView *after = ((id (*)(id, SEL))objc_msgSend)(view, bgGet);
    if (after == pure) {
        if (nativeRadius > 0.0 && fabs(pure.layer.cornerRadius - nativeRadius) > 0.01) {
            pure.layer.cornerRadius = nativeRadius;
        }
        if (!pure.layer.masksToBounds) pure.layer.masksToBounds = YES;
        if (pure.layer.cornerCurve != kCACornerCurveContinuous &&
            ![pure.layer.cornerCurve isEqualToString:kCACornerCurveContinuous]) {
            pure.layer.cornerCurve = kCACornerCurveContinuous;
        }
        if (CGRectIsEmpty(pure.layer.bounds) && !CGRectIsEmpty(targetBounds)) pure.frame = targetBounds;
        return pure;
    }
    return LGFolderDirectMaterial(view);
}

static void LGRestoreSmallFolderBackdrop(UIView *view, LGFolderLifecycle *lifecycle) {
    if (!view || !lifecycle || !lifecycle.ownedSmallBackdropView) return;
    if (!LGSmallFolderSupportsBackgroundView(view.class)) {
        lifecycle.ownedSmallBackdropView = nil;
        return;
    }
    UIView *currentBg = ((id (*)(id, SEL))objc_msgSend)(view, LGBackgroundViewSel());
    if (currentBg == lifecycle.ownedSmallBackdropView) {
        ++lifecycle.nativeDepth;
        @try { ((void (*)(id, SEL, id))objc_msgSend)(view, LGSetBackgroundViewSel(), nil); }
        @finally { --lifecycle.nativeDepth; }
    }
    lifecycle.ownedSmallBackdropView = nil;
}

static UIView *LGFolderBackdropHost(UIView *view) {
    if (LGIsLibraryPodView(view)) return view;
    if (LGIsSmallFolderView(view)) return LGEnsureSmallFolderBackdrop(view, LGFolderLifecycleFor(view));
    return LGFolderDirectMaterial(view);
}

static void LGRestoreFolderShadow(LGFolderLifecycle *state) {
    CALayer *host = state.shadowHost;
    CALayer *saved = state.shadowBaseline;
    if (host && saved) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        host.shadowColor = saved.shadowColor;
        host.shadowOpacity = saved.shadowOpacity;
        host.shadowRadius = saved.shadowRadius;
        host.shadowOffset = saved.shadowOffset;
        host.shadowPath = saved.shadowPath;
        [CATransaction commit];
    }
    state.shadowHost = nil;
    state.shadowBaseline = nil;
}

static CALayer *LGFolderShadowHostLayer(UIView *view, UIView *material, CGRect *outRect) {
    CALayer *host = view.layer;
    CGRect rect = (view == material) ? material.bounds : [material convertRect:material.bounds toView:view];
    if (host.masksToBounds && view.superview && !view.superview.layer.masksToBounds) {
        host = view.superview.layer;
        rect = [material convertRect:material.bounds toView:view.superview];
    }
    if (outRect) *outRect = rect;
    return host;
}

static void LGUpdateFolderShadow(UIView *view, UIView *material, CGFloat radius) {
    LGFolderLifecycle *state = LGFolderLifecycleFor(view);
    if (!view || !material || !state) return;
    CGRect rect = CGRectZero;
    CALayer *host = LGFolderShadowHostLayer(view, material, &rect);
    if (!host || CGRectIsEmpty(rect) || !isfinite(rect.origin.x) || !isfinite(rect.origin.y)) return;

    static CGColorRef black = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        const CGFloat components[] = {0.0, 0.0, 0.0, 1.0};
        black = CGColorCreate(space, components);
        CGColorSpaceRelease(space);
    });
    LGGlassPrefs p = LGCurrentPrefs();
    float targetOpacity = LGPrefsFolderShadowOpacity(&p);
    if (state.shadowHost == host &&
        CGRectEqualToRect(state.shadowRect, rect) &&
        fabs(state.shadowCorner - radius) < 0.0001 &&
        fabsf(host.shadowOpacity - targetOpacity) <= 1e-4f &&
        fabs(host.shadowRadius - 2.8) <= 0.0001 &&
        fabs(host.shadowOffset.width) <= 0.0001 &&
        fabs(host.shadowOffset.height - 8.03) <= 0.0001 &&
        host.shadowColor && (host.shadowColor == black || CGColorEqualToColor(host.shadowColor, black)) &&
        host.shadowPath != NULL) {
        return;
    }
    if (state.shadowHost != host) {
        LGRestoreFolderShadow(state);
        CALayer *saved = [CALayer layer];
        saved.shadowColor = host.shadowColor;
        saved.shadowOpacity = host.shadowOpacity;
        saved.shadowRadius = host.shadowRadius;
        saved.shadowOffset = host.shadowOffset;
        saved.shadowPath = host.shadowPath;
        state.shadowHost = host;
        state.shadowBaseline = saved;
        state.shadowRect = CGRectNull;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    host.shadowColor = black;
    host.shadowOpacity = targetOpacity;
    host.shadowRadius = 2.8;
    host.shadowOffset = CGSizeMake(0.0, 8.03);
    CGPathRef path = CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
    host.shadowPath = path;
    CGPathRelease(path);
    [CATransaction commit];
    state.shadowRect = rect;
    state.shadowCorner = radius;
}

static void LGCancelFolderRetry(LGFolderLifecycle *state) {
    if (!state) return;
    state.retryAttempts = 0;
    state.retryScheduled = NO;
}

static void LGDeferFolder(UIView *view, LGFolderBinding *binding) {
    (void)binding;
    LGFolderLifecycle *state = LGFolderLifecycleFor(view);
    if (!state || state.retryScheduled || state.retryAttempts >= 12) return;
    state.retryScheduled = YES;
    ++state.retryAttempts;
    __weak UIView *weakView = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        UIView *strong = weakView;
        if (!strong) return;
        LGFolderLifecycle *st = LGFolderLifecycleFor(strong);
        st.retryScheduled = NO;
        LGFolderRefresh(strong);
    });
}

static void LGFolderRestore(LGFolderBinding *binding) {
    if (!binding) return;
    CALayer *layer = binding.backdrop;
    LGBackdropLock *lock = binding.lock;
    if (lock) {
        lock.active = NO;
        lock.applying = YES;
    }
    if (layer && lock) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        @try {
            layer.filters = lock.originalFilters;
            LGFolderRestoreConfiguration(layer, lock.originalConfiguration);
            if (lock.originalScale) [layer setValue:lock.originalScale forKey:@"scale"];
            if (lock.originalEnabled) [layer setValue:lock.originalEnabled forKey:@"enabled"];
            if (binding.suppressVisualStyling) {
                layer.backgroundColor = lock.originalBackgroundColor;
                layer.compositingFilter = lock.originalCompositingFilter;
            }
        } @catch (__unused NSException *ex) {}
        [CATransaction commit];
        if (LGBackdropLockForLayer(layer) == lock) {
            LGAttachBackdropLock(layer, nil);
        }
        lock.applying = NO;
    }
    if (LGFolderAssociatedBinding(binding.material, &kLGFolderMaterialBindingKey) == binding) {
        LGFolderSetWeakBinding(binding.material, &kLGFolderMaterialBindingKey, nil);
    }
    binding.active = NO;
    binding.cachedFilter = nil;
    if (binding.packed) {
        LGPublishGeometrySlot(binding.globalSlot, 0ULL);
    }
    binding.packed = 0ULL;
    UIView *owner = binding.owner;
    if (owner && objc_getAssociatedObject(owner, &kLGFolderBindingKey) == binding) {
        objc_setAssociatedObject(owner, &kLGFolderBindingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void LGFolderRefresh(UIView *view) {
    if (!NSThread.isMainThread || !view) return;
    LGFolderLifecycle *state = LGFolderLifecycleFor(view);
    if (state.refreshing || state.nativeDepth) return;
    state.refreshing = YES;
    @try { LGFolderRefreshBody(view); }
    @finally { state.refreshing = NO; }
}

static void LGFolderRefreshBody(UIView *view) {
    if (![LGSeenFolders() containsObject:view]) [LGSeenFolders() addObject:view];
    LGFolderBinding *binding = objc_getAssociatedObject(view, &kLGFolderBindingKey);
    LGFolderLifecycle *lifecycle = LGFolderLifecycleFor(view);
    if (!LGFolderModuleEnabled()) {
        LGCancelFolderRetry(lifecycle);
        LGRestoreFolderShadow(lifecycle);
        LGFolderRestore(binding);
        LGFolderRestore(lifecycle.previousBinding);
        lifecycle.previousBinding = nil;
        ++lifecycle.previousGeneration;
        LGRestoreSmallFolderBackdrop(view, lifecycle);
        return;
    }
    uint64_t ready = LGBackboardReadyState();
    if (ready != LG_READY_IDENTITY_HOOKED && ready != LG_READY_PROBE_FALLBACK) {
        if (!binding.active) LGDeferFolder(view, binding);
        return;
    }
    if (!view.window) {
        if (binding.active) LGFolderApply(binding, binding.filterName, binding.probe);
        return;
    }

    // O(1) steady-state fast path during 120Hz Home Screen / App Library scrolling:
    // skips superview radius walks, NSString formatting, convertRect & CGPath recreation.
    if (binding && binding.active && !binding.needsConfigSync && binding.owner == view &&
        binding.material && binding.backdrop && binding.cachedFilter &&
        binding.cachedReadyState == ready &&
        binding.cachedRefreshVariant == gLGFolderRefreshVariant &&
        (binding.material == view || binding.material.superview == view)) {
        CALayer *cachedLayer = binding.backdrop;
        CGRect cb = cachedLayer.bounds;
        BOOL curDark = (view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
        LGGlassPrefs curPrefs = LGCurrentPrefs();
        float curShadowOp = LGPrefsFolderShadowOpacity(&curPrefs);
        if (fabs(cb.size.width - binding.cachedWidth) <= 0.01 &&
            fabs(cb.size.height - binding.cachedHeight) <= 0.01 &&
            curDark == binding.cachedDark &&
            fabsf(curShadowOp - binding.cachedShadowOpacity) <= 1e-4f &&
            lifecycle.shadowHost != nil &&
            (!binding.suppressVisualStyling ||
             (cachedLayer.backgroundColor == NULL && cachedLayer.compositingFilter == nil))) {
            NSArray *curFilters = cachedLayer.filters;
            if (curFilters.count == 1 && curFilters.firstObject == binding.cachedFilter) {
                return;
            }
        }
    }

    UIView *material = LGFolderBackdropHost(view);
    if (!material || CGRectIsEmpty(material.bounds)) {
        LGDeferFolder(view, binding);
        return;
    }
    CALayer *layer = nil;
    if (binding && binding.material == material && binding.backdrop) {
        if (binding.backdropIsMaterialRoot && material.layer == binding.backdrop) {
            layer = binding.backdrop;
        } else if (!binding.backdropIsMaterialRoot) {
            NSArray<CALayer *> *sublayers = material.layer.sublayers;
            if (sublayers.count == 1 && sublayers.firstObject == binding.backdrop &&
                [binding.backdrop isKindOfClass:LGBackdropLayerClass()]) {
                layer = binding.backdrop;
            }
        }
    }
    if (!layer) layer = LGFolderNativeBackdrop(material);
    if (!layer || CGRectIsEmpty(layer.bounds)) {
        LGDeferFolder(view, binding);
        return;
    }

    CGFloat width = CGRectGetWidth(layer.bounds);
    CGFloat height = CGRectGetHeight(layer.bounds);
    if (width < 1.0 || height < 1.0) {
        LGDeferFolder(view, binding);
        return;
    }
    CGFloat radius = layer.cornerRadius;
    if (radius <= 0.0) {
        radius = LGIsSmallFolderView(view)
            ? LGSmallFolderRadius(view, material, lifecycle)
            : LGFolderNativeRadius(view, material);
    }
    if (!isfinite(radius) || radius < 0.0) {
        LGDeferFolder(view, binding);
        return;
    }
    radius = MIN(radius, MIN(width, height) * 0.5);

    if (binding && (binding.material != material || binding.backdrop != layer)) {
        LGFolderBinding *outgoing = binding;
        binding = nil;
        objc_setAssociatedObject(view, &kLGFolderBindingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (lifecycle.previousBinding && lifecycle.previousBinding != outgoing) {
            LGFolderRestore(lifecycle.previousBinding);
        }
        lifecycle.previousBinding = outgoing;
        NSUInteger gen = ++lifecycle.previousGeneration;
        __weak UIView *weakView = view;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2000 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            UIView *strong = weakView;
            if (!strong) return;
            LGFolderLifecycle *st = LGFolderLifecycleFor(strong);
            if (st.previousGeneration == gen && st.previousBinding == outgoing) {
                LGFolderRestore(outgoing);
                st.previousBinding = nil;
            }
        });
    }

    if (!binding) {
        uint32_t localSlot = 0;
        if (!LGSlotAcquire(gLGFolderUsedSlots, LG_FOLDER_SLOT_COUNT, &localSlot)) return;
        binding = [LGFolderBinding new];
        binding.localSlot = localSlot;
        binding.globalSlot = LG_FOLDER_SLOT_BASE + localSlot;
        binding.owner = view;
        binding.material = material;
        binding.backdrop = layer;
        binding.backdropIsMaterialRoot = (material.layer == layer);
        binding.suppressVisualStyling = LGIsLibraryPodView(view);
        binding.filterName = [NSString stringWithFormat:@LG_FILTER_PREFIX "f.%u.light.v0", localSlot];
        binding.groupName = [NSString stringWithFormat:@"com.ning.liquidglass27.f.p%d.s%u", getpid(), localSlot];
        binding.needsConfigSync = YES;

        LGBackdropLock *lock = [LGBackdropLock new];
        lock.layer = layer;
        lock.recordOriginals = YES;
        lock.suppressVisualStyling = binding.suppressVisualStyling;
        lock.targetScale = LGIsSmallFolderView(view) ? (2.0 / 3.0) : 0.5;
        lock.targetReducesBitDepth = NO;
        lock.groupName = binding.groupName;
        lock.groupNamespace = @"com.ning.liquidglass27.folder";
        lock.originalFilters = layer.filters;
        lock.originalConfiguration = LGFolderCopyConfiguration(layer);
        if (binding.suppressVisualStyling) {
            lock.originalBackgroundColor = layer.backgroundColor;
            lock.originalCompositingFilter = layer.compositingFilter;
        }
        binding.lock = lock;
        LGAttachBackdropLock(layer, lock);
        objc_setAssociatedObject(view, &kLGFolderBindingKey, binding, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        LGFolderSetWeakBinding(material, &kLGFolderMaterialBindingKey, binding);
    }

    BOOL dark = (view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    CGFloat screenScale = view.window.screen.scale > 0.0 ? view.window.screen.scale : UIScreen.mainScreen.scale;
    uint64_t packed = LGPackGeometryState((float)width, (float)height, (float)radius,
                                          (float)screenScale, dark, false);
    if (!packed) { LGDeferFolder(view, binding); return; }
    if (packed != binding.packed) {
        LGPublishGeometrySlot(binding.globalSlot, packed);
        binding.packed = packed;
    }

    NSString *filterName = binding.filterName;
    if (!filterName.length || binding.cachedRefreshVariant != gLGFolderRefreshVariant) {
        filterName = [NSString stringWithFormat:@LG_FILTER_PREFIX "f.%u.light.v%u",
                      binding.localSlot, (unsigned)gLGFolderRefreshVariant];
        binding.filterName = filterName;
    }
    if (LGFolderApply(binding, filterName, ready == LG_READY_PROBE_FALLBACK)) {
        LGCancelFolderRetry(lifecycle);
        LGUpdateFolderShadow(view, material, radius);
        LGGlassPrefs curPrefs = LGCurrentPrefs();
        binding.cachedReadyState = ready;
        binding.cachedRefreshVariant = gLGFolderRefreshVariant;
        binding.cachedWidth = width;
        binding.cachedHeight = height;
        binding.cachedDark = dark;
        binding.cachedShadowOpacity = LGPrefsFolderShadowOpacity(&curPrefs);
    } else {
        LGDeferFolder(view, binding);
    }
}

static BOOL LGFolderSignature(Method method, unsigned count) {
    if (!method || method_getNumberOfArguments(method) != count) return NO;
    char type[32];
    method_getReturnType(method, type, sizeof(type));
    if (strcmp(type, "v") != 0) return NO;
    if (count == 3) {
        method_getArgumentType(method, 2, type, sizeof(type));
        if (type[0] != '@') return NO;
    }
    return YES;
}

static BOOL gLGLibraryLayerClassInstalled = NO;
static Class LGLibraryPodLayerClass(id self, SEL cmd) {
    (void)self; (void)cmd;
    return LGBackdropLayerClass() ?: CALayer.class;
}

static void LGFolderInstallLibraryLayerClass(void) {
    if (gLGLibraryLayerClassInstalled) return;
    Class cls = LGLibraryPodClass();
    if (!cls || cls == UIView.class || ![cls isSubclassOfClass:UIView.class]) return;
    Class meta = object_getClass(cls);
    SEL selector = @selector(layerClass);
    Method method = class_getClassMethod(cls, selector);
    if (!meta || !method || method_getNumberOfArguments(method) != 2) return;
    char type[32];
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != '#') return;
    if (class_addMethod(meta, selector, (IMP)LGLibraryPodLayerClass, method_getTypeEncoding(method))) {
        gLGLibraryLayerClassInstalled = YES;
        return;
    }
    unsigned count = 0;
    Method *owned = class_copyMethodList(meta, &count);
    Method local = NULL;
    for (unsigned i = 0; i < count; ++i) {
        if (method_getName(owned[i]) == selector) { local = owned[i]; break; }
    }
    free(owned);
    if (!local) return;
    method_setImplementation(local, (IMP)LGLibraryPodLayerClass);
    gLGLibraryLayerClassInstalled = YES;
}

static IMP gLGOrigLibraryVisualStyling = NULL;
static void LGLibraryVisualStylingHook(UIView *s, SEL c) {
    if (gLGOrigLibraryVisualStyling) {
        ((void (*)(id, SEL))gLGOrigLibraryVisualStyling)(s, c);
    }
    if (objc_getAssociatedObject(s, &kLGFolderBindingKey) && !LGFolderNativeUpdating(s)) {
        LGFolderRefresh(s);
    }
}

static void LGFolderInstallLibraryStylingHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class cls = LGLibraryPodClass();
    if (!cls || cls == UIView.class) return;
    SEL selector = sel_registerName("_updateVisualStyling");
    LGInstallTypedMethodHook(cls, selector, 2, "v", NULL,
                             (IMP)LGLibraryVisualStylingHook, &gLGOrigLibraryVisualStyling);
    installed = (gLGOrigLibraryVisualStyling != NULL);
}

typedef struct {
    __unsafe_unretained Class cls;
    IMP layout;
    IMP window;
    IMP traits;
    BOOL installed;
} LGFolderHooks;

static LGFolderHooks gLGSmall, gLGLarge, gLGAppLibrary, gLGFolderMaterialHooks;
static IMP gLGOrigSmallCleanup, gLGOrigSmallAppearance;
static IMP gLGOrigSmallBgStyle, gLGOrigSmallRasterization, gLGOrigSmallReuse, gLGOrigSmallSetBgView;
static IMP gLGOrigLargeUpdateGlass, gLGOrigLargeUpdateEffect;

static void LGFolderNativeCallback(UIView *s, SEL c, IMP original, UITraitCollection *previous,
                                   BOOL isTrait, BOOL isMaterial) {
    LGFolderBinding *binding = isMaterial ? LGFolderAssociatedBinding(s, &kLGFolderMaterialBindingKey) : nil;
    UIView *owner = isMaterial ? binding.owner : s;
    LGFolderLifecycle *state = owner ? LGFolderLifecycleFor(owner) : nil;
    if (state) ++state.nativeDepth;
    @try {
        if (original) {
            if (isTrait) ((void (*)(id, SEL, id))original)(s, c, previous);
            else ((void (*)(id, SEL))original)(s, c);
        }
    } @finally {
        if (state) --state.nativeDepth;
    }
    if (owner) LGFolderRefresh(owner);
}

static void LGFolderMatLayout(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGFolderMaterialHooks.layout, nil, NO, YES); }
static void LGFolderMatWindow(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGFolderMaterialHooks.window, nil, NO, YES); }
static void LGFolderMatTraits(UIView *s, SEL c, UITraitCollection *p) { LGFolderNativeCallback(s, c, gLGFolderMaterialHooks.traits, p, YES, YES); }

static void LGSmallLayout(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGSmall.layout, nil, NO, NO); }
static void LGSmallWindow(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGSmall.window, nil, NO, NO); }
static void LGSmallTraits(UIView *s, SEL c, UITraitCollection *p) { LGFolderNativeCallback(s, c, gLGSmall.traits, p, YES, NO); }

static void LGLargeLayout(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGLarge.layout, nil, NO, NO); }
static void LGLargeWindow(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGLarge.window, nil, NO, NO); }
static void LGLargeTraits(UIView *s, SEL c, UITraitCollection *p) { LGFolderNativeCallback(s, c, gLGLarge.traits, p, YES, NO); }

static void LGAppLibLayout(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGAppLibrary.layout, nil, NO, NO); }
static void LGAppLibWindow(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGAppLibrary.window, nil, NO, NO); }
static void LGAppLibTraits(UIView *s, SEL c, UITraitCollection *p) { LGFolderNativeCallback(s, c, gLGAppLibrary.traits, p, YES, NO); }

static void LGSmallCleanupHook(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGOrigSmallCleanup, nil, NO, NO); }
static void LGSmallAppearanceHook(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGOrigSmallAppearance, nil, NO, NO); }
static void LGSmallBgStyleHook(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGOrigSmallBgStyle, nil, NO, NO); }
static void LGSmallRasterHook(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGOrigSmallRasterization, nil, NO, NO); }
static void LGSmallReuseHook(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGOrigSmallReuse, nil, NO, NO); }
static void LGLargeUpdateGlassHook(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGOrigLargeUpdateGlass, nil, NO, NO); }
static void LGLargeUpdateEffectHook(UIView *s, SEL c) { LGFolderNativeCallback(s, c, gLGOrigLargeUpdateEffect, nil, NO, NO); }

static void LGSmallSetBgViewHook(UIView *s, SEL c, UIView *bg) {
    LGFolderLifecycle *state = s ? LGFolderLifecycleFor(s) : nil;
    // Match Folder 27 0.1.16 anti-detach guard: during folder close crossfade / cleanup,
    // SpringBoard calls setBackgroundView:nil or setBackgroundView:MTMaterialView.
    // Do not detach our live LGSmallFolderBackdropView only to re-attach it immediately —
    // detaching clears CABackdropLayer's compositor cache and causes desktop folder flashes.
    if (s && state && !LGFolderNativeUpdating(s) && LGFolderModuleEnabled() &&
        state.ownedSmallBackdropView &&
        LGSmallFolderSupportsBackgroundView(s.class)) {
        SEL bgGet = LGBackgroundViewSel();
        UIView *currentBg = ((id (*)(id, SEL))objc_msgSend)(s, bgGet);
        Class matCls = LGMaterialClass();
        BOOL incomingIsStockOrNil = (!bg || (matCls && [bg isKindOfClass:matCls]));
        if (currentBg == state.ownedSmallBackdropView && incomingIsStockOrNil) {
            LGFolderRefresh(s);
            return;
        }
    }
    if (gLGOrigSmallSetBgView) {
        if (state) ++state.nativeDepth;
        @try { ((void (*)(id, SEL, id))gLGOrigSmallSetBgView)(s, c, bg); }
        @finally { if (state) --state.nativeDepth; }
    }
    if (s && !LGFolderNativeUpdating(s) && (!bg || ![bg isKindOfClass:LGSmallFolderBackdropView.class])) {
        LGFolderRefresh(s);
    }
}

static void LGFolderInstallTriplet(LGFolderHooks *h, NSString *clsName,
                                   IMP layout, IMP window, IMP traits) {
    if (h->installed) return;
    Class cls = NSClassFromString(clsName);
    if (!cls || cls == UIView.class) return;
    h->cls = cls;
    LGInstallTypedMethodHook(cls, @selector(layoutSubviews), 2, "v", NULL, layout, &h->layout);
    LGInstallTypedMethodHook(cls, @selector(didMoveToWindow), 2, "v", NULL, window, &h->window);
    LGInstallTypedMethodHook(cls, @selector(traitCollectionDidChange:), 3, "v", "@", traits, &h->traits);
    h->installed = (h->layout != NULL);
}

static void LGFolderInstallAllHooks(void) {
    LGFolderInstallLibraryLayerClass();
    LGFolderInstallLibraryStylingHook();
    LGFolderInstallTriplet(&gLGFolderMaterialHooks, @"MTMaterialView",
                           (IMP)LGFolderMatLayout, (IMP)LGFolderMatWindow, (IMP)LGFolderMatTraits);
    LGFolderInstallTriplet(&gLGSmall, @"SBFolderIconImageView",
                           (IMP)LGSmallLayout, (IMP)LGSmallWindow, (IMP)LGSmallTraits);
    LGFolderInstallTriplet(&gLGLarge, @"SBFolderBackgroundView",
                           (IMP)LGLargeLayout, (IMP)LGLargeWindow, (IMP)LGLargeTraits);
    LGFolderInstallTriplet(&gLGAppLibrary, @"SBHLibraryCategoryPodBackgroundView",
                           (IMP)LGAppLibLayout, (IMP)LGAppLibWindow, (IMP)LGAppLibTraits);

    LGInstallTypedMethodHook(gLGSmall.cls, sel_registerName("cleanupAfterFloatyFolderCrossfade"),
                             2, "v", NULL, (IMP)LGSmallCleanupHook, &gLGOrigSmallCleanup);
    LGInstallTypedMethodHook(gLGSmall.cls, sel_registerName("updateBackgroundAppearance"),
                             2, "v", NULL, (IMP)LGSmallAppearanceHook, &gLGOrigSmallAppearance);
    LGInstallTypedMethodHook(gLGSmall.cls, sel_registerName("_updateCurrentBackgroundStyle"),
                             2, "v", NULL, (IMP)LGSmallBgStyleHook, &gLGOrigSmallBgStyle);
    LGInstallTypedMethodHook(gLGSmall.cls, sel_registerName("_updateRasterization"),
                             2, "v", NULL, (IMP)LGSmallRasterHook, &gLGOrigSmallRasterization);
    LGInstallTypedMethodHook(gLGSmall.cls, sel_registerName("prepareForReuse"),
                             2, "v", NULL, (IMP)LGSmallReuseHook, &gLGOrigSmallReuse);
    LGInstallTypedMethodHook(gLGSmall.cls, sel_registerName("setBackgroundView:"),
                             3, "v", "@", (IMP)LGSmallSetBgViewHook, &gLGOrigSmallSetBgView);
    LGInstallTypedMethodHook(gLGLarge.cls, sel_registerName("updateGlass"),
                             2, "v", NULL, (IMP)LGLargeUpdateGlassHook, &gLGOrigLargeUpdateGlass);
    LGInstallTypedMethodHook(gLGLarge.cls, sel_registerName("_updateCurrentEffect"),
                             2, "v", NULL, (IMP)LGLargeUpdateEffectHook, &gLGOrigLargeUpdateEffect);
}

static void LGFolderScanView(UIView *v, NSUInteger *budget) {
    if (!v || !*budget) return;
    --*budget;
    if ((gLGSmall.cls && [v isKindOfClass:gLGSmall.cls]) ||
        (gLGLarge.cls && [v isKindOfClass:gLGLarge.cls]) ||
        (gLGAppLibrary.cls && [v isKindOfClass:gLGAppLibrary.cls])) {
        LGFolderRefresh(v);
    }
    for (UIView *child in v.subviews) {
        LGFolderScanView(child, budget);
    }
}

void LGFolderModuleScanExistingWindows(void) {
    NSUInteger budget = 4096;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            LGFolderScanView(window, &budget);
        }
    }
}

void LGFolderModuleRefreshAll(void) {
    for (UIView *view in LGSeenFolders().allObjects) {
        LGFolderRefresh(view);
    }
}

void LGFolderModuleInstall(void) {
    LGFolderInstallAllHooks();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!gLGAppLibrary.installed || !gLGSmall.installed ||
            !gLGLarge.installed || !gLGFolderMaterialHooks.installed) {
            __block id bundleObserver = nil;
            bundleObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSBundleDidLoadNotification
                object:nil
                queue:nil
                usingBlock:^(__unused NSNotification *note) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        LGFolderInstallAllHooks();
                        if (gLGAppLibrary.installed && gLGSmall.installed &&
                            gLGLarge.installed && gLGFolderMaterialHooks.installed && bundleObserver) {
                            [NSNotificationCenter.defaultCenter removeObserver:bundleObserver];
                            bundleObserver = nil;
                        }
                    });
                }];
        }
        LGRegisterPrefsListener(^(__unused const LGGlassPrefs *prefs) {
            gLGFolderRefreshVariant ^= 1u;
            LGFolderModuleRefreshAll();
        });
        LGRegisterReadyListener(^{
            LGFolderModuleRefreshAll();
        });
    });
}
