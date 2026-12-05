#pragma once
#import "FTClockCore.h"
#import "FTClockBackdrop.h"

 
BOOL FTClockHostEnabled(void);
BOOL FTClockBackboardSafeMode(void);
NSArray<UIView *> *FTClockObstacles(UIView *host);
BOOL FTClockObstacleIsControl(UIView *view);
CGRect FTClockArtworkRectInView(UIView *container);
void FTClockTrackMotion(void);
BOOL FTClockPublishMask(CGPathRef path, CGSize size);
FOUNDATION_EXPORT char FTClockCoreFontKey;

@interface FTClockState : NSObject
// Editor-owned preview is isolated from the normal CoverSheet state.
@property(nonatomic) BOOL editorPreview;
@property(nonatomic,copy) NSDictionary<NSString *,id> *editorPreferences;
@property(nonatomic,weak) UIView *editorContainer;
@property(nonatomic) CGRect renderedGlyphBounds;
@property(nonatomic,copy) void (^editorDidRender)(void);
@property(nonatomic,weak) UIView *host;
@property(nonatomic,weak) UILabel *sourceLabel;
@property(nonatomic,weak) UIView *visibleSourceView;
@property(nonatomic,strong) UIFont *previousFont;
@property(nonatomic) CGFloat previousLabelAlpha;
@property(nonatomic) BOOL previousLabelHidden;
@property(nonatomic) CGFloat previousVisibleSourceAlpha;
@property(nonatomic) float previousVisibleSourceLayerOpacity;
@property(nonatomic) BOOL previousVisibleSourceHidden;
@property(nonatomic,strong) FTClockBackdropView *glassView;
@property(nonatomic,strong) UIView *pullBlurView;
@property(nonatomic,strong) UIView *glyphMaskView;
@property(nonatomic,strong) CAShapeLayer *glyphMaskLayer;
@property(nonatomic,strong) UIView *colorOverlayView;
@property(nonatomic,strong) CAGradientLayer *colorGradientLayer;
@property(nonatomic,strong) UIView *colorMaskView;
@property(nonatomic,strong) CAShapeLayer *colorMaskLayer;
@property(nonatomic,weak) UIView *renderContainer;
@property(nonatomic) CGRect previousLabelFrame;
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
UIView *FTClockCoreRenderContainer(UIView *host);
UIView *FTClockCoreVisibleSource(UILabel *source);
UILabel *FTClockCoreSelectSource(UIView *host);
