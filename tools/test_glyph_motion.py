#!/usr/bin/env python3
"""Exercise production prepare/commit/worker code with deliberately late rasters.
No UIKit/device: real macOS CALayer/CGPath + a controlled rasterizer stand-in.
This validates state scheduling/geometry, not measured device FPS or optics.
"""
from pathlib import Path
import runpy,sys,subprocess,tempfile,unittest
ROOT=Path(__file__).resolve().parents[1]
extract=runpy.run_path(str(ROOT/'tools/test_font_height.py'))['extract_function']
PREFIX=r'''
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cmath>
static void require(bool ok,const char *why) { if(!ok){ fprintf(stderr,"FAIL: %s\n",why); std::exit(1); } }
static dispatch_semaphore_t permits;
static std::atomic<int> started{0};
static std::atomic<int> finishCount{0};
static std::atomic<bool> failRaster{false};
enum { UIUserInterfaceStyleDark=2 };
@interface UITraitCollection : NSObject
@property(nonatomic) CGFloat displayScale;
@property(nonatomic) NSInteger userInterfaceStyle;
@end
@implementation UITraitCollection @end
@interface UIView : NSObject
@property(nonatomic,strong) CALayer *layer;
@end
@implementation UIView @end
'''
RASTER=r'''
static FTClockGlyphImages *FTClockRasterizeGlyph(CGPathRef path, CGFloat scale, BOOL dark) {
    (void)dark; ++started;
    require(dispatch_semaphore_wait(permits,dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC))==0,"raster gate timeout");
    if(failRaster) { ++finishCount; return nil; }
    const CGRect bounds=CGPathGetPathBoundingBox(path);
    unsigned char pixel[4]={255,255,255,255};
    CFDataRef bytes=CFDataCreate(nullptr,pixel,4);
    CGDataProviderRef provider=CGDataProviderCreateWithCFData(bytes);
    CGColorSpaceRef colors=CGColorSpaceCreateDeviceRGB();
    CGImageRef image=CGImageCreate(1,1,8,32,4,colors,kCGImageAlphaPremultipliedLast,provider,nullptr,false,kCGRenderingIntentDefault);
    require(image!=nullptr,"test raster allocation");
    FTClockGlyphImages *result=[FTClockGlyphImages new];
    result.frame=CGRectInset(bounds,-20,-20); result.scale=scale;
    id value=CFBridgingRelease(image); result.images=@[value,value,value];
    CGColorSpaceRelease(colors); CGDataProviderRelease(provider); CFRelease(bytes);
    ++finishCount; return result;
}
'''
TEST=r'''
static void pump(double seconds) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:seconds];
    while(deadline.timeIntervalSinceNow>0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.001]];
}
static void until(BOOL (^done)(void),const char *why) {
    for(int i=0;i<3000 && !done();++i) pump(.001);
    require(done(),why);
}
static CGPathRef shape(double x,double y,double w,double h) {
    CGMutablePathRef p=CGPathCreateMutable(); CGPathAddRect(p,nullptr,CGRectMake(x,y,w,h)); return p;
}
static NSArray<CALayer*> *layers(FTClockGlyphEffects *f) { return [f valueForKey:@"layers"]; }
static void assertGeometry(FTClockGlyphEffects *f,CGRect source,CGRect target,CGAffineTransform placement) {
    auto all=layers(f); require(all.count==3,"three native layers retained");
    double sx=target.size.width/source.size.width,sy=target.size.height/source.size.height;
    CGRect expected=CGRectMake(target.origin.x-20*sx,target.origin.y-20*sy,
                              (source.size.width+40)*sx,(source.size.height+40)*sy);
    expected=CGRectApplyAffineTransform(expected,placement);
    for(CALayer *l in all) {
        require(l.contents!=nil,"no blank interim glow/shadow");
        CGRect a=l.frame;
        require(fabs(a.origin.x-expected.origin.x)<.00001 && fabs(a.origin.y-expected.origin.y)<.00001 &&
                fabs(a.size.width-expected.size.width)<.00001 && fabs(a.size.height-expected.size.height)<.00001,
                "full padded raster follows the same live placement");
    }
}
int main() { @autoreleasepool {
    permits=dispatch_semaphore_create(0);
    UITraitCollection *trait=[UITraitCollection new]; trait.displayScale=3; trait.userInterfaceStyle=1;
    FTClockGlyphEffects *f=[FTClockGlyphEffects new];
    CGPathRef full=shape(3,5,100,180),small=shape(1,2,98,90),mid=shape(2,3,99,120);
    __block int callbacks=0;
    void (^notify)(void)=^{++callbacks;};
    CGAffineTransform T=CGAffineTransformMake(1,0,0,.9,50,40);
    require(![f prepareGlyphPath:full identity:@"11:33|font" trait:trait completion:notify],"first raster waits safely");
    until(^BOOL{return started>=1;},"initial worker starts"); dispatch_semaphore_signal(permits);
    until(^BOOL{return callbacks>=1;},"initial raster staged");
    require([f prepareGlyphPath:full identity:@"11:33|font" trait:trait completion:notify],"initial raster ready");
    [f commitGlyphPath:full transform:T]; [f refreshWithTrait:trait visible:YES];
    assertGeometry(f,CGPathGetPathBoundingBox(full),CGPathGetPathBoundingBox(full),T);
    // The worker is blocked: every displayed height must STILL commit now.
    require([f prepareGlyphPath:small identity:@"11:33|font" trait:trait completion:notify],"height motion must not wait for raster");
    until(^BOOL{return started>=2;},"held motion worker starts");
    for(int frame=0;frame<120;++frame) {
        double h=90+30*sin(frame*.09),x=1+.2*sin(frame*.05);
        CGPathRef live=shape(x,2,98,h);
        require([f prepareGlyphPath:live identity:@"11:33|font" trait:trait completion:notify],"every 120Hz animation frame is nonblocking");
        [f commitGlyphPath:live transform:T];
        assertGeometry(f,CGPathGetPathBoundingBox(full),CGPathGetPathBoundingBox(live),T);
        CGPathRelease(live);
    }
    require([f prepareGlyphPath:mid identity:@"11:33|font" trait:trait completion:notify],"retarget latest shape");
    [f commitGlyphPath:mid transform:T]; int old=callbacks;
    dispatch_semaphore_signal(permits); // obsolete small raster, not latest mid
    until(^BOOL{return started>=3;},"obsolete result triggers latest coalesced request");
    require(callbacks==old,"obsolete raster never installs or publishes");
    assertGeometry(f,CGPathGetPathBoundingBox(full),CGPathGetPathBoundingBox(mid),T);
    dispatch_semaphore_signal(permits);
    until(^BOOL{return callbacks>old;},"final precise raster callback survives temporary commits");
    require([f prepareGlyphPath:mid identity:@"11:33|font" trait:trait completion:notify],"final precise raster ready");
    [f commitGlyphPath:mid transform:T];
    assertGeometry(f,CGPathGetPathBoundingBox(mid),CGPathGetPathBoundingBox(mid),T);
    // Identical bounds from another minute must not inherit the old digit.
    int begin=started; old=callbacks;
    require(![f prepareGlyphPath:mid identity:@"11:34|font" trait:trait completion:notify],"new minute waits for its own raster");
    until(^BOOL{return started>begin;},"minute worker starts"); dispatch_semaphore_signal(permits);
    until(^BOOL{return callbacks>old;},"minute ready");
    require([f prepareGlyphPath:mid identity:@"11:34|font" trait:trait completion:notify],"new minute exact ready");
    [f commitGlyphPath:mid transform:T];
    trait.userInterfaceStyle=UIUserInterfaceStyleDark; begin=started; old=callbacks;
    require(![f prepareGlyphPath:mid identity:@"11:34|font" trait:trait completion:notify],"trait changes cannot reuse old style");
    until(^BOOL{return started>begin;},"trait worker starts"); dispatch_semaphore_signal(permits);
    until(^BOOL{return callbacks>old;},"trait ready");
    require([f prepareGlyphPath:mid identity:@"11:34|font" trait:trait completion:notify],"dark raster exact ready");
    [f commitGlyphPath:mid transform:T];
    // Allocation failure budget follows content/style, even as geometry changes.
    failRaster=true; begin=started; old=callbacks;
    require(![f prepareGlyphPath:small identity:@"11:35|font" trait:trait completion:notify],"new minute starts a fresh failure budget");
    until(^BOOL{return started>begin;},"first failed worker starts");
    require(![f prepareGlyphPath:mid identity:@"11:35|font" trait:trait completion:notify],"first failed request becomes obsolete");
    dispatch_semaphore_signal(permits);
    until(^BOOL{return started>begin+1;},"failure retries the latest moving geometry");
    require(![f prepareGlyphPath:full identity:@"11:35|font" trait:trait completion:notify],"second failed request also becomes obsolete");
    dispatch_semaphore_signal(permits);
    until(^BOOL{return callbacks>old;},"moving geometry still reaches failure fallback");
    require([f prepareGlyphPath:full identity:@"11:35|font" trait:trait completion:notify],"new body can commit after bounded failures");
    [f commitGlyphPath:full transform:T];
    for(CALayer *l in layers(f)) require(l.contents==nil && l.hidden,"failed new minute cannot inherit old lighting");
    // A new content identity can recover normally after the fallback.
    failRaster=false; begin=started; old=callbacks;
    require(![f prepareGlyphPath:full identity:@"11:36|font" trait:trait completion:notify],"next minute resets the failure budget");
    until(^BOOL{return started>begin;},"recovery worker starts"); dispatch_semaphore_signal(permits);
    until(^BOOL{return callbacks>old;},"recovery raster staged");
    require([f prepareGlyphPath:full identity:@"11:36|font" trait:trait completion:notify],"recovered exact raster ready");
    [f commitGlyphPath:full transform:T]; [f refreshWithTrait:trait visible:YES];
    assertGeometry(f,CGPathGetPathBoundingBox(full),CGPathGetPathBoundingBox(full),T);
    // Reset while work is in flight: late completion must not resurrect layers.
    begin=started; old=callbacks;
    require([f prepareGlyphPath:small identity:@"11:36|font" trait:trait completion:notify],"same dark content retargets");
    until(^BOOL{return started>begin;},"reset worker starts"); [f reset];
    int finished=finishCount; dispatch_semaphore_signal(permits);
    until(^BOOL{return finishCount>finished;},"reset job finishes"); pump(.03);
    require(callbacks==old,"reset invalidates outstanding callback");
    for(CALayer *l in layers(f)) require(l.contents==nil && l.hidden,"reset cannot resurrect imagery");
    CGPathRelease(full);CGPathRelease(small);CGPathRelease(mid);
    puts("PASS: 120 nonblocking motion commits; padded geometry; obsolete result rejection; final exact callback; minute/trait isolation; moving allocation failures; recovery; reset in flight");
} return 0; }
'''
def native_source():
    source=(ROOT/'src/FTClockGlyphEffects.mm').read_text()
    function=extract(source,'FTClockRasterizeGlyph')
    source=source.replace(function,RASTER)
    header=(ROOT/'src/FTClockGlyphEffects.h').read_text().replace('#pragma once','').replace('#import <UIKit/UIKit.h>','')
    source=source.replace('#import "FTClockGlyphEffects.h"',PREFIX+'\n'+header)
    return source+'\n'+TEST
class MotionTests(unittest.TestCase):
    def test_extract_production_not_a_rewritten_state_machine(self):
        s=native_source()
        for value in ['return compatible;', '_requestedIdentity', 'same dark content retargets', 'final precise raster callback']:
            self.assertIn(value,s)
    @unittest.skipUnless(sys.platform=='darwin','native CALayer async regression requires macOS Apple frameworks')
    def test_late_raster_never_blocks_geometry(self):
        with tempfile.TemporaryDirectory(prefix='clock-motion-test-') as td:
            source=Path(td)/'motion.mm';binary=Path(td)/'motion';source.write_text(native_source())
            cmd=['xcrun','--sdk','macosx','clang++','-std=c++17','-fobjc-arc','-fblocks','-O1',
                 '-I',str(ROOT/'src'),str(source),'-framework','Foundation','-framework','CoreGraphics','-framework','QuartzCore','-o',str(binary)]
            built=subprocess.run(cmd,capture_output=True,text=True,timeout=120)
            self.assertEqual(built.returncode,0,built.stdout+built.stderr)
            run=subprocess.run([str(binary)],capture_output=True,text=True,timeout=60)
            print(run.stdout,flush=True)
            self.assertEqual(run.returncode,0,run.stdout+run.stderr)
if __name__=='__main__':unittest.main(verbosity=2)
