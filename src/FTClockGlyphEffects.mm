#import "FTClockGlyphEffects.h"
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#include "FTClockGlyphRaster.h"
#include <new>

@interface FTClockGlyphImages : NSObject
@property(nonatomic) CGRect frame;
@property(nonatomic) CGRect glyphBounds;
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
    result.glyphBounds = box;
    result.images = images;
    return result;
}

@interface FTClockGlyphEffects () {
    CGPathRef _path;
    NSArray<CALayer *> *_layers;
    BOOL _visible, _dark, _busy;
    CGFloat _scale;
    CGPoint _digitOrigin;
    CGRect _rasterFrame, _rasterGlyphBounds, _glyphBounds;
    NSUInteger _revision, _attempted, _styleGeneration;
}
- (void)enqueueIfNeeded;
- (void)clearImages;
- (void)layoutRaster;
@end

@implementation FTClockGlyphEffects
- (instancetype)init {
    if ((self=[super init])) {
        _layers = @[[CALayer layer],[CALayer layer],[CALayer layer]];
        _layers[2].compositingFilter = @"plusL";
        for (CALayer *layer in _layers) {
            layer.hidden = YES;
            layer.actions = @{@"bounds":NSNull.null,@"position":NSNull.null,@"contents":NSNull.null,@"hidden":NSNull.null};
        }
    }
    return self;
}
- (void)dealloc {
    if (_path) CGPathRelease(_path);
    for (CALayer *layer in _layers) [layer removeFromSuperlayer];
}
- (void)clearImages {
    for (CALayer *layer in _layers) { layer.contents = nil; layer.hidden = YES; }
}
- (void)setGlyphPath:(CGPathRef)path {
    if (_path == path || (_path && path && CGPathEqualToPath(_path,path))) return;
    CGPathRef replacement = path ? CGPathRetain(path) : NULL;
    if (_path) CGPathRelease(_path);
    _path = replacement;
    ++_revision;
    _glyphBounds = path ? CGPathGetPathBoundingBox(path) : CGRectNull;
    if (path) [self layoutRaster];
    else { ++_styleGeneration; [self clearImages]; }
}
- (void)layoutRaster {
    if (!_layers[0].contents || CGRectIsEmpty(_rasterGlyphBounds) || CGRectIsEmpty(_glyphBounds)) return;
    // Until the replacement raster is ready, map the last good frame to
    // the live glyph geometry. Shape, rim and shadow move in the same commit.
    const double sx = CGRectGetWidth(_glyphBounds)/CGRectGetWidth(_rasterGlyphBounds);
    const double sy = CGRectGetHeight(_glyphBounds)/CGRectGetHeight(_rasterGlyphBounds);
    const CGRect frame = CGRectMake(
        _digitOrigin.x+CGRectGetMinX(_glyphBounds)+sx*(CGRectGetMinX(_rasterFrame)-CGRectGetMinX(_rasterGlyphBounds)),
        _digitOrigin.y+CGRectGetMinY(_glyphBounds)+sy*(CGRectGetMinY(_rasterFrame)-CGRectGetMinY(_rasterGlyphBounds)),
        sx*_rasterFrame.size.width,sy*_rasterFrame.size.height);
    for (CALayer *layer in _layers) layer.frame=frame;
}
- (void)placeIn:(UIView *)container digitView:(UIView *)digit {
    CALayer *parent = container.layer;
    if (!parent || digit.layer.superlayer != parent) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    const CGPoint origin = [digit.layer convertPoint:CGPointZero toLayer:parent];
    if (!CGPointEqualToPoint(origin,_digitOrigin)) {
        _digitOrigin = origin;
        [self layoutRaster];
    }
    NSArray<CALayer *> *siblings = parent.sublayers;
    NSUInteger i = [siblings indexOfObjectIdenticalTo:digit.layer];
    if (i != NSNotFound && (i == 0 || siblings[i-1] != _layers[0]))
        [parent insertSublayer:_layers[0] below:digit.layer];
    siblings = parent.sublayers;
    i = [siblings indexOfObjectIdenticalTo:digit.layer];
    if (i != NSNotFound && (i+2 >= siblings.count || siblings[i+1] != _layers[1] || siblings[i+2] != _layers[2])) {
        [parent insertSublayer:_layers[1] above:digit.layer];
        [parent insertSublayer:_layers[2] above:_layers[1]];
    }
    [CATransaction commit];
}
- (void)refreshWithTrait:(UITraitCollection *)trait visible:(BOOL)visible {
    const CGFloat nativeScale = trait.displayScale;
    const CGFloat scale = nativeScale >= 1 ? std::min(nativeScale,CGFloat(3)) : 2;
    const BOOL dark = trait.userInterfaceStyle == UIUserInterfaceStyleDark;
    if (_dark != dark || _scale != scale) {
        _dark = dark;
        _scale = scale;
        ++_revision;
        ++_styleGeneration;
        [self clearImages];
    }
    _visible = visible;
    for (CALayer *layer in _layers) layer.hidden = !visible || !layer.contents || CGRectIsEmpty(_glyphBounds);
    [self enqueueIfNeeded];
}
- (void)enqueueIfNeeded {
    if (_busy || !_visible || !_path || _attempted == _revision) return;
    _busy = YES;
    const NSUInteger revision = _attempted = _revision;
    const NSUInteger generation = _styleGeneration;
    const CGFloat scale = _scale;
    const BOOL dark = _dark;
    CGPathRef path = CGPathRetain(_path);
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.ning.clock.glyph-effects", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0));
    });
    __weak FTClockGlyphEffects *weakSelf = self;
    dispatch_async(queue, ^{
        @autoreleasepool {
            FTClockGlyphImages *result = nil;
            try { result = FTClockRasterizeGlyph(path,scale,dark); }
            catch (const std::bad_alloc &) { }
            CGPathRelease(path);
            dispatch_async(dispatch_get_main_queue(), ^{
                FTClockGlyphEffects *strong = weakSelf;
                if (!strong) return;
                strong->_busy = NO;
                // Scale the last good raster while moving. Commit a replacement
                // only for the current outline, never an obsolete async result.
                if (result && strong->_path && generation == strong->_styleGeneration &&
                    revision == strong->_revision) {
                    [CATransaction begin]; [CATransaction setDisableActions:YES];
                    strong->_rasterFrame = result.frame;
                    strong->_rasterGlyphBounds = result.glyphBounds;
                    [strong->_layers enumerateObjectsUsingBlock:^(CALayer *layer, NSUInteger i, BOOL *) {
                        layer.contentsScale = result.scale;
                        layer.contents = result.images[i];
                        layer.hidden = !strong->_visible || CGRectIsEmpty(strong->_glyphBounds);
                    }];
                    [strong layoutRaster];
                    [CATransaction commit];
                }
                [strong enqueueIfNeeded];
            });
        }
    });
}
- (void)reset {
    [self setGlyphPath:NULL];
    _visible = NO;
    [self clearImages];
    for (CALayer *layer in _layers) [layer removeFromSuperlayer];
}
@end
