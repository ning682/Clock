#!/usr/bin/env python3
"""Real packaged-font HGHT regression (macOS CoreText; honest skip elsewhere).

Run: python3 tools/test_font_height.py
Only two production functions are extracted; no UIKit shim, iOS build, install,
or fixture outline is used. Native files/executable live in TemporaryDirectory.
The Python extraction tests run on every platform. Native assertions run only
on macOS with the macOS SDK, and compiler/runtime failures are test failures.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src/FTClockCoreGlyph.mm"
FONT = ROOT / "resources/Clock-SFAdaptiveSoftNumeric.ttf"


def extract_function(source, name):
    """Brace-match a definition, ignoring comments and string/char literals."""
    # Mask, rather than remove, so offsets remain offsets into the real source.
    masked = re.sub(r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|'
                    r"'(?:\\.|[^'\\])*'",
                    lambda m: " " * len(m.group()), source)
    match = re.search(r"\b" + re.escape(name) + r"\s*\(", masked)
    if not match:
        raise AssertionError("missing production definition: " + name)
    start = masked.rfind("\n", 0, match.start()) + 1
    opening = masked.find("{", match.end())
    if opening < 0 or ";" in masked[match.end():opening]:
        raise AssertionError("not a function definition: " + name)
    depth = 1
    end = opening + 1
    while depth and end < len(masked):
        depth += (masked[end] == "{") - (masked[end] == "}")
        end += 1
    if depth:
        raise AssertionError("unbalanced production definition: " + name)
    return source[start:end]


def production_functions():
    text = SOURCE.read_text(encoding="utf-8")
    functions = [extract_function(text, name) for name in
                 ("FTClockLineBounds", "FTClockCoreRenderFont")]
    adapted = "\n\n".join(functions)
    adapted, replacements = re.subn(
        r"\bpreviousFont\s*\.\s*pointSize\b",
        "CTFontGetSize((__bridge CTFontRef)previousFont)", adapted)
    if replacements != 1:
        raise AssertionError("expected exactly one previousFont.pointSize adaptation")
    adapted = re.sub(r"\bUIFont\s*\*", "id ", adapted)
    if "UIFont" in adapted:
        raise AssertionError("unsupported UIKit dependency in extracted functions")
    return adapted


NATIVE_PREFIX = r'''
#import <Foundation/Foundation.h>
#import <CoreText/CoreText.h>
#import <CoreGraphics/CoreGraphics.h>
#include <algorithm>
#include <cmath>
#include <cfloat>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "FTClockFit.h"

static void require(bool ok, const char *message) {
    if (!ok) { fprintf(stderr, "FAIL: %s\n", message); std::exit(1); }
}
static bool closeTo(double a, double b, double eps = 0.001) {
    return std::isfinite(a) && std::isfinite(b) && std::abs(a-b) <= eps;
}
static NSNumber *tag(unsigned value) { return @(value); }
static const unsigned HGHT=0x48474854, WGHT=0x77676874;
static const unsigned WDTH=0x77647468, SOFT=0x534f4654;
static double FTClockCoreNumber(NSString *key, double fallback) {
    return [key isEqualToString:@"Clock.VariableFont.SizeScale"] ? 1.25 : fallback;
}
static double FTClockCoreAxisValue(NSString *axis) {
    if ([axis isEqualToString:@"height"]) return 300.0;
    if ([axis isEqualToString:@"weight"]) return 750.0;
    if ([axis isEqualToString:@"width"]) return 100.0;
    if ([axis isEqualToString:@"softness"]) return 0.0;
    require(false, "unexpected production axis"); return 0;
}

@interface FTClockFontStore : NSObject {
    CGFontRef _graphicsFont;
    NSString *_postScriptName;
    NSDictionary *_ranges;
    NSDictionary *_defaults;
}
- (instancetype)initWithURL:(NSURL *)url;
- (id)fontAtPointSize:(double)size heightAxis:(double)height;
@property(nonatomic, readonly) double minimumHeightAxis;
@end
@implementation FTClockFontStore
- (instancetype)initWithURL:(NSURL *)url {
    if ((self = [super init])) {
        CGDataProviderRef provider=CGDataProviderCreateWithURL((__bridge CFURLRef)url);
        require(provider!=nullptr,"open the exact bundled variable-font file");
        _graphicsFont=CGFontCreateWithDataProvider(provider); CGDataProviderRelease(provider);
        require(_graphicsFont!=nullptr,"create CGFont from bundled file");
        _postScriptName=CFBridgingRelease(CGFontCopyPostScriptName(_graphicsFont));
        require(_postScriptName.length>0,"read bundled font PostScript name");
        require(CTFontManagerRegisterGraphicsFont(_graphicsFont,nullptr),"register bundled variable font");
        CTFontRef font = CTFontCreateWithGraphicsFont(_graphicsFont,60,nullptr,nullptr);
        require(font != nullptr, "load actual packaged font");
        NSArray *axes = CFBridgingRelease(CTFontCopyVariationAxes(font));
        NSMutableDictionary *ranges = [NSMutableDictionary dictionary];
        NSMutableDictionary *defaults = [NSMutableDictionary dictionary];
        for (NSDictionary *axis in axes) {
            NSNumber *key = axis[(__bridge id)kCTFontVariationAxisIdentifierKey];
            ranges[key] = @[axis[(__bridge id)kCTFontVariationAxisMinimumValueKey],
                            axis[(__bridge id)kCTFontVariationAxisMaximumValueKey]];
            defaults[key] = axis[(__bridge id)kCTFontVariationAxisDefaultValueKey];
        }
        CFRelease(font);
        _ranges = [ranges copy]; _defaults = [defaults copy];
        for (NSNumber *key in @[tag(HGHT),tag(WGHT),tag(WDTH),tag(SOFT)])
            require(_ranges[key] != nil, "packaged HGHT/wght/wdth/SOFT axes exist");
        require([_ranges[tag(HGHT)][0] doubleValue] < 300 &&
                [_ranges[tag(HGHT)][1] doubleValue] >= 300, "HGHT 300 is reducible");
    }
    return self;
}
- (void)dealloc { if (_graphicsFont) CGFontRelease(_graphicsFont); }
- (double)minimumHeightAxis { return [_ranges[tag(HGHT)][0] doubleValue]; }
- (id)fontAtPointSize:(double)size heightAxis:(double)height {
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    NSArray *keys = @[tag(HGHT),tag(WGHT),tag(WDTH),tag(SOFT)];
    const double requested[] = {height,750,100,0};
    for (NSUInteger i=0; i<keys.count; ++i) {
        NSArray *range = _ranges[keys[i]];
        values[keys[i]] = @(std::clamp(requested[i], [range[0] doubleValue],
                                      [range[1] doubleValue]));
    }
    NSDictionary *attributes=@{(__bridge id)kCTFontNameAttribute:_postScriptName,
                               (__bridge id)kCTFontVariationAttribute:values};
    CTFontDescriptorRef descriptor=CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attributes);
    require(descriptor!=nullptr,"create production-compatible variation descriptor");
    CTFontRef font=CTFontCreateWithFontDescriptor(descriptor,size,nullptr);
    CFRelease(descriptor);
    require(font!=nullptr,"create CoreText font from actual variation descriptor");
    return CFBridgingRelease(font);
}
@end
'''


NATIVE_TEST = r'''
static double variation(id font, unsigned axis) {
    NSDictionary *values = CFBridgingRelease(CTFontCopyVariation((__bridge CTFontRef)font));
    NSNumber *value = values[tag(axis)];
    if (value) return value.doubleValue;
    NSArray *axes = CFBridgingRelease(CTFontCopyVariationAxes((__bridge CTFontRef)font));
    for (NSDictionary *entry in axes) {
        if ([entry[(__bridge id)kCTFontVariationAxisIdentifierKey] unsignedIntValue] == axis)
            return [entry[(__bridge id)kCTFontVariationAxisDefaultValueKey] doubleValue];
    }
    require(false, "actual CoreText font exposes requested variation axis");
    return 0;
}
static void checkAxes(id font, double height, double size) {
    require(closeTo(variation(font,HGHT),height,0.02), "actual HGHT equals returned height axis");
    require(closeTo(variation(font,WGHT),750), "actual wght stays 750");
    require(closeTo(variation(font,WDTH),100), "actual wdth stays 100");
    require(closeTo(variation(font,SOFT),0), "actual SOFT stays 0");
    require(closeTo(CTFontGetSize((__bridge CTFontRef)font),size), "SizeScale stays 1.25");
}
static CGPathRef glyphPath(id font, UniChar character) {
    CGGlyph glyph = 0;
    require(CTFontGetGlyphsForCharacters((__bridge CTFontRef)font,&character,&glyph,1)
            && glyph != 0, "real 0/3 glyph mapping");
    CGPathRef path = CTFontCreatePathForGlyph((__bridge CTFontRef)font,glyph,nullptr);
    require(path && !CGPathIsEmpty(path), "real nonempty glyph contour");
    return path;
}
struct Strokes { double bottom, top, width, height; size_t runs; };
static Strokes strokes(CGPathRef path) {
    CGRect b = CGPathGetPathBoundingBox(path);
    require(b.size.width>0 && b.size.height>0, "finite nonempty contour bounds");
    // Each glyph has its own local midpoint; never use the whole line midpoint.
    const double x = CGRectGetMidX(b);
    const double step = b.size.height / 16384.0;
    const double low = CGRectGetMinY(b)-step, high = CGRectGetMaxY(b)+step;
    auto inside = [&](double y) {
        return bool(CGPathContainsPoint(path,nullptr,CGPointMake(x,y),false));
    };
    std::vector<double> edges;
    double previous=low;
    bool was=false;
    for (int i=1; i<=16386; ++i) {
        double y = i==16386 ? high : low+i*step;
        bool now = inside(y);
        if (now != was) {
            double a=previous, z=y;
            for (int j=0; j<24; ++j) {
                double mid=(a+z)*0.5;
                if (inside(mid)==was) a=mid; else z=mid;
            }
            edges.push_back((a+z)*0.5);
        }
        was=now; previous=y;
    }
    require(!was && edges.size()>=4 && edges.size()%2==0,
            "midpoint intersects distinct bottom and top horizontal strokes");
    return {edges[1]-edges[0],edges.back()-edges[edges.size()-2],
            b.size.width,b.size.height,edges.size()/2};
}
static void compareContours(id full, id fitted, double sy, double available) {
    require(sy>0 && sy<1, "anisotropic baseline is a real compression");
    for (UniChar character : {UniChar('0'),UniChar('3')}) {
        CGPathRef original=glyphPath(full,character), adaptive=glyphPath(fitted,character);
        CGAffineTransform squash=CGAffineTransformMakeScale(1,sy);
        CGPathRef scaled=CGPathCreateCopyByTransformingPath(original,&squash);
        Strokes a=strokes(original), b=strokes(adaptive), c=strokes(scaled);
        require(a.runs==b.runs && a.runs==c.runs, "stroke intersection topology unchanged");
        // HGHT may make optical x corrections even while the wdth axis stays
        // fixed. Normalize by each actual local width, not an assumed constant.
        const double base[]={a.bottom/a.width,a.top/a.width};
        const double axis[]={b.bottom/b.width,b.top/b.width};
        const double affine[]={c.bottom/c.width,c.top/c.width};
        for (int edge=0; edge<2; ++edge) {
            double axisError=std::abs(axis[edge]-base[edge]);
            double affineError=std::abs(affine[edge]-base[edge]);
            printf("STROKE available=%.6f glyph=%c edge=%s normalized_full=%.9f "
                   "normalized_HGHT=%.9f normalized_sy=%.9f "
                   "HGHT_error=%.9f sy_error=%.9f\n",available,char(character),
                   edge ? "top" : "bottom",base[edge],axis[edge],affine[edge],
                   axisError,affineError);
            require(affineError>0.0001, "squash comparator is discriminating");
            require(axisError < affineError*0.85,
                    "HGHT preserves each normalized horizontal stroke better than sy");
        }
        CGPathRelease(original); CGPathRelease(adaptive); CGPathRelease(scaled);
    }
}
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        require(argc==2,"font path argument");
        FTClockFontStore *store=[[FTClockFontStore alloc] initWithURL:
            [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]]];
        const double size=75, tolerance=0.25;
        id previous=[store fontAtPointSize:60 heightAxis:300];
        NSString *text=@"03:30";
        CGRect source=CGRectMake(17,40,340,80);
        double axis=0,minimum=0,natural=0,available=0;
        id full=FTClockCoreRenderFont(store,previous,text,source,DBL_MAX,
                                     &axis,&minimum,&natural,&available);
        require(full != nil,"production render returns real full-space font");
        checkAxes(full,300,size);
        require(closeTo(axis,300) && closeTo(minimum,store.minimumHeightAxis),
                "unconstrained axis outputs");
        double fullHeight=CGRectGetHeight(FTClockLineBounds(text,full,CGRectZero));
        const double fullNatural=fullHeight+FTClockFit::verticalInsets;
        require(closeTo(natural,fullNatural) && closeTo(available,natural),
                "unconstrained metrics match actual CoreText glyph bounds");
        id small=[store fontAtPointSize:size heightAxis:store.minimumHeightAxis];
        double minimumNatural=CGRectGetHeight(FTClockLineBounds(text,small,CGRectZero))
                              +FTClockFit::verticalInsets;
        require(fullNatural>minimumNatural+10,"HGHT actually changes font outline height");
        printf("FULL HGHT=%.6f minimum=%.6f point_size=%.6f glyph_height=%.6f "
               "natural=%.6f available=%.6f min_natural=%.6f wght=%.6f wdth=%.6f\n",
               axis,minimum,CTFontGetSize((__bridge CTFontRef)full),fullHeight,natural,
               available,minimumNatural,variation(full,WGHT),variation(full,WDTH));
        double priorAxis=300;
        for (double fraction : {0.8,0.5,0.2}) {
            const double target=minimumNatural+(fullNatural-minimumNatural)*fraction;
            const double nearest=CGRectGetMinY(source)+FTClockFit::obstacleGap+target;
            id fitted=FTClockCoreRenderFont(store,previous,text,source,nearest,
                                           &axis,&minimum,&natural,&available);
            require(fitted != nil,"production fitted font exists");
            checkAxes(fitted,axis,size);
            double measured=CGRectGetHeight(FTClockLineBounds(text,fitted,CGRectZero));
            printf("FIT fraction=%.2f available=%.6f HGHT=%.6f minimum=%.6f "
                   "glyph_height=%.6f natural=%.6f slack=%.6f wght=%.6f wdth=%.6f\n",
                   fraction,available,axis,minimum,measured,natural,available-natural,
                   variation(fitted,WGHT),variation(fitted,WDTH));
            require(closeTo(available,target),"source top and obstacleGap define available height");
            require(axis>=minimum && axis<priorAxis,"tightening space lowers only HGHT");
            require(closeTo(natural,fullNatural), "preserve 1.0.4 natural-height output");
            const double expectedAxis=std::fma(300-store.minimumHeightAxis,fraction,store.minimumHeightAxis);
            require(closeTo(axis,expectedAxis), "exact 1.0.4 HGHT interpolation");
            require(std::abs(measured+FTClockFit::verticalInsets-available)<=tolerance,
                    "actual interpolated contour fits ceiling within CoreText quantization");
            auto placement=FTClockFit::place(300,measured,187,40,380,available);
            require(placement.valid && placement.scaleY>0.995,
                    "normal avoidance uses HGHT, not a vertically squashed full glyph");
            compareContours(full,fitted,measured/fullHeight,available);
            priorAxis=axis;
        }
        // Below the real minimum, report unavoidable overflow, never fake a fit.
        const double impossible=std::max(1.0,minimumNatural-8.0);
        id floorFont=FTClockCoreRenderFont(store,previous,text,source,
            CGRectGetMinY(source)+FTClockFit::obstacleGap+impossible,
            &axis,&minimum,&natural,&available);
        require(floorFont != nil,"minimum-height font exists");
        checkAxes(floorFont,store.minimumHeightAxis,size);
        require(closeTo(axis,store.minimumHeightAxis,0.02),"unattainable fit clamps HGHT minimum");
        require(closeTo(natural,fullNatural,0.02) && closeTo(available,impossible),
                "preserve 1.0.4 natural and available outputs at minimum");
        const double floorHeight=CGRectGetHeight(FTClockLineBounds(text,floorFont,CGRectZero));
        auto floorPlacement=FTClockFit::place(300,floorHeight,187,40,380,available);
        require(floorPlacement.valid && floorPlacement.scaleY>0 && floorPlacement.scaleY<1,
                "below HGHT minimum preserve 1.0.4 residual fit without native-clock pop");
        printf("CLAMP available=%.6f HGHT=%.6f natural=%.6f overflow=%.6f\n",
               available,axis,natural,natural-available);
        puts("PASS: actual production height fitting; 3 ceilings; 0/3 top/bottom "
             "contours beat anisotropic sy; wght/wdth/SOFT/point size unchanged");
    }
    return 0;
}
'''


class FontHeightRegression(unittest.TestCase):
    def test_brace_extractor_ignores_literals_and_comments(self):
        sample = ('static int wanted(int n) { const char *s="}\\\"{"; '
                  "/* } */ // {\n if (n) { return 1; } return 0; }\n"
                  'int unrelated() { return 2; }')
        result = extract_function(sample, "wanted")
        self.assertIn("if (n) { return 1; }", result)
        self.assertNotIn("unrelated", result)
        self.assertTrue(result.endswith("return 0; }"))

    def test_extract_current_production_functions(self):
        adapted = production_functions()
        self.assertIn("CTLineGetBoundsWithOptions", adapted)
        self.assertIn("kCTLineBoundsUseGlyphPathBounds", adapted)
        self.assertIn("CTFontGetSize((__bridge CTFontRef)previousFont)", adapted)
        self.assertNotIn("FTClockCoreCreateGlyphPath", adapted)
        self.assertTrue(FONT.is_file(), "packaged font resource must exist")

    @unittest.skipUnless(sys.platform == "darwin",
                         "native font/contour regression needs macOS Apple frameworks; "
                         "source checks alone do not validate real font behavior")
    def test_real_coretext_height_and_strokes(self):
        xcrun = shutil.which("xcrun")
        if not xcrun:
            self.skipTest("macOS developer tools unavailable (xcrun not found)")
        probe = subprocess.run([xcrun,"--sdk","macosx","--show-sdk-path"],
                               capture_output=True, text=True, timeout=30)
        if probe.returncode:
            self.skipTest("macOS SDK unavailable: " + probe.stderr.strip())
        sdk = probe.stdout.strip()
        with tempfile.TemporaryDirectory(prefix="clock-font-height-") as folder:
            native = Path(folder) / "font_height.mm"
            binary = Path(folder) / "font_height"
            native.write_text(NATIVE_PREFIX + "\n" + production_functions() +
                              "\n" + NATIVE_TEST, encoding="utf-8")
            command = [xcrun,"--sdk","macosx","clang++","-std=c++17","-fobjc-arc",
                       "-O2","-isysroot",sdk,"-I",str(ROOT / "src"),str(native),
                       "-framework","Foundation","-framework","CoreText",
                       "-framework","CoreGraphics","-o",str(binary)]
            built = subprocess.run(command,capture_output=True,text=True,timeout=120)
            self.assertEqual(built.returncode,0,
                             "native compilation failed:\n" + built.stdout + built.stderr)
            result = subprocess.run([str(binary),str(FONT)],capture_output=True,
                                    text=True,timeout=90)
            # Keep exact measurements visible in both direct execution and check.py.
            print("\n" + result.stdout, end="", flush=True)
            if result.stderr:
                print(result.stderr, file=sys.stderr, end="", flush=True)
            self.assertEqual(result.returncode,0,"native font regression failed")
            self.assertIn("PASS: actual production height fitting",result.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
