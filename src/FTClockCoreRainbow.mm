#import "FTClockCore.h"
#import <math.h>

UIColor *FTClockCoreColor(id value, UIColor *fallback) {
    if (![value isKindOfClass:NSString.class]) return fallback;
    NSString *text = [value stringByTrimmingCharactersInSet:
                      NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL p3 = [text hasPrefix:@"p3:"];
    BOOL srgb = [text hasPrefix:@"srgb:"];
    if (!p3 && !srgb) {
        NSString *hex = [text stringByReplacingOccurrencesOfString:@"#" withString:@""];
        if (hex.length != 6 && hex.length != 8) return fallback;
        unsigned rgba = 0;
        NSScanner *scanner = [NSScanner scannerWithString:hex];
        if (![scanner scanHexInt:&rgba] || !scanner.isAtEnd) return fallback;
        if (hex.length == 6) rgba = (rgba << 8) | 255;
        return [UIColor colorWithRed:(rgba >> 24) / 255.0
                               green:((rgba >> 16) & 255) / 255.0
                                blue:((rgba >> 8) & 255) / 255.0
                               alpha:(rgba & 255) / 255.0];
    }
    NSArray<NSString *> *components = [[text substringFromIndex:p3 ? 3 : 5]
                                       componentsSeparatedByString:@","];
    if (components.count != 4) return fallback;
    double c[4];
    for (NSUInteger i = 0; i != 4; ++i) {
        NSScanner *scanner = [NSScanner scannerWithString:components[i]];
        if (![scanner scanDouble:&c[i]] || !scanner.isAtEnd || fabs(c[i]) == INFINITY)
            return fallback;
    }
    if (!(c[3] >= 0.0 && c[3] <= 1.0)) return fallback;
    return p3 ? [UIColor colorWithDisplayP3Red:c[0] green:c[1] blue:c[2] alpha:c[3]]
              : [UIColor colorWithRed:c[0] green:c[1] blue:c[2] alpha:c[3]];
}

 
static NSString * const FTClockCoreRainbowHex[5] = {
    @"#3DDEFA", @"#4F80FF", @"#AD57FF", @"#FF5CB3", @"#FFBA63"
};

void FTClockCoreEnsureRainbow(FTClockRainbowLayers &s, UIView *container, CGRect frame) {
    UIView *overlay = s.colorOverlayView;
    if (!overlay) {
        overlay = [[UIView alloc] initWithFrame:frame];
        overlay.userInteractionEnabled = NO;
        overlay.backgroundColor = UIColor.clearColor;
        CAGradientLayer *gradient = [CAGradientLayer layer];
        gradient.startPoint = CGPointMake(0.0, 0.2);  
        gradient.endPoint = CGPointMake(1.0, 0.8);    
        [overlay.layer addSublayer:gradient];
        UIView *mask = [[UIView alloc] initWithFrame:frame];
        CAShapeLayer *shape = [CAShapeLayer layer];
        shape.fillColor = UIColor.whiteColor.CGColor;
        shape.actions = @{@"path": NSNull.null};
        [mask.layer addSublayer:shape];
        overlay.maskView = mask;
        s.colorOverlayView = overlay;
        s.colorGradientLayer = gradient;
        s.colorMaskView = mask;
        s.colorMaskLayer = shape;
    }
    if (overlay.superview != container) {
        [overlay removeFromSuperview];
        [container addSubview:overlay];
    }
}

 
void FTClockCoreUpdateRainbow(FTClockRainbowLayers &s, CGRect frame) {
    s.colorOverlayView.frame = frame;
    s.colorMaskView.frame = s.colorOverlayView.bounds;
    s.colorMaskLayer.frame = s.colorMaskView.bounds;
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:5];
    for (NSUInteger i = 0; i != 5; ++i) {
        NSString *hex = FTClockCoreRainbowHex[i];
        UIColor *fallback = FTClockCoreColor(hex, UIColor.whiteColor);
         
        NSString *key = [NSString stringWithFormat:@"Clock.Rainbow.Color.%lu", (unsigned long)i];
        UIColor *color = FTClockCoreColor(FTClockCoreString(key, hex), fallback);
        [colors addObject:(__bridge id)color.CGColor];
    }
    s.colorGradientLayer.colors = colors;
    s.colorOverlayView.alpha = 0.9;  
}

 
void FTClockCoreSetRainbowPath(FTClockRainbowLayers &s, CGPathRef path) {
    if (s.colorOverlayView) {
        s.colorMaskLayer.path = path;
        s.colorGradientLayer.frame = CGRectInset(CGPathGetBoundingBox(path), -1.0, -1.0);
    }
}
