#import "FTClockOriginal.h"
#import <float.h>
#import <math.h>
#import <stdlib.h>

// 0xba3c..0xba90 and 0xbb68..0xbbb8, CTLine option 8 = glyph-path bounds.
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

// Extracted success branch of applyReason:, 0xb460..0xb528,0xb9a8..0xbc68.
// Caller still owns font-unavailable behavior; the original does not fall back
// to drawing glyphs using originalFont in that branch.
UIFont *FTClockOriginalRenderFont(FTClockFontStore *store, UIFont *originalFont,
    NSString *text, CGRect sourceRect, double nearestTop,
    double *heightAxis, double *minimumHeight, double *naturalHeight,
    double *availableHeight) {
    double pointSize = originalFont.pointSize *
                      FTClockOriginalNumber(@"Clock.VariableFont.SizeScale", 1.25);
    double height = FTClockOriginalAxisValue(@"height");
    UIFont *font = [store fontAtPointSize:pointSize heightAxis:height];
    if (!font) return nil;
    CGRect requestedBounds = FTClockLineBounds(text, font, CGRectZero);
    double natural = ceil(CGRectGetHeight(requestedBounds) + 24.0); // 0xbab0 FRINTP
    double available = natural;
    if (nearestTop != DBL_MAX)
        available = fmax((nearestTop - CGRectGetMinY(sourceRect)) - 10.0, 1.0);
    double minimum = store.minimumHeightAxis;
    UIFont *minimumFont = [store fontAtPointSize:pointSize heightAxis:minimum];
    CGRect minimumBounds = FTClockLineBounds(text, minimumFont, requestedBounds);
    // 0xbbd0/0xbbd4: B.PL is taken for >= OR unordered. Strict < reproduces it.
    if (available < natural) {
        double minimumNatural = ceil(CGRectGetHeight(minimumBounds) + 24.0);
        double ratio = (available - minimumNatural) / fmax(natural - minimumNatural, 1.0);
        // 0xbbf8 FMIN propagates NaN, then FMAXNM at 0xbc00 selects 0.
        ratio = fmax(isnan(ratio) ? ratio : fmin(ratio, 1.0), 0.0);
        height = fma(height - minimum, ratio, minimum); // 0xbc0c FMADD
        UIFont *compressed = [store fontAtPointSize:pointSize heightAxis:height];
        font = compressed ?: font;
    }
    if (heightAxis) *heightAxis = height;
    if (minimumHeight) *minimumHeight = minimum;
    if (naturalHeight) *naturalHeight = natural;
    if (availableHeight) *availableHeight = available;
    return font;
}

// applyReason: 0xbf20..0xc15c. No attributed-text attributes are copied into
// this line: the original constructs a new string with just kCTFontAttributeName.
CGPathRef FTClockOriginalCreateGlyphPath(NSString *text, UIFont *font,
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
            // 0xc020..0xc044: CFRange is {x1=0,x2=glyphCount}, not NSRange*.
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

// 0xceb4..0xcf98. CGAffineTransform has six doubles and is passed by pointer.
CGPathRef FTClockOriginalPositionGlyph(CGPathRef path, CGRect lineBounds,
    CGRect sourceRect, CGSize canvas, double translation) {
    double top = CGRectGetMinY(sourceRect) - translation + 10.0;
    // 0xced0 FMSUB is addend - product; preserve the single rounding.
    double left = fma(-canvas.width, 0.5, CGRectGetMidX(sourceRect));
    CGRect destination = CGRectMake(left, top, canvas.width, canvas.height);
    double x = CGRectGetMinX(destination) +
               (floor((canvas.width - CGRectGetWidth(lineBounds)) * 0.5) - CGRectGetMinX(lineBounds));
    double y = (CGRectGetMaxY(lineBounds) + 12.0) + CGRectGetMinY(destination);
    CGAffineTransform transform = {1.0, 0.0, 0.0, -1.0, x, y};
    return CGPathCreateCopyByTransformingPath(path, &transform);
}
