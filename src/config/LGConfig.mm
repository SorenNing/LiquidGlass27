#import "LGConfig.h"
#include <notify.h>
#include <dlfcn.h>

NSNotificationName const LGConfigDidChangeNotification = @"LGConfigDidChangeNotification";
static NSString *const kLGSuiteName = @"com.ning.liquidglass27";

static NSString *LGResolveJBPath(NSString *subpath) {
  // Support RootHide libroothide jbroot() if present, else Rootless /var/jb, else rootful.
  typedef const char *(*JBRootFn)(const char *);
  static JBRootFn fn = NULL;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    void *handle = dlopen("libroothide.dylib", RTLD_LAZY);
    if (!handle) handle = dlopen("@loader_path/libroothide.dylib", RTLD_LAZY);
    if (handle) {
      fn = (JBRootFn)dlsym(handle, "jbroot");
    }
  });
  if (fn) {
    const char *resolved = fn(subpath.UTF8String);
    if (resolved) return [NSString stringWithUTF8String:resolved];
  }
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString *jbSub = [@"/var/jb" stringByAppendingString:subpath];
  if ([fm fileExistsAtPath:jbSub] || [fm fileExistsAtPath:@"/var/jb"]) {
    return jbSub;
  }
  return subpath;
}

static void LGConfigNotifyCallback(CFNotificationCenterRef center,
                                   void *observer,
                                   CFStringRef name,
                                   const void *object,
                                   CFDictionaryRef userInfo) {
  [[LGConfig sharedConfig] reload];
}

@implementation LGConfig

+ (instancetype)sharedConfig {
  static LGConfig *instance = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    instance = [[LGConfig alloc] init];
  });
  return instance;
}

+ (NSString *)preferencesPath {
  return LGResolveJBPath(@"/var/mobile/Library/Preferences/com.ning.liquidglass27.plist");
}

+ (NSString *)resourceBundlePath {
  NSString *path = LGResolveJBPath(@"/Library/Application Support/LiquidGlass27/LiquidGlass27.bundle");
  if ([[NSFileManager defaultManager] fileExistsAtPath:path]) return path;
  return @"/var/jb/Library/Application Support/LiquidGlass27/LiquidGlass27.bundle";
}

+ (NSString *)diagnosticLogPath {
  return @"/var/mobile/Library/Caches/LG27Diag.log";
}

void LG27DiagLog(NSString *format, ...) {
  if (!format) return;
  va_list args;
  va_start(args, format);
  NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);

  NSString *proc = [NSProcessInfo processInfo].processName ?: @"unknown";
  NSString *line = [NSString stringWithFormat:@"[%@] %@\n", proc, msg];
  NSLog(@"[LG27] %@", msg);

  static dispatch_queue_t logQueue = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    logQueue = dispatch_queue_create("com.ning.liquidglass27.diaglog", DISPATCH_QUEUE_SERIAL);
  });
  dispatch_async(logQueue, ^{
    NSString *path = [LGConfig diagnosticLogPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    if (attrs && [attrs fileSize] > 262144) {
      [fm removeItemAtPath:path error:nil];
    }
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (![fm fileExistsAtPath:path]) {
      [data writeToFile:path atomically:NO];
    } else {
      NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
      if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:data];
        [fh closeFile];
      }
    }
  });
}

- (instancetype)init {
  self = [super init];
  if (self) {
    [self reload];
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    (__bridge const void *)self,
                                    LGConfigNotifyCallback,
                                    CFSTR("com.ning.liquidglass27/prefsChanged"),
                                    NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
  }
  return self;
}

- (void)dealloc {
  CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                          (__bridge const void *)self);
}

static BOOL LGBoolValue(NSDictionary *dict, NSString *key, BOOL fallback) {
  id val = dict[key];
  if ([val isKindOfClass:[NSNumber class]]) return [(NSNumber *)val boolValue];
  return fallback;
}

static NSInteger LGIntValue(NSDictionary *dict, NSString *key, NSInteger fallback) {
  id val = dict[key];
  if ([val isKindOfClass:[NSNumber class]]) return [(NSNumber *)val integerValue];
  return fallback;
}

static CGFloat LGFloatValue(NSDictionary *dict, NSString *key, CGFloat fallback) {
  id val = dict[key];
  if ([val isKindOfClass:[NSNumber class]]) return [(NSNumber *)val doubleValue];
  return fallback;
}

- (void)reload {
  NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:[LGConfig preferencesPath]];
  if (!dict) {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kLGSuiteName];
    dict = [defaults dictionaryRepresentation];
  }

  _enabled = LGBoolValue(dict, @"Enabled", YES);
  NSInteger mat = LGIntValue(dict, @"MaterialMode", 0);
  _materialMode = (mat == 1) ? LGMaterialModeClear : LGMaterialModeRegular;

  NSInteger app = LGIntValue(dict, @"AppearanceMode", 0);
  if (app == 1) _appearanceMode = LGAppearanceModeLight;
  else if (app == 2) _appearanceMode = LGAppearanceModeDark;
  else _appearanceMode = LGAppearanceModeAuto;

  _enableTabBar = LGBoolValue(dict, @"EnableTabBar", YES);
  _enableSwitch = LGBoolValue(dict, @"EnableSwitch", YES);
  _enableSlider = LGBoolValue(dict, @"EnableSlider", YES);
  _enableSegmented = LGBoolValue(dict, @"EnableSegmented", YES);
  _enableButtonToolbar = LGBoolValue(dict, @"EnableButtonToolbar", YES);
  _enableMenu = LGBoolValue(dict, @"EnableMenu", YES);
  _enableProgressiveBlur = LGBoolValue(dict, @"EnableProgressiveBlur", YES);
  _enableFingerGlow = LGBoolValue(dict, @"EnableFingerGlow", YES);

  CGFloat spacing = LGFloatValue(dict, @"GroupSpacing", 8.0);
  _groupSpacing = MAX(0.0, MIN(32.0, spacing));

  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter] postNotificationName:LGConfigDidChangeNotification object:self];
  });
}

@end
