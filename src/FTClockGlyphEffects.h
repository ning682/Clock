#pragma once
#import <UIKit/UIKit.h>

@interface FTClockGlyphEffects : NSObject
- (BOOL)prepareGlyphPath:(CGPathRef)path trait:(UITraitCollection *)trait completion:(void (^)(void))completion;
- (void)clipDisplayedGlyphAtY:(CGFloat)maxY;
- (void)commitGlyphPath:(CGPathRef)path transform:(CGAffineTransform)transform;
- (void)placeIn:(UIView *)container digitView:(UIView *)digit;
- (void)refreshWithTrait:(UITraitCollection *)trait visible:(BOOL)visible;
- (void)reset;
@end
