#import "FTClockState.h"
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
        if (node.hidden || live.hidden || live.opacity<.01) return CGRectNull;
        if (node!=view && node.layer.masksToBounds)
            rect=CGRectIntersection(rect,FTClockRectInView(node,container));
        if (node==view.window) break;
    }
    return rect;
}

static double FTClockNearestTop(UIView *container, CGRect source) {
    CGRect expanded=CGRectInset(source,-24.0,0.0);
    CGRect windowRect=FTClockRectInView(container.window,container);
    double nearest=DBL_MAX;
    for (UIView *view in FTClockObstacles()) {
        if (!view.window || view.window!=container.window) continue;
        const BOOL controls=FTClockExactClass(view,@"NCToggleControl") ||
            FTClockExactClass(view,@"NCNotificationListSectionHeaderView") ||
            FTClockExactClass(view,@"NCNotificationListHeaderTitleView") ||
            FTClockExactClass(view,@"NCNotificationListSectionRevealHintView");
        if (CGRectGetWidth(view.bounds)<(controls?20.0:180.0) ||
            CGRectGetHeight(view.bounds)<(controls?16.0:48.0)) continue;
        CGRect rect=FTClockVisibleObstacleRect(view,container,windowRect);
        if (CGRectIsEmpty(rect) || CGRectGetMaxX(rect)<=CGRectGetMinX(expanded) ||
            CGRectGetMinX(rect)>=CGRectGetMaxX(expanded) ||
            CGRectGetMaxY(rect)<=CGRectGetMinY(source)+FTClockFit::topInset) continue;
        nearest=fmin(nearest,CGRectGetMinY(rect));
    }
    CGRect art=FTClockArtworkRectInView(container);
    if (!CGRectIsNull(art) && CGRectGetWidth(art)>=180.0 && CGRectGetHeight(art)>=48.0 &&
        CGRectGetMaxX(art)>CGRectGetMinX(expanded) && CGRectGetMinX(art)<CGRectGetMaxX(expanded) &&
        CGRectGetMaxY(art)>CGRectGetMinY(source)) nearest=fmin(nearest,CGRectGetMinY(art));
    return nearest;
}

@interface FTClockState ()
@property(nonatomic,strong) FTClockGlyphEffects *glyphEffects;
@property(nonatomic,copy) NSString *effectsIdentity;
@property(nonatomic) double obstacleCeiling;
@property(nonatomic) CFTimeInterval obstacleSampleTime;
@property(nonatomic) CFTimeInterval backdropRefreshDeadline;
@property(nonatomic) BOOL backdropRefreshPending;
- (void)flushBackdropRefresh;
- (void)refreshGlyphEffects;
- (void)applyPath:(CGPathRef)path valid:(BOOL)valid bounds:(CGRect)lineBounds
          source:(CGRect)source container:(UIView *)container canvas:(CGSize)canvas
     available:(double)available mode:(NSInteger)mode safeWhite:(BOOL)safeWhite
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
    if (!FTClockHostEnabled() || self.applying || !self.host.window ||
        !self.sourceLabel || !self.hasRenderedGlyph || !self.glassView) return NO;
    if (!FTClockBackboardSafeMode() &&
        ((self.pullBlurActive && self.pullBlurView.maskView==self.glyphMaskView && !self.pullBlurView.hidden) ||
         (!self.pullBlurActive && self.glassView.lgFilterAttached))) return YES;
    return self.colorOverlayView && self.colorMaskLayer.path;
}
 
- (void)refreshGlyphEffects {
    FTClockGlyphEffects *effects=self.glyphEffects;
    if (!effects || self.applying) return;
    UIView *container=self.renderContainer;
    // Effects exist only for the default and custom single-color modes.
    UIView *color=self.colorOverlayView;
    UIView *digit=color ?: (self.pullBlurActive ? self.pullBlurView : self.glassView);
    BOOL visible=container.window && digit && digit.superview==container && !digit.hidden &&
                 digit.alpha>.01 && (!color || self.colorMaskLayer.path) && [self nativeTimeNeedsHiding];
    if (visible) [effects placeIn:container digitView:digit];
    [effects refreshWithTrait:container.traitCollection visible:visible];
}

- (void)reassertNativeTimeHidden {
    [self refreshGlyphEffects];
    if (![self nativeTimeNeedsHiding]) return;
    if (self.sourceLabel.alpha!=0.0) self.sourceLabel.alpha=0.0;
    UIView *visible=self.visibleSourceView;
    if (visible && visible!=self.sourceLabel) {
        if (!visible.hidden) visible.hidden=YES;
        if (visible.alpha!=0.0) visible.alpha=0.0;
        if (visible.layer.opacity!=0.0f) visible.layer.opacity=0.0f;
    }
}
 
- (void)restore {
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
    [self.glyphEffects reset];
    self.glyphEffects=nil;
    self.glassView.maskView=nil;
    [self.glassView removeFromSuperview];
    [self.pullBlurView removeFromSuperview];
    [self.colorOverlayView removeFromSuperview];
    self.glassView=nil; self.pullBlurView=nil; self.colorOverlayView=nil;
    self.colorGradientLayer=nil; self.colorMaskView=nil; self.colorMaskLayer=nil;
    self.glyphMaskView=nil; self.glyphMaskLayer=nil; self.renderContainer=nil;
    self.sourceLabel=nil; self.visibleSourceView=nil; self.previousFont=nil;
    self.renderCanvasSize=CGSizeZero; self.hasRenderedGlyph=NO;
    self.complicationLayoutShift=0.0; self.complicationRow=nil;
    [FTClockCoreRenderContainer(self.host) setNeedsLayout];
    self.lastSignature=nil; self.lastFontDiagnostic=nil;
    self.effectsIdentity=nil; self.obstacleSampleTime=0; self.backdropRefreshDeadline=0; self.pullBlurKnown=NO; self.pullBlurActive=NO;
}

 
- (void)flushBackdropRefresh {
    CFTimeInterval delay=self.backdropRefreshDeadline-CACurrentMediaTime();
    if (delay>.001) {
        __weak FTClockState *weakSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [weakSelf flushBackdropRefresh]; });
        return;
    }
    self.backdropRefreshPending=NO;
    if (self.backdropRefreshDeadline>0 && self.host.window && self.hasRenderedGlyph)
        [self.glassView lgInvalidateFilterContents];
    self.backdropRefreshDeadline=0;
}

- (void)updatePullBlur {
    UIView *container=self.renderContainer;
    UIWindow *window=container.window;
    if (!window || !self.glassView || !self.pullBlurView || !self.sourceLabel) return;
    CGRect rect=[container convertRect:container.bounds toView:window];
    CALayer *present=container.layer.presentationLayer;
    CALayer *windowLayer=window.layer.presentationLayer;
    if (present && windowLayer) {
        CGRect candidate=[windowLayer convertRect:present.bounds fromLayer:present];
        if (!CGRectIsNull(candidate)) rect=candidate;
    }
    BOOL active=fabs(CGRectGetMinX(rect)-CGRectGetMinX(window.bounds))>.5 ||
                fabs(CGRectGetMinY(rect)-CGRectGetMinY(window.bounds))>.5;
    if (self.pullBlurKnown && self.pullBlurActive==active) return;
    self.pullBlurKnown=YES; self.pullBlurActive=active;
    self.pullBlurView.backgroundColor=active ? [UIColor colorWithRed:1 green:1 blue:1 alpha:76.0/255.0] : UIColor.clearColor;
    if (active) [self.pullBlurView setValue:@0.0 forKey:@"lgBlurRadius"];  
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    self.glassView.maskView=nil;
    self.pullBlurView.maskView=nil;
    UIView *front=active ? self.pullBlurView : self.glassView;
    front.maskView=self.glyphMaskView;
    self.glassView.hidden=active;
    self.pullBlurView.hidden=!active;
    [container bringSubviewToFront:front];
    if (self.colorOverlayView.superview==container) [container bringSubviewToFront:self.colorOverlayView];
    if (!self.applying) [self refreshGlyphEffects];
    [CATransaction commit];
}

 
- (void)applyReason:(NSString *)reason {
    UIView *host=self.host;
    if (!host.window) return;
    CFTimeInterval start=CACurrentMediaTime();
    UILabel *label=FTClockCoreSelectSource(host);
    if (label!=self.sourceLabel) {
        [self restore];
        self.sourceLabel=label;
        self.visibleSourceView=FTClockCoreVisibleSource(label);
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
    UIView *container=FTClockCoreRenderContainer(host);
    CGRect source=FTClockRectInView(host,container);
    const double target=enabled ? FTClockNearestTop(container,source) : DBL_MAX;
    const double freeCeiling=CGRectGetMaxY(FTClockRectInView(container.window,container))+FTClockFit::obstacleGap;
    const BOOL sameContainer=container==self.renderContainer;
    const double nearest=FTClockFit::releaseCeiling(
        enabled && sameContainer && self.obstacleSampleTime>0 ? self.obstacleCeiling : DBL_MAX,
        target,freeCeiling,start-self.obstacleSampleTime);
    self.obstacleCeiling=nearest;
    self.obstacleSampleTime=enabled ? start : 0;
    if (enabled && fmin(target,freeCeiling)-nearest>.20) FTClockTrackMotion();
    NSInteger mode=FTClockStateBool(@"Clock.Rainbow.Enabled",NO) ? 1 :
        (FTClockStateBool(@"Clock.CustomColor.Enabled",NO) ? 2 : 0);
    BOOL safeWhite=mode==0 && FTClockBackboardSafeMode();
    NSString *textForSignature=label.text ?: label.attributedText.string;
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
        self.hasRenderedGlyph=NO; self.complicationLayoutShift=0.0; self.backdropRefreshDeadline=0;
        [container setNeedsLayout];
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
        double natural=0,available=0;
        UIFont *font=FTClockCoreRenderFont(FTClockFontStore.shared,self.previousFont,text,source,nearest,
                                             NULL,NULL,&natural,&available);
        NSString *identity=[NSString stringWithFormat:@"%@|%@|%.2f|%.2f|%.2f|%.2f",
            text,self.previousFont.fontName,FTClockCoreAxisValue(@"weight"),FTClockCoreAxisValue(@"width"),
            FTClockCoreAxisValue(@"height"),FTClockCoreAxisValue(@"softness")];
        if (![identity isEqualToString:self.effectsIdentity]) {
            [self.glyphEffects reset]; self.glyphEffects=nil; self.effectsIdentity=identity;
        }
        if (font) {
            CGRect lineBounds=CGRectZero;
            double advance=0;
            CGPathRef path=FTClockCoreCreateGlyphPath(text,font,&lineBounds,&advance);
            BOOL valid=(path && !CGPathIsEmpty(path));  
            CGSize canvas=CGSizeMake(fmax(ceil(fmax(CGRectGetWidth(lineBounds),advance)+40.0),self.previousLabelFrame.size.width),
                                     fmax(natural,self.previousLabelFrame.size.height));
            canvas.width=fmax(canvas.width,self.renderCanvasSize.width);
            canvas.height=fmax(canvas.height,self.renderCanvasSize.height);
            self.renderCanvasSize=canvas;
            [self applyPath:path valid:valid bounds:lineBounds source:source container:container
                     canvas:canvas available:available mode:mode safeWhite:safeWhite reason:reason visible:visible];
            if (path) CGPathRelease(path);
        } else {
            [self.glyphEffects reset];
            self.glyphEffects=nil;
        }
    }
    self.applying=NO;
    [self reassertNativeTimeHidden];
    self.appliedChanges++;
    double duration=CACurrentMediaTime()-start;
    self.totalApplyTime+=duration; self.peakApplyTime=fmax(self.peakApplyTime,duration);
}

 
- (void)applyPath:(CGPathRef)path valid:(BOOL)valid bounds:(CGRect)lineBounds
          source:(CGRect)source container:(UIView *)container canvas:(CGSize)canvas
     available:(double)available mode:(NSInteger)mode safeWhite:(BOOL)safeWhite
          reason:(NSString *)reason visible:(UIView *)visible {
    CGRect frame=container.bounds;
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
    FTClockRainbowLayers color;
    color.colorOverlayView=self.colorOverlayView; color.colorGradientLayer=self.colorGradientLayer;
    color.colorMaskView=self.colorMaskView; color.colorMaskLayer=self.colorMaskLayer;
    if (mode || safeWhite) {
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
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    [self.glassView.layer removeAllAnimations];
    self.glassView.layer.bounds=(CGRect){CGPointZero,frame.size};
    self.glassView.layer.position=CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame));
    self.pullBlurView.frame=frame;
    if (self.colorOverlayView) {
        if (mode==1) FTClockCoreUpdateRainbow(color,frame);
        else {
            self.colorOverlayView.frame=frame;
            self.colorMaskView.frame=self.colorOverlayView.bounds;
            self.colorMaskLayer.frame=self.colorMaskView.bounds;
            UIColor *solid=safeWhite ? UIColor.whiteColor : FTClockCoreColor(
                FTClockCoreString(@"Clock.CustomColor.Hex",@"#FFFFFF"),UIColor.whiteColor);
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
    }
    self.glyphMaskView.layer.bounds=self.glassView.bounds;
    self.glyphMaskView.layer.position=CGPointMake(CGRectGetMidX(self.glassView.bounds),CGRectGetMidY(self.glassView.bounds));
    self.glyphMaskLayer.frame=self.glyphMaskView.bounds;
    const BOOL effectsEnabled=(mode==0 || mode==2) && !safeWhite;
    if (!valid) {
        self.hasRenderedGlyph=NO;
        self.glyphMaskLayer.path=NULL;
        if (self.colorMaskLayer) self.colorMaskLayer.path=NULL;
        [self.glyphEffects reset];
        self.glyphEffects=nil;
    }
    if (valid) {
        CGPathRef transformed=FTClockCorePositionGlyph(path,lineBounds,source,canvas,available);
        if (effectsEnabled && transformed) {
            if (!self.glyphEffects) self.glyphEffects=[FTClockGlyphEffects new];
            [self.glyphEffects setGlyphPath:transformed];
        } else {
            [self.glyphEffects reset];
            self.glyphEffects=nil;
        }
        self.glyphMaskLayer.path=transformed;
        self.renderedGlyphBottom=CGRectGetMaxY(CGPathGetBoundingBox(transformed));
        self.hasRenderedGlyph=YES;
        [container setNeedsLayout];
        if (self.colorOverlayView) FTClockCoreSetRainbowPath(color,transformed);
        if (FTClockPublishMask(transformed,self.glassView.bounds.size)) {
            // Keep the attached material while masks change quickly. A single
            // refresh after settling is enough to invalidate a cached frame.
            [self.glassView.layer setNeedsDisplay];
            self.backdropRefreshDeadline=CACurrentMediaTime()+.12;
            if (!self.backdropRefreshPending) {
                self.backdropRefreshPending=YES;
                [self flushBackdropRefresh];
            }
        }
        if (transformed) CGPathRelease(transformed);
    }
    // Keep the current surface in place during geometry-only updates.
    if (!self.pullBlurKnown) [self updatePullBlur];
    [CATransaction commit];
    if (![reason isEqualToString:@"motion"]) FTClockTrackMotion();
    BOOL hidden=self.hasRenderedGlyph &&
        ((!FTClockBackboardSafeMode() && (self.pullBlurActive || self.glassView.lgFilterAttached)) ||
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
}
@end
