#import "FTRuntime.h"
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <os/lock.h>

static NSString * const FTDomain = @"com.ning.sbxclockstandalone";
static NSDictionary *gFTPreferences;
static NSDictionary *gFTDefaults;
static os_unfair_lock gFTPreferenceLock = OS_UNFAIR_LOCK_INIT;

static NSDictionary *FTLoadDefaults(void) {
    NSBundle *bundle = [NSBundle bundleWithPath:@"/Library/PreferenceBundles/SBXClockPrefs.bundle"];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    if (bundle.bundlePath) [paths addObject:[bundle.bundlePath stringByAppendingPathComponent:@"Defaults.plist"]];
    Dl_info info = {};
    if (dladdr((const void *)&FTLoadDefaults, &info) && info.dli_fname) {
        NSString *dir = [[NSString stringWithUTF8String:info.dli_fname] stringByDeletingLastPathComponent];
        [paths addObject:[[dir stringByAppendingPathComponent:@"../../PreferenceBundles/SBXClockPrefs.bundle/Defaults.plist"] stringByStandardizingPath]];
    }
    for (NSString *path in paths) {
        NSDictionary *defaults = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([defaults isKindOfClass:NSDictionary.class]) return defaults;
    }
    return @{};
}

void FTReloadPreferences(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)FTDomain);
    CFDictionaryRef values = CFPreferencesCopyMultiple(NULL, (__bridge CFStringRef)FTDomain,
                                                      kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    NSDictionary *prefs = values ? CFBridgingRelease(values) : @{};
    os_unfair_lock_lock(&gFTPreferenceLock);
    gFTPreferences = [prefs copy];
    os_unfair_lock_unlock(&gFTPreferenceLock);
}

id FTPreference(NSString *key, id fallback) {
    os_unfair_lock_lock(&gFTPreferenceLock);
    id value = gFTPreferences[key] ?: gFTDefaults[key];
    os_unfair_lock_unlock(&gFTPreferenceLock);
    return value ?: fallback;
}
BOOL FTEnabled(NSString *key) { return [FTPreference(key, @NO) boolValue]; }
double FTNumber(NSString *key, double fallback, double minimum, double maximum) {
    id value = FTPreference(key, @(fallback));
    double n = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : fallback;
    return isfinite(n) ? MAX(minimum, MIN(maximum, n)) : fallback;
}
NSString *FTString(NSString *key, NSString *fallback) {
    id value = FTPreference(key, fallback);
    return [value isKindOfClass:NSString.class] ? value : fallback;
}
NSString *FTProcess(void) {
    return NSBundle.mainBundle.bundleIdentifier ?: NSProcessInfo.processInfo.processName;
}
id FTGet(id object, NSString *key) {
    if (!object || !key.length) return nil;
    @try { return [object valueForKey:key]; }
    @catch (__unused NSException *exception) { return nil; }
}
void FTLog(NSString *format, ...) {
    va_list args; va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSString *line = [NSString stringWithFormat:@"[Feature/%@] %@\n", FTProcess(), message];
    // Per-app fallback is required on containerized processes; don't silently lose diagnostics.
    FILE *file = fopen("/var/mobile/Library/Accessibility/sbxclock.log", "a");
    if (!file) file = fopen([NSTemporaryDirectory() stringByAppendingPathComponent:@"sbxclock.log"].fileSystemRepresentation, "a");
    if (file) { fputs(line.UTF8String, file); fclose(file); }
}

static BOOL FTEqualType(const char *a, const char *b) {
    if (!a || !b) return NO;
    while (strchr("rnNoORV", *a) && *a) a++;
    while (strchr("rnNoORV", *b) && *b) b++;
    // A quoted Objective-C class name has the same calling convention as id.
    if (*a == '@' && *b == '@') return YES;
    // iOS arm64 uses bool; the older runtime sometimes encodes BOOL as c.
    if ((*a == 'B' || *a == 'c') && (*b == 'B' || *b == 'c')) return YES;
    return strcmp(a, b) == 0;
}
static BOOL FTCheckSignature(Method method, const char *wanted) {
    if (!method || !wanted) return NO;
    @try {
        NSMethodSignature *expected = [NSMethodSignature signatureWithObjCTypes:wanted];
        NSMethodSignature *actual = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
        if (!expected || !actual || expected.numberOfArguments != actual.numberOfArguments ||
            !FTEqualType(expected.methodReturnType, actual.methodReturnType)) return NO;
        for (NSUInteger i = 0; i < actual.numberOfArguments; i++)
            if (!FTEqualType([actual getArgumentTypeAtIndex:i], [expected getArgumentTypeAtIndex:i])) return NO;
        return YES;
    } @catch (__unused NSException *e) { return NO; }
}
static BOOL FTInstallHook(const char *name, const char *selector, BOOL classMethod,
                          IMP replacement, IMP *original, const char *encoding) {
    if (!name || !selector || !replacement || !original) return NO;
    Class cls = objc_getClass(name);
    SEL sel = sel_registerName(selector);
    Method method = classMethod ? class_getClassMethod(cls, sel) : class_getInstanceMethod(cls, sel);
    if (!method) { FTLog(@"未找到 %s[%s %s]", classMethod ? "+" : "-", name, selector); return NO; }
    if (!FTCheckSignature(method, encoding)) {
        FTLog(@"签名不符 %s[%s %s] actual=%s expected=%s", classMethod ? "+" : "-", name, selector,
              method_getTypeEncoding(method), encoding);
        return NO;
    }
    typedef void (*HookMessage)(Class, SEL, IMP, IMP *);
    HookMessage hook = (HookMessage)dlsym(RTLD_DEFAULT, "MSHookMessageEx");
    if (!hook) {
        using Root = const char *(*)(const char *);
        Root root = (Root)dlsym(RTLD_DEFAULT, "jbroot");
        const char *paths[] = {"/usr/lib/libellekit.dylib", "/usr/lib/libsubstrate.dylib", "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", "/var/jb/usr/lib/libellekit.dylib", "/var/jb/usr/lib/libsubstrate.dylib"};
        for (const char *path : paths) {
            const char *resolved = root && strncmp(path, "/var/jb/", 8) != 0 ? root(path) : path;
            void *handle = resolved ? dlopen(resolved, RTLD_NOW | RTLD_GLOBAL) : nullptr;
            if (handle) hook = (HookMessage)dlsym(handle, "MSHookMessageEx");
            if (hook) break;
        }
    }
    if (!hook) { FTLog(@"MSHookMessageEx 不可用: %s %s", name, selector); return NO; }
    static NSMutableSet<NSString *> *installed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ installed = [NSMutableSet set]; });
    NSString *key = [NSString stringWithFormat:@"%s/%d/%s", name, classMethod, selector];
    @synchronized (installed) {
        if ([installed containsObject:key]) return YES;
        if (*original || method_getImplementation(method) == replacement) {
            FTLog(@"拒绝覆盖已使用的 orig 槽: %@", key); return NO;
        }
        hook(classMethod ? object_getClass((id)cls) : cls, sel, replacement, original);
        if (!*original || *original == replacement) {
            FTLog(@"hook 未得到有效原实现: %@", key); return NO;
        }
        [installed addObject:key];
    }
    FTLog(@"已安装 %@", key);
    return YES;
}
BOOL FTHookInstance(const char *cls, const char *selector, IMP replacement, IMP *original, const char *encoding) {
    return FTInstallHook(cls, selector, NO, replacement, original, encoding);
}
BOOL FTHookClass(const char *cls, const char *selector, IMP replacement, IMP *original, const char *encoding) {
    return FTInstallHook(cls, selector, YES, replacement, original, encoding);
}
static void FTPreferenceChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                 const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        FTReloadPreferences();
        [[NSNotificationCenter defaultCenter] postNotificationName:@"FTPreferencesChanged" object:nil];
    });
}
void FTInitializeRuntime(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gFTDefaults = [FTLoadDefaults() copy];
        FTReloadPreferences();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, FTPreferenceChanged,
                                        CFSTR("com.ning.sbxclockstandalone/ReloadPrefs"), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    });
}
