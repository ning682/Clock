#!/usr/bin/env python3
"""Actual production fill-union pixels, full optics and bounded current-path motion."""
from pathlib import Path
import runpy,sys,subprocess,tempfile,unittest
ROOT=Path(__file__).resolve().parents[1]
FONT=ROOT/'resources/Clock-SFAdaptiveSoftNumeric.ttf'
FONT_TEST=runpy.run_path(str(ROOT/'tools/test_font_height.py'))
extract=FONT_TEST['extract_function'];FONT_NATIVE=FONT_TEST['NATIVE_PREFIX']
PREFIX=r'''
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cmath>
static dispatch_semaphore_t permits;
static std::atomic<int> started{0}, finished{0}, blocked{0}, failRemaining{0};
static std::atomic<bool> gateRaster{true};
static std::atomic<bool> useSchedulingPixel{false};
static int notifications=0; // Main-thread completion count, distinct from worker finish.
enum { UIUserInterfaceStyleDark=2 };
@interface UITraitCollection : NSObject
@property(nonatomic) CGFloat displayScale;
@property(nonatomic) NSInteger userInterfaceStyle;
@end
@implementation UITraitCollection @end
@interface UIColor : NSObject { CGColorRef _color; }
@property(nonatomic,readonly) CGColorRef CGColor;
+ (instancetype)clearColor;
+ (instancetype)blackColor;
+ (instancetype)whiteColor;
+ (instancetype)colorWithWhite:(CGFloat)white alpha:(CGFloat)alpha;
@end
@implementation UIColor
+ (instancetype)clearColor { return [self colorWithWhite:0 alpha:0]; }
+ (instancetype)blackColor { return [self colorWithWhite:0 alpha:1]; }
+ (instancetype)whiteColor { return [self colorWithWhite:1 alpha:1]; }
+ (instancetype)colorWithWhite:(CGFloat)white alpha:(CGFloat)alpha {
    UIColor *value=[self new];
    value->_color=CGColorCreateGenericGray(white,alpha);
    require(value->_color!=nullptr,"real CGColor allocation");
    return value;
}
- (CGColorRef)CGColor { return _color; }
- (void)dealloc { if (_color) CGColorRelease(_color); }
@end
@interface UIView : NSObject
@property(nonatomic,strong) CALayer *layer;
@end
@implementation UIView @end
'''
RASTER=r'''
static FTClockGlyphImages *FTClockRasterizeGlyph(CGPathRef path, CGFloat scale, BOOL dark, size_t budget=1400000) {
    if (budget<1400000) return FTClockRealRasterizeGlyph(path,scale,dark,budget);
    ++started;
    if (gateRaster) {
        ++blocked;
        require(dispatch_semaphore_wait(permits,dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC))==0,"raster gate timeout: missing permit");
        --blocked;
    }
    FTClockGlyphImages *result=nil;
    if (failRemaining.load()>0) { --failRemaining; ++finished; return nil; }
    if (!useSchedulingPixel) {
        result=FTClockRealRasterizeGlyph(path,scale,dark);
        ++finished; return result;
    }
    // Explicit 1px scheduling substitute, never used for real edge/pixel claims.
    const CGRect bounds=CGPathGetPathBoundingBox(path);
    unsigned char pixel[4]={255,255,255,255};
    CFDataRef bytes=CFDataCreate(nullptr,pixel,4);
    CGDataProviderRef provider=CGDataProviderCreateWithCFData(bytes);
    CGColorSpaceRef colors=CGColorSpaceCreateDeviceRGB();
    CGImageRef image=CGImageCreate(1,1,8,32,4,colors,kCGImageAlphaPremultipliedLast,provider,nullptr,false,kCGRenderingIntentDefault);
    require(image!=nullptr,"test raster allocation");
    result=[FTClockGlyphImages new];
    result.frame=CGRectInset(bounds,-20,-20); result.scale=scale;
    id value=CFBridgingRelease(image); result.images=@[value,value,value];
    CGColorSpaceRelease(colors); CGDataProviderRelease(provider); CFRelease(bytes);
    ++finished; return result;
}
'''
HELPERS=r'''
static void pump(double seconds) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:seconds];
    while(deadline.timeIntervalSinceNow>0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.001]];
}
static void until(BOOL (^done)(void),const char *why) {
    for(int i=0;i<4000 && !done();++i) pump(.001);
    require(done(),why);
}
struct Witness { CGPoint point; bool inside; };
struct Glyph { CGPathRef path; std::vector<Witness> witnesses; };
static Glyph glyph(FTClockFontStore *store,double height,NSString *text=@"08:80") {
    id font=[store fontAtPointSize:75 heightAxis:height];
    CTFontRef ct=(__bridge CTFontRef)font;
    NSDictionary *axes=CFBridgingRelease(CTFontCopyVariation(ct));
    require(std::abs([axes[tag(HGHT)] doubleValue]-height)<.02,"requested real HGHT variation applied");
    CGMutablePathRef line=CGPathCreateMutable();
    Glyph result={line,{}}; double x=0;
    for (NSUInteger i=0;i<text.length;++i) {
        UniChar ch=[text characterAtIndex:i]; CGGlyph g=0;
        require(CTFontGetGlyphsForCharacters(ct,&ch,&g,1) && g,"packaged digit/colon glyph mapping");
        CGPathRef raw=CTFontCreatePathForGlyph(ct,g,nullptr);
        require(raw && !CGPathIsEmpty(raw),"real glyph has contours");
        CGAffineTransform flip=CGAffineTransformMake(1,0,0,-1,x,0);
        CGPathRef p=CGPathCreateCopyByTransformingPath(raw,&flip);
        CGPathAddPath(line,nullptr,p);
        CGRect b=CGPathGetPathBoundingBox(p);
        if (ch=='0') {
            CGPoint hole=CGPointMake(CGRectGetMidX(b),CGRectGetMidY(b));
            require(!CGPathContainsPoint(p,nullptr,hole,false),"actual zero contains an open counter");
            result.witnesses.push_back({hole,false});
            bool found=false;
            for(int j=1;j<256;++j) {
                CGPoint ink=CGPointMake(b.origin.x+b.size.width*j/256.0,hole.y);
                if(CGPathContainsPoint(p,nullptr,ink,false)) {
                    result.witnesses.push_back({ink,true}); found=true; break;
                }
            }
            require(found,"real zero has ink beside its counter");
        }
        if (ch==':') {
            std::vector<std::pair<int,int>> runs;
            int start=-1;
            for(int j=0;j<=512;++j) {
                CGPoint q=CGPointMake(CGRectGetMidX(b),b.origin.y+b.size.height*j/512.0);
                bool ink=j<512 && CGPathContainsPoint(p,nullptr,q,false);
                if(ink && start<0) start=j;
                if(!ink && start>=0) { runs.push_back({start,j-1}); start=-1; }
            }
            require(runs.size()==2,"real colon has two separately filled dots");
            for(auto run:runs) result.witnesses.push_back({CGPointMake(CGRectGetMidX(b),
                b.origin.y+b.size.height*(run.first+run.second)/1024.0),true});
            result.witnesses.push_back({CGPointMake(CGRectGetMidX(b),b.origin.y+
                b.size.height*(runs[0].second+runs[1].first)/1024.0),false});
        }
        CGSize advance={}; CTFontGetAdvancesForGlyphs(ct,kCTFontOrientationHorizontal,&g,&advance,1);
        x+=advance.width;
        CGPathRelease(raw); CGPathRelease(p);
    }
    require(result.witnesses.size()>=5,"real digit holes and colon witnesses exist");
    return result;
}
static void checkWitnesses(CGPathRef path,const Glyph &g,CGAffineTransform t,CGRect bounds) {
    t.tx-=bounds.origin.x; t.ty-=bounds.origin.y;
    CGPathRef placed=CGPathCreateCopyByTransformingPath(path,&t);
    require(placed!=nullptr,"current real font path transforms into the rendered container");
    for(auto witness:g.witnesses) {
        CGPoint q=CGPointApplyAffineTransform(witness.point,t);
        require(bool(CGPathContainsPoint(placed,nullptr,q,false))==witness.inside,
                "current transformed outline preserves real colon dots, gap and digit holes");
    }
    CGPathRelease(placed);
}
static CGPathRef productionGlyph(FTClockFontStore *store,double fraction,CGAffineTransform *placement,double *reference) {
    const CGRect source=CGRectMake(17,40,340,80);
    id previous=[store fontAtPointSize:60 heightAxis:300];
    double axis=0,natural=0,available=0;
    id full=FTClockCoreRenderFont(store,previous,@"05:89",source,DBL_MAX,&axis,nullptr,&natural,&available);
    require(full!=nil,"production unconstrained font exists");
    *reference=natural-FTClockFit::verticalInsets;
    id minimum=[store fontAtPointSize:75 heightAxis:store.minimumHeightAxis];
    double floorNatural=CGRectGetHeight(FTClockLineBounds(@"05:89",minimum,CGRectZero))+FTClockFit::verticalInsets;
    double nearest=fraction>=1 ? DBL_MAX : source.origin.y+FTClockFit::obstacleGap+
        floorNatural+(natural-floorNatural)*fraction;
    id font=FTClockCoreRenderFont(store,previous,@"05:89",source,nearest,&axis,nullptr,&natural,&available);
    CGRect rawBounds=CGRectZero; double advance=0;
    CGPathRef raw=FTClockCoreCreateGlyphPath(@"05:89",font,&rawBounds,&advance);
    require(raw && !CGPathIsEmpty(raw),"production font produces actual CoreText run path");
    rawBounds=CGPathGetPathBoundingBox(raw);
    CGAffineTransform normalize={1,0,0,-1,-CGRectGetMinX(rawBounds),CGRectGetMaxY(rawBounds)};
    CGPathRef local=CGPathCreateCopyByTransformingPath(raw,&normalize); CGPathRelease(raw);
    CGRect b=CGPathGetPathBoundingBox(local);
    CGSize canvas=CGSizeMake(fmax(ceil(fmax(b.size.width,advance)+40.0),340.0),fmax(b.size.height+24.0,80.0));
    *placement=FTClockCoreGlyphPlacement(b,source,canvas,available);
    printf("PRODUCTION fraction=%.2f HGHT=%.6f height=%.6f reference=%.6f placement=%.6f\n",fraction,axis,b.size.height,*reference,placement->d);
    return local;
}
'''
TEST=r'''#import <ImageIO/ImageIO.h>
static NSArray<CALayer *> *layers(FTClockGlyphEffects *f) { return [f valueForKey:@"layers"]; }
static CGPathRef placed(CGPathRef p,CGAffineTransform t,CGRect bounds) {
    t.tx-=bounds.origin.x; t.ty-=bounds.origin.y;
    return CGPathCreateCopyByTransformingPath(p,&t);
}
static std::vector<uint8_t> imageBytes(CGImageRef image) {
    CFDataRef data=CGDataProviderCopyData(CGImageGetDataProvider(image));
    require(data!=nullptr,"real image provider data");
    const uint8_t *p=CFDataGetBytePtr(data);
    std::vector<uint8_t> bytes(p,p+CFDataGetLength(data)); CFRelease(data); return bytes;
}
static std::vector<uint8_t> fillMask(CGPathRef path,FTClockGlyphImages *images,bool stroke=false) {
    CGImageRef image=(__bridge CGImageRef)images.images[0];
    size_t w=CGImageGetWidth(image),h=CGImageGetHeight(image);
    std::vector<uint8_t> mask(w*h);
    CGContextRef c=CGBitmapContextCreate(mask.data(),w,h,8,w,nullptr,kCGImageAlphaOnly);
    require(c!=nullptr,"independent real Quartz fill allocation");
    CGContextTranslateCTM(c,-images.frame.origin.x*images.scale,h+images.frame.origin.y*images.scale);
    CGContextScaleCTM(c,images.scale,-images.scale);
    CGContextSetShouldAntialias(c,true); CGContextSetGrayFillColor(c,1,1);
    CGContextSetGrayStrokeColor(c,1,1); CGContextSetLineWidth(c,1.0/images.scale);
    CGContextAddPath(c,path);
    if(stroke) CGContextStrokePath(c); else CGContextFillPath(c);
    CGContextRelease(c); return mask;
}
static size_t seams=0,pixelCases=0,pixelCount=0;
static void assertPixels(FTClockGlyphEffects *f,CGPathRef path,CGAffineTransform t,CGRect bounds,const char *label,bool fullQuality) {
    FTClockGlyphImages *active=[f valueForKey:@"activeImages"];
    require(active!=nil && active.images.count==3,"three actual optical image buffers exist");
    CGPathRef live=placed(path,t,bounds);
    CGImageRef first=(__bridge CGImageRef)active.images[0];
    int w=int(CGImageGetWidth(first)),h=int(CGImageGetHeight(first)); size_t n=size_t(w)*h;
    require(n>0 && n<=(fullQuality?1400000:120000),"current bitmap satisfies production quality budget");
    auto mask=fillMask(live,active),stroke=fillMask(live,active,true);
    std::vector<uint8_t> expected[3]; for(auto &x:expected)x.resize(n*4);
    const CGRect box=CGPathGetPathBoundingBox(live);
    const double area=(box.size.width+2*FTGlyphRaster::padding+4)*(box.size.height+2*FTGlyphRaster::padding+4);
    const double fullScale=std::min(3.0,std::sqrt(1400000.0/area));
    bool dark=[[f valueForKey:@"dark"] boolValue];
    FTGlyphRaster::renderShadow(mask.data(),w,h,active.scale,expected[0].data());
    FTGlyphRaster::renderRim(mask.data(),w,h,dark,expected[1].data(),expected[2].data(),active.scale/fullScale);
    size_t ink=0; for(auto a:mask)ink+=a>0; require(ink>4,"real font nonzero union mask contains ink");
    auto distance=FTGlyphRaster::signedDistance(mask.data(),w,h);
    size_t internal=0;
    for(size_t i=0;i<n;++i) if(stroke[i]>80 && distance[i]/(active.scale/fullScale)<-4) ++internal;
    seams+=internal;
    for(NSUInteger k=0;k<3;++k) {
        auto bytes=imageBytes((__bridge CGImageRef)active.images[k]);
        require(bytes==expected[k],"all actual shadow/shade/glow pixels equal independent current nonzero-fill oracle");
        size_t nonzero=0; for(size_t i=3;i<bytes.size();i+=4) nonzero+=bytes[i]>0;
        require(nonzero>0,"shadow, dark edge and additive soft light each have nonzero production pixels");
        CALayer *layer=layers(f)[k]; require(layer.contents && !layer.hidden,"each optical layer visible and populated");
        require(layer.contents==active.images[k],"displayed CALayer contents use verified actual image");
        require(std::abs(layer.bounds.size.width-active.frame.size.width)<.0001 && std::abs(layer.bounds.size.height-active.frame.size.height)<.0001,"no old bounding-box remapping");
        require(CATransform3DIsIdentity(layer.transform),"current-space raster not warped by residual layer transform");
        require(std::abs(layer.position.x-bounds.origin.x-CGRectGetMidX(active.frame))<.0001 &&
                std::abs(layer.position.y-bounds.origin.y-CGRectGetMidY(active.frame))<.0001,
                "nonzero body frame origin restored in common parent coordinates");
    }
    ++pixelCases;pixelCount+=n;
    printf("PIXELS %s quality=%s %dx%d scale=%.6f internal_stroke_witnesses=%zu all_three_exact=YES\n",label,fullQuality?"final":"preview",w,h,active.scale,internal);
    CGPathRelease(live);
}
static void savePNG(FTClockGlyphEffects *f,CGPathRef p,CGAffineTransform t,CGRect bounds,NSString *directory,NSString *name) {
    FTClockGlyphImages *a=[f valueForKey:@"activeImages"]; CGPathRef live=placed(p,t,bounds);
    auto mask=fillMask(live,a);CGPathRelease(live);
    CGImageRef first=(__bridge CGImageRef)a.images[0];size_t w=CGImageGetWidth(first),h=CGImageGetHeight(first);
    auto shadow=imageBytes(first),shade=imageBytes((__bridge CGImageRef)a.images[1]),glow=imageBytes((__bridge CGImageRef)a.images[2]);
    std::vector<uint8_t> rgba(w*h*4);
    for(size_t i=0;i<w*h;++i) {
        double alpha=mask[i]/255.0*.72,black=shadow[i*4+3]/255.0,edge=shade[i*4+3]/255.0,light=glow[i*4+3]/255.0;
        double bg[]={.16,.40,.72};
        for(int k=0;k<3;++k) { double v=bg[k]*(1-black);v=v*(1-alpha)+.94*alpha;v=v*(1-edge);rgba[i*4+k]=FTGlyphRaster::byte(v+light); }
        rgba[i*4+3]=255;
    }
    CGColorSpaceRef cs=CGColorSpaceCreateDeviceRGB();
    CGContextRef c=CGBitmapContextCreate(rgba.data(),w,h,8,w*4,cs,kCGImageAlphaPremultipliedLast);
    CGImageRef image=CGBitmapContextCreateImage(c);
    NSURL *url=[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:[name stringByAppendingString:@".png"]]];
    CGImageDestinationRef dest=CGImageDestinationCreateWithURL((__bridge CFURLRef)url,CFSTR("public.png"),1,nullptr);
    require(dest!=nullptr,"create PNG pixel evidence");CGImageDestinationAddImage(dest,image,nullptr);
    require(CGImageDestinationFinalize(dest),"write actual production optical pixel evidence");
    CFRelease(dest);CGImageRelease(image);CGContextRelease(c);CGColorSpaceRelease(cs);
}
static void layerOrder(FTClockGlyphEffects *f,CALayer *digit) {
    NSArray *s=digit.superlayer.sublayers;NSUInteger i=[s indexOfObjectIdenticalTo:digit];auto e=layers(f);
    require(i>=1 && i+2<s.count && s[i-1]==e[0] && s[i+1]==e[1] && s[i+2]==e[2],"shadow below body; shade then additive soft light above");
}
static CGPathRef singleGlyph(FTClockFontStore *store,UniChar ch,double axis) {
    CTFontRef font=(__bridge CTFontRef)[store fontAtPointSize:75 heightAxis:axis];CGGlyph g=0;
    require(CTFontGetGlyphsForCharacters(font,&ch,&g,1) && g,"real requested glyph exists");
    CGPathRef raw=CTFontCreatePathForGlyph(font,g,nullptr);CGAffineTransform flip=CGAffineTransformMakeScale(1,-1);
    CGPathRef result=CGPathCreateCopyByTransformingPath(raw,&flip);CGPathRelease(raw);return result;
}
int main(int argc,const char **argv) { @autoreleasepool {
    require(argc==3,"exact packaged font and evidence directory arguments");
    NSString *output=[NSString stringWithUTF8String:argv[2]];
    [[NSFileManager defaultManager] createDirectoryAtPath:output withIntermediateDirectories:YES attributes:nil error:nullptr];
    permits=dispatch_semaphore_create(0);gateRaster=false;useSchedulingPixel=false;
    FTClockFontStore *store=[[FTClockFontStore alloc] initWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]]];
    UITraitCollection *trait=[UITraitCollection new];trait.displayScale=3;trait.userInterfaceStyle=1;
    FTClockGlyphEffects *f=[FTClockGlyphEffects new];CGRect bounds=CGRectMake(37,19,500,900);
    UIView *container=[UIView new],*digit=[UIView new];container.layer=[CALayer layer];digit.layer=[CALayer layer];
    container.layer.bounds=bounds;[container.layer addSublayer:digit.layer];[f placeIn:container digitView:digit];layerOrder(f,digit.layer);
    void (^completion)(void)=^{++notifications;};
    CGAffineTransform T=CGAffineTransformMake(1,0,0,1,72,80);
    double worstPreviewMS=0;
    for(int theme=1;theme<=2;++theme) {
        trait.userInterfaceStyle=theme;
        for(UniChar ch : {UniChar('0'),UniChar('5'),UniChar('8'),UniChar('9'),UniChar(':')}) {
            CGPathRef p=singleGlyph(store,ch,100);CGAffineTransform t=T;t.a=.65;t.d=.45;
            int prior=notifications;
            require([f prepareGlyphPath:p identity:@"real-small-0589-colon" trait:trait completion:completion],"prepare actual small glyph");
            [f commitGlyphPath:p transform:t containerBounds:bounds referenceHeight:300];[f refreshWithTrait:trait visible:YES];
            char label[80];snprintf(label,sizeof(label),"single-%c-theme-%d",char(ch),theme);
            assertPixels(f,p,t,bounds,label,false);
            until(^BOOL{return notifications>prior;},"real single-glyph full raster ready");
            [f commitGlyphPath:p transform:t containerBounds:bounds referenceHeight:300];assertPixels(f,p,t,bounds,label,true);
            CGPathRelease(p);
        }
        for(double fraction : {1.0,.5,.2,0.0,1.0}) {
            CGAffineTransform t;double reference;CGPathRef p=productionGlyph(store,fraction,&t,&reference);
            int prior=notifications;
            require([f prepareGlyphPath:p identity:@"real-production-05:89" trait:trait completion:completion],"prepare production RenderFont HGHT glyph");
            CFAbsoluteTime begin=CFAbsoluteTimeGetCurrent();
            [f commitGlyphPath:p transform:t containerBounds:bounds referenceHeight:reference];
            worstPreviewMS=std::max(worstPreviewMS,(CFAbsoluteTimeGetCurrent()-begin)*1000);
            [f refreshWithTrait:trait visible:YES];
            char label[80];snprintf(label,sizeof(label),"production-fraction-%.2f-theme-%d",fraction,theme);
            assertPixels(f,p,t,bounds,label,false);
            until(^BOOL{return notifications>prior;},"production HGHT full raster ready");
            [f commitGlyphPath:p transform:t containerBounds:bounds referenceHeight:reference];assertPixels(f,p,t,bounds,label,true);
            savePNG(f,p,t,bounds,output,[NSString stringWithUTF8String:label]);
            int before=started;FTClockGlyphImages *same=[f valueForKey:@"activeImages"];
            for(int j=0;j<4;++j) {
                [f prepareGlyphPath:p identity:@"real-production-05:89" trait:trait completion:completion];
                [f commitGlyphPath:p transform:t containerBounds:bounds referenceHeight:reference];
                [f refreshWithTrait:trait visible:NO];
                for(CALayer *layer in layers(f))require(layer.hidden && layer.contents,"hidden keeps each verified optical buffer");
                [f refreshWithTrait:trait visible:YES];assertPixels(f,p,t,bounds,"stop-hide-show",true);
            }
            pump(.01);require(started==before && [f valueForKey:@"activeImages"]==same,"settled geometry and hide/show never restart or replace pixels");
            CGPathRelease(p);
        }
    }
    // Hold real high-quality work; every moving frame still has current-mask
    // shadow, shade and soft light pixels. No 1px scheduling stand-ins are used.
    gateRaster=true;int startCount=started,prior=notifications;
    Glyph a=glyph(store,300),b=glyph(store,140),c=glyph(store,220);
    [f prepareGlyphPath:a.path identity:@"motion" trait:trait completion:completion];
    [f commitGlyphPath:a.path transform:T containerBounds:bounds referenceHeight:300];
    until(^BOOL{return started>startCount && blocked>0;},"delayed full raster actually blocked");
    for(int j=0;j<6;++j) {
        CGPathRef p=j%2?c.path:b.path;CGAffineTransform t=T;t.c=.025*j;t.d=.35+.08*j;t.tx+=j*3;
        [f prepareGlyphPath:p identity:@"motion" trait:trait completion:completion];
        [f commitGlyphPath:p transform:t containerBounds:bounds referenceHeight:300];
        assertPixels(f,p,t,bounds,"non-affine-current-motion",false);
    }
    CGAffineTransform last=T;last.c=.125;last.d=.75;last.tx+=15;
    checkWitnesses(c.path,c,last,bounds);
    dispatch_semaphore_signal(permits);
    until(^BOOL{return started>startCount+1 && blocked>0;},"stale worker discarded; latest-only request starts");
    require(notifications==prior,"stale HGHT ready never notifies or replaces preview");
    assertPixels(f,c.path,last,bounds,"stale-ready-keeps-current-pixels",false);
    dispatch_semaphore_signal(permits);
    until(^BOOL{return notifications>prior;},"latest current geometry ready");
    [f commitGlyphPath:c.path transform:last containerBounds:bounds referenceHeight:300];assertPixels(f,c.path,last,bounds,"latest-ready",true);
    // Reset during a real outstanding job, then restore a large current glyph.
    startCount=started;prior=notifications;
    [f prepareGlyphPath:b.path identity:@"old-before-reset" trait:trait completion:completion];
    [f commitGlyphPath:b.path transform:T containerBounds:bounds referenceHeight:300];
    until(^BOOL{return started>startCount && blocked>0;},"reset scenario full raster blocked");
    [f reset];for(CALayer *layer in layers(f)) require(layer.hidden && !layer.contents && !layer.superlayer,"reset clears and detaches all optical images");
    [f prepareGlyphPath:a.path identity:@"restored-large" trait:trait completion:completion];
    [f commitGlyphPath:a.path transform:T containerBounds:bounds referenceHeight:300];
    [f placeIn:container digitView:digit];[f refreshWithTrait:trait visible:YES];layerOrder(f,digit.layer);
    assertPixels(f,a.path,T,bounds,"reset-large-preview",false);
    dispatch_semaphore_signal(permits);
    until(^BOOL{return started>startCount+1 && blocked>0;},"reset stale generation drained before new request");
    require(notifications==prior,"pre-reset generation cannot publish ready or complete");
    dispatch_semaphore_signal(permits);until(^BOOL{return notifications>prior;},"large restore full raster ready");
    [f commitGlyphPath:a.path transform:T containerBounds:bounds referenceHeight:300];assertPixels(f,a.path,T,bounds,"reset-large-final",true);
    savePNG(f,a.path,T,bounds,output,@"reset-large-restored");
    require(seams>0,"actual real-font stroke has buried internal subpath pixels; union oracle is discriminating");
    require(!useSchedulingPixel,"every asserted runtime image used the actual production rasterizer");
    printf("PASS: real 0/5/8/9/colon pixels; production HGHT small/motion/late-ready/settled/hide-show/reset/large-restore; all three optical buffers match current fill union\n");
    printf("PIXEL_SUMMARY cases=%zu pixels=%zu internal_stroke_witnesses=%zu worst_preview_ms=%.3f\n",pixelCases,pixelCount,seams,worstPreviewMS);
    CGPathRelease(a.path);CGPathRelease(b.path);CGPathRelease(c.path);[f reset];
    return 0;
}}
'''
def native_source():
    source=(ROOT/'src/FTClockGlyphEffects.mm').read_text()
    function=extract(source,'FTClockRasterizeGlyph')
    production=function.replace('FTClockRasterizeGlyph','FTClockRealRasterizeGlyph',1)
    source=source.replace(function,production+'\n'+RASTER)
    header=(ROOT/'src/FTClockGlyphEffects.h').read_text().replace('#pragma once','').replace('#import <UIKit/UIKit.h>','')
    core=(ROOT/'src/FTClockCoreGlyph.mm').read_text()
    functions=FONT_TEST['production_functions']()+'\n'+extract(core,'FTClockCoreCreateGlyphPath').replace('UIFont *','id ')+'\n'+extract(core,'FTClockCoreGlyphPlacement')
    source=source.replace('#import "FTClockGlyphEffects.h"',FONT_NATIVE+'\n'+functions+'\n'+PREFIX+'\n'+header)
    return source+'\n'+HELPERS+'\n'+TEST
class EdgeTests(unittest.TestCase):
    def test_fill_union_source(self):
        s=native_source()
        self.assertNotIn('CAShapeLayer',s)
        self.assertIn('CGContextFillPath(ctx)',s)
        self.assertIn('CGPathEqualToPath(live,_activePath)',s)
    @unittest.skipUnless(sys.platform=='darwin','native Quartz/CoreText requires Apple frameworks')
    def test_non_affine_edges_follow_current_path_when_raster_is_late(self):
        with tempfile.TemporaryDirectory(prefix='clock-fill-test-') as td:
            source=Path(td)/'edge.mm';binary=Path(td)/'edge';source.write_text(native_source())
            cmd=['xcrun','--sdk','macosx','clang++','-std=c++17','-fobjc-arc','-fblocks','-O2','-I',str(ROOT/'src'),str(source),'-framework','Foundation','-framework','CoreGraphics','-framework','CoreText','-framework','QuartzCore','-framework','ImageIO','-o',str(binary)]
            built=subprocess.run(cmd,capture_output=True,text=True,timeout=120)
            self.assertEqual(built.returncode,0,built.stdout+built.stderr)
            result=subprocess.run([str(binary),str(FONT),str(Path(td)/'evidence')],capture_output=True,text=True,timeout=180)
            print(result.stdout,flush=True)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
if __name__=='__main__': unittest.main(verbosity=2)
