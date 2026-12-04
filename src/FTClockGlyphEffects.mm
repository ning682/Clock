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

@interface FTClockGlyphCacheEntry : NSObject {
@public
    CGPathRef path;
    CGFloat scale;
    BOOL dark;
    FTClockGlyphImages *images;
}
- (instancetype)initWithPath:(CGPathRef)source scale:(CGFloat)rasterScale dark:(BOOL)isDark images:(FTClockGlyphImages *)raster;
- (BOOL)matchesPath:(CGPathRef)candidate scale:(CGFloat)candidateScale dark:(BOOL)isDark;
@end
@implementation FTClockGlyphCacheEntry
- (instancetype)initWithPath:(CGPathRef)source scale:(CGFloat)rasterScale dark:(BOOL)isDark images:(FTClockGlyphImages *)raster {
    if ((self=[super init])) { path=CGPathRetain(source); scale=rasterScale; dark=isDark; images=raster; }
    return self;
}
- (void)dealloc { if (path) CGPathRelease(path); }
- (BOOL)matchesPath:(CGPathRef)candidate scale:(CGFloat)candidateScale dark:(BOOL)isDark {
    return path && candidate && dark==isDark && scale==candidateScale && CGPathEqualToPath(path,candidate);
}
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
    CGPathRef _activePath, _requestedPath, _runningPath;
    FTClockGlyphImages *_activeImages;
    NSArray<CALayer *> *_layers;
    NSMutableArray<FTClockGlyphCacheEntry *> *_cache;
    CGAffineTransform _placement;
    BOOL _visible, _busy, _requestedDark, _activeDark;
    CGFloat _requestedScale, _activeScale, _runningScale;
    NSUInteger _revision, _runningRevision, _generation, _attemptedRevision, _failures;
    BOOL _runningDark;
    void (^_completion)(void);
}
- (void)enqueueIfNeeded;
- (void)layoutRaster;
- (FTClockGlyphCacheEntry *)cachedEntryForPath:(CGPathRef)path scale:(CGFloat)scale dark:(BOOL)dark;
- (void)cacheImages:(FTClockGlyphImages *)images path:(CGPathRef)path scale:(CGFloat)scale dark:(BOOL)dark;
- (void)notifyCompletionIfReady;
@end

@implementation FTClockGlyphEffects
- (instancetype)init {
    if ((self=[super init])) {
        _layers=@[[CALayer layer],[CALayer layer],[CALayer layer]];
        _layers[2].compositingFilter=@"plusL";
        _placement=CGAffineTransformIdentity;
        _cache=[NSMutableArray arrayWithCapacity:3];
        _attemptedRevision=NSUIntegerMax;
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
    if (_runningPath) CGPathRelease(_runningPath);
    for (CALayer *layer in _layers) [layer removeFromSuperlayer];
}
- (FTClockGlyphCacheEntry *)cachedEntryForPath:(CGPathRef)path scale:(CGFloat)scale dark:(BOOL)dark {
    for (NSUInteger i=0;i<_cache.count;++i) {
        FTClockGlyphCacheEntry *entry=_cache[i];
        if ([entry matchesPath:path scale:scale dark:dark]) {
            if (i) { [_cache removeObjectAtIndex:i]; [_cache insertObject:entry atIndex:0]; }
            return entry;
        }
    }
    return nil;
}
- (void)cacheImages:(FTClockGlyphImages *)images path:(CGPathRef)path scale:(CGFloat)scale dark:(BOOL)dark {
    if (!images || !path) return;
    for (NSInteger i=(NSInteger)_cache.count-1;i>=0;--i)
        if ([_cache[(NSUInteger)i] matchesPath:path scale:scale dark:dark]) [_cache removeObjectAtIndex:(NSUInteger)i];
    [_cache insertObject:[[FTClockGlyphCacheEntry alloc] initWithPath:path scale:scale dark:dark images:images] atIndex:0];
    while (_cache.count>2) [_cache removeLastObject];
}
- (BOOL)prepareGlyphPath:(CGPathRef)path trait:(UITraitCollection *)trait completion:(void (^)(void))completion {
    if (!path || CGPathIsEmpty(path)) return NO;
    const CGFloat nativeScale=trait.displayScale;
    const CGFloat scale=nativeScale>=1 ? std::min(nativeScale,CGFloat(3)) : 2;
    const BOOL dark=trait.userInterfaceStyle==UIUserInterfaceStyleDark;
    const BOOL sameRequest=_requestedPath && CGPathEqualToPath(_requestedPath,path) &&
        _requestedDark==dark && _requestedScale==scale;
    if (!sameRequest) {
        CGPathRef request=CGPathRetain(path);
        if (_requestedPath) CGPathRelease(_requestedPath);
        _requestedPath=request; _requestedDark=dark; _requestedScale=scale;
        ++_revision; _failures=0; _attemptedRevision=NSUIntegerMax;
    }
    _completion=[completion copy];
    if (_activePath && _activeImages && CGPathEqualToPath(_activePath,path) &&
        _activeDark==dark && _activeScale==scale) { _completion=nil; return YES; }
    if ([self cachedEntryForPath:path scale:scale dark:dark]) return YES;
    if (_failures>=2) return YES;
    [self enqueueIfNeeded];
    return NO;
}
- (void)clipDisplayedGlyphAtY:(CGFloat)maxY {
    if (!_activePath || !_activeImages || !isfinite(maxY)) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (CALayer *layer in _layers) {
        CAShapeLayer *mask=[CAShapeLayer layer];
        mask.frame=layer.bounds;
        mask.fillColor=UIColor.whiteColor.CGColor;
        CGMutablePathRef clip=CGPathCreateMutable();
        CGPathAddRect(clip,NULL,CGRectMake(-8192.0,-8192.0,16384.0,
            fmax(maxY-CGRectGetMinY(layer.frame),0.0)));
        mask.path=clip;
        CGPathRelease(clip);
        layer.mask=mask;
    }
    [CATransaction commit];
}
- (void)commitGlyphPath:(CGPathRef)path transform:(CGAffineTransform)transform {
    if (!path || !_requestedPath || !CGPathEqualToPath(_requestedPath,path)) return;
    FTClockGlyphCacheEntry *entry=[self cachedEntryForPath:path scale:_requestedScale dark:_requestedDark];
    const BOOL activeMatch=_activePath && _activeImages &&
        CGPathEqualToPath(_activePath,path) && _activeDark==_requestedDark && _activeScale==_requestedScale;
    if (entry && !activeMatch) {
        if (!_activePath || !CGPathEqualToPath(_activePath,path) || _activeDark!=_requestedDark || _activeScale!=_requestedScale) {
            CGPathRef active=CGPathRetain(path);
            if (_activePath) CGPathRelease(_activePath);
            _activePath=active; _activeImages=entry->images;
            _activeDark=_requestedDark; _activeScale=_requestedScale;
            // Install all three rasters in the caller's body-mask transaction.
            for (NSUInteger i=0;i<_layers.count;++i) {
                _layers[i].contentsScale=_activeImages.scale;
                _layers[i].contents=_activeImages.images[i];
            }
        }
    } else if (!activeMatch && _failures>=2) {
        // Bounded failure permits the body to advance, but never mismatched effects.
        if (_activePath) CGPathRelease(_activePath);
        _activePath=NULL; _activeImages=nil;
        for (CALayer *layer in _layers) { layer.contents=nil; layer.hidden=YES; }
    } else if (!activeMatch) return;
    if (!_activeImages || !_activePath || !CGPathEqualToPath(_activePath,path) ||
        _activeDark!=_requestedDark || _activeScale!=_requestedScale) return;
    _placement=transform;
    [self layoutRaster];
    _completion=nil;
}
- (void)notifyCompletionIfReady {
    if (!_completion || !_requestedPath) return;
    if (![self cachedEntryForPath:_requestedPath scale:_requestedScale dark:_requestedDark] && _failures<2) return;
    void (^done)(void)=_completion;
    _completion=nil;
    done();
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
    if (_busy || !_requestedPath || _attemptedRevision==_revision || _failures>=2) return;
    if ([self cachedEntryForPath:_requestedPath scale:_requestedScale dark:_requestedDark]) return;
    _busy=YES;
    const NSUInteger revision=_attemptedRevision=_revision;
    const NSUInteger generation=_generation;
    const CGFloat scale=_runningScale=_requestedScale;
    const BOOL dark=_runningDark=_requestedDark;
    CGPathRef path=CGPathRetain(_requestedPath);
    if (_runningPath) CGPathRelease(_runningPath);
    _runningPath=CGPathRetain(path);
    _runningRevision=revision;
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once,^{
        queue=dispatch_queue_create("com.ning.clock.glyph-effects",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
    });
    __weak FTClockGlyphEffects *weakSelf=self;
    dispatch_async(queue,^{
        @autoreleasepool {
            FTClockGlyphImages *result=nil;
            try { result=FTClockRasterizeGlyph(path,scale,dark); } catch (const std::bad_alloc &) {}
            dispatch_async(dispatch_get_main_queue(),^{
                FTClockGlyphEffects *strong=weakSelf;
                if (!strong) { CGPathRelease(path); return; }
                if (strong->_generation==generation) {
                    if (result) [strong cacheImages:result path:path scale:scale dark:dark];
                    if (strong->_runningPath) CGPathRelease(strong->_runningPath);
                    strong->_runningPath=NULL;
                    strong->_busy=NO;
                    BOOL cached=strong->_requestedPath &&
                        [strong cachedEntryForPath:strong->_requestedPath scale:strong->_requestedScale dark:strong->_requestedDark]!=nil;
                    BOOL active=strong->_requestedPath && strong->_activePath && strong->_activeImages &&
                        CGPathEqualToPath(strong->_activePath,strong->_requestedPath) &&
                        strong->_activeDark==strong->_requestedDark && strong->_activeScale==strong->_requestedScale;
                    if (!result && strong->_requestedPath && strong->_revision==revision && !cached && !active)
                        ++strong->_failures;
                    if (strong->_requestedPath && (cached || active || strong->_failures>=2))
                        [strong notifyCompletionIfReady];
                    else if (strong->_requestedPath && strong->_failures<2) {
                        strong->_attemptedRevision=NSUIntegerMax;
                        [strong enqueueIfNeeded];
                    }
                } else {
                    if (strong->_runningPath) CGPathRelease(strong->_runningPath);
                    strong->_runningPath=NULL;
                    strong->_busy=NO;
                    if (strong->_requestedPath) [strong enqueueIfNeeded];
                }
                CGPathRelease(path);
            });
        }
    });
}
- (void)reset {
    ++_generation; ++_revision;
    if (_activePath) CGPathRelease(_activePath); _activePath=NULL;
    if (_requestedPath) CGPathRelease(_requestedPath); _requestedPath=NULL;
    if (_runningPath) CGPathRelease(_runningPath); _runningPath=NULL;
    [_cache removeAllObjects];
    _activeImages=nil; _completion=nil;
    _attemptedRevision=NSUIntegerMax; _failures=0; _visible=NO;
    // Keep _busy until the one in-flight callback drains, then latest request starts.
    for (CALayer *layer in _layers) {
        layer.contents=nil; layer.hidden=YES; [layer removeFromSuperlayer];
    }
}
@end
