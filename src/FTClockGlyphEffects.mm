#import "FTClockGlyphEffects.h"
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#include "FTClockGlyphRaster.h"
#include <new>

@interface FTClockGlyphImages : NSObject
@property(nonatomic) CGRect frame;
@property(nonatomic) CGFloat scale;
@property(nonatomic,strong) NSArray *images;
@end
@implementation FTClockGlyphImages
@end

static FTClockGlyphImages *FTClockRasterizeGlyph(CGPathRef path, CGFloat scale, BOOL dark) {
    CGRect box = CGPathGetPathBoundingBox(path);
    if (CGRectIsNull(box) || CGRectIsEmpty(box) || CGRectIsInfinite(box)) return nil;
    const double pad = FTGlyphRaster::padding;
    if (CGRectGetWidth(box)<1.0 || CGRectGetHeight(box)<1.0) return nil;
    const double area = (CGRectGetWidth(box)+2*pad+4)*(CGRectGetHeight(box)+2*pad+4);
    scale = std::min(scale,CGFloat(std::sqrt(1400000.0/area)));
    const double x0 = std::floor((CGRectGetMinX(box)-pad)*scale);
    const double y0 = std::floor((CGRectGetMinY(box)-pad)*scale);
    const double w = std::ceil((CGRectGetMaxX(box)+pad)*scale)-x0;
    const double h = std::ceil((CGRectGetMaxY(box)+pad)*scale)-y0;
    if (!std::isfinite(x0) || !std::isfinite(y0) || !(w > 0 && h > 0 && w*h <= 1400000)) return nil;
    const int width = int(w), height = int(h);
    const size_t pixels = size_t(width)*height;
    NSMutableData *mask = [NSMutableData dataWithLength:pixels];
    if (!mask) return nil;
    CGContextRef ctx = CGBitmapContextCreate(mask.mutableBytes,width,height,8,width,NULL,kCGImageAlphaOnly);
    if (!ctx) return nil;
    // Map the y-down glyph to Quartz bitmap coordinates, as in the shared mask.
    CGContextTranslateCTM(ctx,-x0,height+y0);
    CGContextScaleCTM(ctx,scale,-scale);
    CGContextSetShouldAntialias(ctx,true);
    CGContextSetGrayFillColor(ctx,1,1);
    CGContextAddPath(ctx,path);
    CGContextFillPath(ctx);
    CGContextRelease(ctx);

    NSMutableData *shade = [NSMutableData dataWithLength:pixels*4];
    NSMutableData *glow = [NSMutableData dataWithLength:pixels*4];
    NSMutableData *shadow = [NSMutableData dataWithLength:pixels*4];
    if (!shade || !glow || !shadow) return nil;
    const auto *alpha = static_cast<const uint8_t *>(mask.bytes);
    FTGlyphRaster::renderRim(alpha,width,height,dark,static_cast<uint8_t *>(shade.mutableBytes),static_cast<uint8_t *>(glow.mutableBytes));
    FTGlyphRaster::renderShadow(alpha,width,height,scale,static_cast<uint8_t *>(shadow.mutableBytes));

    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!space) return nil;
    NSMutableArray *images = [NSMutableArray arrayWithCapacity:3];
    for (NSData *raster in @[shadow,shade,glow]) {
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)raster);
        CGImageRef image = provider ? CGImageCreate(width,height,8,32,width*4,space,
            kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst,provider,NULL,false,kCGRenderingIntentDefault) : NULL;
        if (provider) CGDataProviderRelease(provider);
        if (!image) break;
        [images addObject:CFBridgingRelease(image)];
    }
    CGColorSpaceRelease(space);
    if (images.count != 3) return nil;
    FTClockGlyphImages *result = [FTClockGlyphImages new];
    result.frame = CGRectMake(x0/scale,y0/scale,w/scale,h/scale);
    result.scale = scale;
    result.images = images;
    return result;
}

static BOOL FTGlyphRasterTransformPreservesRim(CGAffineTransform transform) {
    const double sx=hypot(transform.a,transform.b);
    const double sy=hypot(transform.c,transform.d);
    const double scale=fmax(sx,sy);
    if (!isfinite(scale) || scale<1e-6) return NO;
    // Raster rims are generated before placement. An anisotropic or skewed
    // placement also scales their stroke/blur, unlike the live path fallback.
    const double tolerance=scale*0.005;
    const double orthogonalityTolerance=scale*scale*0.005;
    return fabs(sx-sy)<=tolerance &&
           fabs(transform.a*transform.c+transform.b*transform.d)<=orthogonalityTolerance;
}

static CGFloat FTGlyphRasterStrokeScale(CGAffineTransform transform) {
    const CGFloat verticalScale=hypot(transform.c,transform.d);
    return std::clamp(verticalScale,CGFloat(0.25),CGFloat(1.0));
}

static BOOL FTGlyphCompactEdges(CGRect glyphBounds, CGAffineTransform transform, CGFloat referenceHeight) {
    // HGHT changes the path before placement, so transform.d alone misses
    // compact settled glyphs. Measure the actual displayed contour as well.
    const CGFloat height=CGRectGetHeight(glyphBounds)*hypot(transform.c,transform.d);
    return isfinite(height) && height>0 &&
        (height<=100.0 || (isfinite(referenceHeight) && referenceHeight>0 && height<referenceHeight*0.75));
}

@interface FTClockGlyphEffects () {
    CGPathRef _activePath, _requestedPath;
    NSString *_activeIdentity, *_requestedIdentity;
    CGRect _displayedGlyphBounds;
    FTClockGlyphImages *_activeImages, *_readyImages;
    NSArray<CALayer *> *_layers;
    NSArray<CAShapeLayer *> *_fallbackLayers;
    BOOL _usingExactRaster, _compact;
    CGRect _containerBounds;
    CGAffineTransform _placement;
    BOOL _visible, _busy, _requestedDark, _activeDark;
    CGFloat _requestedScale, _activeScale;
    NSUInteger _revision, _readyRevision, _attempted, _failures, _generation;
    void (^_completion)(void);
}
- (void)enqueueIfNeeded;
- (void)layoutRaster;
- (void)layoutFallbackForPath:(CGPathRef)path transform:(CGAffineTransform)transform bounds:(CGRect)bounds;
@end

@implementation FTClockGlyphEffects
- (instancetype)init {
    if ((self=[super init])) {
        _layers=@[[CALayer layer],[CALayer layer],[CALayer layer]];
        _layers[2].compositingFilter=@"plusL";
        CAShapeLayer *shadow=[CAShapeLayer layer];
        shadow.fillColor=UIColor.clearColor.CGColor;
        shadow.strokeColor=UIColor.clearColor.CGColor;
        shadow.shadowColor=UIColor.blackColor.CGColor;
        shadow.shadowOpacity=.22; shadow.shadowRadius=4.0;
        shadow.shadowOffset=CGSizeMake(0,4);
        CAShapeLayer *rim=[CAShapeLayer layer];
        rim.fillColor=UIColor.clearColor.CGColor; rim.lineWidth=3.0;
        rim.lineJoin=kCALineJoinRound; rim.lineCap=kCALineCapRound;
        CAShapeLayer *soft=[CAShapeLayer layer];
        soft.fillColor=UIColor.clearColor.CGColor; soft.lineWidth=8.0;
        soft.lineJoin=kCALineJoinRound; soft.lineCap=kCALineCapRound;
        CAShapeLayer *glow=[CAShapeLayer layer];
        glow.fillColor=UIColor.clearColor.CGColor; glow.lineWidth=2.0;
        glow.lineJoin=kCALineJoinRound; glow.lineCap=kCALineCapRound;
        _fallbackLayers=@[shadow,rim,soft,glow];
        _placement=CGAffineTransformIdentity;
        _attempted=NSUIntegerMax;
        for (CALayer *layer in [_layers arrayByAddingObjectsFromArray:_fallbackLayers]) {
            layer.hidden=YES;
            layer.actions=@{@"bounds":NSNull.null,@"position":NSNull.null,@"transform":NSNull.null,
                            @"contents":NSNull.null,@"hidden":NSNull.null,@"path":NSNull.null,
                            @"shadowPath":NSNull.null};
        }
    }
    return self;
}
- (void)dealloc {
    if (_activePath) CGPathRelease(_activePath);
    if (_requestedPath) CGPathRelease(_requestedPath);
    for (CALayer *layer in [_layers arrayByAddingObjectsFromArray:_fallbackLayers]) [layer removeFromSuperlayer];
}
- (BOOL)prepareGlyphPath:(CGPathRef)path identity:(NSString *)identity trait:(UITraitCollection *)trait completion:(void (^)(void))completion {
    if (!path || CGPathIsEmpty(path) || !identity.length) return NO;
    const CGFloat nativeScale=trait.displayScale;
    const CGFloat scale=nativeScale>=1 ? std::min(nativeScale,CGFloat(3)) : 2;
    const BOOL dark=trait.userInterfaceStyle==UIUserInterfaceStyleDark;
    const BOOL sameGeneration=_requestedPath && [_requestedIdentity isEqualToString:identity] &&
        _requestedDark==dark && fabs(_requestedScale-scale)<.001;
    const BOOL sameRequest=sameGeneration && CGPathEqualToPath(_requestedPath,path);
    if (!sameGeneration) { ++_generation; _failures=0; }
    if (!sameRequest) {
        CGPathRef request=CGPathRetain(path);
        if (_requestedPath) CGPathRelease(_requestedPath);
        _requestedPath=request; _requestedIdentity=[identity copy];
        _requestedDark=dark; _requestedScale=scale;
        ++_revision; _readyImages=nil; _readyRevision=0;
    }
    _completion=[completion copy];
    const BOOL compatible=_activePath && _activeImages &&
        [_activeIdentity isEqualToString:identity] &&
        _activeDark==dark && fabs(_activeScale-scale)<.001;
    const BOOL activeReady=compatible && CGPathEqualToPath(_activePath,path);
    if (activeReady) { _completion=nil; return YES; }
    if ((_readyImages && _readyRevision==_revision) || _failures>=2) return YES;
    [self enqueueIfNeeded];
    // A path-shaped edge fallback is available synchronously, so no mask or
    // notification-motion frame waits for the asynchronous distance-field raster.
    return YES;
}
- (void)commitGlyphPath:(CGPathRef)path transform:(CGAffineTransform)transform containerBounds:(CGRect)containerBounds referenceHeight:(CGFloat)referenceHeight {
    if (!path || !_requestedPath || !CGPathEqualToPath(_requestedPath,path)) return;
    if (_readyImages && _readyRevision==_revision) {
        CGPathRef active=CGPathRetain(path);
        if (_activePath) CGPathRelease(_activePath);
        _activePath=active; _activeImages=_readyImages; _readyImages=nil;
        _activeIdentity=[_requestedIdentity copy];
        _activeDark=_requestedDark; _activeScale=_requestedScale;
        for (NSUInteger i=0;i<_layers.count;++i) {
            _layers[i].contentsScale=_activeImages.scale;
            _layers[i].contents=_activeImages.images[i];
        }
    }
    _containerBounds=containerBounds;
    _displayedGlyphBounds=CGPathGetPathBoundingBox(path);
    _placement=transform;
    _compact=FTGlyphCompactEdges(_displayedGlyphBounds,transform,referenceHeight);
    const BOOL exact=!_compact && FTGlyphRasterTransformPreservesRim(transform) &&
        _activeImages && _activePath &&
        [_activeIdentity isEqualToString:_requestedIdentity] &&
        _activeDark==_requestedDark && fabs(_activeScale-_requestedScale)<.001 &&
        CGPathEqualToPath(_activePath,path);
    _usingExactRaster=exact;
    if (exact) {
        for (CAShapeLayer *layer in _fallbackLayers) layer.hidden=YES;
        [self layoutRaster];
        _completion=nil;
    } else {
        for (CALayer *layer in _layers) layer.hidden=YES;
        [self layoutFallbackForPath:path transform:transform bounds:containerBounds];
    }
}

- (void)layoutRaster {
    if (!_usingExactRaster || !_activeImages || !_activePath) return;
    // Only the identical current glyph may display this padded raster. Apply
    // the body's placement directly; never remap an old outline through a bbox.
    CGAffineTransform localPlacement=_placement;
    localPlacement.tx-=CGRectGetMinX(_containerBounds);
    localPlacement.ty-=CGRectGetMinY(_containerBounds);
    const CGRect frame=CGRectApplyAffineTransform(_activeImages.frame,localPlacement);
    for (CALayer *layer in _layers) {
        layer.bounds=(CGRect){CGPointZero,frame.size};
        layer.position=CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame));
        layer.transform=CATransform3DIdentity;
        layer.hidden=!_visible || CGRectIsEmpty(frame) || !layer.contents;
    }
}
- (void)layoutFallbackForPath:(CGPathRef)path transform:(CGAffineTransform)transform bounds:(CGRect)bounds {
    if (!path || CGRectIsEmpty(bounds)) return;
    CGAffineTransform localTransform=transform;
    localTransform.tx-=CGRectGetMinX(bounds);
    localTransform.ty-=CGRectGetMinY(bounds);
    CGPathRef live=CGPathCreateCopyByTransformingPath(path,&localTransform);
    if (!live || CGPathIsEmpty(live)) { if (live) CGPathRelease(live); return; }
    const CGRect layerBounds=CGRectMake(0,0,bounds.size.width,bounds.size.height);
    const CGPoint center=CGPointMake(CGRectGetMidX(bounds),CGRectGetMidY(bounds));
    CAShapeLayer *shadow=_fallbackLayers[0], *rim=_fallbackLayers[1];
    CAShapeLayer *soft=_fallbackLayers[2], *glow=_fallbackLayers[3];
    for (CAShapeLayer *layer in _fallbackLayers) {
        layer.bounds=layerBounds; layer.position=center;
        layer.contentsScale=MAX(1,_requestedScale);
        layer.transform=CATransform3DIdentity;
        layer.path=live;
    }
    const CGFloat edgeScale=FTGlyphRasterStrokeScale(transform);
    const BOOL compact=_compact;
    shadow.shadowRadius=4.0*edgeScale;
    shadow.shadowOffset=CGSizeMake(0,4.0*edgeScale);
    shadow.shadowOpacity=compact ? 0.0 : 0.22;
    rim.lineWidth=3.0*edgeScale;
    soft.lineWidth=8.0*edgeScale;
    glow.lineWidth=2.0*edgeScale;
    shadow.shadowPath=live;
    rim.strokeColor=[UIColor colorWithWhite:0 alpha:(_requestedDark?.22:.13)].CGColor;
    soft.strokeColor=[UIColor colorWithWhite:1 alpha:(_requestedDark?.10:.055)].CGColor;
    glow.strokeColor=[UIColor colorWithWhite:1 alpha:(_requestedDark?.48:.34)].CGColor;
    for (NSUInteger i=0;i<_layers.count;++i) _layers[i].hidden=YES;
    for (NSUInteger i=0;i<_fallbackLayers.count;++i) {
        const BOOL redundantCompactEdge=compact && (i==0 || i==2 || i==3);
        _fallbackLayers[i].hidden=!_visible || redundantCompactEdge;
    }
    CGPathRelease(live);
}
- (void)placeIn:(UIView *)container digitView:(UIView *)digit {
    CALayer *parent=container.layer;
    if (!parent || digit.layer.superlayer!=parent) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    NSArray<CALayer *> *siblings=parent.sublayers;
    NSUInteger i=[siblings indexOfObjectIdenticalTo:digit.layer];
    BOOL before=i!=NSNotFound && i>=2 && siblings[i-2]==_layers[0] && siblings[i-1]==_fallbackLayers[0];
    if (!before) {
        [parent insertSublayer:_layers[0] below:digit.layer];
        [parent insertSublayer:_fallbackLayers[0] above:_layers[0]];
    }
    siblings=parent.sublayers; i=[siblings indexOfObjectIdenticalTo:digit.layer];
    BOOL after=i!=NSNotFound && i+5<siblings.count &&
        siblings[i+1]==_layers[1] && siblings[i+2]==_layers[2] &&
        siblings[i+3]==_fallbackLayers[1] && siblings[i+4]==_fallbackLayers[2] &&
        siblings[i+5]==_fallbackLayers[3];
    if (!after) {
        [parent insertSublayer:_layers[1] above:digit.layer];
        [parent insertSublayer:_layers[2] above:_layers[1]];
        [parent insertSublayer:_fallbackLayers[1] above:_layers[2]];
        [parent insertSublayer:_fallbackLayers[2] above:_fallbackLayers[1]];
        [parent insertSublayer:_fallbackLayers[3] above:_fallbackLayers[2]];
    }
    [CATransaction commit];
}
- (void)refreshWithTrait:(UITraitCollection *)trait visible:(BOOL)visible {
    (void)trait; // Style changes are prepared, not independently displayed here.
    _visible=visible;
    for (CALayer *layer in _layers)
        layer.hidden=!visible || !_usingExactRaster || !layer.contents;
    for (NSUInteger i=0;i<_fallbackLayers.count;++i) {
        const BOOL redundantCompactEdge=_compact && (i==0 || i==2 || i==3);
        _fallbackLayers[i].hidden=!visible || _usingExactRaster || !_fallbackLayers[i].path || redundantCompactEdge;
    }
}
- (void)enqueueIfNeeded {
    if (_busy || !_requestedPath || _attempted==_revision || _failures>=2) return;
    _busy=YES;
    const NSUInteger revision=_attempted=_revision;
    const NSUInteger generation=_generation;
    const CGFloat scale=_requestedScale; const BOOL dark=_requestedDark;
    CGPathRef path=CGPathRetain(_requestedPath);
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once,^{
        queue=dispatch_queue_create("com.ning.clock.glyph-effects",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0));
    });
    __weak FTClockGlyphEffects *weakSelf=self;
    dispatch_async(queue,^{
        @autoreleasepool {
            FTClockGlyphImages *result=nil;
            try { result=FTClockRasterizeGlyph(path,scale,dark); } catch (const std::bad_alloc &) {}
            CGPathRelease(path);
            dispatch_async(dispatch_get_main_queue(),^{
                FTClockGlyphEffects *strong=weakSelf; if (!strong) return;
                strong->_busy=NO;
                if (generation!=strong->_generation || !strong->_requestedPath) {
                    [strong enqueueIfNeeded]; return;
                }
                if (!result) {
                    // A path may already be obsolete while its allocation failure
                    // still belongs to this content/style. Motion must not erase
                    // the failure budget and freeze an incompatible old minute.
                    ++strong->_failures;
                    if (strong->_failures<2) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                            FTClockGlyphEffects *retry=weakSelf;
                            if (retry && retry->_generation==generation && !retry->_busy &&
                                !(retry->_readyImages && retry->_readyRevision==retry->_revision)) {
                                retry->_attempted=NSUIntegerMax; [retry enqueueIfNeeded];
                            }
                        });
                    } else {
                        void (^done)(void)=strong->_completion;
                        strong->_completion=nil;
                        if (done) done();
                    }
                } else if (revision==strong->_revision) {
                    // Only an exact current revision can stage successful images.
                    strong->_failures=0;
                    strong->_readyImages=result; strong->_readyRevision=revision;
                    void (^done)(void)=strong->_completion;
                    if (done) done();
                } else [strong enqueueIfNeeded];
            });
        }
    });
}
- (void)reset {
    ++_revision; ++_generation; _failures=0;
    if (_activePath) CGPathRelease(_activePath); _activePath=NULL;
    if (_requestedPath) CGPathRelease(_requestedPath); _requestedPath=NULL;
    _activeImages=nil; _readyImages=nil; _completion=nil;
    _activeIdentity=nil; _requestedIdentity=nil; _displayedGlyphBounds=CGRectZero;
    _containerBounds=CGRectZero; _usingExactRaster=NO; _compact=NO;
    _readyRevision=0; _attempted=NSUIntegerMax; _visible=NO;
    for (CALayer *layer in [_layers arrayByAddingObjectsFromArray:_fallbackLayers]) {
        layer.hidden=YES; layer.contents=nil;
        if ([layer isKindOfClass:CAShapeLayer.class]) {
            CAShapeLayer *shape=(CAShapeLayer *)layer;
            shape.path=NULL; shape.shadowPath=NULL;
        }
        [layer removeFromSuperlayer];
    }
}
@end
