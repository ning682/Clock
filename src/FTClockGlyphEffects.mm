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

@interface FTClockGlyphEffects () {
    CGPathRef _activePath, _requestedPath;
    NSString *_activeIdentity, *_requestedIdentity;
    CGRect _displayedGlyphBounds;
    FTClockGlyphImages *_activeImages, *_readyImages;
    NSArray<CALayer *> *_layers;
    CGAffineTransform _placement;
    BOOL _visible, _busy, _requestedDark, _activeDark;
    CGFloat _requestedScale, _activeScale;
    NSUInteger _revision, _readyRevision, _attempted, _failures, _generation;
    void (^_completion)(void);
}
- (void)enqueueIfNeeded;
- (void)layoutRaster;
@end

@implementation FTClockGlyphEffects
- (instancetype)init {
    if ((self=[super init])) {
        _layers=@[[CALayer layer],[CALayer layer],[CALayer layer]];
        _layers[2].compositingFilter=@"plusL";
        _placement=CGAffineTransformIdentity;
        _attempted=NSUIntegerMax;
        for (CALayer *layer in _layers) {
            layer.hidden=YES;
            layer.actions=@{@"bounds":NSNull.null,@"position":NSNull.null,@"transform":NSNull.null,
                            @"contents":NSNull.null,@"hidden":NSNull.null};
        }
    }
    return self;
}
- (void)dealloc {
    if (_activePath) CGPathRelease(_activePath);
    if (_requestedPath) CGPathRelease(_requestedPath);
    for (CALayer *layer in _layers) [layer removeFromSuperlayer];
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
    // HGHT changes every animation frame. Reuse this content's last good
    // raster at the live geometry; do not hold the digit waiting for the CPU.
    // A different time, font setting or trait must still await its own raster.
    return compatible;
}
- (void)commitGlyphPath:(CGPathRef)path transform:(CGAffineTransform)transform {
    if (!path || !_requestedPath || !CGPathEqualToPath(_requestedPath,path)) return;
    if (_readyImages && _readyRevision==_revision) {
        CGPathRef active=CGPathRetain(path);
        if (_activePath) CGPathRelease(_activePath);
        _activePath=active; _activeImages=_readyImages; _readyImages=nil;
        _activeIdentity=[_requestedIdentity copy];
        _activeDark=_requestedDark; _activeScale=_requestedScale;
        // This method runs inside the same transaction that installs the body mask.
        for (NSUInteger i=0;i<_layers.count;++i) {
            _layers[i].contentsScale=_activeImages.scale;
            _layers[i].contents=_activeImages.images[i];
        }
    }
    const BOOL compatible=_activeImages && _activePath &&
        [_activeIdentity isEqualToString:_requestedIdentity] &&
        _activeDark==_requestedDark && fabs(_activeScale-_requestedScale)<.001;
    if (!compatible && _failures>=2) {
        // A failed new minute must not inherit the preceding minute's effects.
        if (_activePath) CGPathRelease(_activePath);
        _activePath=NULL; _activeImages=nil; _activeIdentity=nil;
        for (CALayer *layer in _layers) { layer.contents=nil; layer.hidden=YES; }
    }
    if (!compatible) return;
    _displayedGlyphBounds=CGPathGetPathBoundingBox(path);
    _placement=transform;
    [self layoutRaster];
    // Keep the callback while using a temporary fit. A settled frame still
    // needs to install its precise raster when background work completes.
    if (CGPathEqualToPath(_activePath,path)) _completion=nil;
}
- (void)layoutRaster {
    if (!_activeImages || !_activePath || CGRectIsEmpty(_displayedGlyphBounds)) return;
    // Map the complete padded raster from its original glyph bounds to the
    // current HGHT outline, then apply the body's one container transform.
    // Padding must participate in this remap or the glow/shadow will drift.
    const CGRect original=CGPathGetPathBoundingBox(_activePath);
    if (CGRectIsEmpty(original)) return;
    const double sx=_displayedGlyphBounds.size.width/original.size.width;
    const double sy=_displayedGlyphBounds.size.height/original.size.height;
    const CGRect raster=_activeImages.frame;
    const CGRect fitted=CGRectMake(
        _displayedGlyphBounds.origin.x+(raster.origin.x-original.origin.x)*sx,
        _displayedGlyphBounds.origin.y+(raster.origin.y-original.origin.y)*sy,
        raster.size.width*sx,raster.size.height*sy);
    const CGRect frame=CGRectApplyAffineTransform(fitted,_placement);
    for (CALayer *layer in _layers) {
        layer.bounds=(CGRect){CGPointZero,frame.size};
        layer.position=CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame));
        layer.transform=CATransform3DIdentity;
        layer.hidden=!_visible || CGRectIsEmpty(frame) || !layer.contents;
    }
}
- (void)placeIn:(UIView *)container digitView:(UIView *)digit {
    CALayer *parent=container.layer;
    if (!parent || digit.layer.superlayer!=parent) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    NSArray<CALayer *> *siblings=parent.sublayers;
    NSUInteger i=[siblings indexOfObjectIdenticalTo:digit.layer];
    if (i!=NSNotFound && (i==0 || siblings[i-1]!=_layers[0])) [parent insertSublayer:_layers[0] below:digit.layer];
    siblings=parent.sublayers; i=[siblings indexOfObjectIdenticalTo:digit.layer];
    if (i!=NSNotFound && (i+2>=siblings.count || siblings[i+1]!=_layers[1] || siblings[i+2]!=_layers[2])) {
        [parent insertSublayer:_layers[1] above:digit.layer];
        [parent insertSublayer:_layers[2] above:_layers[1]];
    }
    [CATransaction commit];
}
- (void)refreshWithTrait:(UITraitCollection *)trait visible:(BOOL)visible {
    (void)trait; // Style changes are prepared, not independently displayed here.
    _visible=visible;
    for (CALayer *layer in _layers) layer.hidden=!visible || !layer.contents || !_activeImages;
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
    _readyRevision=0; _attempted=NSUIntegerMax; _visible=NO;
    for (CALayer *layer in _layers) {
        layer.contents=nil; layer.hidden=YES; [layer removeFromSuperlayer];
    }
}
@end
