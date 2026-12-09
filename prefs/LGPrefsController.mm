#import "LGPrefsHeaders.h"
#import "LGGlassIPC.h"
#import "LGGlassPrefs.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <notify.h>
#include <stddef.h>
#include <string.h>

typedef NS_ENUM(uint8_t, LGPrefScope) {
    LGPrefScopeGlobal = 0,
    LGPrefScopeNotification = 1,
    LGPrefScopeFolder = 2,
    LGPrefScopeDock = 3,
};

typedef struct LGPrefKeyMap {
    const char *key;
    size_t offset;
    bool isBool;
    LGPrefScope scope;
} LGPrefKeyMap;

static const LGPrefKeyMap kLGPrefKeyMap[] = {
    // Home switches (3)
    {"enableNotification",      offsetof(LGGlassPrefs, enableNotification),      true,  LGPrefScopeGlobal},
    {"enableFolder",            offsetof(LGGlassPrefs, enableFolder),            true,  LGPrefScopeGlobal},
    {"enableDock",              offsetof(LGGlassPrefs, enableDock),              true,  LGPrefScopeGlobal},

    // Notification sliders (27)
    {"blurStrength",            offsetof(LGGlassPrefs, blurStrength),            false, LGPrefScopeNotification},
    {"blurOpacity",             offsetof(LGGlassPrefs, blurOpacity),             false, LGPrefScopeNotification},
    {"edgeBlurOpacity",         offsetof(LGGlassPrefs, edgeBlurOpacity),         false, LGPrefScopeNotification},
    {"glassThickness",          offsetof(LGGlassPrefs, glassThickness),          false, LGPrefScopeNotification},
    {"innerRefraction",         offsetof(LGGlassPrefs, innerRefraction),         false, LGPrefScopeNotification},
    {"innerRefractionHeight",   offsetof(LGGlassPrefs, innerRefractionHeight),   false, LGPrefScopeNotification},
    {"outerRefraction",         offsetof(LGGlassPrefs, outerRefraction),         false, LGPrefScopeNotification},
    {"outerRefractionThickness",offsetof(LGGlassPrefs, outerRefractionThickness),false, LGPrefScopeNotification},
    {"edgeWidth",               offsetof(LGGlassPrefs, edgeWidth),               false, LGPrefScopeNotification},
    {"chromaticSpread",         offsetof(LGGlassPrefs, chromaticSpread),         false, LGPrefScopeNotification},
    {"chromaticBand",           offsetof(LGGlassPrefs, chromaticBand),           false, LGPrefScopeNotification},
    {"glassOpacity",            offsetof(LGGlassPrefs, glassOpacity),            false, LGPrefScopeNotification},
    {"faceLift",                offsetof(LGGlassPrefs, faceLift),                false, LGPrefScopeNotification},
    {"colorSaturation",         offsetof(LGGlassPrefs, colorSaturation),         false, LGPrefScopeNotification},
    {"faceFillTint",            offsetof(LGGlassPrefs, faceFillTint),            false, LGPrefScopeNotification},
    {"colorTemp",               offsetof(LGGlassPrefs, colorTemp),               false, LGPrefScopeNotification},
    {"edgeGlowStrength",        offsetof(LGGlassPrefs, edgeGlowStrength),        false, LGPrefScopeNotification},
    {"edgeGlowWidth",           offsetof(LGGlassPrefs, edgeGlowWidth),           false, LGPrefScopeNotification},
    {"lightAngle",              offsetof(LGGlassPrefs, lightAngle),              false, LGPrefScopeNotification},
    {"highlightBoost",          offsetof(LGGlassPrefs, highlightBoost),          false, LGPrefScopeNotification},
    {"edgeDarkStrength",        offsetof(LGGlassPrefs, edgeDarkStrength),        false, LGPrefScopeNotification},
    {"innerSoftShade",          offsetof(LGGlassPrefs, innerSoftShade),          false, LGPrefScopeNotification},
    {"rearStackOpacity",        offsetof(LGGlassPrefs, rearStackOpacity),        false, LGPrefScopeNotification},
    {"rearStackBorder",         offsetof(LGGlassPrefs, rearStackBorder),         false, LGPrefScopeNotification},
    {"shadowOpacity",           offsetof(LGGlassPrefs, shadowOpacity),           false, LGPrefScopeNotification},
    {"shadowRadius",            offsetof(LGGlassPrefs, shadowRadius),            false, LGPrefScopeNotification},
    {"shadowOffsetY",           offsetof(LGGlassPrefs, shadowOffsetY),           false, LGPrefScopeNotification},

    // Folder sliders (8)
    {"folderThickness",         offsetof(LGGlassPrefs, folderThickness),         false, LGPrefScopeFolder},
    {"folderBlurStrength",      offsetof(LGGlassPrefs, folderBlurStrength),      false, LGPrefScopeFolder},
    {"folderRefraction",        offsetof(LGGlassPrefs, folderRefraction),        false, LGPrefScopeFolder},
    {"folderEdgeGlow",          offsetof(LGGlassPrefs, folderEdgeGlow),          false, LGPrefScopeFolder},
    {"folderGlowWidth",         offsetof(LGGlassPrefs, folderGlowWidth),         false, LGPrefScopeFolder},
    {"folderLightAngle",        offsetof(LGGlassPrefs, folderLightAngle),        false, LGPrefScopeFolder},
    {"folderFaceTint",          offsetof(LGGlassPrefs, folderFaceTint),          false, LGPrefScopeFolder},
    {"folderShadowOpacity",     offsetof(LGGlassPrefs, folderShadowOpacity),     false, LGPrefScopeFolder},

    // Dock sliders (7)
    {"dockThickness",           offsetof(LGGlassPrefs, dockThickness),           false, LGPrefScopeDock},
    {"dockRefraction",          offsetof(LGGlassPrefs, dockRefraction),          false, LGPrefScopeDock},
    {"dockEdgeGlow",            offsetof(LGGlassPrefs, dockEdgeGlow),            false, LGPrefScopeDock},
    {"dockGlowWidth",           offsetof(LGGlassPrefs, dockGlowWidth),           false, LGPrefScopeDock},
    {"dockLightAngle",          offsetof(LGGlassPrefs, dockLightAngle),          false, LGPrefScopeDock},
    {"dockInnerShadow",         offsetof(LGGlassPrefs, dockInnerShadow),         false, LGPrefScopeDock},
    {"dockShadowOpacity",       offsetof(LGGlassPrefs, dockShadowOpacity),       false, LGPrefScopeDock},
};

static const size_t kLGPrefKeyCount = sizeof(kLGPrefKeyMap) / sizeof(kLGPrefKeyMap[0]);

static CFStringRef LGPrefsDomainCF(void);
static const LGPrefKeyMap *LGFindPrefKey(NSString *key);
static uint8_t LGReadFieldFromPrefs(const LGGlassPrefs *prefs, const LGPrefKeyMap *entry);
static void LGWriteFieldToPrefs(LGGlassPrefs *prefs, const LGPrefKeyMap *entry, uint8_t value);
static LGGlassPrefs LGBuildCurrentPrefsSnapshot(void);
static void LGPostPrefsChangedNotification(void);

static CFStringRef LGPrefsDomainCF(void) {
    return CFSTR(LG_PREFS_DOMAIN);
}

static const LGPrefKeyMap *LGFindPrefKey(NSString *key) {
    if (!key.length) return NULL;
    const char *utf8 = key.UTF8String;
    if (!utf8) return NULL;
    for (size_t i = 0; i < kLGPrefKeyCount; ++i) {
        if (strcmp(utf8, kLGPrefKeyMap[i].key) == 0) return &kLGPrefKeyMap[i];
    }
    return NULL;
}

static uint8_t LGReadFieldFromPrefs(const LGGlassPrefs *prefs, const LGPrefKeyMap *entry) {
    uint8_t value = entry->isBool ? 1 : 50;
    memcpy(&value, (const uint8_t *)prefs + entry->offset, sizeof(value));
    return entry->isBool ? (value ? 1 : 0) : LGClampSliderValue((int)value);
}

static void LGWriteFieldToPrefs(LGGlassPrefs *prefs, const LGPrefKeyMap *entry, uint8_t value) {
    uint8_t clamped = entry->isBool ? (value ? 1 : 0) : LGClampSliderValue((int)value);
    memcpy((uint8_t *)prefs + entry->offset, &clamped, sizeof(clamped));
}

static LGGlassPrefs LGBuildCurrentPrefsSnapshot(void) {
    LGGlassPrefs prefs = LGLoadPrefs();
    CFStringRef domain = LGPrefsDomainCF();
    CFPreferencesAppSynchronize(domain);
    for (size_t i = 0; i < kLGPrefKeyCount; ++i) {
        const LGPrefKeyMap *e = &kLGPrefKeyMap[i];
        NSString *nsKey = [NSString stringWithUTF8String:e->key];
        CFPropertyListRef cfVal = CFPreferencesCopyAppValue((__bridge CFStringRef)nsKey, domain);
        if (cfVal) {
            id obj = CFBridgingRelease(cfVal);
            if (e->isBool && [obj respondsToSelector:@selector(boolValue)]) {
                LGWriteFieldToPrefs(&prefs, e, [obj boolValue] ? 1 : 0);
            } else if (!e->isBool && [obj respondsToSelector:@selector(doubleValue)]) {
                int v = (int)lround([obj doubleValue]);
                LGWriteFieldToPrefs(&prefs, e, LGClampSliderValue(v));
            }
        }
    }
    LGSanitizePrefs(&prefs);
    return prefs;
}

static void LGPostPrefsChangedNotification(void) {
    notify_post(LG_PREFS_CHANGED_NOTIFY);
}

@interface LGBasePrefsController : PSListController
- (NSString *)plistName;
- (void)resetScope:(LGPrefScope)scope;
- (void)resetSectionDefaults:(PSSpecifier *)specifier;
- (void)resetToDefaults:(PSSpecifier *)specifier;
@end

@interface LGPrefsController : LGBasePrefsController
@end

@interface LGNotificationDetailController : LGBasePrefsController
@end

@interface LGFolderDetailController : LGBasePrefsController
@end

@interface LGDockDetailController : LGBasePrefsController
@end

// Custom PSTableCell displaying a numbered small title at top-left,
// live integer value at top-right, and full-width slider underneath.
@interface LGSliderCell : PSTableCell
@property(nonatomic, strong) PSSpecifier *lgSpecifier;
@property(nonatomic, strong) UILabel *lgTitle;
@property(nonatomic, strong) UILabel *lgValue;
@property(nonatomic, strong) UISlider *lgSlider;
@property(nonatomic) int lastCommittedValue;
@end

@implementation LGSliderCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        _lastCommittedValue = -1;
        _lgTitle = [UILabel new];
        _lgTitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _lgTitle.adjustsFontForContentSizeCategory = YES;
        _lgTitle.textColor = UIColor.labelColor;
        _lgTitle.lineBreakMode = NSLineBreakByTruncatingTail;

        _lgValue = [UILabel new];
        _lgValue.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
        _lgValue.textColor = UIColor.secondaryLabelColor;
        _lgValue.textAlignment = NSTextAlignmentRight;

        _lgSlider = [UISlider new];
        _lgSlider.tintColor = UIColor.systemBlueColor;
        _lgSlider.continuous = YES;
        [_lgSlider addTarget:self action:@selector(lgSliderChanged:) forControlEvents:UIControlEventValueChanged];

        [self.contentView addSubview:_lgTitle];
        [self.contentView addSubview:_lgValue];
        [self.contentView addSubview:_lgSlider];
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        [self refreshCellContentsWithSpecifier:specifier];
    }
    return self;
}

- (LGBasePrefsController *)lgController {
    for (UIResponder *r = self.nextResponder; r; r = r.nextResponder) {
        if ([r isKindOfClass:LGBasePrefsController.class]) {
            return (LGBasePrefsController *)r;
        }
    }
    id target = [self.lgSpecifier target];
    if ([target isKindOfClass:LGBasePrefsController.class]) {
        return (LGBasePrefsController *)target;
    }
    return nil;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    if (!specifier) specifier = [self specifier];
    self.lgSpecifier = specifier;
    self.textLabel.text = nil;
    self.detailTextLabel.text = nil;

    NSString *title = [specifier name];
    if (!title.length) title = [specifier propertyForKey:@"label"] ?: @"";
    self.lgTitle.text = title;

    NSNumber *minNum = [specifier propertyForKey:@"min"];
    NSNumber *maxNum = [specifier propertyForKey:@"max"];
    self.lgSlider.minimumValue = minNum ? minNum.floatValue : 0.0f;
    self.lgSlider.maximumValue = maxNum ? maxNum.floatValue : 100.0f;
    self.lgSlider.accessibilityLabel = title;
    self.lastCommittedValue = -1;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.textLabel.text = nil;
    self.detailTextLabel.text = nil;

    CGFloat w = self.contentView.bounds.size.width;
    CGFloat h = self.contentView.bounds.size.height;
    BOOL rtl = (self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft);
    CGFloat pad = 20.0;
    CGFloat valueWidth = 44.0;
    CGFloat titleWidth = MAX(0.0, w - 2.0 * pad - valueWidth - 8.0);

    self.lgTitle.textAlignment = rtl ? NSTextAlignmentRight : NSTextAlignmentLeft;
    self.lgValue.textAlignment = rtl ? NSTextAlignmentLeft : NSTextAlignmentRight;
    self.lgTitle.frame = CGRectMake(rtl ? (pad + valueWidth + 8.0) : pad, 10.0, titleWidth, 22.0);
    self.lgValue.frame = CGRectMake(rtl ? pad : (w - pad - valueWidth), 10.0, valueWidth, 22.0);
    self.lgSlider.frame = CGRectMake(pad, 36.0, MAX(0.0, w - 2.0 * pad), MAX(32.0, h - 44.0));

    if (!self.lgSlider.tracking) {
        LGBasePrefsController *controller = [self lgController];
        id value = controller
            ? [controller readPreferenceValue:self.lgSpecifier]
            : ([self.lgSpecifier propertyForKey:@"default"] ?: @50);
        int clamped = (int)LGClampSliderValue((int)lround([value doubleValue]));
        self.lgSlider.value = (float)clamped;
        self.lastCommittedValue = clamped;
    }
    int shown = (int)LGClampSliderValue((int)lroundf(self.lgSlider.value));
    self.lgValue.text = [NSString stringWithFormat:@"%d", shown];
}

- (void)lgSliderChanged:(UISlider *)slider {
    int rounded = (int)LGClampSliderValue((int)lroundf(slider.value));
    self.lgValue.text = [NSString stringWithFormat:@"%d", rounded];
    if (rounded == self.lastCommittedValue) return;
    self.lastCommittedValue = rounded;

    LGBasePrefsController *controller = [self lgController];
    if (controller && self.lgSpecifier) {
        [controller setPreferenceValue:@(rounded) specifier:self.lgSpecifier];
    }
}

@end

@implementation LGBasePrefsController

- (NSBundle *)bundle {
    return [NSBundle bundleForClass:LGBasePrefsController.class];
}

- (NSString *)plistName {
    return @"Root";
}

- (NSMutableArray *)specifiers {
    // KVC access avoids linking private _OBJC_IVAR_$_PSListController._specifiers symbol.
    NSMutableArray *specifiers = [self valueForKey:@"_specifiers"];
    if (!specifiers) {
        NSString *name = [self plistName];
        if ([self respondsToSelector:@selector(loadSpecifiersFromPlistName:target:bundle:)]) {
            specifiers = [self loadSpecifiersFromPlistName:name target:self bundle:[self bundle]];
        } else {
            specifiers = [self loadSpecifiersFromPlistName:name target:self];
        }
        [self setValue:specifiers forKey:@"_specifiers"];
    }
    return specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadSpecifiers];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    const LGPrefKeyMap *entry = LGFindPrefKey(key);
    if (!key.length) return [specifier propertyForKey:@"default"] ?: @50;

    CFStringRef domain = LGPrefsDomainCF();
    CFPreferencesAppSynchronize(domain);
    CFPropertyListRef cfVal = CFPreferencesCopyAppValue((__bridge CFStringRef)key, domain);
    if (cfVal) {
        id obj = CFBridgingRelease(cfVal);
        if (entry && entry->isBool && [obj respondsToSelector:@selector(boolValue)]) {
            return @([obj boolValue]);
        }
        if ([obj respondsToSelector:@selector(doubleValue)]) {
            int clamped = (int)LGClampSliderValue((int)lround([obj doubleValue]));
            return @(clamped);
        }
    }

    if (entry) {
        LGGlassPrefs snapshot = LGLoadPrefs();
        uint8_t v = LGReadFieldFromPrefs(&snapshot, entry);
        return entry->isBool ? @(v != 0) : @(v);
    }
    return [specifier propertyForKey:@"default"] ?: @50;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    const LGPrefKeyMap *entry = LGFindPrefKey(key);
    if (!key.length || !value) return;

    uint8_t rawVal = 0;
    id stored = nil;
    if (entry && entry->isBool) {
        if (![value respondsToSelector:@selector(boolValue)]) return;
        BOOL b = [value boolValue];
        rawVal = b ? 1 : 0;
        stored = @(b);
    } else {
        if (![value respondsToSelector:@selector(doubleValue)]) return;
        rawVal = LGClampSliderValue((int)lround([value doubleValue]));
        stored = @(rawVal);
    }

    CFStringRef domain = LGPrefsDomainCF();
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)stored, domain);
    CFPreferencesAppSynchronize(domain);

    LGGlassPrefs snapshot = LGBuildCurrentPrefsSnapshot();
    if (entry) {
        LGWriteFieldToPrefs(&snapshot, entry, rawVal);
    }
    snapshot.generation += 1u;
    LGSavePrefs(&snapshot);
    LGPostPrefsChangedNotification();
}

- (void)resetScope:(LGPrefScope)scope {
    CFStringRef domain = LGPrefsDomainCF();
    LGGlassPrefs snapshot = LGBuildCurrentPrefsSnapshot();
    if (scope == LGPrefScopeGlobal) {
        uint32_t nextGen = snapshot.generation + 1u;
        snapshot = LGDefaultPrefs();
        snapshot.generation = nextGen;
        for (size_t i = 0; i < kLGPrefKeyCount; ++i) {
            const LGPrefKeyMap *e = &kLGPrefKeyMap[i];
            NSString *nsKey = [NSString stringWithUTF8String:e->key];
            id val = e->isBool ? @YES : @50;
            CFPreferencesSetAppValue((__bridge CFStringRef)nsKey, (__bridge CFPropertyListRef)val, domain);
        }
    } else {
        if (scope == LGPrefScopeNotification) LGResetNotificationPrefs(&snapshot);
        else if (scope == LGPrefScopeFolder) LGResetFolderPrefs(&snapshot);
        else if (scope == LGPrefScopeDock) LGResetDockPrefs(&snapshot);
        snapshot.generation += 1u;
        for (size_t i = 0; i < kLGPrefKeyCount; ++i) {
            const LGPrefKeyMap *e = &kLGPrefKeyMap[i];
            if (e->scope != scope) continue;
            NSString *nsKey = [NSString stringWithUTF8String:e->key];
            CFPreferencesSetAppValue((__bridge CFStringRef)nsKey, (__bridge CFPropertyListRef)@50, domain);
        }
    }
    CFPreferencesAppSynchronize(domain);
    LGSavePrefs(&snapshot);
    LGPostPrefsChangedNotification();
    [self reloadSpecifiers];
}

- (void)resetSectionDefaults:(__unused PSSpecifier *)specifier {
    [self resetScope:LGPrefScopeGlobal];
}

- (void)resetToDefaults:(__unused PSSpecifier *)specifier {
    [self resetScope:LGPrefScopeGlobal];
}

@end

@implementation LGPrefsController
- (NSString *)plistName { return @"Root"; }
@end

@implementation LGNotificationDetailController
- (NSString *)plistName { return @"Notification"; }
- (void)resetSectionDefaults:(__unused PSSpecifier *)specifier {
    [self resetScope:LGPrefScopeNotification];
}
@end

@implementation LGFolderDetailController
- (NSString *)plistName { return @"Folder"; }
- (void)resetSectionDefaults:(__unused PSSpecifier *)specifier {
    [self resetScope:LGPrefScopeFolder];
}
@end

@implementation LGDockDetailController
- (NSString *)plistName { return @"Dock"; }
- (void)resetSectionDefaults:(__unused PSSpecifier *)specifier {
    [self resetScope:LGPrefScopeDock];
}
@end
