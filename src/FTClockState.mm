#import "FTClockState.h"
#import "FTClockEditorPreferences.h"
#import "FTClockGlyphEffects.h"
#include "FTClockFit.h"
#import "FTRuntime.h"
#import <math.h>
#import <objc/message.h>
#import <float.h>

static BOOL FTClockExactClass(id object, NSString *name) {
    return [NSStringFromClass([object class]) isEqualToString:name];
}
 
static void FTClockCollectLabels(UIView *view, NSMutableArray<UILabel *> *labels) {
    if ([view isKindOfClass:UILabel.class]) [labels addObject:(UILabel *)view];
    for (UIView *subview in view.subviews) FTClockCollectLabels(subview, labels);
}
 
static BOOL FTClockWithinLegibility(UILabel *label, UIView *host) {
    for (UIView *view=label.superview; view && view!=host; view=view.superview)
        if (FTClockExactClass(view,@"SBUILegibilityLabel")) return YES;
    return NO;
}
 
static BOOL FTClockTimeText(NSString *text) {
    return text.length && [text rangeOfString:@":"].location != NSNotFound &&
        [text rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound;
}
 
UILabel *FTClockCoreSelectSource(UIView *host) {
    BOOL legacy=FTClockExactClass(host,@"SBFLockScreenDateView");
    NSMutableArray<UILabel *> *labels=[NSMutableArray array];
    if (legacy) {
        SEL selector=sel_registerName("_timeLabel");
        UIView *time=[host respondsToSelector:selector] ? ((id(*)(id,SEL))objc_msgSend)(host,selector) : nil;
        if (FTClockExactClass(time,@"SBUILegibilityLabel")) FTClockCollectLabels(time,labels);
        else for (UIView *subview in host.subviews)
            if (FTClockExactClass(subview,@"SBUILegibilityLabel")) FTClockCollectLabels(subview,labels);
    } else {
        SEL selector=sel_registerName("textLabel");
        id label=[host respondsToSelector:selector] ? ((id(*)(id,SEL))objc_msgSend)(host,selector) : nil;
        if ([label isKindOfClass:UILabel.class]) return label;
        FTClockCollectLabels(host,labels);
    }
    UILabel *best=nil;
    double bestScore=-DBL_MAX;
    for (UILabel *label in labels) {
        NSString *text=label.text.length ? label.text : label.attributedText.string;
        if (!text.length || (legacy && !FTClockWithinLegibility(label,host))) continue;
        double score=label.font.pointSize+(FTClockTimeText(text)?1000.0:0.0);
        if (!legacy && FTClockExactClass(label,@"_UIAnimatingLabel")) score+=200.0;
        if (bestScore<score) { best=label; bestScore=score; }
    }
    return best;
}
 
UIView *FTClockCoreVisibleSource(UILabel *source) {
    if (!source || FTClockExactClass(source,@"_UIAnimatingLabel")) return nil;
    for (UIView *view=source; view; view=view.superview)
        if (FTClockExactClass(view,@"SBUILegibilityLabel")) return view;
    return source;
}
 
UIView *FTClockCoreRenderContainer(UIView *host) {
    if (FTClockExactClass(host,@"SBFLockScreenDateView")) return host.superview ?: host;
    UIView *candidate=host;
    for (UIView *view=host.superview; view; view=view.superview) {
        if (FTClockExactClass(view,@"CSProminentDisplayView")) return view;
        if (FTClockExactClass(view,@"CSCoverSheetView")) candidate=view;
    }
    return candidate;
}

static BOOL FTClockStateBool(NSString *key, BOOL fallback) {
    id value=FTPreference(key,nil);
    return [value isKindOfClass:NSNumber.class] ? [value boolValue] : fallback;
}
 
// Use the same live coordinate space for the clock and obstacles. Never
// mix a model layer and a presentation layer in a coordinate conversion.
static CGRect FTClockRectInView(UIView *view, UIView *container) {
    CALayer *source=view.layer.presentationLayer;
    CALayer *target=container.layer.presentationLayer;
    if (source && target && view!=container) {
        CGRect rect=[target convertRect:source.bounds fromLayer:source];
        if (!CGRectIsNull(rect) && !CGRectIsInfinite(rect) && !CGRectIsEmpty(rect)) return rect;
    }
    return [view convertRect:view.bounds toView:container];
}

static CGRect FTClockVisibleObstacleRect(UIView *view, UIView *container, CGRect windowRect) {
    CGRect rect=CGRectIntersection(FTClockRectInView(view,container),windowRect);
    for (UIView *node=view; node && !CGRectIsEmpty(rect); node=node.superview) {
        CALayer *live=node.layer.presentationLayer ?: node.layer;
        if (live.hidden || live.opacity<.025 || (live==node.layer && node.hidden)) return CGRectNull;
        if (node!=view && live.masksToBounds)
            rect=CGRectIntersection(rect,FTClockRectInView(node,container));
        if (node==view.window) break;
    }
    return rect;
}

static double FTClockNearestTop(UIView *host, UIView *container, CGRect source) {
    const CGFloat center=CGRectGetMidX(source);
    const CGFloat halfWidth=fmax(CGRectGetWidth(source)/2,
        CGRectGetWidth(container.bounds)*.47);
    const double left=center-halfWidth, right=center+halfWidth;
    CGRect windowRect=FTClockRectInView(container.window,container);
    double nearest=DBL_MAX;
    for (UIView *view in FTClockObstacles(host)) {
        if (view.window!=container.window) continue;
        const CGRect rect=FTClockVisibleObstacleRect(view,container,windowRect);
        const BOOL control=FTClockObstacleIsControl(view);
        nearest=fmin(nearest,FTClockFit::obstacleTop(CGRectGetMinX(rect),CGRectGetMinY(rect),
            CGRectGetWidth(rect),CGRectGetHeight(rect),left,right,
            CGRectGetMinY(source),control));
    }
    CGRect art=FTClockArtworkRectInView(container);
    if (!CGRectIsNull(art) && CGRectGetWidth(art)>=180.0 && CGRectGetHeight(art)>=48.0 &&
        CGRectGetMaxX(art)>left && CGRectGetMinX(art)<right &&
        CGRectGetMaxY(art)>CGRectGetMinY(source)) nearest=fmin(nearest,CGRectGetMinY(art));
    return nearest;
}

@interface FTClockState ()
@property(nonatomic,strong) FTClockGlyphEffects *glyphEffects;
@property(nonatomic,copy) NSString *effectsIdentity;
@property(nonatomic,copy) NSString *glyphContentIdentity;
@property(nonatomic,strong) UIBezierPath *canonicalGlyph;
@property(nonatomic) double canonicalAdvance;
@property(nonatomic) double obstacleCeiling;
@property(nonatomic) CFTimeInterval obstacleSampleTime;
@property(nonatomic) CGSize publishedMaskSize;
- (void)restoreSource;
- (void)refreshGlyphEffects;
- (void)applyPath:(CGPathRef)path bounds:(CGRect)lineBounds
          source:(CGRect)source container:(UIView *)container canvas:(CGSize)canvas
     available:(double)available referenceHeight:(double)referenceHeight mode:(NSInteger)mode safeWhite:(BOOL)safeWhite
          reason:(NSString *)reason visible:(UIView *)visible;
@end

@implementation FTClockState
 
- (instancetype)init {
    if ((self=[super init])) _sampleStart=CACurrentMediaTime();
    return self;
}
 
- (void)scheduleApply:(NSString *)reason {
    self.layoutCalls++;
    if (self.scheduled) return;
    self.scheduled=YES;
    __weak FTClockState *weakSelf=self;
    dispatch_async(dispatch_get_main_queue(), ^{
        FTClockState *state=weakSelf;
        if (state) {
            state.scheduled=NO;
            [state applyReason:reason];
        }
    });
}
 
- (BOOL)nativeTimeNeedsHiding {
    BOOL enabled=self.editorPreview && self.editorPreferences[@"Clock.Enabled"] ?
        [self.editorPreferences[@"Clock.Enabled"] boolValue] : FTClockHostEnabled();
    if (!enabled || self.applying || !self.host.window ||
        !self.sourceLabel || !self.hasRenderedGlyph || !self.glassView) return NO;
    if (!FTClockBackboardSafeMode() && self.glassView.lgFilterAttached &&
        self.glassView.maskView==self.glyphMaskView && self.glyphMaskLayer.path) return YES;
    return self.colorOverlayView && self.colorMaskLayer.path;
}
 
- (void)refreshGlyphEffects {
    FTClockGlyphEffects *effects=self.glyphEffects;
    if (!effects || self.applying) return;
    UIView *container=self.renderContainer;
    // Effects exist only for the default and custom single-color modes.
    UIView *color=self.colorOverlayView;
    UIView *digit=color ?: self.glassView;
    BOOL visible=container.window && digit && digit.superview==container && !digit.hidden &&
                 digit.alpha>.01 && (!color || self.colorMaskLayer.path) && [self nativeTimeNeedsHiding];
    if (visible) [effects placeIn:container digitView:digit];
    [effects refreshWithTrait:container.traitCollection visible:visible];
}

- (void)reassertNativeTimeHidden {
    [self updatePullBlur];
    [self refreshGlyphEffects];
    if (![self nativeTimeNeedsHiding]) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    if (self.sourceLabel.alpha!=0.0) self.sourceLabel.alpha=0.0;
    UIView *visible=self.visibleSourceView;
    if (visible && visible!=self.sourceLabel) {
        if (!visible.hidden) visible.hidden=YES;
        if (visible.alpha!=0.0) visible.alpha=0.0;
        if (visible.layer.opacity!=0.0f) visible.layer.opacity=0.0f;
    }
    [CATransaction commit];
}

- (void)restoreSource {
    if (self.sourceLabel && !self.applying) {
        self.applying=YES;
        if (self.previousFont) self.sourceLabel.font=self.previousFont;
        self.sourceLabel.alpha=self.previousLabelAlpha;
        self.sourceLabel.hidden=self.previousLabelHidden;
        self.applying=NO;
    }
    if (self.visibleSourceView) {
        BOOL previous=self.applying;
        self.applying=YES;
        self.visibleSourceView.hidden=self.previousVisibleSourceHidden;
        self.visibleSourceView.alpha=self.previousVisibleSourceAlpha;
        self.visibleSourceView.layer.opacity=self.previousVisibleSourceLayerOpacity;
        self.applying=previous;
    }
    self.sourceLabel=nil; self.visibleSourceView=nil; self.previousFont=nil;
}

- (void)restore {
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    [self restoreSource];
    [self.glyphEffects reset];
    self.glyphEffects=nil;
    self.glassView.maskView=nil;
    self.pullBlurView.maskView=nil;
    [self.glassView removeFromSuperview];
    [self.pullBlurView removeFromSuperview];
    [self.colorOverlayView removeFromSuperview];
    self.glassView=nil; self.pullBlurView=nil; self.colorOverlayView=nil;
    self.colorGradientLayer=nil; self.colorMaskView=nil; self.colorMaskLayer=nil;
    self.glyphMaskView=nil; self.glyphMaskLayer=nil; self.renderContainer=nil;
    self.renderCanvasSize=CGSizeZero; self.renderedGlyphBounds=CGRectZero; self.hasRenderedGlyph=NO;
    self.complicationLayoutShift=0.0; self.complicationRow=nil;
    if (!self.editorPreview) [FTClockCoreRenderContainer(self.host) setNeedsLayout];
    self.lastSignature=nil; self.lastFontDiagnostic=nil;
    self.effectsIdentity=nil; self.glyphContentIdentity=nil; self.canonicalGlyph=nil; self.canonicalAdvance=0; self.obstacleSampleTime=0; self.pullBlurKnown=NO; self.pullBlurActive=NO;
    [CATransaction commit];
}

 
// A notification transition must not move the mask between surfaces or
// switch to a differently shaded surface based on the container's position.
- (void)updatePullBlur {
    if (!self.glassView) return;
    self.pullBlurActive=NO;
    self.pullBlurKnown=YES;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    // Keep exactly one surface and one persistent glyph mask during motion.
    self.pullBlurView.hidden=YES;
    self.glassView.hidden=NO;
    if (self.glassView.maskView!=self.glyphMaskView)
        self.glassView.maskView=self.glyphMaskView;
    [CATransaction commit];
}

 
- (void)applyReason:(NSString *)reason {
    if (self.editorPreview) {
        FTClockWithEditorPreferences(self.editorPreferences, ^{
            [self applyReasonInternal:reason];
        });
        if (self.editorDidRender) self.editorDidRender();
    } else [self applyReasonInternal:reason];
}

- (void)applyReasonInternal:(NSString *)reason {
    UIView *host=self.host;
    if (!host.window) return;
    CFTimeInterval start=CACurrentMediaTime();
    UILabel *label=FTClockCoreSelectSource(host);
    if (FTClockHostEnabled() && (!label || !(label.text.length || label.attributedText.length))) {
        [self reassertNativeTimeHidden];
        return;
    }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    @try {
    if (label!=self.sourceLabel) {
        // A transient source change must not tear down the already visible material.
        UIView *newVisible=FTClockCoreVisibleSource(label);
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        [self restoreSource];
        [CATransaction commit];
        self.lastSignature=nil;
        self.sourceLabel=label;
        self.visibleSourceView=newVisible;
        self.previousVisibleSourceAlpha=self.visibleSourceView.alpha;
        self.previousVisibleSourceLayerOpacity=self.visibleSourceView.layer.opacity;
        self.previousVisibleSourceHidden=self.visibleSourceView.hidden;
        UIFont *font=objc_getAssociatedObject(label,&FTClockCoreFontKey);
        if (!font && ![label.font.fontName containsString:@"SFAdaptiveSoftNumeric"]) {
            font=label.font;
            objc_setAssociatedObject(label,&FTClockCoreFontKey,font,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        self.previousFont=font ?: label.font;
        self.previousLabelAlpha=label.alpha;
        self.previousLabelHidden=label.hidden;
        self.previousLabelFrame=label.frame;
    }
    if (!label) return;
    UIView *visible=self.visibleSourceView ?: FTClockCoreVisibleSource(label);
    BOOL enabled=FTClockHostEnabled();
    UIView *container=(self.editorPreview && self.editorContainer) ? self.editorContainer : FTClockCoreRenderContainer(host);
    CGRect source=FTClockRectInView(host,container);
    const double target=(enabled && !self.editorPreview) ? FTClockNearestTop(host,container,source) : DBL_MAX;
    const double freeCeiling=CGRectGetMaxY(FTClockRectInView(container.window,container))+FTClockFit::obstacleGap;
    const BOOL sameContainer=container==self.renderContainer;
    const double nearest=self.editorPreview ? DBL_MAX : FTClockFit::releaseCeiling(
        enabled && sameContainer && self.obstacleSampleTime>0 ? self.obstacleCeiling : DBL_MAX,
        target,freeCeiling,start-self.obstacleSampleTime);
    self.obstacleCeiling=nearest;
    self.obstacleSampleTime=(enabled && !self.editorPreview) ? start : 0;
    if (enabled && !self.editorPreview && fmin(target,freeCeiling)-nearest>.20) FTClockTrackMotion();
    NSInteger mode=FTClockStateBool(@"Clock.Rainbow.Enabled",NO) ? 1 :
        (FTClockStateBool(@"Clock.CustomColor.Enabled",NO) ? 2 : 0);
    BOOL safeWhite=mode==0 && FTClockBackboardSafeMode();
    NSString *textForSignature=label.text.length ? label.text : label.attributedText.string;
    NSString *signature=[NSString stringWithFormat:@"%d|%d|%@|%.2f|%.1f|%.1f|%.1f|%.1f|%.1f|%.1f|%.1f|%.2f|%.2f|%.2f|%.2f",
        enabled,1,textForSignature,self.previousFont.pointSize,
        FTClockCoreAxisValue(@"weight"),FTClockCoreAxisValue(@"width"),
        FTClockCoreAxisValue(@"height"),FTClockCoreAxisValue(@"softness"),
        FTClockCoreNumber(@"Clock.VariableFont.SizeScale",1.25),nearest,0.0,
        CGRectGetMinX(source),CGRectGetMinY(source),CGRectGetWidth(source),CGRectGetHeight(source)];
    signature=[signature stringByAppendingFormat:@"|%ld|%d|%@",(long)mode,safeWhite,
        mode==2 ? FTClockCoreString(@"Clock.CustomColor.Hex",@"#FFFFFF") : @""];
    if (mode==1) {
        NSArray *colors=@[@"#3DDEFA",@"#4F80FF",@"#AD57FF",@"#FF5CB3",@"#FFBA63"];
        for (NSUInteger i=0;i<5;i++) signature=[signature stringByAppendingFormat:@"|%@",
            FTClockCoreString([NSString stringWithFormat:@"Clock.Rainbow.Color.%lu",(unsigned long)i],colors[i])];
    }
    CGRect surfaceBounds=container.bounds;
    signature=[signature stringByAppendingFormat:@"|%ld|%.3f|%.3f|%.3f|%.3f|%.3f",
        (long)container.traitCollection.userInterfaceStyle,container.traitCollection.displayScale,
        surfaceBounds.origin.x,surfaceBounds.origin.y,surfaceBounds.size.width,surfaceBounds.size.height];
    BOOL reusable;
    if (!enabled) {
        NSAttributedString *attributed=label.attributedText;
        UIFont *attrFont=attributed.length ? [attributed attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] : nil;
        if (!attrFont && attributed.length) attrFont=[attributed attribute:(__bridge NSString *)kCTFontAttributeName atIndex:0 effectiveRange:NULL];
        reusable=![label.font.fontName containsString:@"SFAdaptiveSoftNumeric"] &&
                 ![attrFont.fontName containsString:@"SFAdaptiveSoftNumeric"];
    } else reusable=sameContainer && self.glassView && ((mode==0 && !safeWhite) || self.colorOverlayView);
    if ([signature isEqualToString:self.lastSignature] && reusable) {
        [self reassertNativeTimeHidden]; self.skippedChanges++; return;
    }
    self.lastSignature=signature;
    self.applying=YES;
    if (!enabled) {
        self.hasRenderedGlyph=NO; self.renderedGlyphBounds=CGRectZero; self.complicationLayoutShift=0.0;
        if (!self.editorPreview) [container setNeedsLayout];
        if (self.previousFont) label.font=self.previousFont;
        label.alpha=self.previousLabelAlpha; label.hidden=self.previousLabelHidden;
        visible.hidden=self.previousVisibleSourceHidden; visible.alpha=self.previousVisibleSourceAlpha;
        visible.layer.opacity=self.previousVisibleSourceLayerOpacity;
        [self.glyphEffects reset];
        self.glyphEffects=nil;
        self.glassView.maskView=nil;
        [self.glassView removeFromSuperview]; [self.pullBlurView removeFromSuperview]; [self.colorOverlayView removeFromSuperview];
        self.glassView=nil; self.pullBlurView=nil; self.colorOverlayView=nil;
        self.colorGradientLayer=nil; self.colorMaskView=nil; self.colorMaskLayer=nil;
        self.glyphMaskView=nil; self.glyphMaskLayer=nil; self.pullBlurKnown=NO;
    } else {
        NSString *text=label.text.length ? label.text : label.attributedText.string;
        const double sizeScale=FTClockCoreNumber(@"Clock.VariableFont.SizeScale",1.25);
        double fittedHeight=FTClockCoreAxisValue(@"height"), naturalHeight=0;
        UIFont *font=FTClockCoreRenderFont(FTClockFontStore.shared,self.previousFont,text,source,
            nearest,&fittedHeight,NULL,&naturalHeight,NULL);
        NSString *contentIdentity=[NSString stringWithFormat:@"%@|%@|%.17g|%.17g|%.17g|%.17g|%.17g|%.17g",
            text,self.previousFont.fontName,self.previousFont.pointSize,sizeScale,
            FTClockCoreAxisValue(@"weight"),FTClockCoreAxisValue(@"width"),
            FTClockCoreAxisValue(@"height"),FTClockCoreAxisValue(@"softness")];
        NSString *identity=font ? [contentIdentity stringByAppendingFormat:@"|%.17g",fittedHeight] : nil;
        if (font && (!self.canonicalGlyph || ![identity isEqualToString:self.effectsIdentity])) {
            CGRect rawBounds=CGRectZero; double advance=0;
            CGPathRef raw=FTClockCoreCreateGlyphPath(text,font,&rawBounds,&advance);
            if (raw && !CGPathIsEmpty(raw)) {
                rawBounds=CGPathGetPathBoundingBox(raw);
                CGAffineTransform normalize={1,0,0,-1,-CGRectGetMinX(rawBounds),CGRectGetMaxY(rawBounds)};
                CGPathRef local=CGPathCreateCopyByTransformingPath(raw,&normalize);
                if (local && !CGRectIsEmpty(CGPathGetPathBoundingBox(local))) {
                    self.canonicalGlyph=[UIBezierPath bezierPathWithCGPath:local];
                    self.canonicalAdvance=advance;
                    self.effectsIdentity=identity;
                    self.glyphContentIdentity=contentIdentity;
                }
                if (local) CGPathRelease(local);
            }
            if (raw) CGPathRelease(raw);
        }
        if (font && self.canonicalGlyph && [identity isEqualToString:self.effectsIdentity]) {
            CGPathRef local=self.canonicalGlyph.CGPath;
            CGRect localBounds=CGPathGetPathBoundingBox(local);
            const double natural=CGRectGetHeight(localBounds)+FTClockFit::verticalInsets;
            const double available=nearest==DBL_MAX ? natural :
                fmax(nearest-CGRectGetMinY(source)-FTClockFit::obstacleGap,1.0);
            CGSize canvas=CGSizeMake(fmax(ceil(fmax(CGRectGetWidth(localBounds),self.canonicalAdvance)+40.0),
                                         self.previousLabelFrame.size.width),
                                     fmax(natural,self.previousLabelFrame.size.height));
            self.renderCanvasSize=canvas;
            [self applyPath:local bounds:localBounds source:source container:container
                canvas:canvas available:available referenceHeight:naturalHeight-FTClockFit::verticalInsets
                mode:mode safeWhite:safeWhite reason:reason visible:visible];
        } else self.lastSignature=nil;
    }
    self.applying=NO;
    [self reassertNativeTimeHidden];
    self.appliedChanges++;
    double duration=CACurrentMediaTime()-start;
    self.totalApplyTime+=duration; self.peakApplyTime=fmax(self.peakApplyTime,duration);
    } @finally {
        self.applying=NO;
        [CATransaction commit];
    }
}

 
- (void)applyPath:(CGPathRef)path bounds:(CGRect)lineBounds
          source:(CGRect)source container:(UIView *)container canvas:(CGSize)canvas
     available:(double)available referenceHeight:(double)referenceHeight mode:(NSInteger)mode safeWhite:(BOOL)safeWhite
          reason:(NSString *)reason visible:(UIView *)visible {
    const CGRect frame=container.bounds;
    const CGAffineTransform placement=FTClockCoreGlyphPlacement(lineBounds,source,canvas,available);
    if (placement.d==0 && isfinite(available) && available<=FTClockFit::verticalInsets) {
        // No usable room: drop the custom frame rather than leaving a tall glyph over the list.
        // The native clock remains the fallback until a valid custom frame is ready again.
        if (self.hasRenderedGlyph) {
            CGPathRef empty=CGPathCreateMutable();
            if (empty) { FTClockPublishMask(empty,self.publishedMaskSize); CGPathRelease(empty); }
            self.hasRenderedGlyph=NO;
            self.renderedGlyphBounds=CGRectZero;
            self.glyphMaskLayer.path=NULL;
            self.colorMaskLayer.path=NULL;
            self.publishedMaskSize=CGSizeZero;
            [self.glyphEffects refreshWithTrait:container.traitCollection visible:NO];
            [self.glassView.layer setNeedsDisplay];
            [container setNeedsLayout];
        }
        self.sourceLabel.alpha=self.previousLabelAlpha;
        self.sourceLabel.hidden=self.previousLabelHidden;
        if (visible && visible!=self.sourceLabel) {
            visible.hidden=self.previousVisibleSourceHidden;
            visible.alpha=self.previousVisibleSourceAlpha;
            visible.layer.opacity=self.previousVisibleSourceLayerOpacity;
        }
        return;
    }
    CGAffineTransform maskPlacement=placement;
    maskPlacement.tx-=frame.origin.x;
    maskPlacement.ty-=frame.origin.y;
    const CGPathRef transformed=CGPathCreateCopyByTransformingPath(path,&maskPlacement);
    const CGRect transformedBounds=transformed ? CGPathGetPathBoundingBox(transformed) : CGRectNull;
    if (!transformed || CGPathIsEmpty(transformed) || CGRectIsEmpty(transformedBounds) ||
        CGRectIsInfinite(transformedBounds) || !isfinite(CGRectGetMinX(transformedBounds)) ||
        !isfinite(CGRectGetMinY(transformedBounds))) {
        if (transformed) CGPathRelease(transformed);
        self.lastSignature=nil;
        return;
    }
    const BOOL effectsEnabled=(mode==0 || mode==2) && !safeWhite;
    if (effectsEnabled) {
        if (!self.glyphEffects) self.glyphEffects=[FTClockGlyphEffects new];
        __weak FTClockState *weakSelf=self;
        BOOL ready=[self.glyphEffects prepareGlyphPath:path identity:self.glyphContentIdentity trait:container.traitCollection completion:^{
            FTClockState *state=weakSelf;
            if (state.host.window) { state.lastSignature=nil; [state scheduleApply:@"glyph-ready"]; }
        }];
        if (!ready) {
            self.lastSignature=nil;
            CGPathRelease(transformed);
            return; // Keep the complete previous frame until the new shape is ready.
        }
    }
    // Do not resize or replace visible layers until the backend mask is written.
    const BOOL needsBackendMask=!FTClockBackboardSafeMode();
    const BOOL maskChanged=!self.glyphMaskLayer.path ||
        !CGPathEqualToPath(self.glyphMaskLayer.path,transformed) ||
        !CGSizeEqualToSize(self.publishedMaskSize,frame.size);
    BOOL maskPublished=YES;
    if (needsBackendMask && maskChanged) {
        maskPublished=FTClockPublishMask(transformed,frame.size);
        if (!maskPublished && !self.editorPreview) {
            self.lastSignature=nil;
            CGPathRelease(transformed);
            return;
        }
    }
    self.publishedMaskSize=(needsBackendMask && maskPublished) ? frame.size : CGSizeZero;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    if (!self.glassView) {
        self.glassView=[[FTClockBackdropView alloc] initWithFrame:frame groupName:nil
            filterType:@"com.ning.clock.glass.clock"];
        self.glassView.userInteractionEnabled=NO;
        self.glassView.backgroundColor=UIColor.clearColor;
    }
    if (!self.pullBlurView) {
        self.pullBlurView=[[NSClassFromString(@"FTClockBackdropLowBlurView") alloc] initWithFrame:frame];
        self.pullBlurView.userInteractionEnabled=NO;
        self.pullBlurView.hidden=YES;
    }
    if (self.glassView.superview!=container) {
        [self.glassView removeFromSuperview]; [container addSubview:self.glassView];
    }
    if (self.pullBlurView.superview!=container) {
        [self.pullBlurView removeFromSuperview]; [container addSubview:self.pullBlurView];
    }
    const BOOL editorFallbackGlass=self.editorPreview && !mode && !safeWhite &&
        (!maskPublished || !self.glassView.lgFilterAttached);
    FTClockRainbowLayers color;
    color.colorOverlayView=self.colorOverlayView; color.colorGradientLayer=self.colorGradientLayer;
    color.colorMaskView=self.colorMaskView; color.colorMaskLayer=self.colorMaskLayer;
    if (mode || safeWhite || editorFallbackGlass) {
        FTClockCoreEnsureRainbow(color,container,frame);
        self.colorOverlayView=color.colorOverlayView; self.colorGradientLayer=color.colorGradientLayer;
        self.colorMaskView=color.colorMaskView; self.colorMaskLayer=color.colorMaskLayer;
    } else {
        [self.colorOverlayView removeFromSuperview];
        self.colorOverlayView=nil; self.colorGradientLayer=nil;
        self.colorMaskView=nil; self.colorMaskLayer=nil;
    }
    if (self.renderContainer!=container) self.pullBlurKnown=NO;
    self.renderContainer=container;
    self.glassView.layer.bounds=(CGRect){CGPointZero,frame.size};
    self.glassView.layer.position=CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame));
    self.pullBlurView.frame=frame;
    if (self.colorOverlayView) {
        if (mode==1) FTClockCoreUpdateRainbow(color,frame);
        else {
            self.colorOverlayView.frame=frame;
            self.colorMaskView.frame=self.colorOverlayView.bounds;
            self.colorMaskLayer.frame=self.colorMaskView.bounds;
            UIColor *solid=editorFallbackGlass ? [UIColor colorWithWhite:1.0 alpha:0.24] :
                (safeWhite ? UIColor.whiteColor : FTClockCoreColor(
                FTClockCoreString(@"Clock.CustomColor.Hex",@"#FFFFFF"),UIColor.whiteColor));
            self.colorGradientLayer.colors=@[(__bridge id)solid.CGColor,(__bridge id)solid.CGColor];
            self.colorOverlayView.alpha=1.0;
        }
    }
    self.glassView.clipsToBounds=NO; self.glassView.layer.masksToBounds=NO;
    if (!self.glyphMaskView) {
        self.glyphMaskView=[[UIView alloc] initWithFrame:self.glassView.bounds];
        self.glyphMaskView.backgroundColor=UIColor.clearColor;
        self.glyphMaskLayer=[CAShapeLayer layer];
        self.glyphMaskLayer.fillColor=UIColor.whiteColor.CGColor;
        self.glyphMaskLayer.actions=@{@"path":NSNull.null,@"bounds":NSNull.null,@"position":NSNull.null};
        [self.glyphMaskView.layer addSublayer:self.glyphMaskLayer];
        self.glassView.maskView=self.glyphMaskView;
    }
    self.glyphMaskView.layer.bounds=self.glassView.bounds;
    self.glyphMaskView.layer.position=CGPointMake(CGRectGetMidX(self.glassView.bounds),CGRectGetMidY(self.glassView.bounds));
    self.glyphMaskLayer.frame=self.glyphMaskView.bounds;
    if (maskChanged) [self.glassView.layer setNeedsDisplay];
    self.glyphMaskLayer.path=transformed;
    if (effectsEnabled) {
        [self.glyphEffects commitGlyphPath:path transform:placement containerBounds:frame referenceHeight:referenceHeight];
    } else {
        [self.glyphEffects reset]; self.glyphEffects=nil;
    }
    const double bottom=CGRectGetMaxY(transformedBounds)+frame.origin.y;
    if (!self.editorPreview && (!self.hasRenderedGlyph || fabs(bottom-self.renderedGlyphBottom)>.25)) [container setNeedsLayout];
    self.renderedGlyphBottom=bottom;
    self.renderedGlyphBounds=CGRectOffset(transformedBounds,frame.origin.x,frame.origin.y);
    self.hasRenderedGlyph=YES;
    if (self.colorOverlayView) FTClockCoreSetRainbowPath(color,transformed);
    CGPathRelease(transformed);
    [self updatePullBlur];
    if (!self.editorPreview && ![reason isEqualToString:@"motion"]) FTClockTrackMotion();
    BOOL hidden=self.hasRenderedGlyph &&
        ((!FTClockBackboardSafeMode() && self.glassView.lgFilterAttached) ||
         (self.colorOverlayView && self.colorMaskLayer.path));
    self.sourceLabel.alpha=hidden ? 0.0 : self.previousLabelAlpha;
    self.sourceLabel.hidden=self.previousLabelHidden;
    if (visible && visible!=self.sourceLabel) {
        visible.hidden=hidden ? YES : self.previousVisibleSourceHidden;
        visible.alpha=hidden ? 0.0 : self.previousVisibleSourceAlpha;
        visible.layer.opacity=hidden ? 0.0f : self.previousVisibleSourceLayerOpacity;
    }
    if (self.colorOverlayView && container.subviews.lastObject!=self.colorOverlayView)
        [container bringSubviewToFront:self.colorOverlayView];
    [CATransaction commit];
}
@end
