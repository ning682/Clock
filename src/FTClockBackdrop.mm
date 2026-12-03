#import "FTClockBackdrop.h"
#import "FTClockOriginal.h"
#import "FTRuntime.h"
#import <CoreFoundation/CoreFoundation.h>
#import <CoreMotion/CoreMotion.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#if defined(__APPLE__)
__asm__(".linker_option \"-framework\", \"CoreMotion\"");
#endif

// Notification wire name is deliberately unchanged (0x17fd8 / CFString 0x51a68).
NSString * const FTClockBackdropFilterDidAttachNotification = @"LGLiveBackdropViewFilterDidAttach";

// Only the fields consumed by this host are reproduced. Original table has
// 29 records, stride 0x48, at 0x50818: type +8, prefix +16, blur +44,
// specularOpacity +48. All floats below have the original binary32 values.
struct FTClockBackdropHost {
    const char *suffix;
    const char *prefix;
    float blur;
    float specularOpacity;
};
static const FTClockBackdropHost FTBackdropHosts[] = {
    {"refraction", "Default", 1.f, 1.f},
    {"folder", "FolderIcon", 1.f, 1.f},
    {"openfolder", "OpenFolder", 0.f, 1.f},
    {"dock", "Dock", 3.f, 1.f},
    {"banner", "Banner", 3.f, 1.f},
    {"notification", "Notification", 3.f, 1.f},
    {"cc", "ControlCenter", 0.f, 1.f},
    {"applibpod", "AppLibrary", 0.f, 1.f},
    {"applibsearch", "AppLibSearch", 0.f, 1.f},
    {"spotlight", "Spotlight", 0.f, 1.f},
    {"searchpill", "SearchPill", 1.f, 1.f},
    {"widget", "Widgets", 1.f, 1.f},
    {"contextmenu", "ContextMenu", 8.f, 1.f},
    {"alerts", "Alerts", 3.f, 1.f},
    {"quickaction", "QuickActions", 1.f, 1.f},
    {"passcode", "Passcode", 1.f, 1.f},
    {"clock", "Clock", 0.f, 0.f},
    {"prefsslider", "PrefsSlider", 0.f, 1.f},
    {"prefsswitch", "PrefsSwitch", 0.f, 1.f},
    {"prefsbutton", "PrefsButton", 3.f, 1.f},
    {"prefssegment", "PrefsSegment", 0.f, 1.f},
    {"coversheet", "CoverSheet", 0.f, 0.f},
    {"tabbar", "TabBar", 3.f, 1.f},
    {"tabbarselect", "TabBarSelection", 0.f, 1.f},
    {"keyboard", "Keyboard", 8.f, 0.f},
    {"appicons", "AppIcons", 1.f, 1.f},
    {"assistivetouch", "AssistiveTouch", .5f, .35f},
    {"volumehud", "VolumeHUD", 5.f, .35f},
    {"pillhud", "PillHUD", 1.f, .35f},
};

static NSInteger FTBackdropHostIndex(NSString *type) {
    const char *s = type.UTF8String;
    const char *base = "com.ning.sbxclockstandalone.glass.";
    if (!s || strncmp(s, base, strlen(base))) return NSNotFound;
    s += strlen(base);
    for (NSInteger i = 0; i < 29; ++i) {
        size_t n = strlen(FTBackdropHosts[i].suffix);
        if (!strncmp(s, FTBackdropHosts[i].suffix, n) && (!s[n] || s[n] == '.')) return i;
    }
    return NSNotFound;
}
static NSString *FTBackdropKey(NSInteger index, NSString *suffix) {
    return [[NSString stringWithUTF8String:FTBackdropHosts[index].prefix]
            stringByAppendingString:suffix];
}
// Unlike the font-number helper, 0x1795c accepts any object responding to
// doubleValue. Preserve that distinction and keep original preference keys.
static double FTBackdropNumber(id value, double fallback) {
    return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : fallback;
}

static NSHashTable<FTClockBackdropView *> *FTBackdropViews;
static NSHashTable<FTClockBackdropView *> *FTBackdropMotionViews;
static CMMotionManager *FTBackdropMotionManager;
static BOOL FTBackdropMotionObserverInstalled;
static double FTBackdropMotionSensitivity;
static double FTBackdropLoggedSensitivity = -1.;
static char FTBackdropSpecularOverrideKey;

// 0x1603c: this build always applies -pi/4 to visible intersecting views.
static void FTBackdropApplyVisibleAngles(void) {
    if (!FTBackdropMotionViews.count) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (FTClockBackdropView *view in FTBackdropMotionViews.allObjects) {
        UIWindow *window = view.window;
        if (!window || view.hidden || !(view.alpha > .01) || window.hidden ||
            !(window.alpha > .01) || CGRectIsEmpty(view.bounds)) continue;
        if (CGRectIntersectsRect(window.bounds, [view convertRect:view.bounds toView:nil]))
            [view applySpecularAngle:-0.7853981633974483];
    }
    [CATransaction commit];
}
static BOOL FTBackdropIsSpringBoard(void) { // 0x18d54
    return [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.springboard"];
}
static void FTBackdropUpdateMotionPreferences(void) { // 0x18dd4
    double old = FTBackdropMotionSensitivity;
    FTBackdropMotionSensitivity = 0.;
    if (FTBackdropLoggedSensitivity >= 0. && fabs(old) <= .01) return;
    FTBackdropLoggedSensitivity = 0.;
    FTLog(@"motion highlights prefs enabled=%d sensitivity=%.2f", 0, 0.);
}
static void FTBackdropUpdateMotionState(void) { // 0x18e30, no start-updates path
    if (FTBackdropMotionObserverInstalled && FTBackdropIsSpringBoard()) {
        [FTBackdropMotionManager stopDeviceMotionUpdates];
        FTBackdropApplyVisibleAngles();
    }
}
// Feature owns the preference cache. The caller reloads it before these entry
// points; the old plist cache invalidation must not reload the SystemBox domain.
void FTClockBackdropReloadPreferences(void) { // 0x18e74
    FTBackdropUpdateMotionPreferences();
    FTBackdropUpdateMotionState();
}
void FTClockBackdropReloadParameters(void) { // 0x18c10
    NSArray *views = FTBackdropViews.allObjects;
    FTLog(@"render parameters ready: refreshing %lu live filters", (unsigned long)views.count);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (FTClockBackdropView *view in views) [view reapplyFilterForParameterReload];
    [CATransaction commit];
}
static void FTBackdropParameterNotification(CFNotificationCenterRef center, void *observer,
        CFStringRef name, const void *object, CFDictionaryRef info) { // 0x18bfc
    dispatch_async(dispatch_get_main_queue(), ^{ FTClockBackdropReloadParameters(); });
}
static void FTBackdropPreferenceNotification(CFNotificationCenterRef center, void *observer,
        CFStringRef name, const void *object, CFDictionaryRef info) { // 0x18dc0
    dispatch_async(dispatch_get_main_queue(), ^{ FTClockBackdropReloadPreferences(); });
}

// Source port of LGSettingsLowBlurView, 0x18e8c..0x19360. This is the original
// separate gaussianBlur backdrop subview, not a replacement for the custom filter.
@interface FTClockBackdropLowBlurView : UIView
@property(nonatomic) double lgBlurRadius;
- (void)lg_configure;
@end
@implementation FTClockBackdropLowBlurView
+ (Class)layerClass { return NSClassFromString(@"CABackdropLayer") ?: CALayer.class; }
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        _lgBlurRadius = 3.;
        [self lg_configure];
    }
    return self;
}
- (void)didMoveToWindow { [super didMoveToWindow]; [self lg_configure]; }
- (void)layoutSubviews { [super layoutSubviews]; [self lg_configure]; }
- (void)setLgBlurRadius:(double)radius {
    if (fabs(_lgBlurRadius - radius) < .01) return;
    _lgBlurRadius = radius;
    [self lg_configure];
}
- (void)lg_configure {
    @try {
        Class cls = NSClassFromString(@"CABackdropLayer");
        if (!cls || ![self.layer isKindOfClass:cls]) return;
        if (_lgBlurRadius <= 0.) { self.layer.filters = nil; return; }
        [self.layer setValue:@NO forKey:@"layerUsesCoreImageFilters"];
        [self.layer setValue:@YES forKey:@"windowServerAware"];
        if (![self.layer valueForKey:@"groupName"])
            [self.layer setValue:NSUUID.UUID.UUIDString forKey:@"groupName"];
        Class filterClass = NSClassFromString(@"CAFilter");
        SEL selector = NSSelectorFromString(@"filterWithName:");
        if (!filterClass || ![filterClass respondsToSelector:selector]) return;
        id filter = ((id (*)(id, SEL, id))objc_msgSend)(filterClass, selector, @"gaussianBlur");
        if (!filter) return;
        [filter setValue:@(_lgBlurRadius) forKey:@"inputRadius"];
        [filter setValue:@YES forKey:@"inputNormalizeEdges"];
        self.layer.filters = @[filter];
    } @catch (__unused NSException *exception) { // original landing pad 0x1933c
    }
}
@end

@interface FTClockBackdropView () {
    NSString *_lgGroupName;
    CAGradientLayer *_specularLayer;
    CAShapeLayer *_specularMask;
    CAShapeLayer *_edge;
    UIView *_nativeBlurView;
    double _nativeBlurRadius;
    BOOL _backdropConfigured;
    BOOL _filterAttached;
    unsigned int _lgId;
    double _appliedScale;
    double _appliedBackdropZoom;
    BOOL _parameterRefreshVariant;
    long long _lastRadiusStep;
    double _appliedSpecularOpacity;
    NSString *_lgFilterType;
    double _lgShapeCornerRadius;
    double _lgBackdropZoom;
    CGRect _lgShapeRect;
}
@end

@implementation FTClockBackdropView
@synthesize lgFilterType = _lgFilterType;
@synthesize lgShapeRect = _lgShapeRect;
@synthesize lgShapeCornerRadius = _lgShapeCornerRadius;
@synthesize lgBackdropZoom = _lgBackdropZoom;

+ (Class)layerClass { // 0x1657c
    return NSClassFromString(@"CABackdropLayer") ?: CALayer.class;
}
- (NSString *)lgEffectiveFilterType { // 0x16278
    // The nil/empty branch returns early, without dark/refresh/radius suffixes.
    if (!_lgFilterType.length) return @"com.ning.sbxclockstandalone.glass.refraction";
    NSString *type = _lgFilterType;
    NSInteger host = FTBackdropHostIndex(type);
    if (host != 16 && !CGRectIsEmpty(self.bounds)) {
        double width = CGRectGetWidth(self.bounds), height = CGRectGetHeight(self.bounds);
        double dimension = width < height ? width : height; // fcmp/fcsel mi, 0x16364
        double radius = host == 24 ? _lgShapeCornerRadius : self.layer.cornerRadius;
        double ratio = dimension > 0. ? radius / dimension : 0.;
        // 0x1645c is fmin (NaN propagates), then fmaxnm with zero.
        ratio = isnan(ratio) ? 0. : fmax(fmin(ratio, .5), 0.);
        double scaled = ratio * 32.;
        long long step = llround(scaled); // fcvtas at 0x16470, not truncation
        if (_lastRadiusStep >= 0 && fabs(scaled - (double)_lastRadiusStep) < .75)
            step = _lastRadiusStep;
        _lastRadiusStep = step;
        type = [type stringByAppendingFormat:@".r%ld", (long)step];
    }
    if (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark)
        type = [type stringByAppendingString:@".dark"];
    if (_parameterRefreshVariant) type = [type stringByAppendingString:@".refresh"];
    return type;
}
- (instancetype)initWithFrame:(CGRect)frame { // 0x165a8
    return [self initWithFrame:frame groupName:nil filterType:nil];
}
- (instancetype)initWithFrame:(CGRect)frame groupName:(NSString *)groupName { // 0x165b4
    return [self initWithFrame:frame groupName:groupName filterType:nil];
}
- (instancetype)initWithFrame:(CGRect)frame groupName:(NSString *)groupName
                  filterType:(NSString *)filterType { // 0x165bc
    if ((self = [super initWithFrame:frame])) {
        _lastRadiusStep = -1;
        _appliedSpecularOpacity = -1.;
        _lgShapeRect = CGRectNull;
        _lgFilterType = [filterType copy];
        static unsigned int counter;
        _lgId = __atomic_add_fetch(&counter, 1u, __ATOMIC_ACQ_REL); // ldaxr/stlxr
        if (groupName.length) {
            _lgGroupName = [groupName copy];
        } else {
            static uint32_t salt;
            static dispatch_once_t once;
            dispatch_once(&once, ^{ salt = arc4random(); }); // 0x1690c
            _lgGroupName = [NSString stringWithFormat:@"com.ning.sbxclockstandalone.glass.p%d.%08x.g%u",
                            getpid(), salt, _lgId];
        }
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        if (!FTBackdropViews) FTBackdropViews = [NSHashTable weakObjectsHashTable];
        static BOOL parameterObserverInstalled;
        if (!parameterObserverInstalled) {
            parameterObserverInstalled = YES;
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                FTBackdropParameterNotification,
                CFSTR("com.ning.sbxclockstandalone.glass/ParametersReloaded"), NULL,
                CFNotificationSuspensionBehaviorDeliverImmediately);
        }
        [FTBackdropViews addObject:self];
        if (FTBackdropIsSpringBoard()) {
            if (!FTBackdropMotionViews) FTBackdropMotionViews = [NSHashTable weakObjectsHashTable];
            if (!FTBackdropMotionManager) FTBackdropMotionManager = [CMMotionManager new];
            if (!FTBackdropMotionObserverInstalled) {
                FTBackdropMotionObserverInstalled = YES;
                CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                    FTBackdropPreferenceNotification, CFSTR("com.wkk.systembox.prefschanged"), NULL,
                    CFNotificationSuspensionBehaviorDeliverImmediately);
            }
            FTBackdropUpdateMotionPreferences();
            FTBackdropUpdateMotionState();
        }
        [FTBackdropMotionViews addObject:self];
        [self applyFilters];
    }
    return self;
}
- (void)dealloc { // 0x16928 + .cxx_destruct 0x18324
    [FTBackdropViews removeObject:self];
    [FTBackdropMotionViews removeObject:self];
    // ARC emits .cxx_destruct for the strong ivars in reverse declaration order:
    // filterType, nativeBlurView, edge, mask, gradient, groupName, as in original.
}
- (void)didMoveToWindow { // 0x16988
    [super didMoveToWindow];
    [self applyFilters];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous { // 0x169d0
    [super traitCollectionDidChange:previous];
    if (previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        _filterAttached = NO;
        [self applyFilters];
        [self updateSpecular];
    }
}
- (NSNumber *)lgSpecularEnabledOverride { // 0x16a88
    return objc_getAssociatedObject(self, &FTBackdropSpecularOverrideKey);
}
- (void)setLgSpecularEnabledOverride:(NSNumber *)value { // 0x16a94
    NSNumber *old = self.lgSpecularEnabledOverride;
    if (old != value && ![old isEqualToNumber:value]) {
        objc_setAssociatedObject(self, &FTBackdropSpecularOverrideKey,
                                 [value copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self updateSpecular];
    }
}
- (void)layoutSubviews { // 0x16b3c
    [super layoutSubviews];
    [self applyFilters];
    [self updateSpecular];
}
- (void)updateNativeBlurOverlayWithRadius:(double)radius { // 0x16b8c
    if (radius <= 0.) {
        [_nativeBlurView removeFromSuperview];
        _nativeBlurView = nil;
        _nativeBlurRadius = 0.;
        return;
    }
    if (!_nativeBlurView) {
        // The original dynamically looked up LGSettingsLowBlurView. This class
        // is the independent source translation above, never the original class.
        _nativeBlurView = [[FTClockBackdropLowBlurView alloc] initWithFrame:self.bounds];
        _nativeBlurView.userInteractionEnabled = NO;
        [self insertSubview:_nativeBlurView atIndex:0];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _nativeBlurView.frame = self.bounds;
    _nativeBlurView.layer.cornerRadius = self.layer.cornerRadius;
    _nativeBlurView.layer.cornerCurve = self.layer.cornerCurve;
    _nativeBlurView.clipsToBounds = YES;
    if (fabs(_nativeBlurRadius - radius) > .001) {
        @try { [_nativeBlurView setValue:@(radius) forKey:@"lgBlurRadius"]; }
        @catch (__unused NSException *exception) {} // 0x16d9c
        _nativeBlurRadius = radius;
    }
    [CATransaction commit];
}
- (void)setLgShapeRect:(CGRect)rect { // 0x16da8
    if (CGRectEqualToRect(_lgShapeRect, rect)) return;
    _lgShapeRect = rect;
    if (FTBackdropHostIndex(_lgFilterType) == 24) {
        _filterAttached = NO;
        [self applyFilters];
    }
    [self updateSpecular];
}
- (void)setLgShapeCornerRadius:(double)radius { // 0x16ecc
    if (fabs(_lgShapeCornerRadius - radius) < .01) return;
    _lgShapeCornerRadius = radius;
    if (FTBackdropHostIndex(_lgFilterType) == 24) {
        _filterAttached = NO;
        [self applyFilters];
    }
    [self updateSpecular];
}

- (void)updateSpecular { // 0x16fb8..0x178d0
    if (CGRectIsEmpty(self.bounds)) return;
    CGRect rect;
    double corner;
    if (!CGRectIsNull(_lgShapeRect) && !CGRectIsEmpty(_lgShapeRect)) {
        rect = _lgShapeRect;
        corner = _lgShapeCornerRadius;
    } else {
        rect = self.bounds;
        corner = self.layer.cornerRadius;
    }
    NSInteger host = FTBackdropHostIndex(_lgFilterType);
    NSNumber *override = self.lgSpecularEnabledOverride;
    BOOL enabled;
    if (override) {
        enabled = override.boolValue;
    } else if (host != NSNotFound &&
               (host == 21 || !(UINT64_C(0x1edeffff) & (UINT64_C(1) << host)))) {
        enabled = NO;
    } else {
        id value = host == NSNotFound ? nil : FTPreference(FTBackdropKey(host, @".SpecularEnabled"), nil);
        enabled = [value isKindOfClass:NSNumber.class] ? [value boolValue] : YES;
    }
    // Clock has no host-side border/gradient, even with an explicit override.
    if (host == 16 || (!enabled && !_specularLayer)) return;
    if (!_edge) {
        _edge = [CAShapeLayer layer];
        _edge.backgroundColor = UIColor.clearColor.CGColor;
        _edge.borderWidth = 1.;
        [self.layer addSublayer:_edge];
    }
    double opacity = .35;
    if (host != NSNotFound) {
        id value = FTPreference(FTBackdropKey(host, @".SpecularOpacity"), nil);
        float fallback = FTBackdropHosts[host].specularOpacity;
        opacity = FTBackdropNumber(value, fallback > .001f ? (double)fallback : .35);
    }
    // fminnm, then fmaxnm (0x173c0 onwards): NaN becomes 1, not 0.
    opacity = fmax(fmin(opacity, 1.), 0.);
    if (!_specularLayer) {
        _specularLayer = [CAGradientLayer layer];
        // NSConstantArray 0x52f70 -> objects at 0x52e40.
        _specularLayer.locations = @[@0., @.12, @.34, @.66, @.88, @1.];
        _specularMask = [CAShapeLayer layer];
        _specularMask.backgroundColor = UIColor.clearColor.CGColor;
        _specularMask.borderColor = UIColor.blackColor.CGColor;
        _specularMask.borderWidth = 1.;
        _specularLayer.mask = _specularMask;
        [self.layer addSublayer:_specularLayer];
    }
    if (fabs(_appliedSpecularOpacity - opacity) > .001) {
        id clear = (__bridge id)UIColor.clearColor.CGColor;
        _specularLayer.colors = @[
            (__bridge id)[UIColor colorWithWhite:1. alpha:opacity * .28].CGColor,
            (__bridge id)[UIColor colorWithWhite:1. alpha:opacity * .1].CGColor,
            clear, clear,
            (__bridge id)[UIColor colorWithWhite:0. alpha:opacity * .04].CGColor,
            (__bridge id)[UIColor colorWithWhite:1. alpha:opacity * .12].CGColor
        ];
        _appliedSpecularOpacity = opacity;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _specularLayer.hidden = !enabled;
    _specularLayer.frame = rect;
    UIColor *border = [[UIColor.separatorColor colorWithAlphaComponent:.16]
                      resolvedColorWithTraitCollection:self.traitCollection];
    _edge.hidden = NO;
    _edge.frame = rect;
    _edge.cornerRadius = corner;
    _edge.cornerCurve = self.layer.cornerCurve;
    _edge.borderWidth = 1.;
    _edge.borderColor = border.CGColor;
    _specularMask.frame = CGRectMake(0., 0., CGRectGetWidth(rect), CGRectGetHeight(rect));
    _specularMask.cornerRadius = corner;
    _specularMask.cornerCurve = self.layer.cornerCurve;
    _specularMask.borderWidth = 1.;
    [CATransaction commit];
    [self applySpecularAngle:-0.7853981633974483];
}
- (void)applySpecularAngle:(double)angle { // 0x178d4; __sincos_stret = {sin,cos}
    if (!_specularLayer) return;
    double x = cos(angle) * .5, y = sin(angle) * .5;
    _specularLayer.startPoint = CGPointMake(x + .5, y + .5);
    _specularLayer.endPoint = CGPointMake(.5 - x, .5 - y);
}

- (void)applyFilters { // 0x1795c; original ObjC exception pads 0x18080..0x18140
    CALayer *layer = self.layer;
    @try {
        Class backdropClass = NSClassFromString(@"CABackdropLayer");
        if (!backdropClass || ![layer isKindOfClass:backdropClass]) return;
        if (!_backdropConfigured) {
            [layer setValue:@NO forKey:@"layerUsesCoreImageFilters"];
            [layer setValue:@NO forKey:@"windowServerAware"];
            [layer setValue:_lgGroupName forKey:@"groupName"];
            [layer setValue:@"com.wkk.clockglass" forKey:@"groupNamespace"];
            [layer setValue:@YES forKey:@"ignoresScreenClip"];
            _backdropConfigured = YES;
        }
        NSInteger host = FTBackdropHostIndex(_lgFilterType);
        double scale;
        if (host == 16) {
            scale = .5;
        } else if (host >= 21 && host <= 23) {
            scale = 1.;
        } else if (host >= 17 && host <= 20) {
            scale = 1.5;
        } else {
            double area = self.bounds.size.width * self.bounds.size.height;
            scale = .75;
            if (area > 1.) {
                double quality = FTBackdropNumber(FTPreference(@"Global.Quality", nil), 1.);
                if (!isfinite(quality)) quality = 1.; // fccmp/fcsel at 0x17bc4
                quality = fmin(fmax(quality, .1), 1.);
                scale = fmin(fmax(sqrt(quality * 8000. / area), .25), .75);
            }
        }
        double zoom = _lgBackdropZoom > 0. ? _lgBackdropZoom : 1.;
        if ((fabs(zoom - 1.) > .001 || _appliedBackdropZoom > 0.) &&
            fabs(zoom - _appliedBackdropZoom) > .001) {
            // Written before KVC; failure does not roll this field back.
            _appliedBackdropZoom = zoom;
            @try { [layer setValue:@(zoom) forKey:@"zoom"]; }
            @catch (__unused NSException *exception) {} // 0x1808c
            id readback = [layer valueForKey:@"zoom"];
            FTLog(@"glass#%u zoom type=%@ want=%.3f readback=%@", _lgId,
                  _lgFilterType ?: @"", zoom, readback ?: @"<nil>");
        }
        if (fabs(scale - _appliedScale) > .02) {
            [layer setValue:@(scale) forKey:@"scale"];
            _appliedScale = scale;
        }
        NSString *effective = [self lgEffectiveFilterType];
        NSArray *filters = layer.filters;
        Class filterClass = NSClassFromString(@"CAFilter");
        NSInteger blurHost = FTBackdropHostIndex(_lgFilterType ?: effective);
        double blur = 0.;
        if (blurHost != NSNotFound && blurHost != 16) {
            id value = FTPreference(FTBackdropKey(blurHost, @".Blur"), nil);
            if ([value respondsToSelector:@selector(doubleValue)])
                blur = fmax([value doubleValue], 0.);
            else
                blur = FTBackdropHosts[blurHost].blur;
        }
        [self updateNativeBlurOverlayWithRadius:blur];
        if (_filterAttached && filters.count == 1) {
            NSString *currentType = nil;
            @try { currentType = [filters.firstObject valueForKey:@"type"]; }
            @catch (__unused NSException *exception) {} // 0x180a8
            if ([currentType isEqualToString:effective]) return;
        }
        if (!filterClass) {
            FTLog(@"[LGSB] CAFilter class not found");
            return;
        }
        id filter = ((id (*)(id, SEL, id))objc_msgSend)(filterClass,
                      NSSelectorFromString(@"filterWithType:"), effective);
        if (!filter) {
            FTLog(@"glass#%u filterWithType=nil (not registered yet?)", _lgId);
            return; // Do not claim an attachment or install a visual substitute.
        }
        // Same protocol as the Feature-owned backboard component.
        if (access("/var/mobile/Library/Accessibility/sbxclock-gaussian-identity-state.bin", F_OK) == 0) {
            @try { [filter setValue:@1.0 forKey:@"inputRadius"]; }
            @catch (__unused NSException *exception) {} // 0x18080
        }
        layer.filters = @[filter];
        _filterAttached = YES;
        [NSNotificationCenter.defaultCenter postNotificationName:FTClockBackdropFilterDidAttachNotification
                                                          object:self];
    } @catch (NSException *exception) {
        FTLog(@"[LGSB] applyFilters exception: %@", exception.reason);
    }
}
- (void)reapplyFilterForParameterReload { // 0x181d0
    _parameterRefreshVariant = !_parameterRefreshVariant;
    _appliedScale = -1.;
    _filterAttached = NO;
    [self applyFilters];
    [self updateSpecular];
    [self.layer setNeedsDisplay];
    [_specularLayer setNeedsDisplay];
}
- (void)lgInvalidateFilterContents { // 0x18254
    _parameterRefreshVariant = !_parameterRefreshVariant;
    _filterAttached = NO;
    [self applyFilters];
    [self.layer setNeedsDisplay];
}
- (BOOL)lgFilterAttached { return _filterAttached; } // 0x182b0
// Synthesized copy filterType / struct getter / corner getter / zoom getter-setter
// reproduce 0x182c0..0x18320. In particular neither simple setter reapplies filters.
@end
