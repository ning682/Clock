#pragma once
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>

// SystemBoxClockGlass arm64 0x8000..0x8ddc. Independent source implementation;
// no original-library loading. Call shared/loadFont and all UI work on main.
@interface FTClockFontStore : NSObject
@property(nonatomic, assign) CGFontRef graphicsFont;
@property(nonatomic, copy) NSString *postScriptName;
@property(nonatomic, strong) NSDictionary<NSString *, NSNumber *> *axisIDs;
@property(nonatomic, strong) NSDictionary<NSString *, NSArray<NSNumber *> *> *axisRanges;
@property(nonatomic, strong) NSCache<NSString *, UIFont *> *cache;
+ (instancetype)shared;
- (void)loadFont;
- (double)clampedValueForAxis:(NSString *)axis;
- (double)minimumHeightAxis;
- (UIFont *)fontAtPointSize:(double)size;
- (UIFont *)fontAtPointSize:(double)size heightAxis:(double)height;
@end

// Original preference semantics: NSNumber only, no new finite/range filtering.
double FTClockOriginalNumber(NSString *key, double fallback); // 0x19da0
NSString *FTClockOriginalString(NSString *key, NSString *fallback); // 0x19e68
double FTClockOriginalAxisValue(NSString *axis); // 0x87f0
UIColor *FTClockOriginalColor(id string, UIColor *fallback); // 0x11f98

// 0xb930..0xbc68. Inputs must come from LGClockState's original source/obstacle
// chain; nearestTop==DBL_MAX means no obstacle. No label is mutated here.
UIFont *FTClockOriginalRenderFont(FTClockFontStore *store, UIFont *originalFont,
    NSString *text, CGRect sourceRect, double nearestTop,
    double *heightAxis, double *minimumHeight, double *naturalHeight,
    double *availableHeight);

// 0xbf20..0xc15c: retained result, caller CGPathRelease. Empty bounds and null
// path are intentionally distinct; caller retains the original branch checks.
CGPathRef FTClockOriginalCreateGlyphPath(NSString *text, UIFont *font,
    CGRect *lineBounds, double *typographicWidth) CF_RETURNS_RETAINED;
// 0xceB4..0xcf98: original ceil/floor/flip positioning, retained result.
CGPathRef FTClockOriginalPositionGlyph(CGPathRef path, CGRect lineBounds,
    CGRect sourceRect, CGSize canvas, double translation) CF_RETURNS_RETAINED;

// Extracted fields from LGClockState, no replacement lifecycle/state algorithm.
struct FTClockRainbowLayers {
    __strong UIView *colorOverlayView = nil;
    __strong CAGradientLayer *colorGradientLayer = nil;
    __strong UIView *colorMaskView = nil;
    __strong CAShapeLayer *colorMaskLayer = nil;
};
// 0xc524..0xc764, before original CATransaction begin.
void FTClockOriginalEnsureRainbow(FTClockRainbowLayers &layers, UIView *container,
                                 CGRect frame);
// 0xc900..0xcae8; caller's existing CATransaction must have disabled actions.
void FTClockOriginalUpdateRainbow(FTClockRainbowLayers &layers, CGRect frame);
// 0xcfd4..0xd04c; call only at original successful-path branch.
void FTClockOriginalSetRainbowPath(FTClockRainbowLayers &layers, CGPathRef path);
