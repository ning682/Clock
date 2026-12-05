#import "FTRuntime.h"
#import "FTClockEditorPreferences.h"
#include "FTClockPrefSync.h"
#import <CoreFoundation/CoreFoundation.h>
#import <notify.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <os/lock.h>
#import <string.h>

static NSString * const FTDomain = @"com.ning.clock";
static NSDictionary *gFTPreferences;
static NSDictionary *gFTDefaults;
static os_unfair_lock gFTPreferenceLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock gFTMirrorLock = OS_UNFAIR_LOCK_INIT;
static const char * const FTMirrorNames[9] = {
    "com.ning.clock.state.flags",
    "com.ning.clock.state.font0",
    "com.ning.clock.state.font1",
    "com.ning.clock.state.color.custom",
    "com.ning.clock.state.color.0",
    "com.ning.clock.state.color.1",
    "com.ning.clock.state.color.2",
    "com.ning.clock.state.color.3",
    "com.ning.clock.state.color.4",
};
static const char * const FTCommitSlotName = "com.ning.clock.editor.commit";
static int gFTMirrorTokens[9] = {-1, -1, -1, -1, -1, -1, -1, -1, -1};
static int gFTCommitToken = -1;
static BOOL gFTMirrorReady;
static BOOL gFTHasPublishedState;
static FTClockPrefSync::PackedState gFTLastPublishedState;
static uint16_t gFTPublishSeq;
static uint16_t gFTLastCommitNonce;
static BOOL gFTMirrorReadLogged;
static BOOL gFTMirrorMissLogged;
static BOOL gFTMirrorObserverRegistered;

// Forward declarations for all file-local functions.
static NSDictionary *FTLoadDefaults(void);
static FTClockPrefSync::ColorSpec FTParseColorSpec(id value);
static NSString *FTFormatColorSpec(const FTClockPrefSync::ColorSpec &color);
static BOOL FTEnsureMirrorTokensLocked(void);
static void FTPublishPreferenceMirror(NSDictionary *prefs, NSDictionary *defaults);
static NSDictionary *FTReadPreferenceMirror(void);
static void FTEditorCommitReceived(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                   const void *object, CFDictionaryRef userInfo);
static void FTSetupSpringBoardSync(void);
static BOOL FTEqualType(const char *a, const char *b);
static BOOL FTCheckSignature(Method method, const char *wanted);
static BOOL FTInstallHook(const char *name, const char *selector, BOOL classMethod,
                          IMP replacement, IMP *previous, const char *encoding);
static void FTPreferenceChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                const void *object, CFDictionaryRef userInfo);

static NSDictionary *FTLoadDefaults(void) {
    NSBundle *bundle = [NSBundle bundleWithPath:@"/Library/PreferenceBundles/ClockPrefs.bundle"];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    if (bundle.bundlePath) [paths addObject:[bundle.bundlePath stringByAppendingPathComponent:@"Defaults.plist"]];
    Dl_info info = {};
    if (dladdr((const void *)&FTLoadDefaults, &info) && info.dli_fname) {
        NSString *dir = [[NSString stringWithUTF8String:info.dli_fname] stringByDeletingLastPathComponent];
        [paths addObject:[[dir stringByAppendingPathComponent:@"../../PreferenceBundles/ClockPrefs.bundle/Defaults.plist"] stringByStandardizingPath]];
    }
    for (NSString *path in paths) {
        NSDictionary *defaults = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([defaults isKindOfClass:NSDictionary.class]) return defaults;
    }
    return @{};
}

BOOL FTIsSpringBoardProcess(void) {
    NSString *process = FTProcess();
    return [process isEqualToString:@"com.apple.springboard"] ||
           [process isEqualToString:@"SpringBoard"];
}

BOOL FTIsEditorEligibleProcess(void) {
    if (FTIsSpringBoardProcess()) return YES;
    if (objc_getClass("PREditorRootViewController") || objc_getClass("PREditor")) return YES;
    NSString *process = FTProcess();
    if (!process.length) return NO;
    if ([process rangeOfString:@"Poster" options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    if ([process rangeOfString:@"Wallpaper" options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    return NO;
}

static FTClockPrefSync::ColorSpec FTParseColorSpec(id value) {
    FTClockPrefSync::ColorSpec out;
    if (![value isKindOfClass:NSString.class]) return out;
    NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:
                      NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length) return out;
    BOOL p3 = [text hasPrefix:@"p3:"];
    BOOL srgb = [text hasPrefix:@"srgb:"];
    if (!p3 && !srgb) {
        NSString *hex = [text stringByReplacingOccurrencesOfString:@"#" withString:@""];
        if (hex.length != 6 && hex.length != 8) return out;
        unsigned rgba = 0;
        NSScanner *scanner = [NSScanner scannerWithString:hex];
        if (![scanner scanHexInt:&rgba] || !scanner.isAtEnd) return out;
        if (hex.length == 6) rgba = (rgba << 8) | 255u;
        out.valid = true;
        out.isP3 = false;
        out.r = (double)(rgba >> 24) / 255.0;
        out.g = (double)((rgba >> 16) & 255u) / 255.0;
        out.b = (double)((rgba >> 8) & 255u) / 255.0;
        out.a = (double)(rgba & 255u) / 255.0;
        return out;
    }
    NSArray<NSString *> *parts = [[text substringFromIndex:p3 ? 3 : 5] componentsSeparatedByString:@","];
    if (parts.count != 4) return out;
    double c[4] = {};
    for (NSUInteger i = 0; i < 4; ++i) {
        NSScanner *scanner = [NSScanner scannerWithString:parts[i]];
        if (![scanner scanDouble:&c[i]] || !scanner.isAtEnd || !isfinite(c[i])) return out;
    }
    if (!(c[3] >= 0.0 && c[3] <= 1.0)) return out;
    out.valid = true;
    out.isP3 = p3 ? true : false;
    out.r = c[0];
    out.g = c[1];
    out.b = c[2];
    out.a = c[3];
    return out;
}

static NSString *FTFormatColorSpec(const FTClockPrefSync::ColorSpec &color) {
    if (!color.valid) return nil;
    return [NSString stringWithFormat:@"%@%.6f,%.6f,%.6f,%.6f",
            color.isP3 ? @"p3:" : @"srgb:", color.r, color.g, color.b, color.a];
}

static BOOL FTEnsureMirrorTokensLocked(void) {
    for (NSUInteger i = 0; i < 9; ++i) {
        if (gFTMirrorTokens[i] < 0) {
            int token = -1;
            if (notify_register_check(FTMirrorNames[i], &token) != NOTIFY_STATUS_OK || token < 0) {
                return NO;
            }
            gFTMirrorTokens[i] = token;
        }
    }
    return YES;
}

static void FTPublishPreferenceMirror(NSDictionary *prefs, NSDictionary *defaults) {
    if (!FTIsSpringBoardProcess()) return;
    auto readVal = ^id(NSString *key) {
        return prefs[key] ?: defaults[key];
    };
    auto readBool = ^bool(NSString *key, bool fallback) {
        id v = readVal(key);
        return [v respondsToSelector:@selector(boolValue)] ? ([v boolValue] ? true : false) : fallback;
    };
    auto readNum = ^double(NSString *key, double fallback) {
        id v = readVal(key);
        double n = [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : fallback;
        return isfinite(n) ? n : fallback;
    };

    FTClockPrefSync::Snapshot snap;
    snap.enabled = readBool(@"Clock.Enabled", false);
    snap.rainbowEnabled = readBool(@"Clock.Rainbow.Enabled", false);
    snap.customColorEnabled = readBool(@"Clock.CustomColor.Enabled", false);
    snap.hideNCVisuals = readBool(@"Clock.HideNotificationCenterVisuals", true);
    snap.weight = readNum(@"Clock.VariableFont.Weight", 750.0);
    snap.sizeScale = readNum(@"Clock.VariableFont.SizeScale", 1.25);
    snap.width = readNum(@"Clock.VariableFont.Width", 100.0);
    snap.height = readNum(@"Clock.VariableFont.Height", 300.0);
    snap.softness = readNum(@"Clock.VariableFont.Softness", 0.0);
    snap.customColor = FTParseColorSpec(readVal(@"Clock.CustomColor.Hex"));
    for (NSUInteger i = 0; i < 5; ++i) {
        NSString *key = [NSString stringWithFormat:@"Clock.Rainbow.Color.%lu", (unsigned long)i];
        snap.rainbowColors[i] = FTParseColorSpec(readVal(key));
    }

    BOOL changed = NO;
    os_unfair_lock_lock(&gFTMirrorLock);
    if (FTEnsureMirrorTokensLocked()) {
        FTClockPrefSync::PackedState probe = FTClockPrefSync::packState(snap);
        if (!gFTHasPublishedState || !FTClockPrefSync::packedContentEqual(probe, gFTLastPublishedState)) {
            uint16_t nextSeq = (uint16_t)(gFTPublishSeq + 1u);
            if (nextSeq == 0) nextSeq = 1;
            gFTPublishSeq = nextSeq;
            snap.seq = nextSeq;
            FTClockPrefSync::PackedState packed = FTClockPrefSync::packState(snap);
            uint64_t slots[9] = {
                packed.flags, packed.font0, packed.font1, packed.customColor,
                packed.rainbowColors[0], packed.rainbowColors[1], packed.rainbowColors[2],
                packed.rainbowColors[3], packed.rainbowColors[4]
            };
            BOOL allOk = YES;
            for (NSUInteger i = 0; i < 9; ++i) {
                if (notify_set_state(gFTMirrorTokens[i], slots[i]) != NOTIFY_STATUS_OK) allOk = NO;
            }
            if (allOk) {
                gFTLastPublishedState = packed;
                gFTHasPublishedState = YES;
                changed = YES;
            }
        }
    }
    os_unfair_lock_unlock(&gFTMirrorLock);

    if (changed) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFSTR("com.ning.clock/MirrorUpdated"), NULL, NULL, YES);
    }
}

static NSDictionary *FTReadPreferenceMirror(void) {
    uint64_t slots[9] = {};
    BOOL ok = NO;
    os_unfair_lock_lock(&gFTMirrorLock);
    if (FTEnsureMirrorTokensLocked()) {
        ok = YES;
        for (NSUInteger i = 0; i < 9; ++i) {
            if (notify_get_state(gFTMirrorTokens[i], &slots[i]) != NOTIFY_STATUS_OK) {
                ok = NO;
                break;
            }
        }
    }
    os_unfair_lock_unlock(&gFTMirrorLock);
    if (!ok) return nil;

    FTClockPrefSync::PackedState packed;
    packed.flags = slots[0];
    packed.font0 = slots[1];
    packed.font1 = slots[2];
    packed.customColor = slots[3];
    for (NSUInteger i = 0; i < 5; ++i) packed.rainbowColors[i] = slots[4 + i];

    FTClockPrefSync::Snapshot snap = FTClockPrefSync::unpackState(packed);
    if (!snap.valid) return nil;

    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithCapacity:16];
    result[@"Clock.Enabled"] = @(snap.enabled);
    result[@"Clock.Rainbow.Enabled"] = @(snap.rainbowEnabled);
    result[@"Clock.CustomColor.Enabled"] = @(snap.customColorEnabled);
    result[@"Clock.HideNotificationCenterVisuals"] = @(snap.hideNCVisuals);
    result[@"Clock.VariableFont.Weight"] = @(snap.weight);
    result[@"Clock.VariableFont.SizeScale"] = @(snap.sizeScale);
    result[@"Clock.VariableFont.Width"] = @(snap.width);
    result[@"Clock.VariableFont.Height"] = @(snap.height);
    result[@"Clock.VariableFont.Softness"] = @(snap.softness);
    if (snap.customColor.valid) {
        NSString *encoded = FTFormatColorSpec(snap.customColor);
        if (encoded.length) result[@"Clock.CustomColor.Hex"] = encoded;
    }
    for (NSUInteger i = 0; i < 5; ++i) {
        if (snap.rainbowColors[i].valid) {
            NSString *encoded = FTFormatColorSpec(snap.rainbowColors[i]);
            if (encoded.length) {
                result[[NSString stringWithFormat:@"Clock.Rainbow.Color.%lu", (unsigned long)i]] = encoded;
            }
        }
    }
    return [result copy];
}

static void FTEditorCommitReceived(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                   const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!FTIsSpringBoardProcess()) return;
        uint64_t raw = 0;
        BOOL got = NO;
        os_unfair_lock_lock(&gFTMirrorLock);
        if (gFTCommitToken >= 0 && notify_get_state(gFTCommitToken, &raw) == NOTIFY_STATUS_OK) got = YES;
        os_unfair_lock_unlock(&gFTMirrorLock);
        if (!got || raw == 0) return;

        FTClockPrefSync::EditorCommit commit = FTClockPrefSync::unpackEditorCommit(raw);
        if (!commit.valid) {
            FTLog(@"Clock editor: SpringBoard rejected invalid commit payload 0x%llx", (unsigned long long)raw);
            return;
        }
        if (commit.nonce == gFTLastCommitNonce) return;
        gFTLastCommitNonce = commit.nonce;
        NSDictionary<NSString *, NSNumber *> *dims = @{
            @"Clock.VariableFont.SizeScale": @(commit.sizeScale),
            @"Clock.VariableFont.Width": @(commit.width),
            @"Clock.VariableFont.Height": @(commit.height),
        };
        BOOL saved = FTClockSaveEditorDimensions(dims);
        FTLog(@"Clock editor: SpringBoard persisted committed dimensions (scale=%.4f width=%.2f height=%.2f nonce=%u ok=%d)",
              commit.sizeScale, commit.width, commit.height, (unsigned)commit.nonce, (int)saved);
    });
}

static void FTSetupSpringBoardSync(void) {
    if (!FTIsSpringBoardProcess()) return;
    os_unfair_lock_lock(&gFTMirrorLock);
    gFTMirrorReady = YES;
    if (gFTCommitToken < 0) {
        int token = -1;
        if (notify_register_check(FTCommitSlotName, &token) == NOTIFY_STATUS_OK && token >= 0) {
            gFTCommitToken = token;
        }
    }
    os_unfair_lock_unlock(&gFTMirrorLock);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, FTEditorCommitReceived,
                                    CFSTR("com.ning.clock/EditorCommit"), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    os_unfair_lock_lock(&gFTPreferenceLock);
    NSDictionary *prefs = gFTPreferences;
    NSDictionary *defaults = gFTDefaults;
    os_unfair_lock_unlock(&gFTPreferenceLock);
    FTPublishPreferenceMirror(prefs ?: @{}, defaults ?: @{});
}

void FTEnsurePreferenceMirrorObserver(void) {
    if (FTIsSpringBoardProcess()) return;
    BOOL shouldRegister = NO;
    os_unfair_lock_lock(&gFTMirrorLock);
    if (!gFTMirrorObserverRegistered) {
        gFTMirrorObserverRegistered = YES;
        shouldRegister = YES;
    }
    os_unfair_lock_unlock(&gFTMirrorLock);
    if (shouldRegister) {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, FTPreferenceChanged,
                                        CFSTR("com.ning.clock/MirrorUpdated"), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    }
}

void FTReloadPreferences(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)FTDomain);
    CFDictionaryRef values = CFPreferencesCopyMultiple(NULL, (__bridge CFStringRef)FTDomain,
                                                      kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    NSDictionary *prefs = values ? CFBridgingRelease(values) : @{};
    if (!prefs.count && !FTIsSpringBoardProcess() && FTIsEditorEligibleProcess()) {
        NSDictionary *mirrored = FTReadPreferenceMirror();
        if (mirrored.count) {
            prefs = mirrored;
            if (!gFTMirrorReadLogged) {
                gFTMirrorReadLogged = YES;
                FTLog(@"Clock prefs: loaded from Darwin mirror (enabled=%d scale=%.3f width=%.1f height=%.1f)",
                      [prefs[@"Clock.Enabled"] boolValue],
                      [prefs[@"Clock.VariableFont.SizeScale"] doubleValue],
                      [prefs[@"Clock.VariableFont.Width"] doubleValue],
                      [prefs[@"Clock.VariableFont.Height"] doubleValue]);
            }
        } else if (!gFTMirrorMissLogged) {
            gFTMirrorMissLogged = YES;
            FTLog(@"Clock prefs: CFPreferences empty and Darwin mirror unavailable");
        }
    }
    NSDictionary *defaults = nil;
    os_unfair_lock_lock(&gFTPreferenceLock);
    gFTPreferences = [prefs copy];
    defaults = gFTDefaults;
    os_unfair_lock_unlock(&gFTPreferenceLock);

    if (FTIsSpringBoardProcess()) {
        os_unfair_lock_lock(&gFTMirrorLock);
        BOOL ready = gFTMirrorReady;
        os_unfair_lock_unlock(&gFTMirrorLock);
        if (ready) FTPublishPreferenceMirror(prefs, defaults ?: @{});
    }
}

NSDictionary<NSString *, id> *FTStoredGeometryPreferences(void) {
    FTReloadPreferences();
    NSArray<NSString *> *keys = @[
        @"Clock.VariableFont.SizeScale",
        @"Clock.VariableFont.Width",
        @"Clock.VariableFont.Height"
    ];
    NSMutableDictionary<NSString *, id> *result = [NSMutableDictionary dictionaryWithCapacity:3];
    os_unfair_lock_lock(&gFTPreferenceLock);
    for (NSString *key in keys) {
        result[key] = gFTPreferences[key] ?: NSNull.null;
    }
    os_unfair_lock_unlock(&gFTPreferenceLock);
    return [result copy];
}

void FTApplyLocalPreferenceOverrides(NSDictionary<NSString *, id> *overrides) {
    if (!overrides.count) return;
    os_unfair_lock_lock(&gFTPreferenceLock);
    NSMutableDictionary *merged = gFTPreferences ? [gFTPreferences mutableCopy] : [NSMutableDictionary dictionary];
    [merged addEntriesFromDictionary:overrides];
    gFTPreferences = [merged copy];
    os_unfair_lock_unlock(&gFTPreferenceLock);
}

id FTPreference(NSString *key, id fallback) {
    id preview = FTClockEditorPreference(key);
    if (preview) return preview;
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

    FILE *file = fopen("/var/mobile/Library/Accessibility/clock.log", "a");
    if (!file) file = fopen([NSTemporaryDirectory() stringByAppendingPathComponent:@"clock.log"].fileSystemRepresentation, "a");
    if (file) { fputs(line.UTF8String, file); fclose(file); }
}

static BOOL FTEqualType(const char *a, const char *b) {
    if (!a || !b) return NO;
    while (strchr("rnNoORV", *a) && *a) a++;
    while (strchr("rnNoORV", *b) && *b) b++;

    if (*a == '@' && *b == '@') return YES;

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
                          IMP replacement, IMP *previous, const char *encoding) {
    if (!name || !selector || !replacement || !previous) return NO;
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
        if (*previous || method_getImplementation(method) == replacement) {
            FTLog(@"拒绝覆盖已使用的 orig 槽: %@", key); return NO;
        }
        hook(classMethod ? object_getClass((id)cls) : cls, sel, replacement, previous);
        if (!*previous || *previous == replacement) {
            FTLog(@"hook 未得到有效前序实现: %@", key); return NO;
        }
        [installed addObject:key];
    }
    FTLog(@"已安装 %@", key);
    return YES;
}
BOOL FTHookInstance(const char *cls, const char *selector, IMP replacement, IMP *previous, const char *encoding) {
    return FTInstallHook(cls, selector, NO, replacement, previous, encoding);
}
BOOL FTHookClass(const char *cls, const char *selector, IMP replacement, IMP *previous, const char *encoding) {
    return FTInstallHook(cls, selector, YES, replacement, previous, encoding);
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
                                        CFSTR("com.ning.clock/ReloadPrefs"), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        if (FTIsSpringBoardProcess()) {
            dispatch_async(dispatch_get_main_queue(), ^{ FTSetupSpringBoardSync(); });
        } else if (FTIsEditorEligibleProcess()) {
            FTEnsurePreferenceMirrorObserver();
        }
    });
}
