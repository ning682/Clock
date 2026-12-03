#import "FTClockIntegration.h"
#import "FTRuntime.h"
#import <objc/message.h>
#import <notify.h>
#import <sys/sysctl.h>
#import <sys/mman.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <math.h>
#import <string.h>

char FTClockOriginalFontKey;
static char StateKey, VisualAlphaKey, ListPendingKey, ListApplyingKey, ListTimeKey, ListFrameKey, SubtitleFrameKey;
static NSHashTable<FTClockState *> *States;
static NSHashTable<UIView *> *Obstacles;
static NSHashTable<UIView *> *Visuals;
static BOOL BackboardSafe;
static BOOL ComplicationActive;
static double ComplicationShift;
static void TrackObstacle(UIView *view);
static void LegacySubtitle(UIView *host);
static void QueueLegacyList(UIView *view);
static void RefreshHeader(UIView *view);
static void RefreshToggle(UIView *view);
static void Reconcile(void);
static void HideVisual(UIView *view);
static BOOL Exact(id object,NSString *name) { return [NSStringFromClass([object class]) isEqualToString:name]; }
static BOOL Modern(void) { return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion>=16; }
static BOOL PrefBool(NSString *key,BOOL fallback) {
    id value=FTPreference(key,nil); return [value isKindOfClass:NSNumber.class] ? [value boolValue] : fallback;
}
BOOL FTClockHostEnabled(void) { return PrefBool(@"Clock.Enabled",NO); }
BOOL FTClockBackboardSafeMode(void) { return BackboardSafe; }
NSArray<UIView *> *FTClockObstacles(void) { return Obstacles.allObjects; }
static BOOL Host(UIView *view) { return Exact(view,Modern()?@"CSProminentTimeView":@"SBFLockScreenDateView"); }
static UIView *Ancestor(UIView *view,NSString *name) {
    for (;view;view=view.superview) if (Exact(view,name)) return view;
    return nil;
}
static UIView *HostAncestor(UIView *view) {
    for (view=view.superview;view;view=view.superview) if (Host(view)) return view;
    return nil;
}
static UIView *Find(UIView *root,NSString *name) { // original 0x141cc, depth first.
    if (Exact(root,name)) return root;
    for (UIView *view in root.subviews) { UIView *found=Find(view,name); if (found) return found; }
    return nil;
}
static id Get(id obj,const char *name) {
    SEL selector=sel_registerName(name);
    return [obj respondsToSelector:selector] ? ((id(*)(id,SEL))objc_msgSend)(obj,selector) : nil;
}
static FTClockState *State(UIView *host,BOOL create) { // 0x12da8.
    if (!Host(host)) return nil;
    FTClockState *state=objc_getAssociatedObject(host,&StateKey);
    if (!state && create) {
        state=[FTClockState new]; state.host=host; [States addObject:state];
        objc_setAssociatedObject(host,&StateKey,state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}
@interface FTClockMotion : NSObject
@property(nonatomic,strong) CADisplayLink *displayLink;
@property(nonatomic) CFTimeInterval deadline;
+ (instancetype)shared;
- (void)trackMotion;
- (void)tick:(CADisplayLink *)link;
@end
@implementation FTClockMotion
+ (instancetype)shared { static FTClockMotion *motion; static dispatch_once_t once; dispatch_once(&once,^{motion=[self new];}); return motion; }
- (instancetype)init { // 0x8ee4.
    if ((self=[super init])) {
        _displayLink=[CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
        _displayLink.preferredFramesPerSecond=UIScreen.mainScreen.maximumFramesPerSecond;
        _displayLink.paused=YES; [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    } return self;
}
- (void)trackMotion { self.deadline=CACurrentMediaTime()+.3; self.displayLink.preferredFramesPerSecond=120; self.displayLink.paused=NO; }
- (void)tick:(CADisplayLink *)link {
    CFTimeInterval now=CACurrentMediaTime(); BOOL active=NO;
    for (FTClockState *state in States.allObjects) if (state.host.window && state.glassView) {
        [state updatePullBlur]; active|=state.pullBlurActive;
        if (!state.applying) [state applyReason:@"motion"];
    }
    if (self.deadline<=now && !active) link.paused=YES;
}
@end
void FTClockTrackMotion(void) { [FTClockMotion.shared trackMotion]; }
static void TrackObstacle(UIView *view) { if (view) [Obstacles addObject:view]; FTClockTrackMotion(); }
static void HostWindow(UIView *host) {
    FTClockState *state=State(host,FTClockHostEnabled() && host.window);
    if (FTClockHostEnabled() && host.window) [state scheduleApply:@"window"];
    else { [state restore]; objc_setAssociatedObject(host,&StateKey,nil,OBJC_ASSOCIATION_ASSIGN); }
}
static void HostLayout(UIView *host) {
    if (FTClockHostEnabled()) { FTClockState *state=State(host,YES); if (!state.glassView) [state scheduleApply:@"layout"]; FTClockTrackMotion(); }
}
static void HostHide(UIView *host) { if (FTClockHostEnabled() && host.window) [State(host,NO) reassertNativeTimeHidden]; }
// 0x19364: 32-byte guard / magic / version / flag / boot epoch.
static BOOL ReadSafeMode(void) {
    NSData *data=[NSData dataWithContentsOfFile:@FT_CLOCK_GUARD_PATH];
    if (data.length!=32) return NO;
    const uint8_t *b=(const uint8_t *)data.bytes; uint32_t magic,version,flag; int64_t boot;
    memcpy(&magic,b,4); memcpy(&version,b+4,4); memcpy(&boot,b+8,8); memcpy(&flag,b+28,4);
    if (magic!=0x4c47534d || version!=1 || !flag) return NO;
    struct timeval current={}; size_t size=sizeof(current); int name[]={CTL_KERN,KERN_BOOTTIME};
    return sysctl(name,2,&current,&size,NULL,0)==0 && boot==current.tv_sec;
}

static int ArtworkToken=-1;
static BOOL ArtworkRegistered;
static BOOL RegisterArtwork(void) {
    if (!ArtworkRegistered) {
        int token=0;
        if (notify_register_check("com.ning.sbxclockstandalone.glass.lensrect.npartwork",&token)!=0) return NO;
        ArtworkToken=token; ArtworkRegistered=YES;
    }
    return ArtworkToken>=0;
}
static BOOL CoverArtwork(UIView *view) {
    return Ancestor(view,@"MediaRemoteUI.CoverSheetBackgroundView") || Ancestor(view,@"CoverSheetBackgroundView");
}
static uint64_t PackComponent(double value) {
    float normalized=((float)value+.5f)*.5f;
    normalized=fminf(fmaxf(normalized,0.0f),1.0f);
    return (uint64_t)fmaf(normalized,65535.0f,.5f);
}
static void PublishArtwork(UIView *view) { // 0x12434.
    if (!CoverArtwork(view)) return;
    UIWindow *window=view.window;
    UIImageView *image=nil;
    Ivar ivar=class_getInstanceVariable([view class],"_artworkImageView");
    id value=ivar ? object_getIvar(view,ivar) : nil;
    if ([value isKindOfClass:UIImageView.class]) image=value;
    else for (UIView *child in view.subviews.reverseObjectEnumerator)
        if ([child isKindOfClass:UIImageView.class] && !child.hidden &&
            child.contentMode==UIViewContentModeScaleAspectFit && child.layer.cornerRadius>.5 && child.clipsToBounds) {
            image=(UIImageView *)child; break;
        }
    if (!window || !image || image.hidden || image.alpha<=.01 || view.hidden || view.alpha<=.01 ||
        !image.image || !FTClockHostEnabled()) {
        if (RegisterArtwork()) notify_set_state(ArtworkToken,0); return;
    }
    CGRect rect=[image convertRect:image.bounds toView:window];
    CGSize size=window.bounds.size;
    if (size.width<1.0 || size.height<1.0 || !RegisterArtwork()) return;
    uint64_t packed=(PackComponent(CGRectGetMinX(rect)/size.width)<<48) |
        (PackComponent(CGRectGetMinY(rect)/size.height)<<32) |
        (PackComponent(CGRectGetWidth(rect)/size.width)<<16) |
        PackComponent(CGRectGetHeight(rect)/size.height);
    notify_set_state(ArtworkToken,packed);
}
CGRect FTClockArtworkRectInView(UIView *container) {
    UIWindow *window=container.window;
    uint64_t value=0;
    if (!window || !RegisterArtwork() || notify_get_state(ArtworkToken,&value)!=0) return CGRectNull;
    float component[4];
    for (int i=0;i<4;i++) component[i]=fmaf((float)((value>>(48-16*i))&65535)/65535.0f,2.0f,-.5f);
    if (!(component[2]>0 && component[3]>0)) return CGRectNull;
    CGSize size=window.bounds.size;
    CGRect rect=CGRectMake(component[0]*size.width,component[1]*size.height,component[2]*size.width,component[3]*size.height);
    return [container convertRect:rect fromView:nil];
}
static UIFont *AttributedFont(UILabel *label) {
    NSAttributedString *text=label.attributedText;
    if (!text.length) return nil;
    return [text attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] ?:
           [text attribute:(__bridge NSString *)kCTFontAttributeName atIndex:0 effectiveRange:NULL];
}
static BOOL Subtitle(UIView *view) { // 0x14a74.
    if (![view isKindOfClass:UILabel.class]) return NO;
    for (view=view.superview;view;view=view.superview)
        if (Exact(view,@"SBFLockScreenDateSubtitleDateView") || Exact(view,@"CSProminentSubtitleDateView")) return YES;
    return NO;
}
static void CaptureFont(UILabel *label,UIFont *supplied) { // 0x14368.
    UIView *host=HostAncestor(label); if (!host || !FTClockHostEnabled()) return;
    UIFont *font=supplied ?: AttributedFont(label) ?: label.font;
    FTClockState *state=State(host,YES);
    if (!state.applying && font && ![font.fontName containsString:@"SFAdaptiveSoftNumeric"]) {
        state.originalFont=font;
        objc_setAssociatedObject(label,&FTClockOriginalFontKey,font,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
static void TextChanged(UILabel *label) { // 0x14b74.
    UIView *host=HostAncestor(label); if (!host || !FTClockHostEnabled()) return;
    FTClockState *state=State(host,YES);
    if (!state.applying) { CaptureFont(label,nil); [state scheduleApply:@"text"]; }
    else [state scheduleApply:@"text-after-apply"];
}
static CGFloat NativeAlpha(UIView *view,CGFloat alpha) { // 0x1523c.
    if (alpha<=0.0 || !FTClockHostEnabled()) return alpha;
    FTClockState *state=State(HostAncestor(view),NO);
    if ([state nativeTimeNeedsHiding] && (view==state.sourceLabel || view==state.visibleSourceView)) return 0.0;
    return alpha;
}
static BOOL SectionToggle(UIView *view) { return Exact(view,@"NCToggleControl") && Ancestor(view.superview,@"NCNotificationListSectionHeaderView"); }
static BOOL ToggleChild(UIView *view) { // 0x15128: at most five ancestors.
    NSUInteger depth=0;
    for (view=view.superview;view;view=view.superview,depth++) {
        if (Exact(view,@"NCToggleControl")) return SectionToggle(view);
        if (Exact(view,@"NCNotificationListSectionHeaderView") || depth>=4) return NO;
    }
    return NO;
}
static CGFloat VisualAlpha(UIView *view,CGFloat alpha,BOOL affected) { // 0x15368.
    if (affected && PrefBool(@"Clock.HideNotificationCenterVisuals",YES)) {
        if (alpha>.01) { objc_setAssociatedObject(view,&VisualAlphaKey,@(alpha),OBJC_ASSOCIATION_RETAIN_NONATOMIC); [Visuals addObject:view]; }
        return 0.0;
    }
    return alpha;
}
static void HideVisual(UIView *view) { // 0x13ac8.
    if (!view) return;
    NSNumber *saved=objc_getAssociatedObject(view,&VisualAlphaKey);
    if (!PrefBool(@"Clock.HideNotificationCenterVisuals",YES)) {
        if (saved) { view.alpha=saved.doubleValue; objc_setAssociatedObject(view,&VisualAlphaKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); [Visuals removeObject:view]; }
    } else {
        if (!saved) { objc_setAssociatedObject(view,&VisualAlphaKey,@(view.alpha),OBJC_ASSOCIATION_RETAIN_NONATOMIC); [Visuals addObject:view]; }
        if (view.alpha!=0.0) view.alpha=0.0;
    }
}

static UIView *PropertyView(UIView *view,const char *selector,NSString *name) { // 0x13d18.
    id value=Get(view,selector);
    if ([value isKindOfClass:UIView.class]) return value;
    for (UIView *child in view.subviews) if (Exact(child,name)) return child;
    return nil;
}
static void RefreshHeader(UIView *view) { // 0x13030.
    if (!Ancestor(view.superview,@"NCNotificationListSectionHeaderView")) return;
    id title=Get(view,"titleLabel"); if ([title isKindOfClass:UIView.class]) HideVisual(title);
    for (UIView *child in view.subviews)
        if ([child isKindOfClass:UILabel.class] || Exact(child,@"SBUILegibilityLabel")) HideVisual(child);
}
static void RefreshToggle(UIView *view) { // 0x13228.
    if (!SectionToggle(view)) return;
    HideVisual(PropertyView(view,"backgroundMaterialView",@"MTMaterialView"));
    HideVisual(PropertyView(view,"glyphView",@"UIImageView"));
    Class material=NSClassFromString(@"MTMaterialView");
    for (UIView *child in view.subviews)
        if ([child isKindOfClass:UIImageView.class] || [child isKindOfClass:UILabel.class] ||
            (material && [child isKindOfClass:material])) HideVisual(child);
}
static void RefreshSection(UIView *view) { // 0x15734.
    if (!Exact(view,@"NCNotificationListSectionHeaderView")) return;
    RefreshHeader(Get(view,"headerTitleView")); RefreshToggle(Get(view,"clearButton"));
}
static void QueueSection(UIView *view) { // 0x15808/0x15894.
    __weak UIView *weakView=view;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *view=weakView; if (!view.window) return;
        if (Exact(view,@"NCNotificationListSectionHeaderView")) RefreshSection(view);
        else if (Exact(view,@"NCToggleControl")) RefreshToggle(view);
    });
}
static CGRect LegacyListFrame(UIView *view,CGRect frame) { // 0x13670, asm verified.
    if (!view.window || Modern() || !FTClockHostEnabled()) return frame;
    Class list=NSClassFromString(@"NCNotificationListView");
    if (list && [view.superview isKindOfClass:list]) return frame;
    if (!objc_getAssociatedObject(view,&ListFrameKey))
        objc_setAssociatedObject(view,&ListFrameKey,[NSValue valueWithCGRect:frame],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *host=Find(view.window,@"SBFLockScreenDateView");
    if (view.superview && host) {
        CGRect rect=[view.superview convertRect:host.bounds fromView:host];
        double y=CGRectGetMaxY(rect)+28.0;
        double height=frame.size.height-(y-CGRectGetMinY(frame));
        if (height>120.0 && fabs(y-CGRectGetMinY(frame))>.5) { frame.origin.y=y; frame.size.height=height; }
    }
    return frame;
}
static void QueueLegacyList(UIView *view) { // 0x12f28/0x1340c, original 1/15s gate.
    if (!view.window || Modern() || [objc_getAssociatedObject(view,&ListPendingKey) boolValue]) return;
    objc_setAssociatedObject(view,&ListPendingKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_async(dispatch_get_main_queue(), ^{
        objc_setAssociatedObject(view,&ListPendingKey,nil,OBJC_ASSOCIATION_ASSIGN);
        if (!view.window || [objc_getAssociatedObject(view,&ListApplyingKey) boolValue]) return;
        double now=CACurrentMediaTime(),last=[objc_getAssociatedObject(view,&ListTimeKey) doubleValue];
        if (last>0 && now-last<1.0/15.0) return;
        objc_setAssociatedObject(view,&ListTimeKey,@(now),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSValue *saved=objc_getAssociatedObject(view,&ListFrameKey);
        CGRect next=FTClockHostEnabled() ? LegacyListFrame(view,view.frame) : (saved?saved.CGRectValue:view.frame);
        if (!CGRectEqualToRect(next,view.frame)) {
            objc_setAssociatedObject(view,&ListApplyingKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            view.frame=next;
            objc_setAssociatedObject(view,&ListApplyingKey,nil,OBJC_ASSOCIATION_ASSIGN);
        }
    });
}
static void LegacySubtitle(UIView *host) { // 0x13ed4.
    if (!Exact(host,@"SBFLockScreenDateView") || !host.superview) return;
    UIView *subtitle=Find(host,@"SBFLockScreenDateSubtitleDateView");
    if (!subtitle.superview) return;
    NSValue *saved=objc_getAssociatedObject(subtitle,&SubtitleFrameKey);
    if (!saved) {
        saved=[NSValue valueWithCGRect:subtitle.frame];
        objc_setAssociatedObject(subtitle,&SubtitleFrameKey,saved,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!FTClockHostEnabled()) subtitle.frame=saved.CGRectValue;
    else {
        UIView *container=host.superview;
        host.clipsToBounds=NO; host.layer.masksToBounds=NO;
        CGRect source=[container convertRect:host.bounds fromView:host];
        CGRect rect=[container convertRect:subtitle.frame fromView:subtitle.superview];
        rect.origin.x=round(fma(-CGRectGetWidth(rect),.5,CGRectGetMidX(source))); // FRINTA 0x140d4.
        rect.origin.y=round(CGRectGetMinY(source)-CGRectGetHeight(rect)+10.0); // FRINTA 0x14110.
        subtitle.frame=[subtitle.superview convertRect:rect fromView:container];
        [subtitle.superview bringSubviewToFront:subtitle];
    }
}
static void Reconcile(void) { // 0x100bc + 0x1299c.
    BackboardSafe=ReadSafeMode();
    for (UIView *view in Visuals.allObjects) HideVisual(view);
    BOOL enabled=FTClockHostEnabled();
    if (!enabled) for (FTClockState *state in States.allObjects) { UIView *host=state.host; [state restore]; LegacySubtitle(host); }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            NSMutableArray<UIView *> *stack=[NSMutableArray arrayWithObject:window];
            while (stack.count) {
                UIView *view=stack.lastObject; [stack removeLastObject];
                if (Host(view)) { FTClockState *state=State(view,enabled); if (enabled) [state scheduleApply:@"prefs"]; else [state restore]; }
                if (Exact(view,@"NCNotificationListView")) QueueLegacyList(view);
                if (Exact(view,@"NCNotificationListHeaderTitleView")) RefreshHeader(view);
                if (Exact(view,@"NCToggleControl")) RefreshToggle(view);
                [stack addObjectsFromArray:view.subviews];
            }
        }
    }
}
static void SafeModeChanged(CFNotificationCenterRef center,void *observer,CFStringRef name,const void *object,CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{ Reconcile(); });
}

// Every original slot is independent; FTRuntime checks the actual ABI and once.
static void (*OldFont)(id,SEL,id);
static void SetFont(id self,SEL cmd,id font) { OldFont(self,cmd,font); CaptureFont(self,font); }
static void (*OldAnimatingText)(id,SEL,id),(*OldAnimatingAttributed)(id,SEL,id);
static void AnimatingText(id self,SEL cmd,id text) { OldAnimatingText(self,cmd,text); if (!Subtitle(self)) TextChanged(self); }
static void AnimatingAttributed(id self,SEL cmd,id text) { OldAnimatingAttributed(self,cmd,text); if (!Subtitle(self)) TextChanged(self); }
static void (*OldText)(id,SEL,id),(*OldAttributed)(id,SEL,id);
static void LabelText(id self,SEL cmd,id text) {
    OldText(self,cmd,text);
    if (!Subtitle(self) && !Modern() && Ancestor(((UIView *)self).superview,@"SBUILegibilityLabel")) TextChanged(self);
}
static void LabelAttributed(id self,SEL cmd,id text) {
    OldAttributed(self,cmd,text);
    if (!Subtitle(self) && !Modern() && Ancestor(((UIView *)self).superview,@"SBUILegibilityLabel")) TextChanged(self);
}
static void (*OldLabelAlpha)(id,SEL,CGFloat),(*OldLegibilityAlpha)(id,SEL,CGFloat),(*OldImageAlpha)(id,SEL,CGFloat),(*OldMaterialAlpha)(id,SEL,CGFloat);
static void LabelAlpha(id self,SEL cmd,CGFloat alpha) {
    UIView *view=self;
    BOOL affected=(Exact(view.superview,@"NCNotificationListHeaderTitleView") && Ancestor(view.superview.superview,@"NCNotificationListSectionHeaderView")) || ToggleChild(view);
    OldLabelAlpha(self,cmd,NativeAlpha(view,VisualAlpha(view,alpha,affected)));
}
static void LegibilityAlpha(id self,SEL cmd,CGFloat alpha) {
    UIView *view=self;
    BOOL affected=Exact(view,@"SBUILegibilityLabel") && Exact(view.superview,@"NCNotificationListHeaderTitleView") && Ancestor(view.superview.superview,@"NCNotificationListSectionHeaderView");
    OldLegibilityAlpha(self,cmd,NativeAlpha(view,VisualAlpha(view,alpha,affected)));
}
static void ImageAlpha(id self,SEL cmd,CGFloat alpha) { OldImageAlpha(self,cmd,VisualAlpha(self,alpha,ToggleChild(self))); }
static void MaterialAlpha(id self,SEL cmd,CGFloat alpha) { OldMaterialAlpha(self,cmd,VisualAlpha(self,alpha,ToggleChild(self))); }

#define VOID_HOOK(NAME,BODY) static void (*Old##NAME)(id,SEL); \
    static void NAME(id self,SEL cmd) { Old##NAME(self,cmd); BODY; }
VOID_HOOK(ModernWindow,HostWindow(self))
VOID_HOOK(ModernLayout,HostLayout(self); HostHide(self))
VOID_HOOK(UpdateTime,HostLayout(self); HostHide(self))
static void (*OldSetDate)(id,SEL,id);
static void SetDate(id self,SEL cmd,id date) { OldSetDate(self,cmd,date); HostLayout(self); HostHide(self); }
VOID_HOOK(LegacyWindow,if (!Modern()) LegacySubtitle(self); HostWindow(self))
VOID_HOOK(LegacyLayout,if (!Modern()) LegacySubtitle(self); HostLayout(self); if (!Modern()) HostHide(self))
VOID_HOOK(LegacyAlpha,if (!Modern()) HostHide(self))
VOID_HOOK(LegacyLabels,if (!Modern()) HostHide(self))
VOID_HOOK(SubtitleWindow,if (!Modern()) LegacySubtitle(Ancestor(((UIView *)self).superview,@"SBFLockScreenDateView")))
VOID_HOOK(SubtitleLayout,if (!Modern()) LegacySubtitle(Ancestor(((UIView *)self).superview,@"SBFLockScreenDateView")))
VOID_HOOK(PlatterWindow,TrackObstacle(self))
VOID_HOOK(PlatterLayout,TrackObstacle(self))
VOID_HOOK(ShortWindow,if (!Modern()) TrackObstacle(self))
VOID_HOOK(ShortLayout,if (!Modern()) TrackObstacle(self))
VOID_HOOK(LongWindow,if (!Modern()) TrackObstacle(self))
VOID_HOOK(LongLayout,if (!Modern()) TrackObstacle(self))
VOID_HOOK(RevealWindow,if (!Modern()) TrackObstacle(self))
VOID_HOOK(RevealLayout,if (!Modern()) TrackObstacle(self))
VOID_HOOK(HeaderWindow,RefreshHeader(self); TrackObstacle(self))
VOID_HOOK(HeaderLayout,RefreshHeader(self); TrackObstacle(self))
VOID_HOOK(SectionWindow,RefreshSection(self))
VOID_HOOK(SectionLayout,RefreshSection(self))
VOID_HOOK(SectionClear,RefreshSection(self))
VOID_HOOK(ToggleSuperview,RefreshToggle(self))
VOID_HOOK(ToggleWindow,RefreshToggle(self))
VOID_HOOK(ToggleLayout,RefreshToggle(self))
VOID_HOOK(GlyphConfigure,if (Exact(self,@"NCToggleControl")) RefreshToggle(self))
VOID_HOOK(MaterialSuperview,if (ToggleChild(self)) HideVisual(self))
VOID_HOOK(MaterialWindow,if (ToggleChild(self)) HideVisual(self))
VOID_HOOK(ListWindow,QueueLegacyList(self))
VOID_HOOK(ListLayout,QueueLegacyList(self))
VOID_HOOK(ArtworkLayout,PublishArtwork(self))
VOID_HOOK(ArtworkWindow,PublishArtwork(self))
static void (*OldArtworkDealloc)(__unsafe_unretained id,SEL);
static void ArtworkDealloc(__unsafe_unretained id self,SEL cmd) {
    if (CoverArtwork(self) && RegisterArtwork()) notify_set_state(ArtworkToken,0);
    OldArtworkDealloc(self,cmd);
}
static void (*OldSectionTrait)(id,SEL,id),(*OldToggleTrait)(id,SEL,id);
static void SectionTrait(id self,SEL cmd,id trait) { OldSectionTrait(self,cmd,trait); RefreshSection(self); QueueSection(self); }
static void ToggleTrait(id self,SEL cmd,id trait) { OldToggleTrait(self,cmd,trait); RefreshToggle(self); QueueSection(self); }
static void (*OldResetClear)(id,SEL,BOOL);
static void ResetClear(id self,SEL cmd,BOOL animated) { OldResetClear(self,cmd,animated); RefreshSection(self); }
static void (*OldGlyphBackground)(id,SEL,id),(*OldGlyphImage)(id,SEL,id),(*OldToggleStyle)(id,SEL,id);
static void GlyphBackground(id self,SEL cmd,id value) { OldGlyphBackground(self,cmd,value); if (Exact(self,@"NCToggleControl")) RefreshToggle(self); }
static void GlyphImage(id self,SEL cmd,id value) { OldGlyphImage(self,cmd,value); if (Exact(self,@"NCToggleControl")) RefreshToggle(self); }
static void ToggleStyle(id self,SEL cmd,id value) { OldToggleStyle(self,cmd,value); RefreshToggle(self); }
static void (*OldListFrame)(id,SEL,CGRect),(*OldListOffset)(id,SEL,CGPoint);
static void ListFrame(id self,SEL cmd,CGRect frame) {
    if (![objc_getAssociatedObject(self,&ListApplyingKey) boolValue]) frame=LegacyListFrame(self,frame);
    OldListFrame(self,cmd,frame);
}
static void ListOffset(id self,SEL cmd,CGPoint offset) { OldListOffset(self,cmd,offset); FTClockTrackMotion(); }
VOID_HOOK(StructuredWill,if (!Modern()) QueueLegacyList(Find(((UIViewController *)self).view,@"NCNotificationListView")))
VOID_HOOK(StructuredDid,if (!Modern()) QueueLegacyList(Find(((UIViewController *)self).view,@"NCNotificationListView")))
#undef VOID_HOOK

static double (*OldComplicationInstance)(id,SEL),(*OldComplicationClass)(id,SEL);
static double ComplicationInstance(id self,SEL cmd) { return OldComplicationInstance(self,cmd)+(ComplicationActive?ComplicationShift:0.0); }
static double ComplicationClass(id self,SEL cmd) { return OldComplicationClass(self,cmd)+(ComplicationActive?ComplicationShift:0.0); }
static void (*OldDisplayLayout)(id,SEL);
static void DisplayLayout(id self,SEL cmd) { // 0x10b98.
    UIView *display=self;
    FTClockState *state=State(Find(display,@"CSProminentTimeView"),NO);
    UIView *row=Get(display,"complicationRowView");
    double top=row ? CGRectGetMinY([row convertRect:row.bounds toView:display]) : NAN;
    double shift=0.0;
    if (FTClockHostEnabled() && state.hasRenderedGlyph && row.window && !row.hidden && row.alpha>.01 && CGRectGetHeight(row.bounds)>0) {
        if (state.complicationRow==row && fabs(top-state.complicationLastTop)<1.0) top-=state.complicationLayoutShift;
        shift=state.renderedGlyphBottom+12.0-top;
    }
    BOOL previous=ComplicationActive; double previousShift=ComplicationShift;
    ComplicationActive=YES; ComplicationShift=shift;
    OldDisplayLayout(self,cmd);
    double after=row ? CGRectGetMinY([row convertRect:row.bounds toView:display]) : NAN;
    BOOL applied=shift>0 && fabs(after)!=INFINITY && fabs(after-(shift+top))<1.0;
    ComplicationActive=previous; ComplicationShift=previousShift;
    if (state) {
        state.complicationLayoutShift=applied?shift:0.0; state.complicationRow=row;
        state.complicationLastTop=fabs(after)!=INFINITY?after:0.0;
        if (FTClockHostEnabled() && !state.hasRenderedGlyph) [state scheduleApply:@"complication-layout"];
    }
}
static void ClockHook(const char *cls,const char *sel,IMP replacement,IMP *original,const char *type,BOOL meta=NO) {
    if (meta) FTHookClass(cls,sel,replacement,original,type);
    else FTHookInstance(cls,sel,replacement,original,type);
}
#define HOOK(C,S,N,T) ClockHook(C,S,(IMP)N,(IMP *)&Old##N,T)
void FTInstallOriginalClock(void) {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        States=[NSHashTable weakObjectsHashTable]; Obstacles=[NSHashTable weakObjectsHashTable]; Visuals=[NSHashTable weakObjectsHashTable];
        // The original artwork publishing group precedes the SpringBoard gate.
        if (NSClassFromString(@"MRUArtworkView")) {
            HOOK("MRUArtworkView","layoutSubviews",ArtworkLayout,"v@:");
            HOOK("MRUArtworkView","didMoveToWindow",ArtworkWindow,"v@:");
            HOOK("MRUArtworkView","dealloc",ArtworkDealloc,"v@:");
        }
        if (![FTProcess() isEqualToString:@"com.apple.springboard"] && ![FTProcess() isEqualToString:@"SpringBoard"]) return;
        BackboardSafe=ReadSafeMode();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),NULL,SafeModeChanged,
            CFSTR("com.ning.sbxclockstandalone.glass/BackboarddSafeMode"),NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
        ClockHook("CSProminentLayoutController","complicationElementBoundingTopY",(IMP)ComplicationClass,(IMP *)&OldComplicationClass,"d@:",YES);
        (void)FTClockFontStore.shared;
        [NSNotificationCenter.defaultCenter addObserverForName:FTClockBackdropFilterDidAttachNotification object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                for (FTClockState *state in States.allObjects) if (state.glassView==note.object) { [state reassertNativeTimeHidden]; break; }
            }];
        [NSNotificationCenter.defaultCenter addObserverForName:@"FTPreferencesChanged" object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                FTClockBackdropReloadPreferences(); Reconcile();
            }];
        ClockHook("_UIAnimatingLabel","setFont:",(IMP)SetFont,(IMP *)&OldFont,"v@:@");
        ClockHook("_UIAnimatingLabel","setText:",(IMP)AnimatingText,(IMP *)&OldAnimatingText,"v@:@");
        ClockHook("_UIAnimatingLabel","setAttributedText:",(IMP)AnimatingAttributed,(IMP *)&OldAnimatingAttributed,"v@:@");
        ClockHook("UILabel","setAlpha:",(IMP)LabelAlpha,(IMP *)&OldLabelAlpha,"v@:d");
        ClockHook("UILabel","setText:",(IMP)LabelText,(IMP *)&OldText,"v@:@");
        ClockHook("UILabel","setAttributedText:",(IMP)LabelAttributed,(IMP *)&OldAttributed,"v@:@");
        ClockHook("SBUILegibilityLabel","setAlpha:",(IMP)LegibilityAlpha,(IMP *)&OldLegibilityAlpha,"v@:d");
        HOOK("CSProminentTimeView","didMoveToWindow",ModernWindow,"v@:");
        HOOK("CSProminentTimeView","layoutSubviews",ModernLayout,"v@:");
        HOOK("CSProminentTimeView","_updateTimeString",UpdateTime,"v@:");
        HOOK("CSProminentTimeView","setDate:",SetDate,"v@:@");
        HOOK("CSProminentDisplayView","layoutSubviews",DisplayLayout,"v@:");
        HOOK("CSProminentLayoutController","complicationElementBoundingTopY",ComplicationInstance,"d@:");
        HOOK("SBFLockScreenDateView","didMoveToWindow",LegacyWindow,"v@:");
        HOOK("SBFLockScreenDateView","layoutSubviews",LegacyLayout,"v@:");
        HOOK("SBFLockScreenDateView","_updateLabelAlpha",LegacyAlpha,"v@:");
        HOOK("SBFLockScreenDateView","_updateLabels",LegacyLabels,"v@:");
        HOOK("SBFLockScreenDateSubtitleDateView","didMoveToWindow",SubtitleWindow,"v@:");
        HOOK("SBFLockScreenDateSubtitleDateView","layoutSubviews",SubtitleLayout,"v@:");
        HOOK("PLPlatterView","didMoveToWindow",PlatterWindow,"v@:");
        HOOK("PLPlatterView","layoutSubviews",PlatterLayout,"v@:");
        HOOK("NCNotificationShortLookView","didMoveToWindow",ShortWindow,"v@:");
        HOOK("NCNotificationShortLookView","layoutSubviews",ShortLayout,"v@:");
        HOOK("NCNotificationLongLookView","didMoveToWindow",LongWindow,"v@:");
        HOOK("NCNotificationLongLookView","layoutSubviews",LongLayout,"v@:");
        HOOK("NCNotificationListSectionRevealHintView","didMoveToWindow",RevealWindow,"v@:");
        HOOK("NCNotificationListSectionRevealHintView","layoutSubviews",RevealLayout,"v@:");
        HOOK("NCNotificationListHeaderTitleView","didMoveToWindow",HeaderWindow,"v@:");
        HOOK("NCNotificationListHeaderTitleView","layoutSubviews",HeaderLayout,"v@:");
        HOOK("NCNotificationListSectionHeaderView","traitCollectionDidChange:",SectionTrait,"v@:@");
        HOOK("NCNotificationListSectionHeaderView","didMoveToWindow",SectionWindow,"v@:");
        HOOK("NCNotificationListSectionHeaderView","layoutSubviews",SectionLayout,"v@:");
        HOOK("NCNotificationListSectionHeaderView","_configureClearButtonIfNecessary",SectionClear,"v@:");
        HOOK("NCNotificationListSectionHeaderView","resetClearButtonStateAnimated:",ResetClear,"v@:B");
        HOOK("PLGlyphControl","setBackgroundMaterialView:",GlyphBackground,"v@:@");
        HOOK("PLGlyphControl","_configureBackgroundMaterialViewIfNecessary",GlyphConfigure,"v@:");
        HOOK("PLGlyphControl","_configureGlyphViewIfNecessaryWithImage:",GlyphImage,"v@:@");
        HOOK("NCToggleControl","traitCollectionDidChange:",ToggleTrait,"v@:@");
        HOOK("NCToggleControl","didMoveToSuperview",ToggleSuperview,"v@:");
        HOOK("NCToggleControl","didMoveToWindow",ToggleWindow,"v@:");
        HOOK("NCToggleControl","layoutSubviews",ToggleLayout,"v@:");
        HOOK("NCToggleControl","setVisualStyle:",ToggleStyle,"v@:@");
        ClockHook("UIImageView","setAlpha:",(IMP)ImageAlpha,(IMP *)&OldImageAlpha,"v@:d");
        ClockHook("MTMaterialView","setAlpha:",(IMP)MaterialAlpha,(IMP *)&OldMaterialAlpha,"v@:d");
        HOOK("MTMaterialView","didMoveToSuperview",MaterialSuperview,"v@:");
        HOOK("MTMaterialView","didMoveToWindow",MaterialWindow,"v@:");
        HOOK("NCNotificationListView","setFrame:",ListFrame,"v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
        HOOK("NCNotificationListView","setContentOffset:",ListOffset,"v@:{CGPoint=dd}");
        HOOK("NCNotificationListView","didMoveToWindow",ListWindow,"v@:");
        HOOK("NCNotificationListView","layoutSubviews",ListLayout,"v@:");
        HOOK("NCNotificationStructuredListViewController","viewWillLayoutSubviews",StructuredWill,"v@:");
        HOOK("NCNotificationStructuredListViewController","viewDidLayoutSubviews",StructuredDid,"v@:");
        FTLog(@"Clock: original state, text, obstacle and publication hooks installed");
    });
}
#undef HOOK
