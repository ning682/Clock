#pragma once
#import "FTClockOriginal.h"
#import "FTClockBackdrop.h"

// Original loader and shared registries, implemented by FTClock.mm.
BOOL FTClockHostEnabled(void);
BOOL FTClockBackboardSafeMode(void);
NSArray<UIView *> *FTClockObstacles(void);
CGRect FTClockArtworkRectInView(UIView *container);
void FTClockTrackMotion(void);
BOOL FTClockPublishMask(CGPathRef path, CGSize size);
FOUNDATION_EXPORT char FTClockOriginalFontKey;

@interface FTClockState : NSObject
@property(nonatomic,weak) UIView *host;
@property(nonatomic,weak) UILabel *sourceLabel;
@property(nonatomic,weak) UIView *visibleSourceView;
@property(nonatomic,strong) UIFont *originalFont;
@property(nonatomic) CGFloat originalLabelAlpha;
@property(nonatomic) BOOL originalLabelHidden;
@property(nonatomic) CGFloat originalVisibleSourceAlpha;
@property(nonatomic) float originalVisibleSourceLayerOpacity;
@property(nonatomic) BOOL originalVisibleSourceHidden;
@property(nonatomic,strong) FTClockBackdropView *glassView;
@property(nonatomic,strong) UIView *pullBlurView;
@property(nonatomic,strong) UIView *glyphMaskView;
@property(nonatomic,strong) CAShapeLayer *glyphMaskLayer;
@property(nonatomic,strong) UIView *colorOverlayView;
@property(nonatomic,strong) CAGradientLayer *colorGradientLayer;
@property(nonatomic,strong) UIView *colorMaskView;
@property(nonatomic,strong) CAShapeLayer *colorMaskLayer;
@property(nonatomic,weak) UIView *renderContainer;
@property(nonatomic) CGRect originalLabelFrame;
@property(nonatomic) CGSize renderCanvasSize;
@property(nonatomic) CGFloat renderedGlyphBottom;
@property(nonatomic) BOOL hasRenderedGlyph;
@property(nonatomic) CGFloat complicationLayoutShift;
@property(nonatomic) CGFloat complicationLastTop;
@property(nonatomic,weak) UIView *complicationRow;
@property(nonatomic) BOOL applying;
@property(nonatomic) BOOL scheduled;
@property(nonatomic) BOOL pullBlurActive;
@property(nonatomic) BOOL pullBlurKnown;
@property(nonatomic) NSUInteger layoutCalls;
@property(nonatomic) NSUInteger appliedChanges;
@property(nonatomic) NSUInteger skippedChanges;
@property(nonatomic) CFTimeInterval sampleStart;
@property(nonatomic) double totalApplyTime;
@property(nonatomic) double peakApplyTime;
@property(nonatomic,copy) NSString *lastSignature;
@property(nonatomic,copy) NSString *lastFontDiagnostic;
- (void)scheduleApply:(NSString *)reason;
- (void)applyReason:(NSString *)reason;
- (void)updatePullBlur;
- (BOOL)nativeTimeNeedsHiding;
- (void)reassertNativeTimeHidden;
- (void)restore;
@end
UIView *FTClockOriginalRenderContainer(UIView *host);
UIView *FTClockOriginalVisibleSource(UILabel *source);
UILabel *FTClockOriginalSelectSource(UIView *host);
