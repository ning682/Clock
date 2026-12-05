#import "FTClockCore.h"
#import "FTRuntime.h"
#import <dlfcn.h>
#import <math.h>

#if defined(__APPLE__)
__asm__(".linker_option \"-framework\", \"CoreText\"");
#endif

 
double FTClockCoreNumber(NSString *key, double fallback) {
    id value = FTPreference(key, nil);
    return [value isKindOfClass:NSNumber.class] ? [value doubleValue] : fallback;
}
 
NSString *FTClockCoreString(NSString *key, NSString *fallback) {
    id value = FTPreference(key, nil);
    return [value isKindOfClass:NSString.class] && [value length] ? value : fallback;
}
 
double FTClockCoreAxisValue(NSString *axis) {
    if ([axis isEqualToString:@"weight"])
        return FTClockCoreNumber(@"Clock.VariableFont.Weight", 750.0);
    if ([axis isEqualToString:@"width"])
        return FTClockCoreNumber(@"Clock.VariableFont.Width", 100.0);
    if ([axis isEqualToString:@"height"])
        return FTClockCoreNumber(@"Clock.VariableFont.Height", 300.0);
    if ([axis isEqualToString:@"softness"])
        return FTClockCoreNumber(@"Clock.VariableFont.Softness", 0.0);
    return 0.0;
}

static NSData *FTClockCoreFontData(void) {
    static NSData *data;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Dl_info info = {};
        if (dladdr((const void *)&FTClockCoreFontData, &info) && info.dli_fname) {
            NSString *directory = [[NSString stringWithUTF8String:info.dli_fname]
                                   stringByDeletingLastPathComponent];
            NSString *path = [directory stringByAppendingPathComponent:
                              @"Clock-SFAdaptiveSoftNumeric.ttf"];
            NSError *error = nil;
            NSData *candidate = [NSData dataWithContentsOfFile:path options:0 error:&error];
            if (candidate.length == 0x72aa4) data = candidate;
            else FTLog(@"Clock previous font load failed path=%@ len=%lu err=%@",
                       path, (unsigned long)candidate.length, error);
        }
        if (!data) FTLog(@"Clock previous font unavailable (expected 469668 bytes)");
    });
    return data;
}

@implementation FTClockFontStore
 
+ (instancetype)shared {
    static FTClockFontStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [FTClockFontStore new]; });
    return store;
}
 
- (instancetype)init {
    if ((self = [super init])) {
        _cache = [NSCache new];
        _cache.countLimit = 64;
        [self loadFont];
    }
    return self;
}
 
- (void)dealloc {
    if (_graphicsFont) CGFontRelease(_graphicsFont);
}
 
- (void)loadFont {
    NSData *data = FTClockCoreFontData();
    if (!data.length) return;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    if (!provider) { _graphicsFont = NULL; return; }
    _graphicsFont = CGFontCreateWithDataProvider(provider);
    CGDataProviderRelease(provider);
    if (!_graphicsFont) { FTLog(@"Clock previous font decode failed"); return; }
    _postScriptName = CFBridgingRelease(CGFontCopyPostScriptName(_graphicsFont));
    CFErrorRef error = NULL;
    BOOL registered = CTFontManagerRegisterGraphicsFont(_graphicsFont, &error);
    if (!registered && error && CFErrorGetCode(error) != 105)
        FTLog(@"Clock previous font registration failed: %@", (__bridge id)error);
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
            case 0x77676874: axis = @"weight"; break;  
            case 0x77647468: axis = @"width"; break;  
            case 0x48474854: axis = @"height"; break;  
            case 0x534f4654: axis = @"softness"; break;  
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
         
        ranges[axis] = @[entry[(__bridge id)kCTFontVariationAxisMinimumValueKey] ?: @(-DBL_MAX),
                         entry[(__bridge id)kCTFontVariationAxisMaximumValueKey] ?: @(DBL_MAX)];
    }
    _axisIDs = ids;
    _axisRanges = ranges;
}
 
- (double)clampedValueForAxis:(NSString *)axis {
    double value = FTClockCoreAxisValue(axis);
    NSArray<NSNumber *> *range = self.axisRanges[axis];
    if (range.count == 2) {
        double minimum = range[0].doubleValue;
        value = value < minimum ? minimum : value;
        double maximum = range[1].doubleValue;
        value = value < maximum ? value : maximum;
    }
    return value;
}
 
- (UIFont *)fontAtPointSize:(double)size {
    return [self fontAtPointSize:size heightAxis:FTClockCoreAxisValue(@"height")];
}
 
- (double)minimumHeightAxis {
    NSArray<NSNumber *> *range = self.axisRanges[@"height"];
    return range.count == 2 ? range[0].doubleValue : 100.0;
}
 
 
- (UIFont *)fontAtPointSize:(double)size heightAxis:(double)height {
    if (!self.graphicsFont || !self.postScriptName.length) return nil;
    size = fmax(size, 1.0);  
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
    if (!font) { FTLog(@"Clock previous font creation failed: %@", variations); return nil; }
    UIFont *result = CFBridgingRelease(font);
    [self.cache setObject:result forKey:key];
    return result;
}
@end
