#!/usr/bin/env python3
"""Portable REAL bundled-font nonzero-fill pixel regression (Cairo, not Quartz).
Runs the unchanged production C++ optics; Apple layer/scheduling tests are separate.
Requires fonttools, pycairo, Pillow, clang++. Evidence stays outside build inputs.
"""
from pathlib import Path
import ctypes as C, json, math, subprocess, tempfile, time, argparse
import cairo
from fontTools.ttLib import TTFont
from fontTools.pens.basePen import BasePen
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.transformPen import TransformPen
from PIL import Image, ImageChops
ROOT=Path(__file__).resolve().parents[1]
class CairoPen(BasePen):
    def __init__(self,gs,ctx):super().__init__(gs);self.ctx=ctx
    def _moveTo(self,p):self.ctx.move_to(*p)
    def _lineTo(self,p):self.ctx.line_to(*p)
    def _curveToOne(self,a,b,c):self.ctx.curve_to(*a,*b,*c)
    def _qCurveToOne(self,b,c):
        a=self._getCurrentPoint();self._curveToOne(tuple(a[i]+2*(b[i]-a[i])/3 for i in (0,1)),tuple(c[i]+2*(b[i]-c[i])/3 for i in (0,1)),c)
    def _closePath(self):self.ctx.close_path()
    def _endPath(self):pass

def main():
    arg=argparse.ArgumentParser();arg.add_argument('--output',type=Path,required=True);args=arg.parse_args();args.output.mkdir(parents=True,exist_ok=True)
    font=TTFont(ROOT/'resources/Clock-SFAdaptiveSoftNumeric.ttf');upm=font['head'].unitsPerEm;cmap=font.getBestCmap();rows=[];buried=0
    with tempfile.TemporaryDirectory(prefix='clock-real-pixels-') as td:
        src=Path(td)/'bridge.cpp';so=Path(td)/'bridge.so'
        src.write_text('#include "FTClockGlyphRaster.h"\nextern "C" void pixels(const uint8_t*m,int w,int h,double s,double o,bool d,uint8_t*a,uint8_t*b,uint8_t*c,float*f){FTGlyphRaster::renderShadow(m,w,h,s,a);FTGlyphRaster::renderRim(m,w,h,d,b,c,o);auto v=FTGlyphRaster::signedDistance(m,w,h);std::copy(v.begin(),v.end(),f);}\n')
        subprocess.run(['clang++','-shared','-fPIC','-std=c++17','-O2','-Wall','-Wextra','-Werror','-I',str(ROOT/'src'),str(src),'-o',str(so)],check=True)
        lib=C.CDLL(str(so));fn=lib.pixels;fn.argtypes=[C.c_void_p,C.c_int,C.c_int,C.c_double,C.c_double,C.c_bool]+[C.c_void_p]*4
        for axis in (100,300):
            gs=font.getGlyphSet(location={'HGHT':axis,'wght':800,'wdth':100,'SOFT':70})
            for text in ('0','5','8','9',':','09:58'):
                sy=.65 if axis==100 else 1.0;shear=.06 if axis==100 else 0
                recording=cairo.RecordingSurface(cairo.CONTENT_ALPHA,None);ctx=cairo.Context(recording);pen=CairoPen(gs,ctx);x=0
                for ch in text:
                    g=gs[cmap[ord(ch)]];g.draw(TransformPen(pen,(75/upm,0,shear*75/upm,-sy*75/upm,x,0)));x+=g.width*75/upm
                path=ctx.copy_path();x0,y0,x1,y1=ctx.path_extents();area=(x1-x0+40)*(y1-y0+40);full=min(3,math.sqrt(1400000/area))
                for quality,budget in [('preview',120000),('final',1400000)]:
                    scale=min(full,math.sqrt(budget/area));ox=math.floor((x0-18)*scale);oy=math.floor((y0-18)*scale);w=math.ceil((x1+18)*scale)-ox;h=math.ceil((y1+18)*scale)-oy
                    assert w*h<=budget
                    def mask(stroke=False):
                        surface=cairo.ImageSurface(cairo.FORMAT_A8,w,h);c=cairo.Context(surface);c.translate(-ox,-oy);c.scale(scale,scale);c.append_path(path);c.set_source_rgba(1,1,1,1);c.set_fill_rule(cairo.FILL_RULE_WINDING)
                        if stroke:c.set_line_width(1/scale);c.stroke()
                        else:c.fill()
                        surface.flush();data=surface.get_data();stride=surface.get_stride();return b''.join(data[y*stride:y*stride+w] for y in range(h))
                    m=mask();stroke=mask(True);n=w*h;assert max(m)==255 and min(m)==0
                    inp=C.create_string_buffer(m);field=(C.c_float*n)();buf=[(C.c_uint8*(n*4))() for _ in range(3)]
                    for dark in (False,True):
                        begin=time.perf_counter();fn(inp,w,h,scale,scale/full,dark,*buf,field);ms=(time.perf_counter()-begin)*1000
                        rgba=[bytes(b) for b in buf];alpha=[v[3::4] for v in rgba];nonzero=[sum(v>0 for v in a) for a in alpha];assert all(nonzero),'all THREE real pixel buffers must contain light/shade/shadow'
                        # A vector stroke follows buried overlap contours; nonzero fill
                        # removes those seeds. Inspect actual signed distances AND pixels.
                        witnesses=[i for i in range(n) if stroke[i]>80 and field[i]/(scale/full)<-4]
                        buried+=len(witnesses)
                        assert all(alpha[0][i]==0 for i in witnesses),'buried seam must not create a shadow'
                        deep=[i for i in witnesses if field[i]/(scale/full)<-24]
                        assert all(alpha[2][i]==0 for i in deep),'buried seam must not create an inner bright stroke'
                        assert any(alpha[1][i]>0 for i in range(n) if m[i]==0),'visible exterior dark edge retained'
                        assert any(alpha[2][i]>0 for i in range(n) if m[i]>0),'visible inner light retained'
                        # Profile depths and normals use visible fill union, never font contours.
                        rows.append(dict(axis=axis,text=text,quality=quality,dark=dark,width=w,height=h,nonzero=nonzero,buried_stroke_pixels=len(witnesses),deep_buried_pixels=len(deep),render_ms=round(ms,3)))
                        if text=='09:58':
                            base=Image.new('RGB',(w,h),(42,100,183));a=Image.frombytes('L',(w,h),m).point(lambda p:round(p*.72));black=Image.new('RGB',(w,h));white=Image.new('RGB',(w,h),(240,240,240));base=Image.composite(black,base,Image.frombytes('L',(w,h),alpha[0]));base=Image.composite(white,base,a);base=Image.composite(black,base,Image.frombytes('L',(w,h),alpha[1]));base=ImageChops.add(base,Image.merge('RGB',[Image.frombytes('L',(w,h),alpha[2])]*3));base.save(args.output/f'HGHT-{axis}-{quality}-dark-{int(dark)}.png')
                        print(f'FONT_PIXELS HGHT={axis} text={text} {quality} dark={dark} {w}x{h} THREE={nonzero} buried={len(witnesses)} render_ms={ms:.3f}',flush=True)
        assert buried>0,'test must actually distinguish overlapping real-font contours from union boundary'
        summary=dict(status='passed',engine='Cairo real packaged-font nonzero fill + production C++ optics; NOT Apple runtime',cases=len(rows),buried_stroke_witnesses=buried,worst_preview_ms=max(r['render_ms'] for r in rows if r['quality']=='preview'),rows=rows)
        (args.output/'results.json').write_text(json.dumps(summary,indent=2)+'\n');print('PASS: real-font fill-boundary pixels and complete shadow/shade/glow; buried overlap stroke witnesses removed')
if __name__=='__main__':main()
