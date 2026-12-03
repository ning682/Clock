#import "FTClockState.h"
#import "FTRuntime.h"
#import <math.h>
#import <objc/message.h>
#import <float.h>

static BOOL FTClockExactClass(id object, NSString *name) {
    return [NSStringFromClass([object class]) isEqualToString:name];
}
// 0x11c64: recursively include UILabel instances, including the starting view.
static void FTClockCollectLabels(UIView *view, NSMutableArray<UILabel *> *labels) {
    if ([view isKindOfClass:UILabel.class]) [labels addObject:(UILabel *)view];
    for (UIView *subview in view.subviews) FTClockCollectLabels(subview, labels);
}
// 0x11db4: the host itself is excluded from the ancestor check.
static BOOL FTClockWithinLegibility(UILabel *label, UIView *host) {
    for (UIView *view=label.superview; view && view!=host; view=view.superview)
        if (FTClockExactClass(view,@"SBUILegibilityLabel")) return YES;
    return NO;
}
// 0x11e90, CFString at 0x51b68 is ':', score increment at 0x1e260 is 1000.
static BOOL FTClockTimeText(NSString *text) {
    return text.length && [text rangeOfString:@":"].location != NSNotFound &&
        [text rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound;
}
// 0x9ecc..0xa430. Only the original exact-class and selector checks are used.
UILabel *FTClockOriginalSelectSource(UIView *host) {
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
// 0xdd5c: _UIAnimatingLabel uses no separate visibleSourceView.
UIView *FTClockOriginalVisibleSource(UILabel *source) {
    if (!source || FTClockExactClass(source,@"_UIAnimatingLabel")) return nil;
    for (UIView *view=source; view; view=view.superview)
        if (FTClockExactClass(view,@"SBUILegibilityLabel")) return view;
    return source;
}
// 0xe3f4: closest prominent display, otherwise outermost cover sheet, otherwise host.
UIView *FTClockOriginalRenderContainer(UIView *host) {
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
// 0xaa00..0xaf5c: same-window visibility and original size/overlap tests.
static double FTClockNearestTop(UIView *container, CGRect source) {
    CGRect expanded=CGRectInset(source,-24.0,0.0);
    double nearest=DBL_MAX;
    for (UIView *view in FTClockObstacles()) {
        if (!view.window || view.window!=container.window || view.hidden || view.alpha<.01) continue;
        CGRect rect=[view convertRect:view.bounds toView:container];
        double minimum=(FTClockExactClass(view,@"NCNotificationListHeaderTitleView") ||
                        FTClockExactClass(view,@"NCNotificationListSectionRevealHintView")) ? 24.0 : 48.0;
        if (CGRectGetWidth(rect)<180.0 || CGRectGetHeight(rect)<minimum) continue;
        CALayer *present=view.layer.presentationLayer;
        CALayer *target=container.layer.presentationLayer;
        if (present && target) {
            CGRect candidate=[target convertRect:present.bounds fromLayer:present];
            if (!CGRectIsNull(candidate) && !CGRectIsInfinite(candidate) &&
                CGRectGetWidth(candidate)>0.0 && CGRectGetHeight(candidate)>0.0) rect=candidate;
        }
        if (CGRectGetMaxX(rect)<=CGRectGetMinX(expanded) ||
            CGRectGetMinX(rect)>=CGRectGetMaxX(expanded) ||
            CGRectGetMaxY(rect)<=CGRectGetMinY(source)) continue;
        if (CGRectGetMinY(rect)<nearest) nearest=CGRectGetMinY(rect);
    }
    CGRect art=FTClockArtworkRectInView(container);
    if (!CGRectIsNull(art) && CGRectGetWidth(art)>=180.0 && CGRectGetHeight(art)>=48.0 &&
        CGRectGetMaxX(art)>CGRectGetMinX(expanded) && CGRectGetMinX(art)<CGRectGetMaxX(expanded) &&
        CGRectGetMaxY(art)>CGRectGetMinY(source) && CGRectGetMinY(art)<nearest) nearest=CGRectGetMinY(art);
    // 0xafd8 FRINTA, not integer truncation.
    return nearest==DBL_MAX ? nearest : round(nearest);
}

@interface FTClockState ()
- (void)applyPath:(CGPathRef)path valid:(BOOL)valid bounds:(CGRect)lineBounds
          source:(CGRect)source container:(UIView *)container canvas:(CGSize)canvas
     translation:(double)translation mode:(NSInteger)mode safeWhite:(BOOL)safeWhite
          reason:(NSString *)reason visible:(UIView *)visible;
@end

@implementation FTClockState
// 0x92dc.
- (instancetype)init {
    if ((self=[super init])) _sampleStart=CACurrentMediaTime();
    return self;
}
// 0x932c / block 0x9520. Preserve first queued reason and weak ownership.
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
// 0x9b58. Safe mode != Rainbow: DAT_55fb8 is loaded by LGBackboardSafeModeActive.
- (BOOL)nativeTimeNeedsHiding {
    if (!FTClockHostEnabled() || self.applying || !self.host.window ||
        !self.sourceLabel || !self.hasRenderedGlyph || !self.glassView) return NO;
    if (!FTClockBackboardSafeMode() &&
        ((BOOL(*)(id,SEL))objc_msgSend)(self.glassView,sel_registerName("lgFilterAttached"))) return YES;
    return self.colorOverlayView && self.colorMaskLayer.path;
}
// 0x9ce8. Source hidden is not changed; separate visible source is hidden.
- (void)reassertNativeTimeHidden {
    if (![self nativeTimeNeedsHiding]) return;
    if (self.sourceLabel.alpha!=0.0) self.sourceLabel.alpha=0.0;
    UIView *visible=self.visibleSourceView;
    if (visible && visible!=self.sourceLabel) {
        if (!visible.hidden) visible.hidden=YES;
        if (visible.alpha!=0.0) visible.alpha=0.0;
        if (visible.layer.opacity!=0.0f) visible.layer.opacity=0.0f;
    }
}
// 0xe84c: functional path. The original diagnostic logging is omitted here.
- (void)restore {
    if (self.sourceLabel && !self.applying) {
        self.applying=YES;
        if (self.originalFont) self.sourceLabel.font=self.originalFont;
        self.sourceLabel.alpha=self.originalLabelAlpha;
        self.sourceLabel.hidden=self.originalLabelHidden;
        self.applying=NO;
    }
    if (self.visibleSourceView) {
        BOOL previous=self.applying;
        self.applying=YES;
        self.visibleSourceView.hidden=self.originalVisibleSourceHidden;
        self.visibleSourceView.alpha=self.originalVisibleSourceAlpha;
        self.visibleSourceView.layer.opacity=self.originalVisibleSourceLayerOpacity;
        self.applying=previous;
    }
    self.glassView.maskView=nil;
    [self.glassView removeFromSuperview];
    [self.pullBlurView removeFromSuperview];
    [self.colorOverlayView removeFromSuperview];
    self.glassView=nil; self.pullBlurView=nil; self.colorOverlayView=nil;
    self.colorGradientLayer=nil; self.colorMaskView=nil; self.colorMaskLayer=nil;
    self.glyphMaskView=nil; self.glyphMaskLayer=nil; self.renderContainer=nil;
    self.sourceLabel=nil; self.visibleSourceView=nil; self.originalFont=nil;
    self.renderCanvasSize=CGSizeZero; self.hasRenderedGlyph=NO;
    self.complicationLayoutShift=0.0; self.complicationRow=nil;
    [FTClockOriginalRenderContainer(self.host) setNeedsLayout];
    self.lastSignature=nil; self.lastFontDiagnostic=nil;
}

// 0x95c0..0x9b58: the presentation position changes masks, not the glyph path.
- (void)updatePullBlur {
    UIView *container=self.renderContainer;
    UIWindow *window=container.window;
    if (!window || !self.glassView || !self.pullBlurView || !self.sourceLabel) return;
    CGRect rect=[container convertRect:container.bounds toView:window];
    CALayer *present=container.layer.presentationLayer;
    if (present) {
        CGRect candidate=[window.layer convertRect:present.bounds fromLayer:present];
        if (!CGRectIsNull(candidate)) rect=candidate;
    }
    BOOL active=fabs(CGRectGetMinX(rect)-CGRectGetMinX(window.bounds))>.5 ||
                fabs(CGRectGetMinY(rect)-CGRectGetMinY(window.bounds))>.5;
    if (self.pullBlurKnown && self.pullBlurActive==active) return;
    self.pullBlurKnown=YES; self.pullBlurActive=active;
    self.pullBlurView.backgroundColor=active ? [UIColor colorWithRed:1 green:1 blue:1 alpha:76.0/255.0] : UIColor.clearColor;
    if (active) [self.pullBlurView setValue:@0.0 forKey:@"lgBlurRadius"]; // NSNumber 0x52d80 = 0.
    self.glassView.maskView=nil;
    self.pullBlurView.maskView=nil;
    UIView *front=active ? self.pullBlurView : self.glassView;
    front.maskView=self.glyphMaskView;
    self.glassView.hidden=active;
    self.pullBlurView.hidden=!active;
    [container bringSubviewToFront:front];
    if (self.colorOverlayView.superview==container) [container bringSubviewToFront:self.colorOverlayView];
}

// 0x9e34: operational branches; diagnostic formatting/timings are not effects.
- (void)applyReason:(NSString *)reason {
    UIView *host=self.host;
    if (!host.window) return;
    CFTimeInterval start=CACurrentMediaTime();
    UILabel *label=FTClockOriginalSelectSource(host);
    if (label!=self.sourceLabel) {
        [self restore];
        self.sourceLabel=label;
        self.visibleSourceView=FTClockOriginalVisibleSource(label);
        self.originalVisibleSourceAlpha=self.visibleSourceView.alpha;
        self.originalVisibleSourceLayerOpacity=self.visibleSourceView.layer.opacity;
        self.originalVisibleSourceHidden=self.visibleSourceView.hidden;
        UIFont *font=objc_getAssociatedObject(label,&FTClockOriginalFontKey);
        if (!font && ![label.font.fontName containsString:@"SFAdaptiveSoftNumeric"]) {
            font=label.font;
            objc_setAssociatedObject(label,&FTClockOriginalFontKey,font,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        self.originalFont=font ?: label.font;
        self.originalLabelAlpha=label.alpha;
        self.originalLabelHidden=label.hidden;
        self.originalLabelFrame=label.frame;
    }
    if (!label) return;
    UIView *visible=self.visibleSourceView ?: FTClockOriginalVisibleSource(label);
    BOOL enabled=FTClockHostEnabled();
    UIView *container=FTClockOriginalRenderContainer(host);
    CGRect source=[host convertRect:host.bounds toView:container];
    double nearest=FTClockNearestTop(container,source);
    NSInteger mode=FTClockStateBool(@"Clock.Rainbow.Enabled",NO) ? 1 :
        (FTClockStateBool(@"Clock.CustomColor.Enabled",NO) ? 2 : 0);
    BOOL safeWhite=mode==0 && FTClockBackboardSafeMode();
    NSString *textForSignature=label.text ?: label.attributedText.string;
    NSString *signature=[NSString stringWithFormat:@"%d|%d|%@|%.2f|%.1f|%.1f|%.1f|%.1f|%.1f|%.1f|%.1f|%.1f|%.1f|%.1f|%.1f",
        enabled,1,textForSignature,self.originalFont.pointSize,
        FTClockOriginalAxisValue(@"weight"),FTClockOriginalAxisValue(@"width"),
        FTClockOriginalAxisValue(@"height"),FTClockOriginalAxisValue(@"softness"),
        FTClockOriginalNumber(@"Clock.VariableFont.SizeScale",1.25),nearest,0.0,
        CGRectGetMinX(source),CGRectGetMinY(source),CGRectGetWidth(source),CGRectGetHeight(source)];
    signature=[signature stringByAppendingFormat:@"|%ld|%d|%@",(long)mode,safeWhite,
        mode==2 ? FTClockOriginalString(@"Clock.CustomColor.Hex",@"#FFFFFF") : @""];
    if (mode==1) {
        NSArray *colors=@[@"#3DDEFA",@"#4F80FF",@"#AD57FF",@"#FF5CB3",@"#FFBA63"];
        for (NSUInteger i=0;i<5;i++) signature=[signature stringByAppendingFormat:@"|%@",
            FTClockOriginalString([NSString stringWithFormat:@"Clock.Rainbow.Color.%lu",(unsigned long)i],colors[i])];
    }
    BOOL reusable;
    if (!enabled) {
        NSAttributedString *attributed=label.attributedText;
        UIFont *attrFont=attributed.length ? [attributed attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] : nil;
        if (!attrFont && attributed.length) attrFont=[attributed attribute:(__bridge NSString *)kCTFontAttributeName atIndex:0 effectiveRange:NULL];
        reusable=![label.font.fontName containsString:@"SFAdaptiveSoftNumeric"] &&
                 ![attrFont.fontName containsString:@"SFAdaptiveSoftNumeric"];
    } else reusable=self.glassView && ((mode==0 && !safeWhite) || self.colorOverlayView);
    if ([signature isEqualToString:self.lastSignature] && reusable) {
        [self reassertNativeTimeHidden]; self.skippedChanges++; return;
    }
    self.lastSignature=signature;
    self.applying=YES;
    if (!enabled) {
        self.hasRenderedGlyph=NO; self.complicationLayoutShift=0.0;
        [container setNeedsLayout];
        if (self.originalFont) label.font=self.originalFont;
        label.alpha=self.originalLabelAlpha; label.hidden=self.originalLabelHidden;
        visible.hidden=self.originalVisibleSourceHidden; visible.alpha=self.originalVisibleSourceAlpha;
        visible.layer.opacity=self.originalVisibleSourceLayerOpacity;
        self.glassView.maskView=nil;
        [self.glassView removeFromSuperview]; [self.pullBlurView removeFromSuperview]; [self.colorOverlayView removeFromSuperview];
        self.glassView=nil; self.pullBlurView=nil; self.colorOverlayView=nil;
        self.colorGradientLayer=nil; self.colorMaskView=nil; self.colorMaskLayer=nil;
        self.glyphMaskView=nil; self.glyphMaskLayer=nil;
    } else {
        NSString *text=label.text.length ? label.text : label.attributedText.string;
        double height=0,minimum=0,natural=0,available=0;
        UIFont *font=FTClockOriginalRenderFont(FTClockFontStore.shared,self.originalFont,text,source,nearest,
                                             &height,&minimum,&natural,&available);
        if (font) {
            CGRect lineBounds=CGRectZero;
            double advance=0;
            CGPathRef path=FTClockOriginalCreateGlyphPath(text,font,&lineBounds,&advance);
            BOOL valid=(path!=NULL); // 0xc104 clears failure even for empty bounds.
            double translation=(height<=minimum+.5 && nearest!=DBL_MAX)
                ? fmax(ceil(CGRectGetHeight(lineBounds)+24.0)-available,0.0) : 0.0;
            CGSize canvas=CGSizeMake(fmax(ceil(fmax(CGRectGetWidth(lineBounds),advance)+40.0),self.originalLabelFrame.size.width),
                                     fmax(natural,self.originalLabelFrame.size.height));
            canvas.width=fmax(canvas.width,self.renderCanvasSize.width);
            canvas.height=fmax(canvas.height,self.renderCanvasSize.height);
            self.renderCanvasSize=canvas;
            [self applyPath:path valid:valid bounds:lineBounds source:source container:container
                     canvas:canvas translation:translation mode:mode safeWhite:safeWhite reason:reason visible:visible];
            if (path) CGPathRelease(path);
        }
    }
    self.applying=NO;
    [self reassertNativeTimeHidden];
    self.appliedChanges++;
    double duration=CACurrentMediaTime()-start;
    self.totalApplyTime+=duration; self.peakApplyTime=fmax(self.peakApplyTime,duration);
}

// Extracted from 0xc324..0xd4b0 only to keep the original render path reviewable.
- (void)applyPath:(CGPathRef)path valid:(BOOL)valid bounds:(CGRect)lineBounds
          source:(CGRect)source container:(UIView *)container canvas:(CGSize)canvas
     translation:(double)translation mode:(NSInteger)mode safeWhite:(BOOL)safeWhite
          reason:(NSString *)reason visible:(UIView *)visible {
    CGRect frame=container.bounds;
    if (!self.glassView) {
        self.glassView=[[FTClockBackdropView alloc] initWithFrame:frame groupName:nil
            filterType:@"com.ning.sbxclockstandalone.glass.clock"];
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
        FTClockOriginalEnsureRainbow(color,container,frame);
        self.colorOverlayView=color.colorOverlayView; self.colorGradientLayer=color.colorGradientLayer;
        self.colorMaskView=color.colorMaskView; self.colorMaskLayer=color.colorMaskLayer;
    } else {
        [self.colorOverlayView removeFromSuperview];
        self.colorOverlayView=nil; self.colorGradientLayer=nil;
        self.colorMaskView=nil; self.colorMaskLayer=nil;
    }
    self.renderContainer=container;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    [self.glassView.layer removeAllAnimations];
    self.glassView.layer.bounds=(CGRect){CGPointZero,frame.size};
    self.glassView.layer.position=CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame));
    self.pullBlurView.frame=frame;
    if (self.colorOverlayView) {
        if (mode==1) FTClockOriginalUpdateRainbow(color,frame);
        else {
            self.colorOverlayView.frame=frame;
            self.colorMaskView.frame=self.colorOverlayView.bounds;
            self.colorMaskLayer.frame=self.colorMaskView.bounds;
            UIColor *solid=safeWhite ? UIColor.whiteColor : FTClockOriginalColor(
                FTClockOriginalString(@"Clock.CustomColor.Hex",@"#FFFFFF"),UIColor.whiteColor);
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
    if (valid) {
        CGPathRef transformed=FTClockOriginalPositionGlyph(path,lineBounds,source,canvas,translation);
        self.glyphMaskLayer.path=transformed;
        self.renderedGlyphBottom=CGRectGetMaxY(CGPathGetBoundingBox(transformed));
        self.hasRenderedGlyph=YES;
        [container setNeedsLayout];
        if (self.colorOverlayView) FTClockOriginalSetRainbowPath(color,transformed);
        FTClockPublishMask(transformed,self.glassView.bounds.size);
        [self.glassView lgInvalidateFilterContents];
        if (transformed) CGPathRelease(transformed);
    }
    self.glassView.maskView=self.glyphMaskView;
    [CATransaction commit];
    if (![reason isEqualToString:@"motion"]) FTClockTrackMotion();
    BOOL hidden=(!FTClockBackboardSafeMode() && self.glassView.lgFilterAttached) ||
                (self.colorOverlayView && self.colorMaskLayer.path);
    self.sourceLabel.alpha=hidden ? 0.0 : self.originalLabelAlpha;
    self.sourceLabel.hidden=self.originalLabelHidden;
    if (visible && visible!=self.sourceLabel) {
        visible.hidden=hidden ? YES : self.originalVisibleSourceHidden;
        visible.alpha=hidden ? 0.0 : self.originalVisibleSourceAlpha;
        visible.layer.opacity=hidden ? 0.0f : self.originalVisibleSourceLayerOpacity;
    }
    self.pullBlurKnown=NO; [self updatePullBlur];
    [container bringSubviewToFront:self.colorOverlayView ?: self.glassView];
}
@end
