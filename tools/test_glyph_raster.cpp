#include "../src/FTClockGlyphRaster.h"
#include "../src/FTClockFit.h"
#include <cassert>
#include <cstdio>

using namespace FTGlyphRaster;
constexpr int W=112,H=112;
using Bytes=std::vector<uint8_t>;
static int a(const Bytes &rgba, int x, int y) { return rgba[(y*W+x)*4+3]; }
static void rect(Bytes &mask,int x0,int y0,int x1,int y1,uint8_t value) {
    for(int y=y0;y<y1;++y) for(int x=x0;x<x1;++x) mask[y*W+x]=value;
}
static Bytes rgba() { return Bytes(4*W*H); }

int main() {
    // A fixed top and monotonic glyph bottom across the minimum-axis boundary.
    for (double obstacle=196; obstacle>=80; obstacle-=0.125) {
        const double hostTop=40, nativeHeight=118;
        const double a=obstacle-hostTop-FTClockFit::obstacleGap;
        const double s=FTClockFit::verticalScale(nativeHeight,a);
        const double next=FTClockFit::verticalScale(nativeHeight,a-0.125);
        assert(s>0 && next<=s && (s-next)*nativeHeight<0.126);
        assert(hostTop+FTClockFit::topInset+s*nativeHeight<=obstacle-11.99);
    }
    using FTClockFit::place;
    const auto full=place(120,100,200,40,220,160);
    const auto compressed=place(120,100,200,40,220,84);
    assert(full.valid && compressed.valid && full.scaleY==1.0 && compressed.scaleY>0 && compressed.scaleY<full.scaleY);
    auto map=[&](const FTClockFit::Placement &p,double x,double y) { return std::pair<double,double>{p.mapX(x),p.mapY(y)}; };
    for (auto point : {std::pair<double,double>{0,0},{20,0},{60,48},{120,100}}) {
        const auto a=map(compressed,point.first,point.second);
        assert(std::abs(a.first-(compressed.x+point.first))<1e-9);
        assert(std::abs(a.second-(compressed.y+point.second*compressed.scaleY))<1e-9);
    }
    assert(std::abs(compressed.mapY(0)-full.mapY(0))<1e-9); // Same fixed top anchor.
    assert(compressed.mapY(100)<full.mapY(100));
    assert(!place(120,100,200,40,220,-10).valid);
    using FTClockFit::obstacleTop;
    assert(obstacleTop(12,165,360,68,8,382,40,false)==165);
    assert(obstacleTop(333,145,28,30,8,382,40,true)==145);
    assert(obstacleTop(375,152,15,18,8,382,40,true)==152);
    assert(obstacleTop(8,160,120,11,8,382,40,false)==160); // Partially clipped card.
    assert(std::isinf(obstacleTop(400,145,28,30,8,382,40,true)));
    assert(std::isinf(obstacleTop(20,4,80,18,8,382,40,false)));
    assert(std::isinf(obstacleTop(INFINITY,145,28,30,8,382,40,true)));
    using FTClockFit::releaseCeiling;
    assert(releaseCeiling(170,140,300,0.016)==140);
    double opened=releaseCeiling(140,180,300,0.016);
    assert(opened>140 && opened<180);
    double settled=opened;
    for (int i=0;i<120;++i) settled=releaseCeiling(settled,180,300,0.016);
    assert(settled==180 && releaseCeiling(settled,300,200,0.26)==200);
    // Preserve the exact tuned values and test the rim outside the old bounds.
    static_assert(rimGlowGain == 1.5 * 1.6 && rimGlowWidthScale == 1.2 && rimNearWidth == 1.5 && rimFarWidth == 2.5);
    static_assert(shadowOpacity == 0.05 && shadowSigma == 2.8 && shadowOffset == 8.03);
    for (bool dark : {false,true}) {
        assert(std::abs(rim(-0.5,0,1,1,dark).glow - 2.4*profile(dark,0.5)/255.0)<1e-12);
        const double depth=dark?16.6:9.6;
        assert(profile(dark,depth)==0 && rim(-depth,0,1,1,dark).glow>0);
        assert(rim(-depth*1.3,0,1,1,dark).glow==0);
    }
    assert(rim(2.3,1,0,0,false).shade>0);
    assert(rim(3,1,0,0,false).shade==0);
    Bytes mask(W*H);
    auto shade=rgba(), glow=rgba(), shadow=rgba();
    renderRim(mask.data(),W,H,false,shade.data(),glow.data());
    renderShadow(mask.data(),W,H,2,shadow.data());
    for (auto *p : {&shade,&glow,&shadow})
        assert(std::all_of(p->begin(),p->end(),[](uint8_t v){return v==0;}));

    // Ring, a stand-in for a glyph with a counter (e.g. 0 or 8).
    rect(mask,22,22,90,66,255);
    rect(mask,35,31,77,54,0);
    renderRim(mask.data(),W,H,false,shade.data(),glow.data());
    renderShadow(mask.data(),W,H,2,shadow.data());
    assert(a(glow,56,22)>0 && a(glow,56,30)>0 && a(glow,56,54)>0);
    assert(a(shade,56,31)>0 && a(shade,56,21)>0);
    assert(a(glow,56,37)==0 && a(shade,56,35)==0);
    assert(a(shadow,56,60)==0 && a(shadow,56,12)==0 && a(shadow,56,75)>=9);
    auto darkShade=rgba(),darkGlow=rgba();
    renderRim(mask.data(),W,H,true,darkShade.data(),darkGlow.data());
    assert(a(darkGlow,56,22)>a(glow,56,22));

    for (uint8_t level : {uint8_t(127),uint8_t(128),uint8_t(255)}) {
        std::fill(mask.begin(),mask.end(),0);
        rect(mask,22,44,90,45,level);
        shade=rgba(); glow=rgba();
        renderRim(mask.data(),W,H,false,shade.data(),glow.data());
        assert(a(glow,56,44)>0 && a(shade,56,43)>0);
    }

    // Horizontal, vertical, and diagonal antialiased edge sweeps.
    for (int slope : {0,1,2}) {
        int previous=-1;
        for (int step=110;step<=145;++step) {
            std::fill(mask.begin(),mask.end(),0);
            for(int y=20;y<90;++y) for(int x=20;x<90;++x) {
                const int d = slope==0 ? x-55 : slope==1 ? y-55 : x+y-110;
                mask[y*W+x] = d<0 ? 255 : d==0 ? step : 0;
            }
            shade=rgba(); glow=rgba();
            renderRim(mask.data(),W,H,true,shade.data(),glow.data());
            int sample=a(shade,slope==1?55:56,slope==1?56:55);
            if(previous>=0) assert(std::abs(sample-previous)<=5);
            previous=sample;
        }
    }
    std::puts("PASS: empty mask, glyph counter, light/dark rim, one-pixel strokes, subpixel sweeps, and offset shadow");
}
