#import "FTClockCore.h"
#include "FTClockFit.h"
#import <float.h>
#import <math.h>
#import <stdlib.h>

 
static CGRect FTClockLineBounds(NSString *text, UIFont *font, CGRect failureBounds) {
    NSDictionary *attributes = font ? @{(__bridge id)kCTFontAttributeName : font} : @{};
    NSAttributedString *string = [[NSAttributedString alloc] initWithString:text ?: @""
                                                                attributes:attributes];
    if (!font) return failureBounds;
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)string);
    if (!line) return failureBounds;
    CGRect bounds = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
    CFRelease(line);
    return bounds;
}

UIFont *FTClockCoreRenderFont(FTClockFontStore *store, UIFont *previousFont,
    NSString *text, CGRect sourceRect, double nearestTop,
    double *heightAxis, double *minimumHeight, double *naturalHeight,
    double *availableHeight) {
    double pointSize = previousFont.pointSize *
                      FTClockCoreNumber(@"Clock.VariableFont.SizeScale", 1.25);
    double height = FTClockCoreAxisValue(@"height");
    UIFont *font = [store fontAtPointSize:pointSize heightAxis:height];
    if (!font) return nil;
    CGRect requestedBounds = FTClockLineBounds(text, font, CGRectZero);
    double natural = CGRectGetHeight(requestedBounds) + FTClockFit::verticalInsets;  
    double available = natural;
    if (nearestTop != DBL_MAX)
        available = fmax((nearestTop - CGRectGetMinY(sourceRect)) - FTClockFit::obstacleGap, 1.0);
    double fittedHeight=height;
    const double minimum=fmin(height,store.minimumHeightAxis);
    if (available<natural) {
        UIFont *minimumFont=[store fontAtPointSize:pointSize heightAxis:minimum];
        const CGRect minimumBounds=FTClockLineBounds(text,minimumFont,requestedBounds);
        const double minimumNatural=CGRectGetHeight(minimumBounds)+FTClockFit::verticalInsets;
        if (available<=minimumNatural) {
            height=minimum;
            font=minimumFont ?: font;
        } else {
            double low=minimum,high=height;
            for (int attempt=0;attempt<18 && high-low>.005;++attempt) {
                const double mid=(low+high)*.5;
                UIFont *candidate=[store fontAtPointSize:pointSize heightAxis:mid];
                const double measured=CGRectGetHeight(FTClockLineBounds(text,candidate,minimumBounds))+FTClockFit::verticalInsets;
                if (measured<=available) low=mid; else high=mid;
            }
            // Round toward the minimum so quantization can never overrun the
            // measured notification ceiling; neighbouring frames reuse fonts.
            constexpr double axisStep=8.0;
            height=minimum+std::floor((low-minimum)/axisStep)*axisStep;
            height=std::clamp(height,minimum,low);
            font=[store fontAtPointSize:pointSize heightAxis:height] ?: minimumFont ?: font;
        }
        requestedBounds=FTClockLineBounds(text,font,minimumBounds);
        natural=CGRectGetHeight(requestedBounds)+FTClockFit::verticalInsets;
    }
    height=std::clamp(height,minimum,FTClockCoreAxisValue(@"height"));
    if (heightAxis) *heightAxis = height;
    if (minimumHeight) *minimumHeight = minimum;
    if (naturalHeight) *naturalHeight = natural;
    if (availableHeight) *availableHeight = available;
    return font;
}

CGPathRef FTClockCoreCreateGlyphPath(NSString *text, UIFont *font,
    CGRect *lineBounds, double *typographicWidth) {
    NSAttributedString *string = [[NSAttributedString alloc] initWithString:text ?: @""
        attributes:@{(__bridge id)kCTFontAttributeName : font}];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)string);
    if (!line) {
        if (lineBounds) *lineBounds = CGRectZero;
        if (typographicWidth) *typographicWidth = 0.0;
        return NULL;
    }
    CGRect bounds = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
    double advance = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    CGMutablePathRef path = CGPathCreateMutable();
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    CFIndex count = CFArrayGetCount(runs);
    for (CFIndex i = 0; i < count; ++i) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, i);
        CTFontRef runFont = (CTFontRef)CFDictionaryGetValue(CTRunGetAttributes(run), kCTFontAttributeName);
        CFIndex glyphCount = CTRunGetGlyphCount(run);
        if (!runFont || glyphCount <= 0) continue;
        CGGlyph *glyphs = (CGGlyph *)calloc((size_t)glyphCount, sizeof(CGGlyph));
        CGPoint *positions = (CGPoint *)calloc((size_t)glyphCount, sizeof(CGPoint));
        if (glyphs && positions) {
             
            CTRunGetGlyphs(run, CFRangeMake(0, glyphCount), glyphs);
            CTRunGetPositions(run, CFRangeMake(0, glyphCount), positions);
            for (CFIndex j = 0; j < glyphCount; ++j) {
                CGPathRef glyph = CTFontCreatePathForGlyph(runFont, glyphs[j], NULL);
                if (glyph) {
                    CGAffineTransform transform = CGAffineTransformMakeTranslation(positions[j].x, positions[j].y);
                    CGPathAddPath(path, &transform, glyph);
                    CGPathRelease(glyph);
                }
            }
        }
        free(glyphs);
        free(positions);
    }
    CFRelease(line);
    if (lineBounds) *lineBounds = bounds;
    if (typographicWidth) *typographicWidth = advance;
    return path;
}

 
CGAffineTransform FTClockCoreGlyphPlacement(CGRect localBounds, CGRect sourceRect,
    CGSize canvas, double availableHeight) {
    const auto p=FTClockFit::place(CGRectGetWidth(localBounds),CGRectGetHeight(localBounds),
        CGRectGetMidX(sourceRect),CGRectGetMinY(sourceRect),canvas.width,availableHeight);
    return CGAffineTransformMake(1,0,0,p.valid ? 1.0 : 0.0,p.x,p.y);
}

CGPathRef FTClockCorePositionGlyph(CGPathRef path, CGRect lineBounds,
    CGRect sourceRect, CGSize canvas, double availableHeight) {
    const CGAffineTransform placement=FTClockCoreGlyphPlacement(lineBounds,sourceRect,canvas,availableHeight);
    const CGAffineTransform rawToPlaced={1,0,0,-placement.d,
        placement.tx-CGRectGetMinX(lineBounds),
        placement.ty+CGRectGetMaxY(lineBounds)*placement.d};
    return CGPathCreateCopyByTransformingPath(path,&rawToPlaced);
}
