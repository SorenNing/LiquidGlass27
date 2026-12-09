#import "LGPrefsHeaders.h"
#import "LGGlassIPC.h"
#import "LGGlassPrefs.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <notify.h>
#include <stddef.h>
#include <string.h>

@interface LGPrefsController : PSListController
- (void)resetToDefaults:(PSSpecifier *)specifier;
@end

typedef struct LGPrefKeyMap {
    const char *key;
    size_t offset;
    bool isBool;
} LGPrefKeyMap;

static const LGPrefKeyMap kLGPrefKeyMap[] = {
    {"enableNotification",    offsetof(LGGlassPrefs, enableNotification),    true},
    {"enableFolder",          offsetof(LGGlassPrefs, enableFolder),          true},
    {"enableDock",            offsetof(LGGlassPrefs, enableDock),            true},
    {"blurStrength",          offsetof(LGGlassPrefs, blurStrength),          false},
    {"blurOpacity",           offsetof(LGGlassPrefs, blurOpacity),           false},
    {"innerRefraction",       offsetof(LGGlassPrefs, innerRefraction),       false},
    {"innerRefractionHeight", offsetof(LGGlassPrefs, innerRefractionHeight), false},
    {"outerRefraction",       offsetof(LGGlassPrefs, outerRefraction),       false},
    {"edgeWidth",             offsetof(LGGlassPrefs, edgeWidth),             false},
    {"chromaticSpread",       offsetof(LGGlassPrefs, chromaticSpread),       false},
    {"faceLift",              offsetof(LGGlassPrefs, faceLift),              false},
    {"colorSaturation",       offsetof(LGGlassPrefs, colorSaturation),       false},
    {"faceFillTint",          offsetof(LGGlassPrefs, faceFillTint),          false},
    {"edgeGlowStrength",      offsetof(LGGlassPrefs, edgeGlowStrength),      false},
    {"highlightBoost",        offsetof(LGGlassPrefs, highlightBoost),        false},
    {"edgeDarkStrength",      offsetof(LGGlassPrefs, edgeDarkStrength),      false},
    {"innerSoftShade",        offsetof(LGGlassPrefs, innerSoftShade),        false},
    {"shadowOpacity",         offsetof(LGGlassPrefs, shadowOpacity),         false},
    {"shadowRadius",          offsetof(LGGlassPrefs, shadowRadius),          false},
    {"shadowOffsetY",         offsetof(LGGlassPrefs, shadowOffsetY),         false},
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

@implementation LGPrefsController

- (NSMutableArray *)specifiers {
    // KVC access avoids linking private _OBJC_IVAR_$_PSListController._specifiers symbol.
    NSMutableArray *specifiers = [self valueForKey:@"_specifiers"];
    if (!specifiers) {
        specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        [self setValue:specifiers forKey:@"_specifiers"];
    }
    return specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    const LGPrefKeyMap *entry = LGFindPrefKey(key);
    if (!key.length) return [specifier propertyForKey:@"default"] ?: @50;

    CFPropertyListRef cfVal = CFPreferencesCopyAppValue((__bridge CFStringRef)key, LGPrefsDomainCF());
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

- (void)resetToDefaults:(__unused PSSpecifier *)specifier {
    CFStringRef domain = LGPrefsDomainCF();
    LGGlassPrefs defaults = LGDefaultPrefs();
    LGGlassPrefs current = LGLoadPrefs();
    defaults.generation = current.generation + 1u;

    for (size_t i = 0; i < kLGPrefKeyCount; ++i) {
        const LGPrefKeyMap *e = &kLGPrefKeyMap[i];
        NSString *nsKey = [NSString stringWithUTF8String:e->key];
        id val = e->isBool ? @YES : @50;
        CFPreferencesSetAppValue((__bridge CFStringRef)nsKey, (__bridge CFPropertyListRef)val, domain);
    }
    CFPreferencesAppSynchronize(domain);
    LGSavePrefs(&defaults);
    LGPostPrefsChangedNotification();
    [self reloadSpecifiers];
}

@end
