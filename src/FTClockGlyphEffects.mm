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
    FTClockGlyphImages *_activeImages, *_readyImages;
    NSArray<CALayer *> *_layers;
    CGAffineTransform _placement;
    BOOL _visible, _busy, _requestedDark, _activeDark;
    CGFloat _requestedScale, _activeScale;
    NSUInteger _revision, _readyRevision, _attempted, _failures;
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
- (BOOL)prepareGlyphPath:(CGPathRef)path trait:(UITraitCollection *)trait completion:(void (^)(void))completion {
    if (!path || CGPathIsEmpty(path)) return NO;
    const CGFloat nativeScale=trait.displayScale;
    const CGFloat scale=nativeScale>=1 ? std::min(nativeScale,CGFloat(3)) : 2;
    const BOOL dark=trait.userInterfaceStyle==UIUserInterfaceStyleDark;
    const BOOL sameRequest=_requestedPath && CGPathEqualToPath(_requestedPath,path) &&
        _requestedDark==dark && fabs(_requestedScale-scale)<.001;
    if (!sameRequest) {
        CGPathRef request=CGPathRetain(path);
        if (_requestedPath) CGPathRelease(_requestedPath);
        _requestedPath=request; _requestedDark=dark; _requestedScale=scale;
        ++_revision; _readyImages=nil; _readyRevision=0; _failures=0;
    }
    _completion=[completion copy];
    const BOOL activeReady=_activePath && _activeImages && CGPathEqualToPath(_activePath,path) &&
        _activeDark==dark && fabs(_activeScale-scale)<.001;
    if (activeReady) { _completion=nil; return YES; }
    if ((_readyImages && _readyRevision==_revision) || _failures>=2) return YES;
    [self enqueueIfNeeded];
    return NO;
}
- (void)commitGlyphPath:(CGPathRef)path transform:(CGAffineTransform)transform {
    if (!path || !_requestedPath || !CGPathEqualToPath(_requestedPath,path)) return;
    if (_readyImages && _readyRevision==_revision) {
        CGPathRef active=CGPathRetain(path);
        if (_activePath) CGPathRelease(_activePath);
        _activePath=active; _activeImages=_readyImages; _readyImages=nil;
        _activeDark=_requestedDark; _activeScale=_requestedScale;
        // This method runs inside the same transaction that installs the body mask.
        for (NSUInteger i=0;i<_layers.count;++i) {
            _layers[i].contentsScale=_activeImages.scale;
            _layers[i].contents=_activeImages.images[i];
        }
    }
    if ((!_activeImages || !_activePath || !CGPathEqualToPath(_activePath,path) ||
         _activeDark!=_requestedDark || fabs(_activeScale-_requestedScale)>=.001) && _failures>=2) {
        // Under sustained allocation failure the current time still updates;
        // never present a previous minute's effects on the new outline.
        if (_activePath) CGPathRelease(_activePath);
        _activePath=NULL; _activeImages=nil;
        for (CALayer *layer in _layers) { layer.contents=nil; layer.hidden=YES; }
    }
    if (!_activeImages || !_activePath || !CGPathEqualToPath(_activePath,path)) return;
    _placement=transform;
    [self layoutRaster];
    _completion=nil;
}
- (void)layoutRaster {
    if (!_activeImages) return;
    // T is in container coordinates and maps the complete padded bitmap, not
    // just its glyph bounds. No extra digit origin, inferred bbox ratio or flip.
    const CGRect frame=CGRectApplyAffineTransform(_activeImages.frame,_placement);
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
                if (revision==strong->_revision && strong->_requestedPath) {
                    if (result) {
                        // Staging is deliberately invisible. The host chooses the
                        // latest placement and commits body plus all effects.
                        strong->_readyImages=result; strong->_readyRevision=revision;
                        void (^done)(void)=strong->_completion;
                        if (done) done();
                    } else {
                        ++strong->_failures;
                        if (strong->_failures<2) {
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                                FTClockGlyphEffects *retry=weakSelf;
                                if (retry && retry->_revision==revision) {
                                    retry->_attempted=NSUIntegerMax; [retry enqueueIfNeeded];
                                }
                            });
                        } else {
                            void (^done)(void)=strong->_completion;
                            strong->_completion=nil;
                            if (done) done();
                        }
                    }
                } else [strong enqueueIfNeeded];
            });
        }
    });
}
- (void)reset {
    ++_revision;
    if (_activePath) CGPathRelease(_activePath); _activePath=NULL;
    if (_requestedPath) CGPathRelease(_requestedPath); _requestedPath=NULL;
    _activeImages=nil; _readyImages=nil; _completion=nil;
    _readyRevision=0; _attempted=NSUIntegerMax; _visible=NO;
    for (CALayer *layer in _layers) {
        layer.contents=nil; layer.hidden=YES; [layer removeFromSuperlayer];
    }
}
@end
