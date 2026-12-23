#pragma once

#import <objc/runtime.h>
#include <dlfcn.h>

static inline void LG27HookMessage(Class cls, SEL sel, IMP replacement, IMP *originalOut) {
  if (!cls || !sel || !replacement) return;
  typedef void (*MSHookFn)(Class, SEL, IMP, IMP *);
  static MSHookFn hookFn = NULL;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    hookFn = (MSHookFn)dlsym(RTLD_DEFAULT, "MSHookMessageEx");
  });
  if (hookFn) {
    hookFn(cls, sel, replacement, originalOut);
    return;
  }
  Method m = class_getInstanceMethod(cls, sel);
  if (!m) return;
  const char *types = method_getTypeEncoding(m);
  if (originalOut) *originalOut = method_getImplementation(m);
  if (!class_addMethod(cls, sel, replacement, types)) {
    method_setImplementation(m, replacement);
  }
}
