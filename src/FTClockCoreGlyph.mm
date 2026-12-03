#import "FTClockCore.h"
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
    double natural = ceil(CGRectGetHeight(requestedBounds) + 24.0);  
    double available = natural;
    if (nearestTop != DBL_MAX)
        available = fmax((nearestTop - CGRectGetMinY(sourceRect)) - 10.0, 1.0);
    double minimum = store.minimumHeightAxis;
    UIFont *minimumFont = [store fontAtPointSize:pointSize heightAxis:minimum];
    CGRect minimumBounds = FTClockLineBounds(text, minimumFont, requestedBounds);
     
    if (available < natural) {
        double minimumNatural = ceil(CGRectGetHeight(minimumBounds) + 24.0);
        double ratio = (available - minimumNatural) / fmax(natural - minimumNatural, 1.0);
         
        ratio = fmax(isnan(ratio) ? ratio : fmin(ratio, 1.0), 0.0);
        height = fma(height - minimum, ratio, minimum);  
        UIFont *compressed = [store fontAtPointSize:pointSize heightAxis:height];
        font = compressed ?: font;
    }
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

 
CGPathRef FTClockCorePositionGlyph(CGPathRef path, CGRect lineBounds,
    CGRect sourceRect, CGSize canvas, double translation) {
    double top = CGRectGetMinY(sourceRect) - translation + 10.0;
     
    double left = fma(-canvas.width, 0.5, CGRectGetMidX(sourceRect));
    CGRect destination = CGRectMake(left, top, canvas.width, canvas.height);
    double x = CGRectGetMinX(destination) +
               (floor((canvas.width - CGRectGetWidth(lineBounds)) * 0.5) - CGRectGetMinX(lineBounds));
    double y = (CGRectGetMaxY(lineBounds) + 12.0) + CGRectGetMinY(destination);
    CGAffineTransform transform = {1.0, 0.0, 0.0, -1.0, x, y};
    return CGPathCreateCopyByTransformingPath(path, &transform);
}
