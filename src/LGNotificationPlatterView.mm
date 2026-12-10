#import "LGNotificationPlatterView.h"
#import "LGCommon.h"
#import "LGGlassIPC.h"
#import "LGGlassPrefs.h"
#import "LGGlassSlots.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

@class LGNotifBinding;
@class LGNotifBackdropView;

@interface LGNotificationPlatterView (LGPrefsInternal)
- (void)lg_applyShadowPrefs;
- (void)lg_reloadPrefs;
@end

static bool gLGNotifUsedSlots[LG_NOTIF_SLOT_COUNT] = {};
static NSMutableArray<dispatch_block_t> *gLGLegibilityCallbacks = nil;
static NSInteger gLGWallpaperLegibilityCached = 0;
static const void *kLGOrigOverrideStyleKey = &kLGOrigOverrideStyleKey;
static const void *kLGSyncedVisualStyleKey = &kLGSyncedVisualStyleKey;
static NSHashTable<LGNotificationPlatterView *> *gLGLivePlatterViews = nil;

static void LGNotifSetIfChanged(CALayer *layer, NSString *key, id value);
static BOOL LGNotifApplyBackdropFilter(LGNotifBinding *binding, NSString *name, BOOL probe);
static void LGNotifReleaseSlotDeferred(uint32_t localSlot);
static NSInteger LGParseLegibilitySettings(id settings);
static void LGSyncVisualStylingForView(UIView *view, UIUserInterfaceStyle style);

@interface LGNotifBackdropView : UIView
@end
@implementation LGNotifBackdropView
+ (Class)layerClass {
    return LGBackdropLayerClass() ?: CALayer.class;
}
@end

@interface LGNotifBinding : NSObject
@property(nonatomic) uint32_t localSlot;
@property(nonatomic) BOOL hasSlot;
@property(nonatomic) uint64_t packed;
@property(nonatomic) uint8_t variant;
@property(nonatomic) uint8_t appliedVariant;
@property(nonatomic) BOOL appliedIsDark;
@property(nonatomic) BOOL active;
@property(nonatomic) BOOL needsConfigSync;
@property(nonatomic) BOOL probe;
@property(nonatomic, weak) CALayer *backdrop;
@property(nonatomic, strong) LGBackdropLock *lock;
@property(nonatomic, copy) NSString *filterName;
@property(nonatomic, copy) NSString *groupName;
@property(nonatomic, strong) id cachedFilter;
@end

@implementation LGNotifBinding
- (instancetype)init {
    self = [super init];
    if (self) {
        _needsConfigSync = YES;
    }
    return self;
}
@end

static void LGNotifSetIfChanged(CALayer *layer, NSString *key, id value) {
    @try {
        id current = [layer valueForKey:key];
        if (current == value || (current && value && [current isEqual:value])) return;
        [layer setValue:value forKey:key];
    } @catch (__unused NSException *ex) {}
}

static BOOL LGNotifApplyBackdropFilter(LGNotifBinding *binding, NSString *name, BOOL probe) {
    CALayer *layer = binding.backdrop;
    LGBackdropLock *lock = binding.lock;
    if (!layer || !lock || lock.applying || !name.length) return NO;

    if (binding.active && !binding.needsConfigSync && binding.probe == probe &&
        binding.cachedFilter && [binding.filterName isEqualToString:name]) {
        NSArray *existingFilters = layer.filters;
        BOOL filterIntact = existingFilters.count == 1 && existingFilters.firstObject == binding.cachedFilter;
        BOOL groupIntact = YES;
        SEL groupSel = LGGroupNameSelector();
        if ([layer respondsToSelector:groupSel]) {
            id currentGroup = ((id (*)(id, SEL))objc_msgSend)(layer, groupSel);
            groupIntact = [currentGroup isKindOfClass:NSString.class] &&
                          [currentGroup isEqualToString:binding.groupName];
        }
        if (filterIntact && groupIntact) return YES;
        if (!groupIntact) binding.needsConfigSync = YES;
    }

    lock.applying = YES;
    BOOL success = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try {
        if (binding.needsConfigSync) {
            LGNotifSetIfChanged(layer, @"enabled", @YES);
            // Full 10-bit BGRA10_XR capture (reducesCaptureBitDepth=@NO eliminates 5-bit BGR5A1 banding)
            // at 0.5x scale (1.5 px/pt — 2x sharper than Apple's 0.25x platters recipe, 75% fewer pixels
            // than 1.0x) paired with zero-ghosting single-pass 9-tap Gaussian.
            LGNotifSetIfChanged(layer, @"scale", @0.5);
            LGNotifSetIfChanged(layer, @"ignoresScreenClip", @NO);
            LGNotifSetIfChanged(layer, @"marginWidth", @0.0);
            LGNotifSetIfChanged(layer, @"zoom", @0.0);
            LGNotifSetIfChanged(layer, @"allowsInPlaceFiltering", @NO);
            LGNotifSetIfChanged(layer, @"reducesCaptureBitDepth", @NO);
            LGNotifSetIfChanged(layer, @"zoomEnabled", @NO);
            LGNotifSetIfChanged(layer, @"usesGlobalGroupNamespace", @NO);
            LGNotifSetIfChanged(layer, @"layerUsesCoreImageFilters", @NO);
            LGNotifSetIfChanged(layer, @"windowServerAware", @NO);
            LGNotifSetIfChanged(layer, @"groupName", binding.groupName);
            LGNotifSetIfChanged(layer, @"groupNamespace", @"com.ning.liquidglass27.notif");
            lock.groupName = binding.groupName;
            lock.groupNamespace = @"com.ning.liquidglass27.notif";
        }
        NSArray *filters = layer.filters;
        id current = filters.count == 1 ? filters.firstObject : nil;
        SEL typeSel = LGTypeSelector();
        BOOL matches = binding.probe == probe &&
            ((binding.cachedFilter && current == binding.cachedFilter) ||
             ([current respondsToSelector:typeSel] &&
              [((id (*)(id, SEL))objc_msgSend)(current, typeSel) isEqualToString:name]));
        if (!matches) {
            Class cls = LGFilterClass();
            SEL filterSel = LGFilterWithTypeSelector();
            id filter = [cls respondsToSelector:filterSel]
                ? ((id (*)(id, SEL, id))objc_msgSend)(cls, filterSel, name)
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

static void LGNotifReleaseSlotDeferred(uint32_t localSlot) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LGPublishGeometrySlot(LG_NOTIF_SLOT_BASE + localSlot, 0ULL);
        LGSlotRelease(gLGNotifUsedSlots, LG_NOTIF_SLOT_COUNT, localSlot);
    });
}

static NSInteger LGParseLegibilitySettings(id settings) {
    if (!settings) return 0;
    Class cls = object_getClass(settings);
    if (!cls) return 0;
    SEL colorSel = @selector(primaryColor);
    Method colorMethod = class_getInstanceMethod(cls, colorSel);
    if (colorMethod && method_getNumberOfArguments(colorMethod) == 2) {
        char ret[16] = {0};
        method_getReturnType(colorMethod, ret, sizeof(ret));
        if (ret[0] == '@') {
            id colorObj = ((id (*)(id, SEL))objc_msgSend)(settings, colorSel);
            if ([colorObj isKindOfClass:UIColor.class]) {
                UIColor *color = (UIColor *)colorObj;
                CGFloat r = 0, g = 0, b = 0, w = 0, a = 0;
                CGFloat lum = -1.0;
                if ([color getRed:&r green:&g blue:&b alpha:&a]) {
                    lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
                } else if ([color getWhite:&w alpha:&a]) {
                    lum = w;
                }
                if (lum >= 0.0) {
                    if (lum > 0.55) return 1;
                    if (lum < 0.45) return 2;
                }
            }
        }
    }
    SEL styleSel = @selector(style);
    Method styleMethod = class_getInstanceMethod(cls, styleSel);
    if (styleMethod && method_getNumberOfArguments(styleMethod) == 2) {
        char ret[16] = {0};
        method_getReturnType(styleMethod, ret, sizeof(ret));
        if (ret[0] == 'q' || ret[0] == 'l' || ret[0] == 'i') {
            NSInteger s = ((NSInteger (*)(id, SEL))objc_msgSend)(settings, styleSel);
            if (s == 1 || s == 2) return s;
        }
    }
    return 0;
}

NSInteger LGWallpaperLegibilityStyle(void) {
    return gLGWallpaperLegibilityCached;
}

BOOL LGUpdateWallpaperLegibilityFromSettings(id legibilitySettings) {
    NSInteger parsed = LGParseLegibilitySettings(legibilitySettings);
    if (parsed == 0 || parsed == gLGWallpaperLegibilityCached) return NO;
    gLGWallpaperLegibilityCached = parsed;
    dispatch_block_t notifyBlock = ^{
        NSArray<dispatch_block_t> *callbacks = [gLGLegibilityCallbacks copy];
        for (dispatch_block_t cb in callbacks) cb();
    };
    if (NSThread.isMainThread) notifyBlock();
    else dispatch_async(dispatch_get_main_queue(), notifyBlock);
    return YES;
}

void LGRegisterLegibilityChangeCallback(dispatch_block_t callback) {
    if (!callback) return;
    dispatch_block_t addBlock = ^{
        if (!gLGLegibilityCallbacks) gLGLegibilityCallbacks = [NSMutableArray array];
        [gLGLegibilityCallbacks addObject:[callback copy]];
    };
    if (NSThread.isMainThread) addBlock();
    else dispatch_async(dispatch_get_main_queue(), addBlock);
}

static void LGSyncVisualStylingForView(UIView *view, UIUserInterfaceStyle style) {
    if (!view || style == UIUserInterfaceStyleUnspecified) return;
    NSNumber *synced = objc_getAssociatedObject(view, kLGSyncedVisualStyleKey);
    if (synced && synced.integerValue == (NSInteger)style) return;
    objc_setAssociatedObject(view, kLGSyncedVisualStyleKey, @((NSInteger)style), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    static Class providerCls = Nil;
    static SEL providerSel = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        providerCls = objc_lookUpClass("MTVisualStylingProvider");
        providerSel = sel_registerName("_visualStylingProviderForRecipe:category:andUserInterfaceStyle:");
    });
    if (!providerCls || !providerSel || ![providerCls respondsToSelector:providerSel]) return;

    UIView *content = nil;
    SEL contentSel = sel_registerName("notificationContentView");
    if ([view respondsToSelector:contentSel]) {
        id obj = ((id (*)(id, SEL))objc_msgSend)(view, contentSel);
        if ([obj isKindOfClass:UIView.class]) content = (UIView *)obj;
    }
    SEL setProvSel = sel_registerName("setVisualStylingProvider:forCategory:");
    SEL catsSel = sel_registerName("requiredVisualStyleCategories");
    if (content && [content respondsToSelector:setProvSel]) {
        long long recipe = 1;
        SEL recipeSel = sel_registerName("materialRecipe");
        if ([view respondsToSelector:recipeSel]) {
            long long r = ((long long (*)(id, SEL))objc_msgSend)(view, recipeSel);
            if (r > 0) recipe = r;
        }
        NSArray<NSNumber *> *cats = nil;
        if ([content respondsToSelector:catsSel]) {
            id c = ((id (*)(id, SEL))objc_msgSend)(content, catsSel);
            if ([c isKindOfClass:NSArray.class]) cats = (NSArray<NSNumber *> *)c;
        }
        if (!cats.count) cats = @[@1];
        for (NSNumber *cat in cats) {
            long long catVal = cat.longLongValue;
            id provider = ((id (*)(id, SEL, long long, long long, long long))objc_msgSend)(
                providerCls, providerSel, recipe, catVal, (long long)style);
            if (provider) {
                ((void (*)(id, SEL, id, long long))objc_msgSend)(content, setProvSel, provider, catVal);
            }
        }
    }
    SEL updateToggleSel = sel_registerName("_updateTitleLabelVisualStyling");
    if ([view respondsToSelector:updateToggleSel]) {
        ((void (*)(id, SEL))objc_msgSend)(view, updateToggleSel);
    }
}

void LGApplyWallpaperContrastToView(UIView *view, BOOL allowDarkOverride) {
    if (!view || !NSThread.isMainThread) return;
    UIUserInterfaceStyle systemStyle = view.window
        ? view.window.traitCollection.userInterfaceStyle
        : UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    UIUserInterfaceStyle desiredOverride = UIUserInterfaceStyleUnspecified;
    if (allowDarkOverride) {
        if (gLGWallpaperLegibilityCached == 1 && systemStyle != UIUserInterfaceStyleDark) {
            desiredOverride = UIUserInterfaceStyleDark;
        } else if (gLGWallpaperLegibilityCached == 2 && systemStyle == UIUserInterfaceStyleDark) {
            desiredOverride = UIUserInterfaceStyleLight;
        }
    }
    if (desiredOverride != UIUserInterfaceStyleUnspecified) {
        if (!objc_getAssociatedObject(view, kLGOrigOverrideStyleKey)) {
            objc_setAssociatedObject(view, kLGOrigOverrideStyleKey,
                                     @(view.overrideUserInterfaceStyle),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (view.overrideUserInterfaceStyle != desiredOverride) {
            view.overrideUserInterfaceStyle = desiredOverride;
        }
        LGSyncVisualStylingForView(view, desiredOverride);
    } else {
        LGRestoreWallpaperContrastForView(view);
    }
}

void LGRestoreWallpaperContrastForView(UIView *view) {
    if (!view || !NSThread.isMainThread) return;
    NSNumber *orig = objc_getAssociatedObject(view, kLGOrigOverrideStyleKey);
    if (!orig) return;
    UIUserInterfaceStyle target = (UIUserInterfaceStyle)orig.integerValue;
    objc_setAssociatedObject(view, kLGOrigOverrideStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, kLGSyncedVisualStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (view.overrideUserInterfaceStyle != target) {
        view.overrideUserInterfaceStyle = target;
    }
    UIUserInterfaceStyle effective = (target != UIUserInterfaceStyleUnspecified)
        ? target
        : (view.window ? view.window.traitCollection.userInterfaceStyle
                       : UIScreen.mainScreen.traitCollection.userInterfaceStyle);
    LGSyncVisualStylingForView(view, effective);
    objc_setAssociatedObject(view, kLGSyncedVisualStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void LGNotificationReloadAllPlatterPrefs(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LGNotificationReloadAllPlatterPrefs(); });
        return;
    }
    for (LGNotificationPlatterView *v in gLGLivePlatterViews.allObjects) {
        [v lg_reloadPrefs];
    }
}

@interface LGNotificationPlatterView ()
@property(nonatomic, strong) LGNotifBackdropView *backdropView;
@property(nonatomic, strong) CALayer *rearStackLayer;
@property(nonatomic, strong) CAShapeLayer *rearMaskLayer;
@property(nonatomic, strong) LGNotifBinding *binding;
@property(nonatomic) CGRect lastShadowBounds;
@property(nonatomic) CGFloat lastShadowRadius;
@property(nonatomic) CGRect lastRearBounds;
@property(nonatomic) CGFloat lastRearRadius;
@property(nonatomic) BOOL lastRearIsDark;
@property(nonatomic) NSUInteger lastRearDepth;
@property(nonatomic) CGFloat lastRearFillAlpha;
@property(nonatomic) CGFloat lastRearBorderAlpha;
@property(nonatomic) CGRect rearCutoutRect;
@property(nonatomic) CGFloat rearCutoutRadius;
@property(nonatomic) CGRect lastRearMaskBounds;
@property(nonatomic) CGRect lastRearMaskCutout;
@property(nonatomic) CGFloat lastRearMaskRadius;
@end

@implementation LGNotificationPlatterView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.clipsToBounds = NO;
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;

        self.layer.shadowColor = UIColor.blackColor.CGColor;
        [self lg_applyShadowPrefs];

        _backdropView = [[LGNotifBackdropView alloc] initWithFrame:self.bounds];
        _backdropView.backgroundColor = UIColor.clearColor;
        _backdropView.opaque = NO;
        _backdropView.userInteractionEnabled = NO;
        _backdropView.layer.masksToBounds = YES;
        _backdropView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_backdropView];

        LGBackdropLock *lock = [LGBackdropLock new];
        lock.layer = _backdropView.layer;
        lock.recordOriginals = NO;
        lock.suppressVisualStyling = NO;
        lock.targetScale = 0.5;
        lock.targetReducesBitDepth = NO;
        lock.groupNamespace = @"com.ning.liquidglass27.notif";
        LGAttachBackdropLock(_backdropView.layer, lock);

        _binding = [LGNotifBinding new];
        _binding.backdrop = _backdropView.layer;
        _binding.lock = lock;

        _lastShadowBounds = CGRectNull;
        _lastShadowRadius = -1.0;
        _lastRearBounds = CGRectNull;
        _lastRearRadius = -1.0;
        _lastRearFillAlpha = -1.0;
        _lastRearBorderAlpha = -1.0;
        _rearCutoutRect = CGRectNull;
        _rearCutoutRadius = 0.0;
        _lastRearMaskBounds = CGRectNull;
        _lastRearMaskCutout = CGRectNull;
        _lastRearMaskRadius = -1.0;

        if (!gLGLivePlatterViews) gLGLivePlatterViews = [NSHashTable weakObjectsHashTable];
        [gLGLivePlatterViews addObject:self];
    }
    return self;
}

- (void)dealloc {
    LGNotifBinding *binding = _binding;
    if (binding) {
        binding.active = NO;
        if (binding.lock) binding.lock.active = NO;
        LGAttachBackdropLock(binding.backdrop, nil);
        if (binding.hasSlot) {
            uint32_t localSlot = binding.localSlot;
            binding.hasSlot = NO;
            LGNotifReleaseSlotDeferred(localSlot);
        }
    }
}

- (void)lg_applyShadowPrefs {
    LGGlassPrefs p = LGCurrentPrefs();
    if (_notificationStackDepth > 0) {
        self.layer.shadowOpacity = 0.0f;
        self.layer.shadowPath = NULL;
        return;
    }
    float opacity = LGPrefsShadowOpacity(&p);
    self.layer.shadowOpacity = opacity;
    self.layer.shadowRadius = (CGFloat)LGPrefsShadowRadiusPt(&p);
    self.layer.shadowOffset = CGSizeMake(0.0, (CGFloat)LGPrefsShadowOffsetYPt(&p));
    if (opacity <= 0.001f) {
        self.layer.shadowPath = NULL;
    } else {
        _lastShadowBounds = CGRectNull;
    }
}

- (void)lg_reloadPrefs {
    [self lg_applyShadowPrefs];
    if (_binding && _binding.hasSlot) {
        _binding.variant ^= 1u;
    }
    [self lg_refreshGeometry];
}

- (void)setGlassCornerRadius:(CGFloat)glassCornerRadius {
    if (fabs(_glassCornerRadius - glassCornerRadius) <= 0.01) return;
    _glassCornerRadius = glassCornerRadius;
    [self lg_refreshGeometry];
}

- (void)setContinuousCapsule:(BOOL)continuousCapsule {
    if (_continuousCapsule == continuousCapsule) return;
    _continuousCapsule = continuousCapsule;
    [self lg_refreshGeometry];
}

- (void)setNotificationStackDepth:(NSUInteger)depth {
    if (_notificationStackDepth == depth) return;
    _notificationStackDepth = depth;
    if (depth == 0) {
        _rearCutoutRect = CGRectNull;
        _rearCutoutRadius = 0.0;
        if (_rearStackLayer.mask) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _rearStackLayer.mask = nil;
            [CATransaction commit];
        }
        _lastRearMaskBounds = CGRectNull;
        _lastRearMaskCutout = CGRectNull;
        _lastRearMaskRadius = -1.0;
    }
    [self lg_applyShadowPrefs];
    [self lg_refreshGeometry];
}

- (void)setViewportCulled:(BOOL)viewportCulled {
    // QuartzCore natively skips offscreen/hidden CABackdropLayers with zero GPU cost;
    // tearing down and recreating CAFilters on scroll causes flicker and scroll stutter.
    _viewportCulled = viewportCulled;
}

- (void)lg_setRearStackCutoutRect:(CGRect)cutoutRect cornerRadius:(CGFloat)cornerRadius {
    if (!isfinite(cornerRadius) || cornerRadius < 0.0) cornerRadius = 0.0;
    BOOL valid = !CGRectIsNull(cutoutRect) && !CGRectIsEmpty(cutoutRect) &&
                 isfinite(cutoutRect.origin.x) && isfinite(cutoutRect.origin.y) &&
                 isfinite(cutoutRect.size.width) && isfinite(cutoutRect.size.height);
    CGRect next = valid ? cutoutRect : CGRectNull;
    BOOL sameRect = (CGRectIsNull(_rearCutoutRect) && CGRectIsNull(next)) ||
                    (!CGRectIsNull(_rearCutoutRect) && !CGRectIsNull(next) &&
                     fabs(_rearCutoutRect.origin.x - next.origin.x) <= 0.25 &&
                     fabs(_rearCutoutRect.origin.y - next.origin.y) <= 0.25 &&
                     fabs(_rearCutoutRect.size.width - next.size.width) <= 0.25 &&
                     fabs(_rearCutoutRect.size.height - next.size.height) <= 0.25);
    if (sameRect && fabs(_rearCutoutRadius - cornerRadius) <= 0.1) return;
    _rearCutoutRect = next;
    _rearCutoutRadius = cornerRadius;
    if (_notificationStackDepth > 0 && !CGRectIsEmpty(self.bounds)) {
        BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
        CGFloat w = CGRectGetWidth(self.bounds);
        CGFloat h = CGRectGetHeight(self.bounds);
        CGFloat halfShort = MIN(w, h) * 0.5;
        CGFloat radius = self.glassCornerRadius;
        if (!(radius > 0.0 && isfinite(radius))) radius = MIN(w, h) * 0.24;
        if (radius > halfShort) radius = halfShort;
        [self lg_updateRearStackAppearanceWithBounds:self.bounds radius:radius isDark:isDark];
    }
}

- (void)lg_updateRearStackMaskWithBounds:(CGRect)bounds {
    if (!_rearStackLayer) return;
    if (CGRectIsNull(_rearCutoutRect) || CGRectIsEmpty(_rearCutoutRect)) {
        if (_rearStackLayer.mask) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _rearStackLayer.mask = nil;
            [CATransaction commit];
        }
        _lastRearMaskBounds = CGRectNull;
        _lastRearMaskCutout = CGRectNull;
        _lastRearMaskRadius = -1.0;
        return;
    }
    if (_rearStackLayer.mask == _rearMaskLayer &&
        CGRectEqualToRect(_lastRearMaskBounds, bounds) &&
        !CGRectIsNull(_lastRearMaskCutout) &&
        fabs(_lastRearMaskCutout.origin.x - _rearCutoutRect.origin.x) <= 0.25 &&
        fabs(_lastRearMaskCutout.origin.y - _rearCutoutRect.origin.y) <= 0.25 &&
        fabs(_lastRearMaskCutout.size.width - _rearCutoutRect.size.width) <= 0.25 &&
        fabs(_lastRearMaskCutout.size.height - _rearCutoutRect.size.height) <= 0.25 &&
        fabs(_lastRearMaskRadius - _rearCutoutRadius) <= 0.1) {
        return;
    }
    if (!_rearMaskLayer) {
        _rearMaskLayer = [CAShapeLayer layer];
        _rearMaskLayer.fillRule = kCAFillRuleEvenOdd;
        _rearMaskLayer.fillColor = UIColor.blackColor.CGColor;
    }
    // Cut out the exact covering front card footprint (zero inward shrink so no
    // rear fill pixel ever bleeds inside the front card's CABackdropLayer capture).
    CGRect hole = _rearCutoutRect;
    if (hole.size.width <= 1.0 || hole.size.height <= 1.0) {
        if (_rearStackLayer.mask) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _rearStackLayer.mask = nil;
            [CATransaction commit];
        }
        return;
    }
    CGFloat maxHoleRadius = MIN(CGRectGetWidth(hole), CGRectGetHeight(hole)) * 0.5;
    CGFloat holeRadius = MIN(MAX(_rearCutoutRadius, 0.0), maxHoleRadius);
    UIBezierPath *maskPath = [UIBezierPath bezierPathWithRect:bounds];
    UIBezierPath *holePath = [UIBezierPath bezierPathWithRoundedRect:hole cornerRadius:holeRadius];
    [maskPath appendPath:holePath];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _rearMaskLayer.frame = bounds;
    _rearMaskLayer.path = maskPath.CGPath;
    if (_rearStackLayer.mask != _rearMaskLayer) _rearStackLayer.mask = _rearMaskLayer;
    [CATransaction commit];
    _lastRearMaskBounds = bounds;
    _lastRearMaskCutout = _rearCutoutRect;
    _lastRearMaskRadius = _rearCutoutRadius;
}

- (void)lg_updateRearStackAppearanceWithBounds:(CGRect)bounds radius:(CGFloat)radius isDark:(BOOL)isDark {
    if (!_rearStackLayer) {
        _rearStackLayer = [CALayer layer];
        _rearStackLayer.cornerCurve = kCACornerCurveContinuous;
        _rearStackLayer.masksToBounds = YES;
        _rearStackLayer.borderWidth = 0.5;
        [self.layer insertSublayer:_rearStackLayer atIndex:0];
    }
    LGGlassPrefs p = LGCurrentPrefs();
    // Balanced iOS 27.3 translucent peeking lip: eliminates milky white slabs
    // without looking overly transparent, preserving crisp glass layer separation.
    CGFloat baseFill = (_notificationStackDepth >= 2)
        ? (isDark ? 0.11 : 0.09)
        : (isDark ? 0.17 : 0.15);
    CGFloat baseBorder = (_notificationStackDepth >= 2)
        ? (isDark ? 0.15 : 0.18)
        : (isDark ? 0.24 : 0.28);
    CGFloat fillAlpha = MIN(baseFill * (CGFloat)LGPrefsRearStackOpacityScale(&p), 0.90);
    CGFloat borderAlpha = MIN(baseBorder * (CGFloat)LGPrefsRearStackBorderScale(&p), 0.95);
    BOOL dirty = _rearStackLayer.hidden ||
                 !CGRectEqualToRect(_lastRearBounds, bounds) ||
                 fabs(_lastRearRadius - radius) > 0.01 ||
                 _lastRearIsDark != isDark ||
                 _lastRearDepth != _notificationStackDepth ||
                 fabs(_lastRearFillAlpha - fillAlpha) > 0.002 ||
                 fabs(_lastRearBorderAlpha - borderAlpha) > 0.002;
    if (dirty) {
        UIColor *fill = isDark
            ? [UIColor colorWithWhite:0.05 alpha:fillAlpha]
            : [UIColor colorWithWhite:1.00 alpha:fillAlpha];
        UIColor *border = [UIColor colorWithWhite:1.0 alpha:borderAlpha];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _rearStackLayer.hidden = NO;
        _rearStackLayer.frame = bounds;
        _rearStackLayer.cornerRadius = radius;
        _rearStackLayer.backgroundColor = fill.CGColor;
        _rearStackLayer.borderColor = border.CGColor;
        [CATransaction commit];
        _lastRearBounds = bounds;
        _lastRearRadius = radius;
        _lastRearIsDark = isDark;
        _lastRearDepth = _notificationStackDepth;
        _lastRearFillAlpha = fillAlpha;
        _lastRearBorderAlpha = borderAlpha;
    }
    [self lg_updateRearStackMaskWithBounds:bounds];
}

- (void)setHidden:(BOOL)hidden {
    BOOL changed = (self.hidden != hidden);
    [super setHidden:hidden];
    if (changed && !hidden) {
        [self lg_refreshGeometry];
    }
}

- (void)setAlpha:(CGFloat)alpha {
    BOOL wasVisible = (self.alpha > 0.01);
    [super setAlpha:alpha];
    if (!wasVisible && alpha > 0.01) {
        [self lg_refreshGeometry];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self lg_refreshGeometry];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self lg_refreshGeometry];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (!previousTraitCollection ||
        previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle ||
        previousTraitCollection.displayScale != self.traitCollection.displayScale) {
        [self lg_refreshGeometry];
    }
}

- (void)lg_deactivate {
    LGNotifBinding *binding = _binding;
    if (!binding) return;
    LGBackdropLock *lock = binding.lock;
    if (!binding.active && !binding.hasSlot) return;

    binding.active = NO;
    if (lock) {
        lock.active = NO;
        lock.applying = YES;
    }
    CALayer *layer = binding.backdrop;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try {
        if (layer) {
            layer.filters = nil;
            LGNotifSetIfChanged(layer, @"enabled", @NO);
        }
    } @catch (__unused NSException *ex) {
    } @finally {
        [CATransaction commit];
        if (lock) lock.applying = NO;
    }

    binding.cachedFilter = nil;
    binding.filterName = nil;
    binding.packed = 0ULL;
    binding.needsConfigSync = YES;

    if (binding.hasSlot) {
        uint32_t localSlot = binding.localSlot;
        binding.hasSlot = NO;
        binding.groupName = nil;
        LGNotifReleaseSlotDeferred(localSlot);
    }
}

- (void)lg_refreshGeometry {
    if (!NSThread.isMainThread) return;
    uint64_t readyState = LGBackboardReadyState();
    BOOL ready = (readyState == LG_READY_IDENTITY_HOOKED ||
                  readyState == LG_READY_PROBE_FALLBACK);
    CGRect bounds = self.bounds;
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    UIWindow *win = self.window;
    // Never deactivate when CoverSheet window or view is temporarily hidden/faded:
    // QuartzCore natively skips hidden windows/layers with zero GPU cost, whereas
    // tearing down filters leaves lockscreen camera/notifications permanently blank
    // when CoverSheet reappears without re-running layoutSubviews.
    if (!ready || !LGNotificationModuleEnabled() || !win ||
        !isfinite(w) || !isfinite(h) || w <= 2.0 || h <= 2.0) {
        [self lg_deactivate];
        return;
    }

    CGFloat halfShort = MIN(w, h) * 0.5;
    CGFloat radius = self.glassCornerRadius;
    if (!(radius > 0.0 && isfinite(radius))) radius = MIN(w, h) * 0.24;
    if (radius > halfShort) radius = halfShort;

    BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    if (_notificationStackDepth > 0) {
        [self lg_deactivate];
        if (!_backdropView.hidden) _backdropView.hidden = YES;
        [self lg_updateRearStackAppearanceWithBounds:bounds radius:radius isDark:isDark];
        return;
    }
    if (_rearStackLayer && !_rearStackLayer.hidden) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _rearStackLayer.hidden = YES;
        _backdropView.hidden = NO;
        [CATransaction commit];
    }

    CGFloat screenScale = self.traitCollection.displayScale;
    if (screenScale < 1.0) screenScale = self.window.screen.scale;
    if (screenScale < 1.0) screenScale = 3.0;
    BOOL isCapsule = self.continuousCapsule || (radius >= halfShort - 0.5);
    BOOL probe = (readyState == LG_READY_PROBE_FALLBACK);

    uint64_t packed = LGPackGeometryState((float)w, (float)h, (float)radius,
                                          (float)screenScale, isDark ? true : false,
                                          isCapsule ? true : false);
    if (packed == 0ULL) return;

    BOOL frameDirty = !CGRectEqualToRect(_backdropView.frame, bounds);
    BOOL radiusDirty = fabs(_backdropView.layer.cornerRadius - radius) > 0.001;
    BOOL wantShadow = self.layer.shadowOpacity > 0.001f;
    BOOL shadowDirty = wantShadow &&
        (!CGRectEqualToRect(_lastShadowBounds, bounds) || fabs(_lastShadowRadius - radius) > 0.01);

    LGNotifBinding *binding = self.binding;
    if (binding.active && !binding.needsConfigSync && binding.hasSlot &&
        !frameDirty && !radiusDirty && !shadowDirty &&
        packed == binding.packed &&
        binding.appliedIsDark == isDark &&
        binding.appliedVariant == binding.variant &&
        binding.probe == probe) {
        return;
    }

    if (frameDirty || radiusDirty || shadowDirty) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (frameDirty) _backdropView.frame = bounds;
        if (radiusDirty) _backdropView.layer.cornerRadius = radius;
        if (shadowDirty) {
            _lastShadowBounds = bounds;
            _lastShadowRadius = radius;
            self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:radius].CGPath;
        }
        [CATransaction commit];
    }

    if (!binding.hasSlot) {
        uint32_t localSlot = 0;
        if (!LGSlotAcquire(gLGNotifUsedSlots, LG_NOTIF_SLOT_COUNT, &localSlot)) return;
        binding.localSlot = localSlot;
        binding.hasSlot = YES;
        binding.groupName = [NSString stringWithFormat:@"com.ning.liquidglass27.n.s%u", localSlot];
        binding.filterName = nil;
        binding.needsConfigSync = YES;
    }

    if (packed != binding.packed) {
        binding.packed = packed;
        LGPublishGeometrySlot(LG_NOTIF_SLOT_BASE + binding.localSlot, packed);
    }

    NSString *filterName = binding.filterName;
    if (!filterName || binding.appliedIsDark != isDark || binding.appliedVariant != binding.variant) {
        filterName = [NSString stringWithFormat:@LG_FILTER_PREFIX "n.%u.%s.v%u",
                      binding.localSlot, isDark ? "dark" : "light", (unsigned)binding.variant];
    }
    if (LGNotifApplyBackdropFilter(binding, filterName, probe)) {
        binding.appliedIsDark = isDark;
        binding.appliedVariant = binding.variant;
    }
}

@end
