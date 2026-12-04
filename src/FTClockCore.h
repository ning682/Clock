#pragma once
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>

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

 
double FTClockCoreNumber(NSString *key, double fallback);  
NSString *FTClockCoreString(NSString *key, NSString *fallback);  
double FTClockCoreAxisValue(NSString *axis);  
UIColor *FTClockCoreColor(id string, UIColor *fallback);  

UIFont *FTClockCoreRenderFont(FTClockFontStore *store, UIFont *previousFont,
    NSString *text, CGRect sourceRect, double nearestTop,
    double *heightAxis, double *minimumHeight, double *naturalHeight,
    double *availableHeight);

CGPathRef FTClockCoreCreateGlyphPath(NSString *text, UIFont *font,
    CGRect *lineBounds, double *typographicWidth) CF_RETURNS_RETAINED;
 
CGAffineTransform FTClockCoreGlyphPlacement(CGRect localBounds, CGRect sourceRect,
    CGSize canvas, double availableHeight);
CGPathRef FTClockCorePositionGlyph(CGPathRef path, CGRect lineBounds,
    CGRect sourceRect, CGSize canvas, double availableHeight) CF_RETURNS_RETAINED;

 
struct FTClockRainbowLayers {
    __strong UIView *colorOverlayView = nil;
    __strong CAGradientLayer *colorGradientLayer = nil;
    __strong UIView *colorMaskView = nil;
    __strong CAShapeLayer *colorMaskLayer = nil;
};
 
void FTClockCoreEnsureRainbow(FTClockRainbowLayers &layers, UIView *container,
                                 CGRect frame);
 
void FTClockCoreUpdateRainbow(FTClockRainbowLayers &layers, CGRect frame);
 
void FTClockCoreSetRainbowPath(FTClockRainbowLayers &layers, CGPathRef path);
