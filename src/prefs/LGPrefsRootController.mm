#import "LGPrefsRootController.h"
#import "../config/LGConfig.h"
#include <notify.h>

static NSString *const kLGPrefsDomain = @"com.ning.liquidglass27";
static char const *const kLGPrefsChangedNotify = "com.ning.liquidglass27/prefsChanged";

@implementation LGPrefsRootController

- (NSArray *)specifiers {
  NSArray *existing = nil;
  @try {
    existing = [self valueForKey:@"_specifiers"];
  } @catch (NSException *e) {
    existing = nil;
  }
  if (!existing || existing.count == 0) {
    NSArray *loaded = [self loadSpecifiersFromPlistName:@"Root" target:self];
    LG27DiagLog(@"Prefs loaded specifiers count=%lu", (unsigned long)loaded.count);
    if (loaded) {
      NSMutableArray *mutable = [loaded mutableCopy];
      @try {
        [self setValue:mutable forKey:@"_specifiers"];
      } @catch (NSException *e) {
      }
      existing = mutable;
    }
  }
  return existing;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
  NSString *key = [specifier propertyForKey:@"key"];
  if (!key) return [specifier propertyForKey:@"default"];

  NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:[LGConfig preferencesPath]];
  id val = dict[key];
  if (val) return val;

  NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kLGSuiteNameForPrefs()];
  val = [defaults objectForKey:key];
  return val ?: [specifier propertyForKey:@"default"];
}

static NSString *kLGSuiteNameForPrefs(void) {
  return kLGPrefsDomain;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
  NSString *key = [specifier propertyForKey:@"key"];
  if (!key) return;

  NSString *path = [LGConfig preferencesPath];
  NSString *dir = [path stringByDeletingLastPathComponent];
  if (dir.length > 0) {
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  }
  NSMutableDictionary *dict = [[NSMutableDictionary alloc] initWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
  if (value) {
    dict[key] = value;
  } else {
    [dict removeObjectForKey:key];
  }
  [dict writeToFile:path atomically:YES];

  NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kLGPrefsDomain];
  [defaults setObject:value forKey:key];
  [defaults synchronize];

  notify_post(kLGPrefsChangedNotify);
}

- (void)resetDefaults:(PSSpecifier *)specifier {
  NSDictionary *defaultsDict = @{
    @"Enabled": @YES,
    @"MaterialMode": @0,
    @"AppearanceMode": @0,
    @"EnableTabBar": @YES,
    @"EnableSwitch": @YES,
    @"EnableSlider": @YES,
    @"EnableSegmented": @YES,
    @"EnableButtonToolbar": @YES,
    @"EnableMenu": @YES,
    @"EnableProgressiveBlur": @YES,
    @"EnableFingerGlow": @YES,
    @"GroupSpacing": @8.0,
  };
  [defaultsDict writeToFile:[LGConfig preferencesPath] atomically:YES];

  NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kLGPrefsDomain];
  for (NSString *k in defaultsDict) {
    [defaults setObject:defaultsDict[k] forKey:k];
  }
  [defaults synchronize];

  notify_post(kLGPrefsChangedNotify);
  [self reloadSpecifiers];
}

@end
