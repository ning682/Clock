// Candidate editor integration: no CC18 loading, copying, or cross-process access.
#import "FTClockEditor.h"
#import "FTClockBackdrop.h"
#import "FTClockState.h"
#import "FTClockEditorPreferences.h"
#include "FTClockEditorMath.h"
#import "FTRuntime.h"
#import <objc/message.h>
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <string.h>
#include <initializer_list>

@class FTClockEditorSession;
@class FTClockEditorOverlay;
@interface FTClockCC18ResizeHandle : UIView {
    UIView *_material;
    UIView *_whiteTint;
    UIView *_highlight;
    CAShapeLayer *_mask;
    UIPanGestureRecognizer *_pan;
    BOOL _highlighted;
}
@property(nonatomic,readonly) UIPanGestureRecognizer *pan;
+ (CGRect)frameForModuleBounds:(CGRect)bounds cornerRadius:(double)radius;
+ (UIBezierPath *)_pathWithOrigin:(CGPoint)origin;
- (instancetype)initWithIconCornerRadius:(double)radius;
- (void)animateIn;
- (void)setHighlighted:(BOOL)highlighted;
@end
@interface FTClockEditorWeakSession : NSObject
@property(nonatomic,weak) FTClockEditorSession *session;
@end
@interface FTClockEditorTick : NSObject
@property(nonatomic,weak) FTClockEditorSession *session;
- (void)tick:(CADisplayLink *)link;
@end
@interface FTClockEditorOverlay : UIView
@property(nonatomic,weak) UIView *handle;
@end
@interface FTClockEditorSession : NSObject
@property(nonatomic,weak) UIViewController *root;
@property(nonatomic,weak) id editor;
@property(nonatomic,weak) id look;
@property(nonatomic,weak) UIView *timeContainer;
@property(nonatomic,weak) UIView *timeControllerView;
@property(nonatomic,weak) UIView *host;
@property(nonatomic,strong) FTClockState *state;
@property(nonatomic,strong) UIView *handle;
@property(nonatomic,strong) UIPanGestureRecognizer *pan;
@property(nonatomic,strong) FTClockEditorOverlay *overlay;
@property(nonatomic,strong) CADisplayLink *link;
@property(nonatomic,strong) FTClockEditorTick *ticker;
@property(nonatomic,copy) NSDictionary *originalGeometry;
@property(nonatomic,copy) NSDictionary *draft;
@property(nonatomic,copy) NSDictionary *beganDraft;
@property(nonatomic) CGRect beganBounds;
@property(nonatomic) CGRect lastHostFrame;
@property(nonatomic) CGPoint pendingTranslation;
@property(nonatomic) BOOL pending, dirty, dragging, suspended, ended, refreshing;
@property(nonatomic) BOOL requestInFlight, commitAttempted;
@property(nonatomic) CFTimeInterval lastScan;
@property(nonatomic,strong) NSMutableSet<NSString *> *diagnostics;
- (BOOL)startWithRoot:(UIViewController *)root editor:(id)editor look:(id)look
       timeContainer:(UIView *)container timeView:(UIView *)timeView host:(UIView *)host;
- (void)refresh;
- (void)setPreviewSuspended:(BOOL)suspended;
- (void)didRender;
- (void)resizePan:(UIPanGestureRecognizer *)pan;
- (void)tick:(CADisplayLink *)link;
- (void)consumePendingTranslation;
- (void)finish:(NSString *)reason blockRoot:(BOOL)blockRoot;
- (void)commitObservedAcceptance;
@end

struct FTERequestContext {
    __unsafe_unretained FTClockEditorSession *session;
    FTERequestContext *previous;
    unsigned int actions;
    bool accepted, invalid;
};
using FTEDimensions = FTClockEditorMath::Parameters;
static constexpr double FTEHandleCornerRadius = 22.0;
static constexpr double FTEHandleInset = 13.333333333333334;
static constexpr double FTEHandleOutset = 6.666666666666667;
static constexpr double FTEHandleOriginOffset = 12.333333333333334;
static constexpr double FTEHandleHitSize = 43.66666666666667;
static char FTERootSessionKey, FTEHostStateKey, FTEHostSessionKey;
static char FTEBlockedRootKey, FTEQueuedRootKey, FTEGateGenerationKey;
static NSUInteger FTELogCount, FTEGateGeneration = 1, FTERetryCount;
static BOOL FTEInstallQueued, FTEAcceptanceReady;
static bool FTEBundleQueued;
static NSMutableSet<NSString *> *FTELogKeys, *FTEHooked, *FTEFailed;
static NSHashTable<UIViewController *> *FTERoots;
static NSHashTable<FTClockEditorSession *> *FTESessions;
static thread_local FTERequestContext *FTERequest = nullptr;
static IMP FTEOriginalRequest, FTEOriginalActionInit;
typedef id (*FTEInitFunction)(id __attribute__((ns_consumed)), SEL, bool, id)
    __attribute__((ns_returns_retained));
typedef id (*FTEHandleInitFunction)(id __attribute__((ns_consumed)), SEL, double)
    __attribute__((ns_returns_retained));

// All file-local functions are declared before their first definition.
static BOOL FTEProcessEligible(void);
static void FTELogOnce(FTClockEditorSession *, NSString *, NSString *);
static const char *FTEUnqualifiedType(const char *);
static BOOL FTEEqualType(const char *, const char *);
static BOOL FTEMatches(Method, const char *);
static BOOL FTEHas(id, const char *, const char *, BOOL);
static id FTEObject(id, const char *);
static BOOL FTEBool(id, const char *, BOOL);
static BOOL FTEOwnMethod(Class, SEL);
static BOOL FTEHook(Class, const char *, const char *, IMP, IMP *);
static BOOL FTERectValid(CGRect);
static NSDictionary *FTEStoredGeometry(void);
static NSDictionary *FTEInitialDraft(void);
static FTEDimensions FTEDragDimensions(NSDictionary *, CGRect, CGPoint);
static UIViewController *FTERootForView(UIView *);
static BOOL FTERootABI(UIViewController *);
static BOOL FTEEditorABI(id);
static BOOL FTEEditorScope(UIViewController *, id *, id *, UIView **, UIView **);
static BOOL FTEHasModal(UIViewController *, id);
static UIView *FTEUniqueHost(UIView *, UIView *);
static Class FTELiveCC18HandleClass(void);
static Class FTEHandleClass(void);
static UIView *FTECreateHandle(UIPanGestureRecognizer **);
static void FTEHighlight(UIView *, BOOL);
static void FTEQueueRoot(UIViewController *);
static void FTEUpdateRoot(UIViewController *);
static FTClockEditorSession *FTESessionForEditor(id);
static void FTERequestDismissal(id, SEL, long long);
static id FTEActionInit(id __attribute__((ns_consumed)), SEL, bool, id)
    __attribute__((ns_returns_retained));
static BOOL FTEInstallVoidHook(Class, const char *, NSInteger);
static BOOL FTEInstallBoolHook(Class, const char *, NSInteger);
static BOOL FTEInstallObjectHook(Class, const char *, NSInteger);
static BOOL FTEInstallMoveHook(Class);
static void FTEInstallAvailable(void);
static void FTEScheduleInstall(void);
static void FTERefreshKnownRoots(void);
static void FTEBootstrap(void);

@implementation FTClockEditorWeakSession
@end
@implementation FTClockEditorTick
- (void)tick:(CADisplayLink *)link { [self.session tick:link]; }
@end
@implementation FTClockEditorOverlay
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *handle=self.handle;
    if (self.hidden || self.alpha<.01 || !self.userInteractionEnabled ||
        !handle || handle.hidden || handle.alpha<.01 || handle.superview!=self) return nil;
    CGPoint local=[self convertPoint:point toView:handle];
    if (!CGRectContainsPoint(CGRectInset(handle.bounds,-16.0,-16.0),local)) return nil;
    return [handle hitTest:local withEvent:event];
}
@end

// Exact 1:1 port of CC18's C18ResizeHandle for processes (such as PosterBoard)
// where ControlCenter18.dylib is not injected.
@implementation FTClockCC18ResizeHandle
- (UIPanGestureRecognizer *)pan { return _pan; }
+ (CGRect)frameForModuleBounds:(CGRect)bounds cornerRadius:(double)radius {
    CGFloat side=(CGFloat)(radius+FTEHandleInset);
    return CGRectMake(CGRectGetMaxX(bounds)+(CGFloat)FTEHandleOutset-side,
                      CGRectGetMaxY(bounds)+(CGFloat)FTEHandleOutset-side,
                      side,side);
}
+ (UIBezierPath *)_pathWithOrigin:(CGPoint)origin {
    UIBezierPath *path=[UIBezierPath bezierPath];
    CGFloat ox=origin.x, oy=origin.y;
    [path moveToPoint:CGPointMake(ox+11.5,oy)];
    [path addArcWithCenter:CGPointMake(ox,oy) radius:11.5 startAngle:0.0 endAngle:(CGFloat)M_PI_2 clockwise:YES];
    [path addArcWithCenter:CGPointMake(ox,oy+18.0) radius:6.5 startAngle:(CGFloat)(-M_PI_2) endAngle:(CGFloat)M_PI_2 clockwise:NO];
    [path addArcWithCenter:CGPointMake(ox,oy) radius:24.5 startAngle:(CGFloat)M_PI_2 endAngle:0.0 clockwise:NO];
    [path addArcWithCenter:CGPointMake(ox+18.0,oy) radius:6.5 startAngle:0.0 endAngle:(CGFloat)(-M_PI) clockwise:NO];
    [path closePath];
    return path;
}
- (instancetype)initWithIconCornerRadius:(double)radius {
    CGFloat side=(CGFloat)(radius+FTEHandleInset);
    if (!(self=[super initWithFrame:CGRectMake(0.0,0.0,side,side)])) return nil;
    self.backgroundColor=UIColor.clearColor;
    self.opaque=NO;
    self.clipsToBounds=NO;
    @try {
        Class materialClass=NSClassFromString(@"MTMaterialView");
        NSBundle *bundle=[NSBundle bundleWithIdentifier:@"com.apple.SpringBoardHome"] ?:
            [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/SpringBoardHome.framework"];
        if (materialClass && [materialClass isSubclassOfClass:UIView.class] && bundle &&
            FTEHas((id)materialClass,"materialViewWithRecipeNamed:inBundle:options:initialWeighting:scaleAdjustment:","@@:@@Qd@?",YES)) {
            id created=((id (*)(id,SEL,id,id,unsigned long long,double,id))objc_msgSend)(
                (id)materialClass,
                sel_registerName("materialViewWithRecipeNamed:inBundle:options:initialWeighting:scaleAdjustment:"),
                @"folderLight",bundle,0ULL,1.0,nil);
            if ([created isKindOfClass:UIView.class]) {
                _material=created;
                if (FTEHas(_material,"setGroupNameBase:","v@:@",NO))
                    ((void (*)(id,SEL,id))objc_msgSend)(_material,sel_registerName("setGroupNameBase:"),@"SBIconCloseBox");
            }
        }
    } @catch (__unused NSException *exception) { _material=nil; }
    if (!_material) {
        _material=[[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialLight]];
    }
    _material.frame=self.bounds;
    _material.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    _material.userInteractionEnabled=NO;
    [self addSubview:_material];

    _whiteTint=[[UIView alloc] initWithFrame:self.bounds];
    _whiteTint.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    _whiteTint.backgroundColor=UIColor.whiteColor;
    _whiteTint.alpha=0.42;
    _whiteTint.userInteractionEnabled=NO;
    [self addSubview:_whiteTint];

    _highlight=[[UIView alloc] initWithFrame:self.bounds];
    _highlight.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    _highlight.backgroundColor=UIColor.blackColor;
    _highlight.alpha=0.0;
    _highlight.userInteractionEnabled=NO;
    Class filterClass=NSClassFromString(@"CAFilter");
    if (filterClass && FTEHas((id)filterClass,"filterWithType:","@@:@",YES)) {
        @try {
            id atop=((id (*)(id,SEL,id))objc_msgSend)((id)filterClass,sel_registerName("filterWithType:"),@"sourceAtop");
            if (atop) _highlight.layer.compositingFilter=atop;
        } @catch (__unused NSException *exception) {}
    }
    [self addSubview:_highlight];

    CGFloat origin=(CGFloat)(radius-FTEHandleOriginOffset);
    _mask=[CAShapeLayer layer];
    _mask.fillColor=UIColor.blackColor.CGColor;
    _mask.path=[FTClockCC18ResizeHandle _pathWithOrigin:CGPointMake(origin,origin)].CGPath;
    self.layer.mask=_mask;

    if (filterClass && FTEHas((id)filterClass,"filterWithType:","@@:@",YES)) {
        @try {
            id brightness=((id (*)(id,SEL,id))objc_msgSend)((id)filterClass,sel_registerName("filterWithType:"),@"colorBrightness");
            id saturation=((id (*)(id,SEL,id))objc_msgSend)((id)filterClass,sel_registerName("filterWithType:"),@"colorSaturate");
            if (brightness && saturation) {
                [brightness setValue:@"highlightBrightness" forKey:@"name"];
                [brightness setValue:@0.0 forKey:@"inputAmount"];
                [saturation setValue:@"highlightSaturation" forKey:@"name"];
                [saturation setValue:@1.0 forKey:@"inputAmount"];
                self.layer.filters=@[brightness,saturation];
            }
        } @catch (__unused NSException *exception) {}
    }

    _pan=[[UIPanGestureRecognizer alloc] init];
    _pan.delaysTouchesBegan=NO;
    if (FTEHas(_pan,"_setHysteresis:","v@:d",NO))
        ((void (*)(id,SEL,double))objc_msgSend)(_pan,sel_registerName("_setHysteresis:"),0.0);
    [self addGestureRecognizer:_pan];
    return self;
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGRect hit=CGRectMake(CGRectGetMaxX(self.bounds)-(CGFloat)FTEHandleOutset-22.0,
                          CGRectGetMaxY(self.bounds)-(CGFloat)FTEHandleOutset-22.0,
                          (CGFloat)FTEHandleHitSize,(CGFloat)FTEHandleHitSize);
    return CGRectContainsPoint(hit,point);
}
- (void)animateIn {
    CASpringAnimation *scale=[CASpringAnimation animationWithKeyPath:@"transform.scale"];
    scale.mass=1.0;
    scale.stiffness=168.211;
    scale.damping=22.0484;
    scale.initialVelocity=0.0;
    scale.fromValue=@0.2;
    scale.toValue=@1.0;
    scale.duration=scale.settlingDuration;
    [self.layer addAnimation:scale forKey:@"ftClockHandleIn"];
}
- (void)setHighlighted:(BOOL)highlighted {
    if (_highlighted==highlighted) return;
    _highlighted=highlighted;
    void (^apply)(void)=^{
        self->_highlight.alpha=highlighted ? 0.16 : 0.0;
        @try {
            if (self.layer.filters.count>=2) {
                [self.layer setValue:@(highlighted ? 0.12 : 0.0) forKeyPath:@"filters.highlightBrightness.inputAmount"];
                [self.layer setValue:@(highlighted ? 1.2 : 1.0) forKeyPath:@"filters.highlightSaturation.inputAmount"];
            }
        } @catch (__unused NSException *exception) {}
    };
    if (highlighted) [UIView performWithoutAnimation:apply];
    else [UIView animateWithDuration:0.18 animations:apply];
}
@end

static BOOL FTEProcessEligible(void) {
    return FTIsEditorEligibleProcess();
}

static void FTELogOnce(FTClockEditorSession *session, NSString *key, NSString *message) {
    if (!NSThread.isMainThread || FTELogCount>=128) return;
    NSMutableSet *seen=session ? session.diagnostics : FTELogKeys;
    if (!seen || [seen containsObject:key]) return;
    [seen addObject:key]; ++FTELogCount;
    FTLog(@"Clock editor: %@",message);
}
static const char *FTEUnqualifiedType(const char *type) {
    if (!type) return "";
    while (*type && strchr("rnNoORV",*type)) ++type;
    return type;
}
static BOOL FTEEqualType(const char *a, const char *b) {
    a=FTEUnqualifiedType(a); b=FTEUnqualifiedType(b);
    if ((*a=='B' || *a=='c') && (*b=='B' || *b=='c')) return YES;
    // Blocks are not normalized into arbitrary objects.
    if (*a=='@' && *b=='@') return (a[1]=='?')==(b[1]=='?');
    return strcmp(a,b)==0;
}
static BOOL FTEMatches(Method method, const char *expected) {
    if (!method || !expected) return NO;
    @try {
        NSMethodSignature *a=[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
        NSMethodSignature *b=[NSMethodSignature signatureWithObjCTypes:expected];
        if (!a || !b || a.numberOfArguments!=b.numberOfArguments ||
            !FTEEqualType(a.methodReturnType,b.methodReturnType)) return NO;
        for (NSUInteger i=0;i<a.numberOfArguments;++i)
            if (!FTEEqualType([a getArgumentTypeAtIndex:i],[b getArgumentTypeAtIndex:i])) return NO;
        return YES;
    } @catch (__unused NSException *exception) { return NO; }
}
static BOOL FTEHas(id object, const char *name, const char *type, BOOL classMethod) {
    if (!object) return NO;
    Class cls=classMethod ? (Class)object : object_getClass(object);
    Method method=classMethod ? class_getClassMethod(cls,sel_registerName(name)) :
        class_getInstanceMethod(cls,sel_registerName(name));
    return FTEMatches(method,type);
}
static id FTEObject(id object, const char *selector) {
    if (!FTEHas(object,selector,"@@:",NO)) return nil;
    return ((id (*)(id,SEL))objc_msgSend)(object,sel_registerName(selector));
}
static BOOL FTEBool(id object, const char *selector, BOOL fallback) {
    Method method=object ? class_getInstanceMethod(object_getClass(object),sel_registerName(selector)) : nullptr;
    if (!FTEMatches(method,"B@:")) return fallback;
    NSMethodSignature *sig=[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (*FTEUnqualifiedType(sig.methodReturnType)=='c')
        return ((signed char (*)(id,SEL))objc_msgSend)(object,sel_registerName(selector))!=0;
    return ((bool (*)(id,SEL))objc_msgSend)(object,sel_registerName(selector));
}
static BOOL FTEOwnMethod(Class cls, SEL selector) {
    unsigned int count=0; Method *methods=class_copyMethodList(cls,&count); BOOL found=NO;
    for (unsigned int i=0;i<count;++i) if (method_getName(methods[i])==selector) { found=YES; break; }
    free(methods); return found;
}
static BOOL FTEHook(Class cls, const char *name, const char *type, IMP replacement, IMP *previous) {
    if (!cls) return NO;
    NSString *key=[NSString stringWithFormat:@"%s/%s",class_getName(cls),name];
    if ([FTEHooked containsObject:key]) return YES;
    if ([FTEFailed containsObject:key]) return NO;
    Method method=class_getInstanceMethod(cls,sel_registerName(name));
    if (!FTEMatches(method,type)) {
        [FTEFailed addObject:key]; FTELogOnce(nil,key,@"runtime method ABI rejected; keeping native editor");
        return NO;
    }
    // Pass the actual, untouched runtime encoding to the shared installer.
    BOOL result=FTHookInstance(class_getName(cls),name,replacement,previous,method_getTypeEncoding(method));
    [(result ? FTEHooked : FTEFailed) addObject:key]; return result;
}
static BOOL FTERectValid(CGRect r) {
    return !CGRectIsNull(r) && !CGRectIsInfinite(r) && isfinite(r.origin.x) && isfinite(r.origin.y) &&
        isfinite(r.size.width) && isfinite(r.size.height) && r.size.width>1 && r.size.height>1;
}

static NSDictionary *FTEStoredGeometry(void) {
    return FTStoredGeometryPreferences();
}
static NSDictionary *FTEInitialDraft(void) {
    return @{@"Clock.VariableFont.SizeScale":@(FTNumber(@"Clock.VariableFont.SizeScale",1.25,.8,2)),
        @"Clock.VariableFont.Width":@(FTNumber(@"Clock.VariableFont.Width",100,60,100)),
        @"Clock.VariableFont.Height":@(FTNumber(@"Clock.VariableFont.Height",300,100,500))};
}
// Pure-numeric font-axis solver shared with the parent's independently tested math header.
static FTEDimensions FTEDragDimensions(NSDictionary *draft, CGRect bounds, CGPoint translation) {
    FTEDimensions invalid;
    if (!FTERectValid(bounds) || !draft) return invalid;
    FTEDimensions base;
    base.sizeScale=[draft[@"Clock.VariableFont.SizeScale"] doubleValue];
    base.width=[draft[@"Clock.VariableFont.Width"] doubleValue];
    base.height=[draft[@"Clock.VariableFont.Height"] doubleValue];
    base.valid=true;
    return FTClockEditorMath::dragParameters(base,bounds.size.width,bounds.size.height,translation.x,translation.y);
}
static UIViewController *FTERootForView(UIView *view) {
    Class rootClass=NSClassFromString(@"PREditorRootViewController");
    if (!rootClass || !view) return nil;
    UIView *current=view;
    for (NSUInteger i=0;current && i<96;++i,current=current.superview) {
        UIResponder *responder=current.nextResponder;
        if ([responder isKindOfClass:rootClass]) {
            UIViewController *root=(UIViewController *)responder;
            if (root.isViewLoaded && root.view==current) return root;
        }
    }
    return nil;
}
BOOL FTClockEditorContainsView(UIView *view) {
    if (!NSThread.isMainThread) return NO;
    return FTERootForView(view)!=nil;
}
FTClockState *FTClockEditorStateForHost(UIView *host) {
    if (!NSThread.isMainThread || !host) return nil;
    FTClockEditorWeakSession *box=objc_getAssociatedObject(host,&FTEHostSessionKey);
    FTClockEditorSession *session=box.session;
    if (!session || session.ended || session.suspended || session.host!=host ||
        !session.root.viewIfLoaded.window || !session.state.editorPreview) return nil;
    return objc_getAssociatedObject(host,&FTEHostStateKey)==session.state ? session.state : nil;
}
static BOOL FTERootABI(UIViewController *root) {
    const char *objects[]={"editor","currentLook","timeContainerView","titleReticleView","acceptButton","cancelButton"};
    for (const char *name:objects) if (!FTEHas(root,name,"@@:",NO)) return NO;
    return FTEHas(root,"timeViewControllerForLook:","@@:@",NO) &&
        FTEHas(root,"usesEditingLayout","B@:",NO) && FTEHas(root,"isDisconnected","B@:",NO);
}
static BOOL FTEEditorABI(id editor) {
    return FTEHas(editor,"rootViewController","@@:",NO) &&
        FTEHas(editor,"fontAndColorPickerViewController","@@:",NO) &&
        FTEHas(editor,"isPresentingModalViewController","B@:",NO) &&
        FTEHas(editor,"isCoveredByHostModalPresentation","B@:",NO);
}
static BOOL FTEEditorScope(UIViewController *root, id *editorOut, id *lookOut,
                           UIView **containerOut, UIView **timeViewOut) {
    if (!root.isViewLoaded || !root.view.window) return NO;
    if (!FTERootABI(root)) {
        FTELogOnce(nil,@"scope-root-abi",[NSString stringWithFormat:@"scope rejected: FTERootABI failed for %@",NSStringFromClass(root.class)]);
        return NO;
    }
    if (!FTEBool(root,"usesEditingLayout",NO)) {
        FTELogOnce(nil,@"scope-editing-layout",@"scope rejected: usesEditingLayout=NO");
        return NO;
    }
    if (FTEBool(root,"isDisconnected",YES)) {
        FTELogOnce(nil,@"scope-disconnected",@"scope rejected: isDisconnected=YES");
        return NO;
    }
    id editor=FTEObject(root,"editor"), look=FTEObject(root,"currentLook");
    if (!editor || !look || ![editor isKindOfClass:NSClassFromString(@"PREditor")] ||
        !FTEEditorABI(editor) || FTEObject(editor,"rootViewController")!=root) {
        FTELogOnce(nil,@"scope-editor",[NSString stringWithFormat:@"scope rejected: editor=%@ look=%@ abi=%d rootMatch=%d",
            NSStringFromClass([editor class]),NSStringFromClass([look class]),
            (int)(editor && FTEEditorABI(editor)),(int)(FTEObject(editor,"rootViewController")==root)]);
        return NO;
    }
    id container=FTEObject(root,"timeContainerView");
    if (![container isKindOfClass:UIView.class] || ![container isDescendantOfView:root.view] ||
        [container window]!=root.view.window) {
        FTELogOnce(nil,@"scope-container",[NSString stringWithFormat:@"scope rejected: timeContainerView=%@ inRoot=%d",
            NSStringFromClass([container class]),(int)([container isKindOfClass:UIView.class] && [container isDescendantOfView:root.view])]);
        return NO;
    }
    for (const char *name:{"titleReticleView","acceptButton","cancelButton"}) {
        id witness=FTEObject(root,name);
        if (![witness isKindOfClass:UIView.class] || ![witness isDescendantOfView:root.view]) {
            FTELogOnce(nil,[NSString stringWithFormat:@"scope-witness-%s",name],
                [NSString stringWithFormat:@"scope rejected: witness %s=%@ inRoot=%d",name,
                    NSStringFromClass([witness class]),(int)([witness isKindOfClass:UIView.class] && [witness isDescendantOfView:root.view])]);
            return NO;
        }
    }
    id controller=((id (*)(id,SEL,id))objc_msgSend)(root,sel_registerName("timeViewControllerForLook:"),look);
    if (![controller isKindOfClass:UIViewController.class] || ![(UIViewController *)controller isViewLoaded]) {
        FTELogOnce(nil,@"scope-timevc",[NSString stringWithFormat:@"scope rejected: timeViewControllerForLook=%@ loaded=%d",
            NSStringFromClass([controller class]),(int)([controller isKindOfClass:UIViewController.class] && [(UIViewController *)controller isViewLoaded])]);
        return NO;
    }
    UIView *timeView=[(UIViewController *)controller viewIfLoaded];
    if (!timeView || ![timeView isDescendantOfView:root.view] || timeView.window!=root.view.window) {
        FTELogOnce(nil,@"scope-timeview",[NSString stringWithFormat:@"scope rejected: timeView=%@ inRoot=%d winMatch=%d",
            NSStringFromClass([timeView class]),(int)(timeView && [timeView isDescendantOfView:root.view]),
            (int)(timeView && timeView.window==root.view.window)]);
        return NO;
    }
    if (editorOut) *editorOut=editor; if (lookOut) *lookOut=look;
    if (containerOut) *containerOut=container; if (timeViewOut) *timeViewOut=timeView;
    return YES;
}
static BOOL FTEHasModal(UIViewController *root, id editor) {
    if (FTEBool(editor,"isPresentingModalViewController",YES)) {
        FTELogOnce(nil,@"modal-presenting",@"modal gate: isPresentingModalViewController=YES");
        return YES;
    }
    if (FTEBool(editor,"isCoveredByHostModalPresentation",YES)) {
        FTELogOnce(nil,@"modal-covered",@"modal gate: isCoveredByHostModalPresentation=YES");
        return YES;
    }
    UIViewController *controller=root;
    for (NSUInteger i=0;controller && i<24;++i,controller=controller.parentViewController)
        if (controller.presentedViewController) {
            FTELogOnce(nil,@"modal-vc",[NSString stringWithFormat:@"modal gate: presentedViewController=%@",
                NSStringFromClass(controller.presentedViewController.class)]);
            return YES;
        }
    id picker=FTEObject(editor,"fontAndColorPickerViewController");
    if ([picker isKindOfClass:UIViewController.class]) {
        UIViewController *vc=(UIViewController *)picker;
        if (vc.presentingViewController || vc.viewIfLoaded.window) {
            FTELogOnce(nil,@"modal-picker",@"modal gate: fontAndColorPickerViewController active");
            return YES;
        }
    }
    return NO;
}
static UIView *FTEUniqueHost(UIView *timeView, UIView *container) {
    Class cls=NSClassFromString(@"CSProminentTimeView");
    if (!cls) {
        FTELogOnce(nil,@"host-noclass",@"FTEUniqueHost: CSProminentTimeView class unavailable");
        return nil;
    }
    NSMutableArray<UIView *> *stack=[NSMutableArray arrayWithObject:timeView]; UIView *found=nil;
    NSUInteger visited=0, inTimeView=0, inBoth=0;
    while (stack.count && visited++<384) {
        UIView *view=stack.lastObject; [stack removeLastObject];
        if ([view isKindOfClass:cls]) {
            ++inTimeView;
            if ([view isDescendantOfView:container]) {
                ++inBoth;
                if (found) found=nil;
                else if (inBoth==1) found=view;
            }
        }
        [stack addObjectsFromArray:view.subviews];
    }
    if (stack.count || inBoth!=1 || !found) {
        FTELogOnce(nil,@"host-detail",[NSString stringWithFormat:@"FTEUniqueHost failed: timeView=%@ container=%@ inTimeView=%lu inBoth=%lu visited=%lu overflow=%d",
            NSStringFromClass(timeView.class),NSStringFromClass(container.class),
            (unsigned long)inTimeView,(unsigned long)inBoth,(unsigned long)visited,(int)(stack.count>0)]);
        return nil;
    }
    return found;
}

static Class FTELiveCC18HandleClass(void) {
    Class cls=NSClassFromString(@"C18ResizeHandle");
    const char *image=cls ? class_getImageName(cls) : nullptr;
    NSString *path=image ? [NSString stringWithUTF8String:image] : nil;
    if (!cls || ![cls isSubclassOfClass:UIView.class] ||
        ![path.lastPathComponent isEqualToString:@"ControlCenter18.dylib"]) {
        return Nil;
    }
    struct Check { const char *selector, *type; bool meta; };
    const Check checks[]={
        {"initWithIconCornerRadius:","@@:d",false}, {"pan","@@:",false},
        {"animateIn","v@:",false}, {"setHighlighted:","v@:B",false},
        {"frameForModuleBounds:cornerRadius:","{CGRect={CGPoint=dd}{CGSize=dd}}@:{CGRect={CGPoint=dd}{CGSize=dd}}d",true}};
    for (const Check &check:checks) {
        Method method=check.meta ? class_getClassMethod(cls,sel_registerName(check.selector)) :
            class_getInstanceMethod(cls,sel_registerName(check.selector));
        if (!FTEMatches(method,check.type)) {
            FTELogOnce(nil,@"cc18-abi",@"CC18 handle runtime ABI mismatch; using local CC18 port"); return Nil;
        }
    }
    Class material=NSClassFromString(@"MTMaterialView"), filter=NSClassFromString(@"CAFilter");
    NSBundle *bundle=[NSBundle bundleWithIdentifier:@"com.apple.SpringBoardHome"];
    Ivar ivar=class_getInstanceVariable(cls,"_material");
    const char *ivarType=ivar ? ivar_getTypeEncoding(ivar) : nullptr;
    if (!material || !filter || ![material isSubclassOfClass:UIView.class] ||
        !FTEHas((id)filter,"filterWithType:","@@:@",YES) ||
        !FTEHas((id)material,"materialViewWithRecipeNamed:inBundle:options:initialWeighting:scaleAdjustment:","@@:@@Qd@?",YES) ||
        !bundle.bundlePath.length || !ivar || !ivarType || *FTEUnqualifiedType(ivarType)!='@' ||
        ivar_getOffset(ivar)<0 || (size_t)ivar_getOffset(ivar)+sizeof(id)>class_getInstanceSize(cls)) {
        FTELogOnce(nil,@"cc18-material",@"CC18 live dependency incomplete; using local CC18 port");
        return Nil;
    }
    return cls;
}
static Class FTEHandleClass(void) {
    return FTELiveCC18HandleClass() ?: FTClockCC18ResizeHandle.class;
}
static UIView *FTECreateHandle(UIPanGestureRecognizer **panOut) {
    Class live=FTELiveCC18HandleClass();
    if (live) {
        @try {
            // Prefer a fresh instance of ControlCenter18's live class when loaded in-process.
            id allocated=[(id)live alloc];
            UIView *handle=((FTEHandleInitFunction)objc_msgSend)(allocated,sel_registerName("initWithIconCornerRadius:"),FTEHandleCornerRadius);
            if (handle && object_getClass(handle)==live && !handle.superview) {
                id material=object_getIvar(handle,class_getInstanceVariable(live,"_material"));
                id pan=FTEObject(handle,"pan");
                if (material && [material isKindOfClass:NSClassFromString(@"MTMaterialView")] &&
                    [pan isKindOfClass:UIPanGestureRecognizer.class] && [(UIPanGestureRecognizer *)pan view]==handle) {
                    if (panOut) *panOut=pan;
                    return handle;
                }
            }
        } @catch (__unused NSException *exception) {
            FTELogOnce(nil,@"cc18-init-exception",@"Live CC18 handle init failed; falling back to local CC18 port");
        }
    }
    @try {
        FTClockCC18ResizeHandle *handle=[[FTClockCC18ResizeHandle alloc] initWithIconCornerRadius:FTEHandleCornerRadius];
        if (!handle || !handle.pan || handle.pan.view!=handle) return nil;
        if (panOut) *panOut=handle.pan;
        return handle;
    } @catch (__unused NSException *exception) {
        FTELogOnce(nil,@"cc18-port-exception",@"Local CC18 handle port init failed; native editor retained");
        return nil;
    }
}
static void FTEHighlight(UIView *handle, BOOL value) {
    if (!handle) return;
    Method method=class_getInstanceMethod(object_getClass(handle),sel_registerName("setHighlighted:"));
    if (!FTEMatches(method,"v@:B")) return;
    NSMethodSignature *sig=[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (*FTEUnqualifiedType([sig getArgumentTypeAtIndex:2])=='c')
        ((void (*)(id,SEL,signed char))objc_msgSend)(handle,sel_registerName("setHighlighted:"),(signed char)value);
    else ((void (*)(id,SEL,bool))objc_msgSend)(handle,sel_registerName("setHighlighted:"),(bool)value);
}

@implementation FTClockEditorSession
- (BOOL)startWithRoot:(UIViewController *)root editor:(id)editor look:(id)look
       timeContainer:(UIView *)container timeView:(UIView *)timeView host:(UIView *)host {
    self.diagnostics=[NSMutableSet set];
    self.root=root; self.editor=editor; self.look=look; self.timeContainer=container;
    self.timeControllerView=timeView; self.host=host; self.lastScan=CACurrentMediaTime();
    UIPanGestureRecognizer *pan=nil;
    self.handle=FTECreateHandle(&pan); self.pan=pan;
    if (!self.handle || !pan || !host.window || FTERootForView(host)!=root) return NO;
    self.originalGeometry=FTEStoredGeometry(); self.draft=FTEInitialDraft();
    self.overlay=[[FTClockEditorOverlay alloc] initWithFrame:root.view.bounds];
    self.overlay.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    self.overlay.backgroundColor=UIColor.clearColor; self.overlay.opaque=NO; self.overlay.clipsToBounds=NO;
    self.overlay.hidden=YES; self.overlay.handle=self.handle;
    [self.overlay addSubview:self.handle]; [root.view addSubview:self.overlay];
    [pan addTarget:self action:@selector(resizePan:)];
    self.state=[FTClockState new]; self.state.editorPreview=YES;
    self.state.editorPreferences=self.draft; self.state.editorContainer=root.view; self.state.host=host;
    __weak FTClockEditorSession *weakSelf=self;
    self.state.editorDidRender=^{ [weakSelf didRender]; };
    FTClockEditorWeakSession *box=[FTClockEditorWeakSession new]; box.session=self;
    objc_setAssociatedObject(host,&FTEHostSessionKey,box,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(host,&FTEHostStateKey,self.state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    self.ticker=[FTClockEditorTick new]; self.ticker.session=self;
    self.link=[CADisplayLink displayLinkWithTarget:self.ticker selector:@selector(tick:)];
    self.link.preferredFramesPerSecond=10;
    [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [FTESessions addObject:self]; self.dirty=YES;
    return YES;
}
- (void)refresh {
    if (self.ended || self.refreshing || self.requestInFlight) return;
    self.refreshing=YES;
    @try {
        UIViewController *root=self.root;
        if (!root || FTEBool(root,"isDisconnected",YES)) { [self finish:@"root disconnected" blockRoot:YES]; return; }
        if (!root.viewIfLoaded.window) { [self setPreviewSuspended:YES]; return; }
        id editor=nil,look=nil; UIView *container=nil,*timeView=nil;
        if (!FTEEditorScope(root,&editor,&look,&container,&timeView) || editor!=self.editor ||
            look!=self.look || container!=self.timeContainer || timeView!=self.timeControllerView ||
            !self.host || FTERootForView(self.host)!=root || ![self.host isDescendantOfView:container] ||
            ![self.host isDescendantOfView:timeView]) {
            [self finish:@"editor/look/time scope changed; draft discarded" blockRoot:NO]; return;
        }
        if (CACurrentMediaTime()-self.lastScan>.5) {
            self.lastScan=CACurrentMediaTime();
            if (FTEUniqueHost(timeView,container)!=self.host) {
                [self finish:@"time host is no longer unique" blockRoot:YES]; return;
            }
        }
        [self setPreviewSuspended:FTEHasModal(root,editor)];
        if (!self.suspended) {
            self.overlay.frame=root.view.bounds;
            [self.state reassertNativeTimeHidden];
            [self didRender];
        }
    } @finally { self.refreshing=NO; }
}
- (void)setPreviewSuspended:(BOOL)value {
    if (self.ended || self.suspended==value) return;
    self.suspended=value;
    if (value) {
        if (self.dragging && self.beganDraft) self.draft=self.beganDraft;
        self.dragging=NO; self.pending=NO; self.dirty=NO;
        self.overlay.hidden=YES; FTEHighlight(self.handle,NO);
        // A queued State.scheduleApply cannot resurrect a suspended preview.
        [self.state restore]; self.state.host=nil; self.state.editorContainer=nil;
        self.link.preferredFramesPerSecond=10;
    } else {
        self.state.host=self.host; self.state.editorContainer=self.root.viewIfLoaded;
        self.state.editorPreferences=self.draft; self.state.lastSignature=nil; self.dirty=YES;
    }
}
- (void)didRender {
    if (self.ended || self.suspended || self.requestInFlight) return;
    UIViewController *root=self.root;
    CGRect bounds=self.state.renderedGlyphBounds;
    if (!root.viewIfLoaded.window || self.state.editorContainer!=root.view ||
        !self.state.hasRenderedGlyph || ![self.state nativeTimeNeedsHiding] || !FTERectValid(bounds)) {
        self.overlay.hidden=YES;
        FTELogOnce(self,@"didrender-pending",[NSString stringWithFormat:@"didRender waiting: hasGlyph=%d needsHide=%d boundsValid=%d",
            (int)self.state.hasRenderedGlyph,(int)[self.state nativeTimeNeedsHiding],(int)FTERectValid(bounds)]);
        return;
    }
    @try {
        CGRect target=CGRectInset(bounds,-8.0,-8.0);
        CGRect safe=CGRectInset(root.view.bounds,10.0,10.0);
        if (FTERectValid(safe)) {
            CGFloat maxX=fmin(CGRectGetMaxX(target),CGRectGetMaxX(safe));
            CGFloat maxY=fmin(CGRectGetMaxY(target),CGRectGetMaxY(safe));
            CGFloat minX=fmin(CGRectGetMinX(target),maxX-24.0);
            CGFloat minY=fmin(CGRectGetMinY(target),maxY-24.0);
            target=CGRectMake(minX,minY,fmax(maxX-minX,24.0),fmax(maxY-minY,24.0));
        }
        Class cls=object_getClass(self.handle);
        CGRect frame=((CGRect (*)(id,SEL,CGRect,double))objc_msgSend)((id)cls,
            sel_registerName("frameForModuleBounds:cornerRadius:"),target,FTEHandleCornerRadius);
        if (!FTERectValid(frame) || !CGRectIntersectsRect(frame,root.view.bounds)) {
            self.overlay.hidden=YES; FTELogOnce(self,@"frame",@"CC18 handle frame invalid; no synthetic replacement"); return;
        }
        self.handle.frame=frame; // No transform, zoom, or copied path.
        BOOL wasHidden=self.overlay.hidden; self.overlay.hidden=NO;
        if (self.overlay.superview==root.view) [root.view bringSubviewToFront:self.overlay];
        if (wasHidden) {
            FTELogOnce(self,@"handle-shown",[NSString stringWithFormat:@"handle shown cls=%@ frame=%@ glyphBounds=%@",
                NSStringFromClass(cls),NSStringFromCGRect(frame),NSStringFromCGRect(bounds)]);
            ((void (*)(id,SEL))objc_msgSend)(self.handle,sel_registerName("animateIn"));
        }
    } @catch (__unused NSException *exception) { [self finish:@"CC18 frame/animation failed" blockRoot:YES]; }
}
- (void)resizePan:(UIPanGestureRecognizer *)pan {
    if (self.ended || self.suspended || self.requestInFlight || pan!=self.pan || pan.view!=self.handle) return;
    [self refresh];
    if (self.ended || self.suspended || self.overlay.hidden) return;
    UIGestureRecognizerState phase=pan.state;
    if (phase==UIGestureRecognizerStateBegan) {
        if (self.pending || !FTERectValid(self.state.renderedGlyphBounds)) return;
        self.beganDraft=[self.draft copy]; self.beganBounds=self.state.renderedGlyphBounds;
        self.dragging=YES; self.pendingTranslation=CGPointZero;
        self.link.preferredFramesPerSecond=60; FTEHighlight(self.handle,YES);
    } else if ((phase==UIGestureRecognizerStateChanged || phase==UIGestureRecognizerStateEnded) && self.dragging) {
        // Never reset translation or use the moving handle as the coordinate space.
        self.pendingTranslation=[pan translationInView:self.root.viewIfLoaded]; self.pending=YES;
        if (phase==UIGestureRecognizerStateEnded) {
            self.dragging=NO; FTEHighlight(self.handle,NO);
        }
    } else if ((phase==UIGestureRecognizerStateCancelled || phase==UIGestureRecognizerStateFailed) && self.dragging) {
        self.draft=self.beganDraft; self.pending=NO; self.dragging=NO; self.dirty=YES;
        self.link.preferredFramesPerSecond=60; FTEHighlight(self.handle,NO);
    }
}
- (void)consumePendingTranslation {
    if (!self.pending || !self.beganDraft) return;
    self.pending=NO;
    FTEDimensions next=FTEDragDimensions(self.beganDraft,self.beganBounds,self.pendingTranslation);
    if (!next.valid) return;
    NSDictionary *draft=@{@"Clock.VariableFont.SizeScale":@(next.sizeScale),
        @"Clock.VariableFont.Width":@(next.width),@"Clock.VariableFont.Height":@(next.height)};
    if (![draft isEqualToDictionary:self.draft]) { self.draft=draft; self.dirty=YES; }
}
- (void)tick:(CADisplayLink *)link {
    if (self.ended || self.requestInFlight) return;
    @try {
        if (!FTClockHostEnabled()) { [self finish:@"Clock disabled" blockRoot:YES]; return; }
        [self refresh];
        if (self.ended || self.suspended) return;
        [self consumePendingTranslation];
        if (!self.state.hasRenderedGlyph) {
            self.dirty=YES;
        } else if (self.host && self.root.viewIfLoaded) {
            CGRect hostFrame=[self.host convertRect:self.host.bounds toView:self.root.viewIfLoaded];
            if (FTERectValid(hostFrame) &&
                (!FTERectValid(self.lastHostFrame) ||
                 fabs(CGRectGetMinX(hostFrame)-CGRectGetMinX(self.lastHostFrame))>0.5 ||
                 fabs(CGRectGetMinY(hostFrame)-CGRectGetMinY(self.lastHostFrame))>0.5 ||
                 fabs(CGRectGetWidth(hostFrame)-CGRectGetWidth(self.lastHostFrame))>0.5 ||
                 fabs(CGRectGetHeight(hostFrame)-CGRectGetHeight(self.lastHostFrame))>0.5)) {
                self.lastHostFrame=hostFrame;
                self.dirty=YES;
            }
        }
        if (self.dirty) {
            self.dirty=NO; self.state.editorPreferences=self.draft;
            [self.state applyReason:@"editor.frame"]; // One complete pipeline apply per display frame.
        }
        if (!self.dragging && !self.pending) link.preferredFramesPerSecond=10;
    } @catch (__unused NSException *exception) { [self finish:@"preview failed; native time restored" blockRoot:YES]; }
}
- (void)finish:(NSString *)reason blockRoot:(BOOL)blockRoot {
    if (self.ended) return;
    self.ended=YES; self.pending=NO; self.dragging=NO; self.dirty=NO;
    [self.link invalidate]; self.link=nil; self.ticker.session=nil; self.ticker=nil;
    [self.pan removeTarget:self action:@selector(resizePan:)];
    self.overlay.hidden=YES; self.overlay.handle=nil; [self.overlay removeFromSuperview];
    self.overlay=nil; self.handle=nil; self.pan=nil;
    self.state.editorDidRender=nil;
    [self.state restore]; self.state.host=nil; self.state.editorContainer=nil; self.state.editorPreferences=nil;
    UIView *host=self.host;
    FTClockEditorWeakSession *box=objc_getAssociatedObject(host,&FTEHostSessionKey);
    if (box.session==self) {
        objc_setAssociatedObject(host,&FTEHostSessionKey,nil,OBJC_ASSOCIATION_ASSIGN);
        if (objc_getAssociatedObject(host,&FTEHostStateKey)==self.state)
            objc_setAssociatedObject(host,&FTEHostStateKey,nil,OBJC_ASSOCIATION_ASSIGN);
    }
    UIViewController *root=self.root;
    if (root && blockRoot) objc_setAssociatedObject(root,&FTEBlockedRootKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (objc_getAssociatedObject(root,&FTERootSessionKey)==self)
        objc_setAssociatedObject(root,&FTERootSessionKey,nil,OBJC_ASSOCIATION_ASSIGN);
    [FTESessions removeObject:self];
    FTELogOnce(self,@"finished",reason);
}
- (void)commitObservedAcceptance {
    if (self.ended || self.commitAttempted) return;
    self.commitAttempted=YES;
    [self consumePendingTranslation];
    id editor=nil,look=nil; UIView *container=nil,*timeView=nil;
    if (!FTEEditorScope(self.root,&editor,&look,&container,&timeView) || editor!=self.editor ||
        look!=self.look || container!=self.timeContainer || timeView!=self.timeControllerView ||
        FTEUniqueHost(timeView,container)!=self.host ||
        ![FTEStoredGeometry() isEqualToDictionary:self.originalGeometry]) {
        [self finish:@"acceptance scope/preference conflict; draft discarded" blockRoot:YES]; return;
    }
    NSDictionary *dimensions=[self.draft copy];
    // Tear down first: our Darwin refresh must not be mistaken for an external edit.
    [self finish:@"accepted request observed (not proof of wallpaper disk save)" blockRoot:YES];
    if (!FTClockSaveEditorDimensions(dimensions))
        FTELogOnce(self,@"save-failed",@"Clock dimensions save failed; wallpaper persistence is not observed");
}
- (void)dealloc {
    [_link invalidate]; [_pan removeTarget:self action:@selector(resizePan:)];
    _state.editorDidRender=nil;
    [_state restore]; _state.host=nil; _state.editorContainer=nil;
    [_overlay removeFromSuperview];
}
@end

static void FTEQueueRoot(UIViewController *root) {
    if (!root || objc_getAssociatedObject(root,&FTEQueuedRootKey)) return;
    [FTERoots addObject:root];
    objc_setAssociatedObject(root,&FTEQueuedRootKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIViewController *weakRoot=root;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *live=weakRoot;
        if (!live) return;
        objc_setAssociatedObject(live,&FTEQueuedRootKey,nil,OBJC_ASSOCIATION_ASSIGN);
        @try { FTEUpdateRoot(live); }
        @catch (__unused NSException *exception) {
            FTClockEditorSession *session=objc_getAssociatedObject(live,&FTERootSessionKey);
            [session finish:@"editor inspection failed" blockRoot:YES];
            FTELogOnce(nil,@"inspection-exception",@"editor inspection exception; native editor retained");
        }
    });
}
static void FTEUpdateRoot(UIViewController *root) {
    if (!NSThread.isMainThread || !root) return;
    FTClockEditorSession *session=objc_getAssociatedObject(root,&FTERootSessionKey);
    if (session) { [session refresh]; return; }
    if (!FTEAcceptanceReady) {
        FTELogOnce(nil,@"gate-acceptance",@"FTEUpdateRoot skipped: acceptance hooks not ready");
        return;
    }
    if (objc_getAssociatedObject(root,&FTEBlockedRootKey)) return;
    if (!FTClockHostEnabled()) {
        FTELogOnce(nil,@"gate-disabled",@"FTEUpdateRoot skipped: Clock.Enabled=NO");
        return;
    }
    id editor=nil,look=nil; UIView *container=nil,*timeView=nil;
    if (!FTEEditorScope(root,&editor,&look,&container,&timeView) || FTEHasModal(root,editor)) return;
    NSNumber *generation=objc_getAssociatedObject(root,&FTEGateGenerationKey);
    if (generation.unsignedIntegerValue==FTEGateGeneration) return;
    if (!FTEHandleClass()) {
        objc_setAssociatedObject(root,&FTEGateGenerationKey,@(FTEGateGeneration),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    UIView *host=FTEUniqueHost(timeView,container);
    if (!host) {
        FTELogOnce(nil,@"unique-host",@"current-look timeContainer has no unique local CSProminentTimeView; native editor retained");
        return;
    }
    session=[FTClockEditorSession new];
    @try {
        if (![session startWithRoot:root editor:editor look:look timeContainer:container timeView:timeView host:host]) {
            [session finish:@"owned CC18 handle/session unavailable" blockRoot:NO]; return;
        }
        objc_setAssociatedObject(root,&FTERootSessionKey,session,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        FTELogOnce(session,@"started",@"local current-look candidate session started; no preferences written");
    } @catch (__unused NSException *exception) { [session finish:@"session initialization failed" blockRoot:YES]; }
}
static FTClockEditorSession *FTESessionForEditor(id editor) {
    id root=FTEObject(editor,"rootViewController");
    if (![root isKindOfClass:NSClassFromString(@"PREditorRootViewController")]) return nil;
    FTClockEditorSession *session=objc_getAssociatedObject(root,&FTERootSessionKey);
    return session.editor==editor && !session.ended ? session : nil;
}

static void FTERequestDismissal(id editor, SEL selector, long long action) {
    // Context never crosses threads, editors, asynchronous dispatch, or nested requests.
    FTClockEditorSession *session=NSThread.isMainThread ? FTESessionForEditor(editor) : nil;
    BOOL owner=session && !session.requestInFlight;
    if (session && !owner && FTERequest) FTERequest->invalid=true;
    FTERequestContext context={owner ? session : nil,FTERequest,0,false,false};
    FTERequest=&context;
    if (owner) session.requestInFlight=YES;
    BOOL returned=NO;
    @try {
        ((void (*)(id,SEL,long long))FTEOriginalRequest)(editor,selector,action);
        returned=YES;
    } @finally {
        FTERequest=context.previous;
        if (owner) {
            session.requestInFlight=NO;
            if (returned && context.actions==1 && !context.invalid && context.accepted)
                [session commitObservedAcceptance];
            else [session finish:(returned && context.actions==1 && !context.invalid ?
                @"cancel request observed; draft discarded" : @"no unambiguous synchronous acceptance; draft discarded") blockRoot:YES];
        }
    }
}
static id __attribute__((ns_returns_retained))
FTEActionInit(id __attribute__((ns_consumed)) object, SEL selector, bool accepted, id completion) {
    // The block is an opaque object: no wrapper, invocation, or guessed block ABI.
    id result=((FTEInitFunction)FTEOriginalActionInit)(object,selector,accepted,completion);
    FTERequestContext *context=FTERequest;
    if (context && context->session) {
        ++context->actions;
        if (context->actions!=1 || !result || !FTEHas(result,"userAcceptedChanges","B@:",NO)) context->invalid=true;
        else {
            context->accepted=FTEBool(result,"userAcceptedChanges",NO);
            if (context->accepted!=accepted) context->invalid=true;
        }
    }
    return result;
}
// Per-method blocks own distinct original IMP slots, including subclass overrides.
// Super calls therefore cannot accidentally dispatch through a subclass's original.
static BOOL FTEInstallVoidHook(Class cls, const char *name, NSInteger kind) {
    SEL selector=sel_registerName(name);
    if (!cls || !FTEOwnMethod(cls,selector)) return NO;
    NSString *key=[NSString stringWithFormat:@"%s/%s",class_getName(cls),name];
    if ([FTEHooked containsObject:key]) return YES;
    if ([FTEFailed containsObject:key]) return NO;
    __block IMP previous=nullptr;
    IMP replacement=imp_implementationWithBlock(^(id object) {
        if (kind==1) {
            FTClockEditorSession *session=objc_getAssociatedObject(object,&FTERootSessionKey);
            [session finish:@"root disconnect; draft discarded" blockRoot:YES];
            objc_setAssociatedObject(object,&FTEBlockedRootKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else if (kind==2) [FTESessionForEditor(object) setPreviewSuspended:YES];
        else if (kind==3) [FTESessionForEditor(object) finish:@"editor discarded root; draft discarded" blockRoot:YES];
        ((void (*)(id,SEL))previous)(object,selector);
        if (kind==0) FTEQueueRoot(object);
        else if (kind==2) FTEQueueRoot(FTEObject(object,"rootViewController"));
    });
    if (FTEHook(cls,name,"v@:",replacement,&previous)) return YES;
    if (!previous) imp_removeBlock(replacement);
    return NO;
}
static BOOL FTEInstallBoolHook(Class cls, const char *name, NSInteger kind) {
    SEL selector=sel_registerName(name);
    if (!cls || !FTEOwnMethod(cls,selector)) return NO;
    NSString *key=[NSString stringWithFormat:@"%s/%s",class_getName(cls),name];
    if ([FTEHooked containsObject:key]) return YES;
    if ([FTEFailed containsObject:key]) return NO;
    Method method=class_getInstanceMethod(cls,selector);
    if (!FTEMatches(method,"v@:B")) { [FTEFailed addObject:key]; return NO; }
    NSMethodSignature *signature=[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    BOOL charABI=*FTEUnqualifiedType([signature getArgumentTypeAtIndex:2])=='c';
    __block IMP previous=nullptr;
    IMP replacement=imp_implementationWithBlock(^(id object, bool value) {
        if (kind==1 && value) [FTESessionForEditor(object) setPreviewSuspended:YES];
        if (charABI) ((void (*)(id,SEL,signed char))previous)(object,selector,(signed char)value);
        else ((void (*)(id,SEL,bool))previous)(object,selector,value);
        FTEQueueRoot(kind==0 ? object : FTEObject(object,"rootViewController"));
    });
    if (FTEHook(cls,name,"v@:B",replacement,&previous)) return YES;
    if (!previous) imp_removeBlock(replacement);
    return NO;
}
static BOOL FTEInstallObjectHook(Class cls, const char *name, NSInteger kind) {
    SEL selector=sel_registerName(name);
    if (!cls || !FTEOwnMethod(cls,selector)) return NO;
    NSString *key=[NSString stringWithFormat:@"%s/%s",class_getName(cls),name];
    if ([FTEHooked containsObject:key]) return YES;
    if ([FTEFailed containsObject:key]) return NO;
    __block IMP previous=nullptr;
    IMP replacement=imp_implementationWithBlock(^(id object, id argument) {
        if (kind==1) [FTESessionForEditor(object) finish:@"editor scene disconnected; draft discarded" blockRoot:YES];
        ((void (*)(id,SEL,id))previous)(object,selector,argument);
        if (kind==0) FTEQueueRoot(FTEObject(object,"rootViewController"));
    });
    if (FTEHook(cls,name,"v@:@",replacement,&previous)) return YES;
    if (!previous) imp_removeBlock(replacement);
    return NO;
}
static BOOL FTEInstallMoveHook(Class cls) {
    const char *name="viewDidMoveToWindow:shouldAppearOrDisappear:"; SEL selector=sel_registerName(name);
    if (!cls || !FTEOwnMethod(cls,selector)) return NO;
    NSString *key=[NSString stringWithFormat:@"%s/%s",class_getName(cls),name];
    if ([FTEHooked containsObject:key]) return YES;
    if ([FTEFailed containsObject:key]) return NO;
    Method method=class_getInstanceMethod(cls,selector);
    if (!FTEMatches(method,"v@:@B")) { [FTEFailed addObject:key]; return NO; }
    NSMethodSignature *signature=[NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    BOOL charABI=*FTEUnqualifiedType([signature getArgumentTypeAtIndex:3])=='c';
    __block IMP previous=nullptr;
    IMP replacement=imp_implementationWithBlock(^(id object, id window, bool appear) {
        if (charABI) ((void (*)(id,SEL,id,signed char))previous)(object,selector,window,(signed char)appear);
        else ((void (*)(id,SEL,id,bool))previous)(object,selector,window,appear);
        if (!window) {
            FTClockEditorSession *session=objc_getAssociatedObject(object,&FTERootSessionKey);
            [session setPreviewSuspended:YES];
        }
        FTEQueueRoot(object);
    });
    if (FTEHook(cls,name,"v@:@B",replacement,&previous)) return YES;
    if (!previous) imp_removeBlock(replacement);
    return NO;
}

static void FTEInstallAvailable(void) {
    if (!NSThread.isMainThread) return;
    Class root=NSClassFromString(@"PREditorRootViewController");
    Class editor=NSClassFromString(@"PREditor");
    Class action=NSClassFromString(@"PREditingRequestDismissalAction");
    BOOL layout=NO, disconnect=NO;
    const char *roots[]={"PREditorRootViewController","PREditorCombinedRootViewController","PREditorSeparatedRootViewController"};
    for (const char *name:roots) {
        Class cls=objc_getClass(name); if (!cls) continue;
        BOOL localLayout=FTEInstallVoidHook(cls,"viewDidLayoutSubviews",0);
        BOOL localDisconnect=FTEInstallVoidHook(cls,"disconnect",1);
        if (cls==root) { layout=localLayout; disconnect=localDisconnect; }
        FTEInstallVoidHook(cls,"currentLookDidChange",0);
        FTEInstallBoolHook(cls,"viewDidAppear:",0);
        FTEInstallMoveHook(cls);
    }
    // Both acceptance methods must pass preflight before either is installed.
    BOOL acceptanceABI=editor && action &&
        FTEMatches(class_getInstanceMethod(editor,sel_registerName("requestDismissalWithAction:")),"v@:q") &&
        FTEMatches(class_getInstanceMethod(action,sel_registerName("initWithUserAcceptedChanges:completion:")),"@@:B@?") &&
        FTEMatches(class_getInstanceMethod(action,sel_registerName("userAcceptedChanges")),"B@:") &&
        FTEMatches(class_getInstanceMethod(editor,sel_registerName("sceneDidDisconnect:")),"v@:@");
    BOOL sceneDisconnect=NO;
    if (editor) {
        sceneDisconnect=FTEInstallObjectHook(editor,"sceneDidDisconnect:",1);
        FTEInstallVoidHook(editor,"_discardRootViewController",3);
        FTEInstallVoidHook(editor,"presentTimeStyleEditor",2);
        FTEInstallObjectHook(editor,"fontAndColorPickerViewControllerDidFinish:",0);
        FTEInstallObjectHook(editor,"presentedViewControllerDismissalDidEnd:",0);
        FTEInstallBoolHook(editor,"setPresentingModalViewController:",1);
        FTEInstallBoolHook(editor,"setCoveredByHostModalPresentation:",1);
    }
    if (acceptanceABI && layout && disconnect && sceneDisconnect) {
        BOOL initialized=FTEHook(action,"initWithUserAcceptedChanges:completion:","@@:B@?",
            (IMP)FTEActionInit,&FTEOriginalActionInit);
        BOOL request=initialized && FTEHook(editor,"requestDismissalWithAction:","v@:q",
            (IMP)FTERequestDismissal,&FTEOriginalRequest);
        FTEAcceptanceReady=initialized && request;
    } else {
        FTEAcceptanceReady=NO;
        if (root && editor && action)
            FTELogOnce(nil,@"acceptance-gate",@"acceptance/lifecycle ABI unavailable; dragging and preview remain disabled");
    }
    FTERefreshKnownRoots();
    if (FTEProcessEligible() && FTERetryCount<12 && !FTEAcceptanceReady)
        FTEScheduleInstall();
}
static void FTEScheduleInstall(void) {
    if (FTEInstallQueued || FTERetryCount>=12) return;
    FTEInstallQueued=YES; ++FTERetryCount;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.75*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        FTEInstallQueued=NO; ++FTEGateGeneration; FTEInstallAvailable();
    });
}
static void FTERefreshKnownRoots(void) {
    for (UIViewController *root in FTERoots.allObjects) FTEQueueRoot(root);
}
static void FTEBootstrap(void) {
    if (!NSThread.isMainThread || !FTEProcessEligible()) return;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        FTELogKeys=[NSMutableSet set]; FTEHooked=[NSMutableSet set]; FTEFailed=[NSMutableSet set];
        FTERoots=[NSHashTable weakObjectsHashTable]; FTESessions=[NSHashTable weakObjectsHashTable];
        NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
        // CRITICAL: Never pass NSOperationQueue.mainQueue here. Foundation's
        // queue-bound observer blocks the posting thread until mainQueue finishes;
        // a background thread holding the global bundle lock during
        // NSBundleDidLoadNotification will AB-BA deadlock with main-thread
        // scene-create (0x8badf00d). Always use queue:nil + async main dispatch.
        [center addObserverForName:NSBundleDidLoadNotification object:nil queue:nil
            usingBlock:^(__unused NSNotification *note) {
                if (!__atomic_exchange_n(&FTEBundleQueued,true,__ATOMIC_ACQ_REL)) {
                    dispatch_async(dispatch_get_main_queue(),^{
                        __atomic_store_n(&FTEBundleQueued,false,__ATOMIC_RELEASE);
                        ++FTEGateGeneration; FTEInstallAvailable();
                    });
                }
            }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil
            usingBlock:^(__unused NSNotification *note) {
                dispatch_async(dispatch_get_main_queue(),^{
                    ++FTEGateGeneration; FTEInstallAvailable();
                });
            }];
        [center addObserverForName:FTClockBackdropFilterDidAttachNotification object:nil queue:nil
            usingBlock:^(NSNotification *note) {
                __weak id target=note.object;
                dispatch_async(dispatch_get_main_queue(),^{
                    id glass=target;
                    if (!glass) return;
                    for (FTClockEditorSession *session in FTESessions.allObjects) {
                        if (session.state.glassView==glass) {
                            session.state.lastSignature=nil;
                            session.dirty=YES;
                            [session.state reassertNativeTimeHidden];
                            [session didRender];
                            break;
                        }
                    }
                });
            }];
        [center addObserverForName:@"FTPreferencesChanged" object:nil queue:nil
            usingBlock:^(__unused NSNotification *note) {
                dispatch_async(dispatch_get_main_queue(),^{
                    for (FTClockEditorSession *session in FTESessions.allObjects)
                        [session finish:@"external preferences changed; draft discarded" blockRoot:YES];
                    FTERefreshKnownRoots();
                });
            }];
        FTEnsurePreferenceMirrorObserver();
        FTReloadPreferences();
        FTEInstallAvailable();
    });
}
void FTInstallClockEditor(void) {
    if (!FTEProcessEligible()) return;
    static dispatch_once_t scheduled;
    dispatch_once(&scheduled,^{
        dispatch_async(dispatch_get_main_queue(),^{ FTEBootstrap(); });
    });
}
