#pragma once
#import <UIKit/UIKit.h>

@interface FTClockGlyphEffects : NSObject
- (void)setGlyphPath:(CGPathRef)path;
- (void)placeIn:(UIView *)container digitView:(UIView *)digit;
- (void)refreshWithTrait:(UITraitCollection *)trait visible:(BOOL)visible;
- (void)reset;
@end
