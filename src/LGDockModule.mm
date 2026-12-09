#import "LGDockModule.h"
#import "LGCommon.h"
#import "LGGlassIPC.h"
#import "LGDockAppearance.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>

static char kLGDockBindingKey;
static BOOL gLGDockRefreshVariant = NO;
static BOOL gLGDockHooksInstalled = NO;

static void (*gLGDockOrigLayout)(id, SEL) = NULL;
static void (*gLGDockOrigWindow)(id, SEL) = NULL;
static void (*gLGDockOrigTraits)(id, SEL, UITraitCollection *) = NULL;
static void (*gLGDockOrigSetBgAlpha)(id, SEL, CGFloat) = NULL;
static CGFloat (*gLGDockOrigBgAlpha)(id, SEL) = NULL;
static void (*gLGDockOrigContrast)(id, SEL, id) = NULL;
static void (*gLGDockOrigSetBgView)(id, SEL, id) = NULL;

static void (*gLGFloatingOrigLayout)(id, SEL) = NULL;
static void (*gLGFloatingOrigWindow)(id, SEL) = NULL;
static void (*gLGFloatingOrigTraits)(id, SEL, UITraitCollection *) = NULL;
static void (*gLGFloatingOrigSetBgAlpha)(id, SEL, CGFloat) = NULL;
static CGFloat (*gLGFloatingOrigBgAlpha)(id, SEL) = NULL;
static void (*gLGFloatingOrigSetBgView)(id, SEL, id) = NULL;

@class LGDockBinding;

static NSHashTable<UIView *> *LGSeenDocks(void);
static UIView *LGDockBackground(UIView *dock);
static NSString *LGFilterNameForDock(BOOL isFloating, BOOL isDark, BOOL refreshVariant);
static float LGDockTargetShadowOpacity(BOOL isDark, CGFloat alpha);
static void LGDockRestoreShadow(LGDockBinding *binding);
static void LGDockSyncShadowOpacity(LGDockBinding *binding, BOOL isDark);
static void LGDockUpdateShadow(LGDockBinding *binding, UIView *dock, UIView *background, CGFloat radius, BOOL isDark);
static void LGDockRestore(LGDockBinding *binding);
static void LGDockRemove(UIView *dock);
static void LGDockApplyVisibility(LGDockBinding *binding, BOOL active);
static BOOL LGDockIsPresented(UIView *dock);
static void LGDockWillChangeAppearance(UIView *dock, UITraitCollection *previous);
static BOOL LGDockReadBackgroundAlpha(UIView *dock, CGFloat *outAlpha);
static BOOL LGDockHandleBackgroundAlpha(UIView *dock, CGFloat alpha);
static void LGDockRefresh(UIView *dock);
static void LGDockInstallHooksIfNeeded(void);

static NSHashTable<UIView *> *LGSeenDocks(void) {
    static NSHashTable *seen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = [NSHashTable weakObjectsHashTable]; });
    return seen;
}

typedef struct LGDockBackgroundCacheEntry {
    Class cls;
    SEL getter;
    Ivar ivar;
} LGDockBackgroundCacheEntry;

static LGDockBackgroundCacheEntry gLGDockBgCache[8];
static NSUInteger gLGDockBgCacheCount = 0;

static UIView *LGDockBackground(UIView *dock) {
    Class dockCls = dock.class;
    if (!dockCls) return nil;
    const LGDockBackgroundCacheEntry *entry = NULL;
    for (NSUInteger i = 0; i < gLGDockBgCacheCount; ++i) {
        if (gLGDockBgCache[i].cls == dockCls) {
            entry = &gLGDockBgCache[i];
            break;
        }
    }
    LGDockBackgroundCacheEntry localEntry = {dockCls, NULL, NULL};
    if (!entry) {
        SEL getter = sel_registerName("backgroundView");
        if ([dock respondsToSelector:getter]) {
            NSMethodSignature *signature = [dock methodSignatureForSelector:getter];
            if (signature.numberOfArguments == 2 && signature.methodReturnType[0] == '@') {
                localEntry.getter = getter;
            }
        }
        static const char *const kIvarNames[] = {
            "_backgroundView",
            "_backgroundMaterialView",
            "_platterView",
        };
        for (NSUInteger i = 0; i < 3; ++i) {
            Ivar ivar = class_getInstanceVariable(dockCls, kIvarNames[i]);
            if (ivar && ivar_getTypeEncoding(ivar)[0] == '@') {
                localEntry.ivar = ivar;
                break;
            }
        }
        if (gLGDockBgCacheCount < 8) {
            gLGDockBgCache[gLGDockBgCacheCount] = localEntry;
            entry = &gLGDockBgCache[gLGDockBgCacheCount++];
        } else {
            entry = &localEntry;
        }
    }
    if (entry->getter) {
        id object = ((id (*)(id, SEL))objc_msgSend)(dock, entry->getter);
        if ([object isKindOfClass:UIView.class] && object != dock) return object;
    }
    if (entry->ivar) {
        id object = object_getIvar(dock, entry->ivar);
        if ([object isKindOfClass:UIView.class] && object != dock) return object;
    }
    return nil;
}

@interface LGDockBackdropView : UIView
@property(nonatomic, copy, readonly) NSString *appliedFilterType;
@property(nonatomic, readonly) BOOL filterAttached;
- (BOOL)hasIntactFilterForType:(NSString *)filterType;
- (BOOL)applyFilterType:(NSString *)filterType useProbeRadius:(BOOL)useProbeRadius force:(BOOL)force;
- (void)ensureFilterIntact;
@end

@implementation LGDockBackdropView {
    NSString *_groupName;
    NSString *_appliedFilterType;
    id _appliedFilter;
    BOOL _backdropConfigured;
    BOOL _filterAttached;
    BOOL _appliedProbeRadius;
}

+ (Class)layerClass {
    return LGBackdropLayerClass() ?: CALayer.class;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        _groupName = [NSString stringWithFormat:@"com.ning.liquidglass27.dock.%p", self];
        [self configureBackdropLayerIfNeeded];
    }
    return self;
}

- (void)configureBackdropLayerIfNeeded {
    CALayer *layer = self.layer;
    Class backdropCls = LGBackdropLayerClass();
    if (!backdropCls || ![layer isKindOfClass:backdropCls]) return;
    if (!_backdropConfigured) {
        @try {
            [layer setValue:@NO forKey:@"layerUsesCoreImageFilters"];
            [layer setValue:@NO forKey:@"windowServerAware"];
            [layer setValue:_groupName forKey:@"groupName"];
            [layer setValue:@"com.ning.liquidglass27.dock" forKey:@"groupNamespace"];
            [layer setValue:@YES forKey:@"ignoresScreenClip"];
            // Low-power 0.75x capture + 32-bit BGRA8Unorm (~72% lower Dock GPU bandwidth, crisp 2.25x zero-blur refraction)
            [layer setValue:@0.75 forKey:@"scale"];
            [layer setValue:@YES forKey:@"reducesCaptureBitDepth"];
            _backdropConfigured = YES;
        } @catch (__unused NSException *ex) {
            _backdropConfigured = NO;
        }
        if (_backdropConfigured) {
            static NSString *const kFalseKeys[] = {
                @"usesGlobalGroupNamespace",
                @"zoomEnabled",
                @"allowsInPlaceFiltering",
            };
            for (NSUInteger i = 0; i < 3; ++i) {
                @try { [layer setValue:@NO forKey:kFalseKeys[i]]; }
                @catch (__unused NSException *ex) {}
            }
            @try { [layer setValue:@0.0 forKey:@"marginWidth"]; }
            @catch (__unused NSException *ex) {}
            @try { [layer setValue:@0.0 forKey:@"zoom"]; }
            @catch (__unused NSException *ex) {}
        }
    }
    // Always verify enabled==YES (SpringBoard can disable backdrop layers across lock/app switches).
    static SEL kIsEnabledSel = NULL;
    static SEL kSetEnabledSel = NULL;
    static BOOL kHasDirectEnabled = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SEL getter = sel_registerName("isEnabled");
        SEL setter = sel_registerName("setEnabled:");
        Method gm = class_getInstanceMethod(backdropCls, getter);
        Method sm = class_getInstanceMethod(backdropCls, setter);
        if (gm && sm && method_getNumberOfArguments(gm) == 2 && method_getNumberOfArguments(sm) == 3) {
            char ret[16] = {0}, arg[16] = {0};
            method_getReturnType(gm, ret, sizeof(ret));
            method_getArgumentType(sm, 2, arg, sizeof(arg));
            if ((ret[0] == 'B' || ret[0] == 'c') && (arg[0] == 'B' || arg[0] == 'c')) {
                kIsEnabledSel = getter;
                kSetEnabledSel = setter;
                kHasDirectEnabled = YES;
            }
        }
    });
    if (kHasDirectEnabled) {
        if (!((BOOL (*)(id, SEL))objc_msgSend)(layer, kIsEnabledSel)) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, kSetEnabledSel, YES);
        }
        return;
    }
    @try {
        id enabledVal = [layer valueForKey:@"enabled"];
        if ([enabledVal isKindOfClass:NSNumber.class] && ![enabledVal boolValue]) {
            [layer setValue:@YES forKey:@"enabled"];
        }
    } @catch (__unused NSException *ex) {}
}

- (BOOL)hasIntactFilterForType:(NSString *)filterType {
    if (!_filterAttached || !filterType.length) return NO;
    if (![_appliedFilterType isEqualToString:filterType]) return NO;
    NSArray *filters = self.layer.filters;
    if (_appliedFilter) {
        return filters.count == 1 && filters.firstObject == _appliedFilter;
    }
    return NO;
}

- (BOOL)applyFilterType:(NSString *)filterType useProbeRadius:(BOOL)useProbeRadius force:(BOOL)force {
    if (!filterType.length) return NO;
    [self configureBackdropLayerIfNeeded];
    if (!force && _appliedProbeRadius == useProbeRadius && [self hasIntactFilterForType:filterType]) {
        return YES;
    }
    Class filterCls = LGFilterClass();
    SEL factory = LGFilterWithTypeSelector();
    id filter = nil;
    @try {
        if (filterCls && [filterCls respondsToSelector:factory]) {
            filter = ((id (*)(id, SEL, id))objc_msgSend)(filterCls, factory, filterType);
            if (filter && useProbeRadius) {
                [filter setValue:@(0.01) forKey:@"inputRadius"];
            }
        }
    } @catch (__unused NSException *ex) {
        filter = nil;
    }
    if (!filter) {
        _appliedFilter = nil;
        _filterAttached = NO;
        return NO;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.filters = @[filter];
    [CATransaction commit];
    _appliedFilterType = [filterType copy];
    _appliedFilter = filter;
    _appliedProbeRadius = useProbeRadius;
    _filterAttached = YES;
    return YES;
}

- (void)ensureFilterIntact {
    if (!self.window || !_appliedFilterType.length) return;
    [self configureBackdropLayerIfNeeded];
    if (![self hasIntactFilterForType:_appliedFilterType]) {
        [self applyFilterType:_appliedFilterType useProbeRadius:_appliedProbeRadius force:YES];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self ensureFilterIntact];
}

- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    if (self.superview && self.window) [self ensureFilterIntact];
}
@end

@interface LGDockBinding : NSObject
@property(nonatomic, weak) UIView *dock;
@property(nonatomic, weak) UIView *background;
@property(nonatomic, strong) LGDockBackdropView *backdropView;
@property(nonatomic) CGFloat backgroundAlpha;
@property(nonatomic) BOOL origBackgroundHidden;
@property(nonatomic) CGFloat radius;
@property(nonatomic) BOOL isFloating;
@property(nonatomic) BOOL continuousCapsule;
@property(nonatomic) uint64_t lastPackedState;
@property(nonatomic) BOOL filterIsDark;
@property(nonatomic) UIUserInterfaceStyle observedStyle;
@property(nonatomic) LGDockAppearanceState appearance;
@property(nonatomic) CGFloat pendingBackgroundAlpha;
@property(nonatomic) BOOL active;
@property(nonatomic, weak) CALayer *shadowHost;
@property(nonatomic, strong) CALayer *shadowBaseline;
@property(nonatomic) CGRect shadowRect;
@property(nonatomic) CGFloat shadowCorner;
@property(nonatomic) BOOL shadowApplied;
@property(nonatomic) CGRect cachedBgBounds;
@property(nonatomic) CGPoint cachedBgCenter;
@property(nonatomic) CGFloat cachedBgLayerRadius;
@property(nonatomic) CGFloat cachedDockLayerRadius;
@property(nonatomic, weak) CALayer *cachedChildRadiusLayer;
@property(nonatomic) CGFloat cachedChildLayerRadius;
@property(nonatomic, weak) UIView *cachedBgSuperview;
@property(nonatomic, weak) UIScreen *cachedScreen;
@property(nonatomic) uint64_t cachedReadyState;
@property(nonatomic) BOOL cachedRefreshVariant;
@end
@implementation LGDockBinding
@end

static float LGDockTargetShadowOpacity(BOOL isDark, CGFloat alpha) {
    CGFloat clamped = fmin(fmax(alpha, 0.0), 1.0);
    LGGlassPrefs p = LGCurrentPrefs();
    float shadowScale = LGPrefsDockShadowScale(&p);
    return (float)((isDark ? 0.14 : 0.10) * 1.8 * 0.8 * clamped * shadowScale);
}

static void LGDockRestoreShadow(LGDockBinding *binding) {
    if (!binding) return;
    CALayer *host = binding.shadowHost;
    CALayer *saved = binding.shadowBaseline;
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
    binding.shadowHost = nil;
    binding.shadowBaseline = nil;
    binding.shadowRect = CGRectNull;
    binding.shadowCorner = 0.0;
    binding.shadowApplied = NO;
}

static void LGDockSyncShadowOpacity(LGDockBinding *binding, BOOL isDark) {
    if (!binding || !binding.shadowHost || !binding.shadowApplied) return;
    float targetOpacity = binding.active ? LGDockTargetShadowOpacity(isDark, binding.backgroundAlpha) : 0.0f;
    if (fabsf(binding.shadowHost.shadowOpacity - targetOpacity) <= 1e-4f) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    binding.shadowHost.shadowOpacity = targetOpacity;
    [CATransaction commit];
}

static void LGDockUpdateShadow(LGDockBinding *binding, UIView *dock, UIView *background, CGFloat radius, BOOL isDark) {
    if (!binding || !dock || !background) return;
    if (!binding.active) {
        LGDockRestoreShadow(binding);
        return;
    }
    UIView *hostView = (background.superview && !background.superview.clipsToBounds) ? background.superview : dock;
    CALayer *host = hostView.layer;
    if (!host) return;
    CGRect rect = (hostView == background.superview && CGAffineTransformIsIdentity(background.transform))
        ? background.frame
        : [background convertRect:background.bounds toView:hostView];
    if (CGRectIsEmpty(rect) || !isfinite(rect.origin.x) || !isfinite(rect.origin.y)) return;
    if (binding.shadowHost != host) {
        LGDockRestoreShadow(binding);
        CALayer *saved = [CALayer layer];
        saved.shadowColor = host.shadowColor;
        saved.shadowOpacity = host.shadowOpacity;
        saved.shadowRadius = host.shadowRadius;
        saved.shadowOffset = host.shadowOffset;
        saved.shadowPath = host.shadowPath;
        binding.shadowHost = host;
        binding.shadowBaseline = saved;
        binding.shadowRect = CGRectNull;
        binding.shadowApplied = NO;
    }
    float targetOpacity = LGDockTargetShadowOpacity(isDark, binding.backgroundAlpha);
    BOOL needsPath = !CGRectEqualToRect(binding.shadowRect, rect) ||
                     fabs(binding.shadowCorner - radius) > 1e-3 ||
                     !host.shadowPath;
    if (!needsPath && binding.shadowApplied &&
        fabsf(host.shadowOpacity - targetOpacity) <= 1e-4f) {
        return;
    }
    static CGColorRef blackColor = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        const CGFloat components[] = {0.0, 0.0, 0.0, 1.0};
        blackColor = CGColorCreate(space, components);
        CGColorSpaceRelease(space);
    });
    BOOL needsProps = !binding.shadowApplied ||
                      fabsf(host.shadowOpacity - targetOpacity) > 1e-4f ||
                      fabs(host.shadowRadius - 8.0) > 1e-3 ||
                      fabs(host.shadowOffset.width) > 1e-3 ||
                      fabs(host.shadowOffset.height - 6.0) > 1e-3 ||
                      !host.shadowColor || !CGColorEqualToColor(host.shadowColor, blackColor);
    if (!needsPath && !needsProps) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!host.shadowColor || !CGColorEqualToColor(host.shadowColor, blackColor)) host.shadowColor = blackColor;
    if (fabsf(host.shadowOpacity - targetOpacity) > 1e-4f) host.shadowOpacity = targetOpacity;
    if (fabs(host.shadowRadius - 8.0) > 1e-3) host.shadowRadius = 8.0;
    if (fabs(host.shadowOffset.width) > 1e-3 || fabs(host.shadowOffset.height - 6.0) > 1e-3) {
        host.shadowOffset = CGSizeMake(0.0, 6.0);
    }
    if (needsPath) {
        CGPathRef path = CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
        host.shadowPath = path;
        CGPathRelease(path);
        binding.shadowRect = rect;
        binding.shadowCorner = radius;
    }
    binding.shadowApplied = YES;
    [CATransaction commit];
}

static NSString *LGFilterNameForDock(BOOL isFloating, BOOL isDark, BOOL refreshVariant) {
    return [NSString stringWithFormat:@LG_FILTER_PREFIX "d.%s.%s.v%u",
            isFloating ? "floating" : "dock",
            isDark ? "dark" : "light",
            refreshVariant ? 1u : 0u];
}

static void LGDockRestore(LGDockBinding *binding) {
    if (!binding) return;
    binding.active = NO;
    LGDockRestoreShadow(binding);
    UIView *dock = binding.dock;
    CGFloat restoreAlpha = binding.backgroundAlpha;
    BOOL restoreHidden = (restoreAlpha > 0.01) ? NO : binding.origBackgroundHidden;
    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        binding.backdropView.hidden = YES;
        binding.backdropView.alpha = 0.0;
        [binding.backdropView removeFromSuperview];
        if (binding.background) {
            binding.background.hidden = restoreHidden;
            binding.background.alpha = restoreAlpha;
        }
        if (dock) {
            static SEL setBgAlpha = NULL;
            static dispatch_once_t selOnce;
            dispatch_once(&selOnce, ^{ setBgAlpha = sel_registerName("setBackgroundAlpha:"); });
            if ([dock respondsToSelector:setBgAlpha]) {
                NSMethodSignature *sig = [dock methodSignatureForSelector:setBgAlpha];
                if (sig.numberOfArguments == 3 &&
                    ([sig getArgumentTypeAtIndex:2][0] == 'd' || [sig getArgumentTypeAtIndex:2][0] == 'f')) {
                    ((void (*)(id, SEL, CGFloat))objc_msgSend)(dock, setBgAlpha, restoreAlpha);
                }
            }
        }
        [CATransaction commit];
    }];
}

static void LGDockRemove(UIView *dock) {
    if (!dock) return;
    LGDockBinding *binding = objc_getAssociatedObject(dock, &kLGDockBindingKey);
    objc_setAssociatedObject(dock, &kLGDockBindingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    LGDockRestore(binding);
}

static void LGDockApplyVisibility(LGDockBinding *binding, BOOL active) {
    binding.active = active;
    UIView *host = binding.background.superview;
    BOOL needsReparent = (host != nil && binding.backdropView.superview != host);
    BOOL needsReorder = NO;
    if (host && !needsReparent) {
        NSArray<UIView *> *siblings = host.subviews;
        NSUInteger nativeIdx = [siblings indexOfObjectIdenticalTo:binding.background];
        NSUInteger glassIdx = [siblings indexOfObjectIdenticalTo:binding.backdropView];
        needsReorder = (nativeIdx != NSNotFound && glassIdx != NSNotFound && glassIdx > nativeIdx);
    }
    CGFloat nativeAlpha = active ? 0.0 : binding.backgroundAlpha;
    BOOL nativeHidden = active ? YES : ((binding.backgroundAlpha > 0.01) ? NO : binding.origBackgroundHidden);
    CGFloat glassAlpha = active ? binding.backgroundAlpha : 0.0;
    BOOL glassHidden = active ? NO : YES;

    BOOL needsChange = needsReparent || needsReorder ||
                       (binding.background.hidden != nativeHidden) ||
                       (fabs(binding.background.alpha - nativeAlpha) > 1e-4) ||
                       (binding.backdropView.hidden != glassHidden) ||
                       (fabs(binding.backdropView.alpha - glassAlpha) > 1e-4);
    if (!needsChange) return;

    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (needsReparent) {
            [binding.backdropView removeFromSuperview];
            [host insertSubview:binding.backdropView belowSubview:binding.background];
        } else if (needsReorder) {
            [host insertSubview:binding.backdropView belowSubview:binding.background];
        }
        if (binding.background.hidden != nativeHidden) binding.background.hidden = nativeHidden;
        if (fabs(binding.background.alpha - nativeAlpha) > 1e-4) binding.background.alpha = nativeAlpha;
        if (binding.backdropView.hidden != glassHidden) binding.backdropView.hidden = glassHidden;
        if (fabs(binding.backdropView.alpha - glassAlpha) > 1e-4) binding.backdropView.alpha = glassAlpha;
        [CATransaction commit];
    }];
}

static BOOL LGDockIsPresented(UIView *dock) {
    if (!dock.window) return NO;
    UIView *view = dock;
    for (NSUInteger i = 0; view && i < 32; ++i, view = view.superview) {
        if (view.hidden || view.alpha <= 0.01) return NO;
    }
    return YES;
}

static void LGDockWillChangeAppearance(UIView *dock, UITraitCollection *previous) {
    if (!NSThread.isMainThread || ![dock isKindOfClass:UIView.class]) return;
    LGDockBinding *binding = objc_getAssociatedObject(dock, &kLGDockBindingKey);
    if (!binding) return;
    UIUserInterfaceStyle style = dock.traitCollection.userInterfaceStyle;
    UIUserInterfaceStyle oldStyle = previous ? previous.userInterfaceStyle : binding.observedStyle;
    if (oldStyle == UIUserInterfaceStyleUnspecified || style == oldStyle ||
        binding.observedStyle == style) return;
    binding.observedStyle = style;
    if (binding.active && LGDockIsPresented(dock)) {
        if (binding.appearance.alpha > 0.01 && CACurrentMediaTime() < binding.appearance.until) return;
        binding.appearance = LGDockAppearanceBegin(CACurrentMediaTime(), binding.backgroundAlpha);
        binding.pendingBackgroundAlpha = binding.backgroundAlpha;
        double deadline = binding.appearance.until;
        if (deadline > 0.0) {
            __weak UIView *weakDock = dock;
            __weak LGDockBinding *weakBinding = binding;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIView *currentDock = weakDock;
                LGDockBinding *current = weakBinding;
                if (!currentDock || !current || !current.active ||
                    objc_getAssociatedObject(currentDock, &kLGDockBindingKey) != current ||
                    current.appearance.until != deadline) return;
                CGFloat pending = current.pendingBackgroundAlpha;
                current.appearance = (LGDockAppearanceState){0.0, 0.0};
                LGDockHandleBackgroundAlpha(currentDock, pending);
            });
        }
    }
}

static BOOL LGDockReadBackgroundAlpha(UIView *dock, CGFloat *outAlpha) {
    if (!NSThread.isMainThread || ![dock isKindOfClass:UIView.class]) return NO;
    LGDockBinding *binding = objc_getAssociatedObject(dock, &kLGDockBindingKey);
    if (!binding || !binding.active) return NO;
    if (outAlpha) *outAlpha = binding.backgroundAlpha;
    return YES;
}

static BOOL LGDockHandleBackgroundAlpha(UIView *dock, CGFloat alpha) {
    if (!NSThread.isMainThread || ![dock isKindOfClass:UIView.class]) return NO;
    CGFloat clamped = fmin(fmax(alpha, 0.0), 1.0);
    LGDockBinding *binding = objc_getAssociatedObject(dock, &kLGDockBindingKey);
    if (!binding) {
        LGDockRefresh(dock);
        binding = objc_getAssociatedObject(dock, &kLGDockBindingKey);
    }
    if (!binding || !binding.active) return NO;
    if (binding.observedStyle != dock.traitCollection.userInterfaceStyle) {
        LGDockWillChangeAppearance(dock, nil);
    }
    binding.pendingBackgroundAlpha = clamped;
    BOOL presented = (binding.appearance.until > 0.0) ? LGDockIsPresented(dock) : NO;
    if (LGDockAppearanceHolds(binding.appearance, CACurrentMediaTime(), presented, clamped)) {
        clamped = binding.appearance.alpha;
    } else if (!presented) {
        binding.appearance = (LGDockAppearanceState){0.0, 0.0};
    }
    binding.backgroundAlpha = clamped;
    if (binding.background && (!binding.background.hidden || binding.background.alpha != 0.0)) {
        [UIView performWithoutAnimation:^{
            binding.background.hidden = YES;
            binding.background.alpha = 0.0;
        }];
    }
    if (binding.backdropView) {
        if (binding.backdropView.hidden) {
            [UIView performWithoutAnimation:^{ binding.backdropView.hidden = NO; }];
        }
        if (fabs(binding.backdropView.alpha - clamped) > 1e-4) {
            binding.backdropView.alpha = clamped;
        }
    }
    LGDockSyncShadowOpacity(binding, LGUnpackGeometryState(binding.lastPackedState).isDark);
    return YES;
}

static void LGDockRefresh(UIView *dock) {
    if (!NSThread.isMainThread || ![dock isKindOfClass:UIView.class]) return;
    LGDockBinding *binding = objc_getAssociatedObject(dock, &kLGDockBindingKey);
    if (!binding) [LGSeenDocks() addObject:dock];
    uint64_t readyState = LGBackboardReadyState();
    if (!LGDockModuleEnabled() || readyState == LG_READY_OFF) {
        LGDockRemove(dock);
        return;
    }
    if (!dock.window) return;
    UIView *background = LGDockBackground(dock);
    if (!background.superview || ![background isDescendantOfView:dock]) return;
    if (CGRectIsEmpty(background.bounds)) return;

    LGDockWillChangeAppearance(dock, nil);
    if (binding && binding.background != background) {
        UIView *oldBackground = binding.background;
        BOOL oldHidden = binding.origBackgroundHidden;
        CGFloat oldAlpha = binding.backgroundAlpha;
        [UIView performWithoutAnimation:^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            if (oldBackground) {
                oldBackground.hidden = (oldAlpha > 0.01) ? NO : oldHidden;
                oldBackground.alpha = oldAlpha;
            }
            [CATransaction commit];
        }];
        binding.background = background;
        binding.origBackgroundHidden = background.hidden;
    }

    if (!binding) {
        binding = [LGDockBinding new];
        binding.dock = dock;
        binding.background = background;
        binding.origBackgroundHidden = background.hidden;
        CGFloat initialAlpha = background.alpha;
        static SEL getBgAlpha = NULL;
        static dispatch_once_t selOnce;
        dispatch_once(&selOnce, ^{ getBgAlpha = sel_registerName("backgroundAlpha"); });
        if ([dock respondsToSelector:getBgAlpha]) {
            NSMethodSignature *sig = [dock methodSignatureForSelector:getBgAlpha];
            if (sig.numberOfArguments == 2 &&
                (sig.methodReturnType[0] == 'd' || sig.methodReturnType[0] == 'f')) {
                initialAlpha = ((CGFloat (*)(id, SEL))objc_msgSend)(dock, getBgAlpha);
            }
        }
        binding.backgroundAlpha = fmin(fmax(initialAlpha, 0.0), 1.0);
        if (binding.backgroundAlpha <= 0.01 && !background.hidden) binding.backgroundAlpha = 1.0;
        Class floatingCls = NSClassFromString(@"SBFloatingDockPlatterView");
        binding.isFloating = (floatingCls && [dock isKindOfClass:floatingCls]);
        binding.observedStyle = dock.traitCollection.userInterfaceStyle;
        binding.filterIsDark = (binding.observedStyle == UIUserInterfaceStyleDark);
        binding.backdropView = [[LGDockBackdropView alloc] initWithFrame:background.frame];
        binding.backdropView.alpha = 0.0;
        binding.backdropView.hidden = YES;
        objc_setAssociatedObject(dock, &kLGDockBindingKey, binding, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (!background.hidden && background.alpha > 0.01 && binding.backgroundAlpha <= 0.01) {
        binding.backgroundAlpha = fmin(fmax(background.alpha, 0.0), 1.0);
    }

    UIView *bgSuperview = background.superview;
    UIScreen *screen = dock.window.screen ?: UIScreen.mainScreen;
    BOOL isDark = (dock.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    CGFloat bgLayerRadius = background.layer.cornerRadius;
    CGFloat dockLayerRadius = dock.layer.cornerRadius;
    if (binding.active &&
        binding.lastPackedState != 0ULL &&
        binding.cachedReadyState == readyState &&
        binding.cachedRefreshVariant == gLGDockRefreshVariant &&
        binding.cachedBgSuperview == bgSuperview &&
        binding.backdropView.superview == bgSuperview &&
        binding.cachedScreen == screen &&
        LGUnpackGeometryState(binding.lastPackedState).isDark == isDark &&
        CGRectEqualToRect(background.bounds, binding.cachedBgBounds) &&
        CGPointEqualToPoint(background.center, binding.cachedBgCenter) &&
        CGAffineTransformIsIdentity(background.transform) &&
        fabs(bgLayerRadius - binding.cachedBgLayerRadius) <= 1e-3 &&
        fabs(dockLayerRadius - binding.cachedDockLayerRadius) <= 1e-3 &&
        (!binding.cachedChildRadiusLayer ||
         fabs(binding.cachedChildRadiusLayer.cornerRadius - binding.cachedChildLayerRadius) <= 1e-3) &&
        background.hidden &&
        fabs(background.alpha) <= 1e-4 &&
        !binding.backdropView.hidden &&
        fabs(binding.backdropView.alpha - binding.backgroundAlpha) <= 1e-4 &&
        binding.backdropView.filterAttached &&
        [binding.backdropView hasIntactFilterForType:binding.backdropView.appliedFilterType] &&
        binding.shadowApplied &&
        binding.shadowHost &&
        fabsf(binding.shadowHost.shadowOpacity - LGDockTargetShadowOpacity(isDark, binding.backgroundAlpha)) <= 1e-4f) {
        return;
    }

    CGRect frame = CGAffineTransformIsIdentity(background.transform)
        ? background.frame
        : [background convertRect:background.bounds toView:bgSuperview];
    CGFloat w = CGRectGetWidth(background.bounds);
    CGFloat h = CGRectGetHeight(background.bounds);
    CGFloat shortSide = MIN(w, h);
    CGFloat radius = bgLayerRadius;
    CALayer *childRadiusLayer = nil;
    if (radius <= 0.0) {
        for (UIView *child in background.subviews) {
            CGFloat cr = child.layer.cornerRadius;
            if (cr > radius) {
                radius = cr;
                childRadiusLayer = child.layer;
            }
        }
    }
    if (radius <= 0.0) radius = dockLayerRadius;
    if (radius <= 0.0) radius = shortSide * 0.5;
    radius = MIN(MAX(radius, 0.01), shortSide * 0.5);
    BOOL continuousCapsule = (radius >= shortSide * 0.5 - 0.5);
    CGFloat screenScale = screen.scale > 0.0 ? screen.scale : UIScreen.mainScreen.scale;

    uint64_t packed = LGPackGeometryState((float)w, (float)h, (float)radius,
                                          (float)screenScale, isDark, continuousCapsule);
    uint32_t slot = binding.isFloating ? LG_DOCK_SLOT_FLOATING : LG_DOCK_SLOT_MAIN;
    LGPublishGeometrySlot(slot, packed);

    CALayerCornerCurve targetCurve = continuousCapsule ? kCACornerCurveContinuous : kCACornerCurveCircular;
    CALayer *backdropLayer = binding.backdropView.layer;
    BOOL needsGeometryCommit = !CGRectEqualToRect(binding.backdropView.frame, frame) ||
                               (fabs(backdropLayer.cornerRadius - radius) > 1e-3) ||
                               ![backdropLayer.cornerCurve isEqualToString:targetCurve] ||
                               !backdropLayer.masksToBounds;
    if (needsGeometryCommit) {
        [UIView performWithoutAnimation:^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            if (!CGRectEqualToRect(binding.backdropView.frame, frame)) {
                binding.backdropView.frame = frame;
            }
            backdropLayer.cornerRadius = radius;
            backdropLayer.cornerCurve = targetCurve;
            backdropLayer.masksToBounds = YES;
            [CATransaction commit];
        }];
    }

    BOOL modeChanged = binding.lastPackedState != 0 &&
                       LGUnpackGeometryState(binding.lastPackedState).isDark != isDark;
    binding.radius = radius;
    binding.continuousCapsule = continuousCapsule;
    binding.lastPackedState = packed;
    if (modeChanged) [backdropLayer setNeedsDisplay];

    NSString *filterName = LGFilterNameForDock(binding.isFloating, binding.filterIsDark, gLGDockRefreshVariant);
    BOOL useProbeRadius = (readyState == LG_READY_PROBE_FALLBACK);
    BOOL attached = [binding.backdropView applyFilterType:filterName
                                           useProbeRadius:useProbeRadius
                                                    force:NO];
    LGDockApplyVisibility(binding, attached);
    LGDockUpdateShadow(binding, dock, background, radius, isDark);

    binding.cachedBgBounds = background.bounds;
    binding.cachedBgCenter = background.center;
    binding.cachedBgLayerRadius = bgLayerRadius;
    binding.cachedDockLayerRadius = dockLayerRadius;
    binding.cachedChildRadiusLayer = childRadiusLayer;
    binding.cachedChildLayerRadius = childRadiusLayer ? childRadiusLayer.cornerRadius : 0.0;
    binding.cachedBgSuperview = bgSuperview;
    binding.cachedScreen = screen;
    binding.cachedReadyState = readyState;
    binding.cachedRefreshVariant = gLGDockRefreshVariant;
}

static void LGDockLayoutHook(UIView *s, SEL c) {
    if (gLGDockOrigLayout) gLGDockOrigLayout(s, c);
    LGDockRefresh(s);
}
static void LGDockWindowHook(UIView *s, SEL c) {
    if (gLGDockOrigWindow) gLGDockOrigWindow(s, c);
    LGDockRefresh(s);
}
static void LGDockTraitsHook(UIView *s, SEL c, UITraitCollection *prev) {
    LGDockWillChangeAppearance(s, prev);
    if (gLGDockOrigTraits) gLGDockOrigTraits(s, c, prev);
    LGDockRefresh(s);
}
static void LGDockSetBgAlphaHook(UIView *s, SEL c, CGFloat alpha) {
    if (LGDockHandleBackgroundAlpha(s, alpha)) {
        if (gLGDockOrigSetBgAlpha) gLGDockOrigSetBgAlpha(s, c, 0.0);
        return;
    }
    if (gLGDockOrigSetBgAlpha) gLGDockOrigSetBgAlpha(s, c, alpha);
}
static CGFloat LGDockGetBgAlphaHook(UIView *s, SEL c) {
    CGFloat alpha = 0.0;
    if (LGDockReadBackgroundAlpha(s, &alpha)) return alpha;
    return gLGDockOrigBgAlpha ? gLGDockOrigBgAlpha(s, c) : 0.0;
}
static void LGDockContrastHook(UIView *s, SEL c, id arg) {
    if (gLGDockOrigContrast) gLGDockOrigContrast(s, c, arg);
    LGDockRefresh(s);
}
static void LGDockSetBgViewHook(UIView *s, SEL c, id view) {
    if (gLGDockOrigSetBgView) gLGDockOrigSetBgView(s, c, view);
    LGDockRefresh(s);
}

static void LGFloatingLayoutHook(UIView *s, SEL c) {
    if (gLGFloatingOrigLayout) gLGFloatingOrigLayout(s, c);
    LGDockRefresh(s);
}
static void LGFloatingWindowHook(UIView *s, SEL c) {
    if (gLGFloatingOrigWindow) gLGFloatingOrigWindow(s, c);
    LGDockRefresh(s);
}
static void LGFloatingTraitsHook(UIView *s, SEL c, UITraitCollection *prev) {
    LGDockWillChangeAppearance(s, prev);
    if (gLGFloatingOrigTraits) gLGFloatingOrigTraits(s, c, prev);
    LGDockRefresh(s);
}
static void LGFloatingSetBgAlphaHook(UIView *s, SEL c, CGFloat alpha) {
    if (LGDockHandleBackgroundAlpha(s, alpha)) {
        if (gLGFloatingOrigSetBgAlpha) gLGFloatingOrigSetBgAlpha(s, c, 0.0);
        return;
    }
    if (gLGFloatingOrigSetBgAlpha) gLGFloatingOrigSetBgAlpha(s, c, alpha);
}
static CGFloat LGFloatingGetBgAlphaHook(UIView *s, SEL c) {
    CGFloat alpha = 0.0;
    if (LGDockReadBackgroundAlpha(s, &alpha)) return alpha;
    return gLGFloatingOrigBgAlpha ? gLGFloatingOrigBgAlpha(s, c) : 0.0;
}
static void LGFloatingSetBgViewHook(UIView *s, SEL c, id view) {
    if (gLGFloatingOrigSetBgView) gLGFloatingOrigSetBgView(s, c, view);
    LGDockRefresh(s);
}

static void LGDockInstallHooksIfNeeded(void) {
    if (gLGDockHooksInstalled) return;
    Class dock = NSClassFromString(@"SBDockView");
    LGInstallMethodHook(dock, @selector(layoutSubviews), (IMP)LGDockLayoutHook, (IMP *)&gLGDockOrigLayout);
    LGInstallMethodHook(dock, @selector(didMoveToWindow), (IMP)LGDockWindowHook, (IMP *)&gLGDockOrigWindow);
    LGInstallMethodHook(dock, @selector(traitCollectionDidChange:), (IMP)LGDockTraitsHook, (IMP *)&gLGDockOrigTraits);
    LGInstallTypedMethodHook(dock, sel_registerName("setBackgroundAlpha:"), 3, "v", "df",
                             (IMP)LGDockSetBgAlphaHook, (IMP *)&gLGDockOrigSetBgAlpha);
    LGInstallTypedMethodHook(dock, sel_registerName("backgroundAlpha"), 2, "df", NULL,
                             (IMP)LGDockGetBgAlphaHook, (IMP *)&gLGDockOrigBgAlpha);
    LGInstallMethodHook(dock, sel_registerName("_backgroundContrastDidChange:"),
                        (IMP)LGDockContrastHook, (IMP *)&gLGDockOrigContrast);
    LGInstallMethodHook(dock, sel_registerName("setBackgroundView:"),
                        (IMP)LGDockSetBgViewHook, (IMP *)&gLGDockOrigSetBgView);

    Class floating = NSClassFromString(@"SBFloatingDockPlatterView");
    LGInstallMethodHook(floating, @selector(layoutSubviews), (IMP)LGFloatingLayoutHook, (IMP *)&gLGFloatingOrigLayout);
    LGInstallMethodHook(floating, @selector(didMoveToWindow), (IMP)LGFloatingWindowHook, (IMP *)&gLGFloatingOrigWindow);
    LGInstallMethodHook(floating, @selector(traitCollectionDidChange:), (IMP)LGFloatingTraitsHook, (IMP *)&gLGFloatingOrigTraits);
    LGInstallTypedMethodHook(floating, sel_registerName("setBackgroundAlpha:"), 3, "v", "df",
                             (IMP)LGFloatingSetBgAlphaHook, (IMP *)&gLGFloatingOrigSetBgAlpha);
    LGInstallTypedMethodHook(floating, sel_registerName("backgroundAlpha"), 2, "df", NULL,
                             (IMP)LGFloatingGetBgAlphaHook, (IMP *)&gLGFloatingOrigBgAlpha);
    LGInstallMethodHook(floating, sel_registerName("setBackgroundView:"),
                        (IMP)LGFloatingSetBgViewHook, (IMP *)&gLGFloatingOrigSetBgView);

    if ((dock || floating) && (!dock || gLGDockOrigLayout) && (!floating || gLGFloatingOrigLayout)) {
        gLGDockHooksInstalled = YES;
    }
}

static void LGDockFindExisting(UIView *view, NSUInteger *budget, Class dockCls, Class floatingCls) {
    if (!view || !*budget) return;
    (*budget)--;
    if ((dockCls && [view isKindOfClass:dockCls]) ||
        (floatingCls && [view isKindOfClass:floatingCls])) {
        LGDockRefresh(view);
    }
    for (UIView *child in view.subviews) {
        LGDockFindExisting(child, budget, dockCls, floatingCls);
    }
}

void LGDockModuleScanExistingWindows(void) {
    Class dockCls = NSClassFromString(@"SBDockView");
    Class floatingCls = NSClassFromString(@"SBFloatingDockPlatterView");
    if (!dockCls && !floatingCls) return;
    NSUInteger budget = 4096;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            LGDockFindExisting(window, &budget, dockCls, floatingCls);
        }
    }
}

void LGDockModuleRefreshAll(void) {
    for (UIView *dock in LGSeenDocks().allObjects) {
        LGDockRefresh(dock);
    }
}

void LGDockModuleHandleBackboardStateChange(void) {
    gLGDockRefreshVariant = !gLGDockRefreshVariant;
    LGDockModuleRefreshAll();
}

void LGDockModuleInstall(void) {
    LGDockInstallHooksIfNeeded();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LGRegisterPrefsListener(^(__unused const LGGlassPrefs *prefs) {
            LGDockModuleHandleBackboardStateChange();
        });
        LGRegisterReadyListener(^{
            LGDockModuleHandleBackboardStateChange();
        });
        LGRegisterLockCompleteListener(^{
            LGDockModuleRefreshAll();
        });
    });
}
