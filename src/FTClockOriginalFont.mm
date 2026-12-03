#import "FTClockOriginal.h"
#import "FTRuntime.h"
#import <dlfcn.h>
#import <math.h>

// Mach-O autolink metadata for the existing wildcard build; no Makefile edit.
// This is a platform dependency, never SystemBoxClockGlass.dylib.
#if defined(__APPLE__)
__asm__(".linker_option \"-framework\", \"CoreText\"");
#endif

// 0x19da0: only NSNumber is accepted. FTNumber's extra clamps are not original.
double FTClockOriginalNumber(NSString *key, double fallback) {
    id value = FTPreference(key, nil);
    return [value isKindOfClass:NSNumber.class] ? [value doubleValue] : fallback;
}
// 0x19e68: empty strings use the supplied default.
NSString *FTClockOriginalString(NSString *key, NSString *fallback) {
    id value = FTPreference(key, nil);
    return [value isKindOfClass:NSString.class] && [value length] ? value : fallback;
}
// 0x87f0, literal doubles at 0x1e268/0x1e270.
double FTClockOriginalAxisValue(NSString *axis) {
    if ([axis isEqualToString:@"weight"])
        return FTClockOriginalNumber(@"Clock.VariableFont.Weight", 750.0);
    if ([axis isEqualToString:@"width"])
        return FTClockOriginalNumber(@"Clock.VariableFont.Width", 100.0);
    if ([axis isEqualToString:@"height"])
        return FTClockOriginalNumber(@"Clock.VariableFont.Height", 300.0);
    if ([axis isEqualToString:@"softness"])
        return FTClockOriginalNumber(@"Clock.VariableFont.Softness", 0.0);
    return 0.0;
}

// 0x11b40 originally inflates __const[0x1e2f0, +0x2c461] into 0x72aa4 bytes.
// Packaging adaptation: exactly those decompressed bytes are a standalone file.
// New path only; the font bytes, lifetime (dispatch_once), and size are original.
// No runtime reference to the original dylib. Main-thread integration required.
static NSData *FTClockOriginalFontData(void) {
    static NSData *data;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Dl_info info = {};
        if (dladdr((const void *)&FTClockOriginalFontData, &info) && info.dli_fname) {
            NSString *directory = [[NSString stringWithUTF8String:info.dli_fname]
                                   stringByDeletingLastPathComponent];
            NSString *path = [directory stringByAppendingPathComponent:
                              @"FTClockOriginal-SFAdaptiveSoftNumeric.ttf"];
            NSData *candidate = [NSData dataWithContentsOfFile:path];
            if (candidate.length == 0x72aa4) data = candidate;
        }
        if (!data) FTLog(@"Clock original font unavailable (expected 469668 bytes)");
    });
    return data;
}

@implementation FTClockFontStore
// 0x8000, once block 0x8040.
+ (instancetype)shared {
    static FTClockFontStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [FTClockFontStore new]; });
    return store;
}
// 0x806c.
- (instancetype)init {
    if ((self = [super init])) {
        _cache = [NSCache new];
        _cache.countLimit = 64;
        [self loadFont];
    }
    return self;
}
// 0x80f4. The original does not unregister its graphics font.
- (void)dealloc {
    if (_graphicsFont) CGFontRelease(_graphicsFont);
}
// 0x8140..0x86f8; axis tag comparisons verified against instructions + fvar.
- (void)loadFont {
    NSData *data = FTClockOriginalFontData();
    if (!data.length) return;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    if (!provider) { _graphicsFont = NULL; return; }
    _graphicsFont = CGFontCreateWithDataProvider(provider);
    CGDataProviderRelease(provider);
    if (!_graphicsFont) { FTLog(@"Clock original font decode failed"); return; }
    _postScriptName = CFBridgingRelease(CGFontCopyPostScriptName(_graphicsFont));
    CFErrorRef error = NULL;
    BOOL registered = CTFontManagerRegisterGraphicsFont(_graphicsFont, &error);
    if (!registered && error && CFErrorGetCode(error) != 105)
        FTLog(@"Clock original font registration failed: %@", (__bridge id)error);
    if (error) CFRelease(error);
    CTFontRef font = CTFontCreateWithGraphicsFont(_graphicsFont, 60.0, NULL, NULL);
    NSArray *axes = nil;
    if (font) {
        axes = CFBridgingRelease(CTFontCopyVariationAxes(font));
        CFRelease(font);
    }
    NSMutableDictionary *ids = [NSMutableDictionary dictionary];
    NSMutableDictionary *ranges = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in axes) {
        NSString *name = [entry[(__bridge id)kCTFontVariationAxisNameKey] lowercaseString];
        NSNumber *identifier = entry[(__bridge id)kCTFontVariationAxisIdentifierKey];
        if (!identifier) continue;
        NSString *axis = nil;
        switch (identifier.unsignedIntValue) {
            case 0x77676874: axis = @"weight"; break; // wght
            case 0x77647468: axis = @"width"; break; // wdth
            case 0x48474854: axis = @"height"; break; // HGHT
            case 0x534f4654: axis = @"softness"; break; // SOFT
            default:
                if (name.length) {
                    if ([name containsString:@"weight"] || [name containsString:@"wght"])
                        axis = @"weight";
                    else if ([name containsString:@"width"] || [name containsString:@"wdth"])
                        axis = @"width";
                    else if ([name containsString:@"height"] || [name containsString:@"hght"])
                        axis = @"height";
                    else if ([name containsString:@"soft"])
                        axis = @"softness";
                }
        }
        if (!axis) continue;
        ids[axis] = identifier;
        // Constant NSNumber payloads at 0x52d68/0x52d78 are -/+DBL_MAX.
        ranges[axis] = @[entry[(__bridge id)kCTFontVariationAxisMinimumValueKey] ?: @(-DBL_MAX),
                         entry[(__bridge id)kCTFontVariationAxisMaximumValueKey] ?: @(DBL_MAX)];
    }
    _axisIDs = ids;
    _axisRanges = ranges;
}
// 0x8798/0x87c8: FCMP/FCSEL MI, not fmax/fmin. Unordered selects else.
- (double)clampedValueForAxis:(NSString *)axis {
    double value = FTClockOriginalAxisValue(axis);
    NSArray<NSNumber *> *range = self.axisRanges[axis];
    if (range.count == 2) {
        double minimum = range[0].doubleValue;
        value = value < minimum ? minimum : value;
        double maximum = range[1].doubleValue;
        value = value < maximum ? value : maximum;
    }
    return value;
}
// 0x88c4.
- (UIFont *)fontAtPointSize:(double)size {
    return [self fontAtPointSize:size heightAxis:FTClockOriginalAxisValue(@"height")];
}
// 0x8904.
- (double)minimumHeightAxis {
    NSArray<NSNumber *> *range = self.axisRanges[@"height"];
    return range.count == 2 ? range[0].doubleValue : 100.0;
}
// 0x89a4, block 0x8ce4 (x0=block,x1=axis,x2=axisID; height at block+0x30).
// The height argument is deliberately NOT clamped by this method in original.
- (UIFont *)fontAtPointSize:(double)size heightAxis:(double)height {
    if (!self.graphicsFont || !self.postScriptName.length) return nil;
    size = fmax(size, 1.0); // 0x8a14..0x8a18
    NSString *key = [NSString stringWithFormat:@"%.2f|%.1f|%.1f|%.1f|%.1f", size,
                     [self clampedValueForAxis:@"weight"],
                     [self clampedValueForAxis:@"width"], height,
                     [self clampedValueForAxis:@"softness"]];
    UIFont *cached = [self.cache objectForKey:key];
    if (cached) return cached;
    NSMutableDictionary *variations = [NSMutableDictionary dictionary];
    [self.axisIDs enumerateKeysAndObjectsUsingBlock:^(NSString *axis, NSNumber *identifier, BOOL *stop) {
        variations[identifier] = @([axis isEqualToString:@"height"] ? height :
                                   [self clampedValueForAxis:axis]);
    }];
    NSDictionary *attributes = @{(__bridge id)kCTFontNameAttribute : self.postScriptName,
                                 (__bridge id)kCTFontVariationAttribute : variations};
    CTFontDescriptorRef descriptor = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attributes);
    CTFontRef font = NULL;
    if (descriptor) {
        font = CTFontCreateWithFontDescriptor(descriptor, size, NULL);
        CFRelease(descriptor);
    }
    if (!font) { FTLog(@"Clock original font creation failed: %@", variations); return nil; }
    UIFont *result = CFBridgingRelease(font);
    [self.cache setObject:result forKey:key];
    return result;
}
@end
