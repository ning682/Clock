#!/usr/bin/env python3
"""Production edge fallback tests with non-affine multi-contour paths and late rasters."""
from pathlib import Path
import runpy, shutil, sys, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[1]
FONT = ROOT / 'resources/Clock-SFAdaptiveSoftNumeric.ttf'
FONT_TEST = runpy.run_path(str(ROOT / 'tools/test_font_height.py'))
extract = FONT_TEST['extract_function']
# Reuse its exact packaged-font registration and variation descriptor, not fixtures.
FONT_NATIVE = FONT_TEST['NATIVE_PREFIX']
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
static FTClockGlyphImages *FTClockRasterizeGlyph(CGPathRef path, CGFloat scale, BOOL dark) {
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
TEST=r'''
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
static NSArray<CALayer*> *layers(FTClockGlyphEffects *f) { return [f valueForKey:@"layers"]; }
static NSArray<CAShapeLayer*> *fallback(FTClockGlyphEffects *f) { return [f valueForKey:@"fallbackLayers"]; }
static CGPathRef expectedPath(CGPathRef p,CGAffineTransform t,CGRect bounds) {
    t.tx-=CGRectGetMinX(bounds); t.ty-=CGRectGetMinY(bounds);
    return CGPathCreateCopyByTransformingPath(p,&t);
}
static void assertCurrentContour(FTClockGlyphEffects *f,CGPathRef p,CGAffineTransform t,CGRect bounds) {
    auto edge=fallback(f); auto raster=layers(f);
    require(edge.count==4 && raster.count==3,"vector edge and exact raster layers exist");
    CGPathRef expected=expectedPath(p,t,bounds);
    require(expected!=nullptr,"expected path transform");
    for(CAShapeLayer *layer in edge) {
        require(!layer.hidden,"current-path fallback edge remains visible during motion");
        require(layer.path && CGPathEqualToPath(layer.path,expected),"every fallback edge uses current transformed contour");
    }
    require(edge[0].shadowPath && CGPathEqualToPath(edge[0].shadowPath,expected),"shadow follows current contour, not old bbox");
    for(CALayer *layer in raster) require(layer.hidden,"old SDF edge bitmap never stretches across different HGHT contour");
    CGPathRelease(expected);
}
static void assertFallbackScale(FTClockGlyphEffects *f,CGFloat scale) {
    auto e=fallback(f);
    require(std::abs(e[1].lineWidth-3.0*scale)<.01,"hard rim width follows vertical compression");
    require(std::abs(e[2].lineWidth-8.0*scale)<.01,"soft rim width follows vertical compression");
    require(std::abs(e[3].lineWidth-2.0*scale)<.01,"glow width follows vertical compression");
    require(std::abs(e[0].shadowRadius-4.0*scale)<.01 && std::abs(e[0].shadowOffset.height-4.0*scale)<.01,
            "fallback shadow follows vertical compression");
}
static void assertLayerOrder(FTClockGlyphEffects *f,CALayer *digit) {
    NSArray<CALayer*> *siblings=digit.superlayer.sublayers;
    NSUInteger i=[siblings indexOfObjectIdenticalTo:digit];
    auto r=layers(f); auto v=fallback(f);
    require(i>=2 && siblings[i-2]==r[0] && siblings[i-1]==v[0],"shadow pair stays immediately below the body glyph");
    require(i+5<siblings.count && siblings[i+1]==r[1] && siblings[i+2]==r[2] &&
        siblings[i+3]==v[1] && siblings[i+4]==v[2] && siblings[i+5]==v[3],
        "rim and glow pairs stay immediately above the body glyph");
}
static void assertExactRaster(FTClockGlyphEffects *f) {
    for(CALayer *layer in layers(f)) require(!layer.hidden && layer.contents,"exact current raster displayed");
    for(CALayer *layer in fallback(f)) require(layer.hidden,"vector fallback atomically leaves when exact raster arrives");
}
int main(int argc,const char **argv) { @autoreleasepool {
    require(argc==2,"bundled font path argument");
    permits=dispatch_semaphore_create(0);
    gateRaster=false;
    FTClockFontStore *store=[[FTClockFontStore alloc] initWithURL:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]]];
    UITraitCollection *trait=[UITraitCollection new]; trait.displayScale=3; trait.userInterfaceStyle=1;
    FTClockGlyphEffects *f=[FTClockGlyphEffects new];
    CGRect bounds=CGRectMake(37,19,300,700);
    UIView *container=[UIView new], *digit=[UIView new];
    container.layer=[CALayer layer]; digit.layer=[CALayer layer];
    container.layer.bounds=bounds;
    [container.layer addSublayer:digit.layer];
    [f placeIn:container digitView:digit]; assertLayerOrder(f,digit.layer);
    // Nonzero bounds origin catches coordinate mismatches between the body
    // mask, the same-level edge layers, and their shared placement transform.
    Glyph full=glyph(store,300), prior=glyph(store,260), reduced=glyph(store,140);
    void (^exactReady)(void)=^{++notifications;};
    CGAffineTransform T=CGAffineTransformMake(1,0,0,1,72,80);
    require([f prepareGlyphPath:full.path identity:@"23:25|font" trait:trait completion:exactReady],"initial outline submits without waiting");
    [f commitGlyphPath:full.path transform:T containerBounds:bounds]; [f refreshWithTrait:trait visible:YES];
    checkWitnesses(full.path,full,T,bounds); assertCurrentContour(f,full.path,T,bounds);
    // First install a real production SDF from the bundled font. The next HGHT
    // must hide this old exact bitmap as soon as its different path is committed.
    gateRaster=false;
    until(^BOOL{return notifications>0;},"initial exact font raster callback"); pump(.01);
    [f commitGlyphPath:full.path transform:T containerBounds:bounds]; assertExactRaster(f);
    CGAffineTransform compressed=CGAffineTransformMake(1,0,0,.45,72,80);
    [f commitGlyphPath:full.path transform:compressed containerBounds:bounds];
    assertCurrentContour(f,full.path,compressed,bounds); assertFallbackScale(f,.45);
    [f commitGlyphPath:full.path transform:T containerBounds:bounds]; assertExactRaster(f);
    require([f prepareGlyphPath:prior.path identity:@"23:25|font" trait:trait completion:exactReady],"new HGHT submits against same content identity");
    [f commitGlyphPath:prior.path transform:T containerBounds:bounds];
    checkWitnesses(prior.path,prior,T,bounds); assertCurrentContour(f,prior.path,T,bounds);
    until(^BOOL{return notifications>1;},"prior HGHT exact raster callback"); pump(.01);
    [f commitGlyphPath:prior.path transform:T containerBounds:bounds]; assertExactRaster(f);

    // Hold one real-font raster in flight while every new HGHT frame changes
    // its own counter, colon-dot spacing, and stroke contour.
    gateRaster=true;
    Glyph final=glyph(store,180); int callbackBase=notifications;
    require([f prepareGlyphPath:final.path identity:@"23:25|font" trait:trait completion:^{++notifications;}],"motion starts while effects raster is outstanding");
    [f commitGlyphPath:final.path transform:T containerBounds:bounds];
    assertCurrentContour(f,final.path,T,bounds);
    until(^BOOL{return blocked>0;},"controlled raster is blocked");
    for(int frame=0;frame<120;++frame) {
        double height=105+165*(.5+.5*sin(frame*.09));
        Glyph live=glyph(store,height);
        require([f prepareGlyphPath:live.path identity:@"23:25|font" trait:trait completion:^{++notifications;}],"HGHT motion never waits for the worker");
        [f commitGlyphPath:live.path transform:T containerBounds:bounds];
        checkWitnesses(live.path,live,T,bounds); assertCurrentContour(f,live.path,T,bounds);
        CGPathRelease(live.path);
    }
    final=glyph(store,126);
    require([f prepareGlyphPath:final.path identity:@"23:25|font" trait:trait completion:^{++notifications;}],"settled HGHT path becomes latest requested revision");
    [f commitGlyphPath:final.path transform:T containerBounds:bounds];
    checkWitnesses(final.path,final,T,bounds); assertCurrentContour(f,final.path,T,bounds);
    gateRaster=false; dispatch_semaphore_signal(permits);
    until(^BOOL{return notifications>callbackBase;},"stale worker rejected and latest exact raster committed");
    [f commitGlyphPath:final.path transform:T containerBounds:bounds]; assertExactRaster(f);

    Glyph next=glyph(store,205); callbackBase=notifications;
    require([f prepareGlyphPath:next.path identity:@"23:26|font" trait:trait completion:^{++notifications;}],"new minute uses its own contour");
    [f commitGlyphPath:next.path transform:T containerBounds:bounds];
    checkWitnesses(next.path,next,T,bounds); assertCurrentContour(f,next.path,T,bounds);
    until(^BOOL{return notifications>callbackBase;},"new minute exact raster callback");
    [f commitGlyphPath:next.path transform:T containerBounds:bounds]; assertExactRaster(f);

    // Trait change invalidates old contents but keeps current outline edges live.
    trait.userInterfaceStyle=UIUserInterfaceStyleDark;
    Glyph dark=glyph(store,170); callbackBase=notifications;
    require([f prepareGlyphPath:dark.path identity:@"23:26|font" trait:trait completion:^{++notifications;}],"dark style creates a fresh generation");
    [f commitGlyphPath:dark.path transform:T containerBounds:bounds];
    checkWitnesses(dark.path,dark,T,bounds); assertCurrentContour(f,dark.path,T,bounds);
    until(^BOOL{return notifications>callbackBase;},"dark precise raster callback");
    [f commitGlyphPath:dark.path transform:T containerBounds:bounds]; assertExactRaster(f);

    // Two allocation failures must not hide the current contour or reuse SDF.
    failRemaining=2; Glyph failed=glyph(store,160); callbackBase=notifications;
    require([f prepareGlyphPath:failed.path identity:@"23:27|font" trait:trait completion:^{++notifications;}],"failure path submitted");
    [f commitGlyphPath:failed.path transform:T containerBounds:bounds];
    checkWitnesses(failed.path,failed,T,bounds); assertCurrentContour(f,failed.path,T,bounds);
    until(^BOOL{return notifications>callbackBase;},"bounded retry failure callback");
    [f commitGlyphPath:failed.path transform:T containerBounds:bounds]; assertCurrentContour(f,failed.path,T,bounds);
    Glyph recovered=glyph(store,150); callbackBase=notifications;
    require([f prepareGlyphPath:recovered.path identity:@"23:28|font" trait:trait completion:^{++notifications;}],"new content generation retries after prior failures");
    [f commitGlyphPath:recovered.path transform:T containerBounds:bounds]; assertCurrentContour(f,recovered.path,T,bounds);
    until(^BOOL{return notifications>callbackBase;},"recovered generation gets exact raster");
    [f commitGlyphPath:recovered.path transform:T containerBounds:bounds]; assertExactRaster(f);

    // Reset must invalidate a blocked raster before it returns to the main queue.
    gateRaster=true; Glyph pending=glyph(store,145); callbackBase=notifications;
    int beforeResetFinish=finished.load();
    require([f prepareGlyphPath:pending.path identity:@"23:29|font" trait:trait completion:^{++notifications;}],"reset test path accepted");
    [f commitGlyphPath:pending.path transform:T containerBounds:bounds];
    assertCurrentContour(f,pending.path,T,bounds); until(^BOOL{return blocked>0;},"reset worker blocked");
    [f reset]; gateRaster=false; dispatch_semaphore_signal(permits);
    until(^BOOL{return finished>beforeResetFinish;},"obsolete reset worker returns"); pump(.02);
    for(CALayer *layer in layers(f)) require(layer.contents==nil && layer.hidden,"reset clears old SDF");
    for(CAShapeLayer *layer in fallback(f)) require(layer.path==NULL && layer.hidden,"reset clears path edges");
    CGPathRelease(full.path);CGPathRelease(prior.path);CGPathRelease(reduced.path);CGPathRelease(final.path);
    CGPathRelease(next.path);CGPathRelease(dark.path);CGPathRelease(failed.path);CGPathRelease(recovered.path);CGPathRelease(pending.path);
    puts("PASS: bundled HGHT contours with zero counters and colon dots; 120 nonblocking edge commits under a delayed worker; stale exact raster suppression; atomic exact replacement; failure, recovery, trait, minute and reset");
} return 0; }
'''
def native_source():
    source=(ROOT/'src/FTClockGlyphEffects.mm').read_text()
    function=extract(source,'FTClockRasterizeGlyph')
    production=function.replace('FTClockRasterizeGlyph','FTClockRealRasterizeGlyph',1)
    source=source.replace(function,production+'\n'+RASTER)
    header=(ROOT/'src/FTClockGlyphEffects.h').read_text().replace('#pragma once','').replace('#import <UIKit/UIKit.h>','')
    source=source.replace('#import "FTClockGlyphEffects.h"',FONT_NATIVE+'\n'+PREFIX+'\n'+header)
    return source+'\n'+TEST
class EdgeTests(unittest.TestCase):
    def test_source_keeps_exact_font_and_motion_but_has_current_contour_fallback(self):
        s=native_source()
        for x in ['layoutFallbackForPath:path transform:transform bounds:containerBounds','shadow.shadowPath=live','CGPathEqualToPath(_activePath,path)','return YES;']:
            self.assertIn(x,s)
        self.assertIn('FTGlyphRasterTransformPreservesRim(transform)',s)
        self.assertIn('fabs(sx-sy)<=tolerance',s)
        self.assertNotIn('CGRectApplyAffineTransform(fitted,_placement)',s)
    @unittest.skipUnless(sys.platform=='darwin','native QuartzCore edge regression requires macOS Apple frameworks')
    def test_non_affine_edges_follow_current_path_when_raster_is_late(self):
        with tempfile.TemporaryDirectory(prefix='clock-edge-test-') as td:
            source=Path(td)/'edge.mm';binary=Path(td)/'edge';source.write_text(native_source())
            cmd=['xcrun','--sdk','macosx','clang++','-std=c++17','-fobjc-arc','-fblocks','-O1','-I',str(ROOT/'src'),str(source),'-framework','Foundation','-framework','CoreGraphics','-framework','CoreText','-framework','QuartzCore','-o',str(binary)]
            built=subprocess.run(cmd,capture_output=True,text=True,timeout=120)
            self.assertEqual(built.returncode,0,built.stdout+built.stderr)
            result=subprocess.run([str(binary),str(FONT)],capture_output=True,text=True,timeout=120)
            print(result.stdout,flush=True)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
if __name__=='__main__':unittest.main(verbosity=2)
