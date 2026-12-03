#include "../src/FTClockGlyphRaster.h"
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
    // Preserve the exact tuned values and test the rim outside the old bounds.
    static_assert(rimGlowGain == 1.5 && rimNearWidth == 1.5 && rimFarWidth == 2.5);
    static_assert(shadowOpacity == 0.05 && shadowSigma == 2.8 && shadowOffset == 8.03);
    assert(byte(rim(-0.5,0,1,1,false).glow)==65);
    assert(byte(rim(-0.5,0,1,1,true).glow)==80);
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
    assert(a(glow,56,35)==0 && a(shade,56,35)==0);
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
