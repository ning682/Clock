#pragma once
#include <algorithm>
#include <cmath>
#include <limits>

namespace FTClockFit {
// The shadow raster is padded by 18 points. Reserve the top placement inset
// plus that full padding so even an old, still-visible raster stays above the
// obstacle gap while the newest request is being prepared.
constexpr double topInset = 22.0;
constexpr double obstacleGap = 10.0;
constexpr double glyphEffectPadding = 18.0;
constexpr double verticalInsets = topInset + glyphEffectPadding;
// The fitted variable-font HGHT axis is responsible for fitting height while
// retaining horizontal stroke thickness. Placement only translates the actual
// outline; it must never apply a second non-uniform vertical squeeze.
struct Placement {
    double x=0, y=0, scaleY=0;
    bool valid=false;
    double mapX(double value) const { return x+value; }
    double mapY(double value) const { return std::fma(value,scaleY,y); }
};
inline Placement place(double width,double height,double centerX,double hostTop,
                       double canvasWidth,double available) {
    Placement p;
    if (!(width>0 && height>0 && canvasWidth>0) || !std::isfinite(width) ||
        !std::isfinite(height) || !std::isfinite(centerX) || !std::isfinite(hostTop) ||
        !std::isfinite(canvasWidth) || !std::isfinite(available)) return p;
    p.x=std::fma(-canvasWidth,.5,centerX)+std::floor((canvasWidth-width)*.5);
    p.y=hostTop+topInset;
    // Font HGHT already fits the actual glyph height. Placement cannot squash strokes.
    p.scaleY=1.0;
    p.valid=height+verticalInsets<=available;
    return p;
}
// Coordinates are in the clock's container after window/viewport clipping.
// Buttons can be far narrower and shorter than a notification card.
inline double obstacleTop(double x, double y, double w, double h,
                          double left, double right, double hostTop, bool control) {
    if (!std::isfinite(x) || !std::isfinite(y) || !std::isfinite(w) || !std::isfinite(h) ||
        w<(control?12.0:50.0) || h<(control?5.0:10.0) ||
        x+w<=left || x>=right || y+h<=hostTop+topInset) return std::numeric_limits<double>::infinity();
    return y;
}
// Respect a tighter ceiling immediately; ease only into newly freed space.
inline double releaseCeiling(double prior, double target, double freeCeiling, double dt) {
    target = std::min(target, freeCeiling);
    if (!std::isfinite(prior) || target <= prior || dt >= .25) return target;
    const double next = target - (target-prior)*std::exp(-std::max(0.0,dt)/.060);
    return target-next < .20 ? target : next;
}
}
