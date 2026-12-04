#pragma once
#include <algorithm>
#include <cmath>
#include <limits>

namespace FTClockFit {
constexpr double verticalInsets = 24.0;
constexpr double topInset = 22.0;
constexpr double obstacleGap = 10.0;
// Maximum height is measured from host top + obstacleGap. Keep the
// glyph's top anchored; reserve the last two points plus obstacleGap.
inline double verticalScale(double glyphHeight, double available) {
    if (!(glyphHeight > 0.0)) return 1.0;
    return std::clamp((available - verticalInsets) / glyphHeight, 0.0, 1.0);
}
// One placement is consumed by both the body and the full padded effects.
// Font axes do not depend on this geometry; all contours stay affine-equivalent.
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
    p.scaleY=verticalScale(height,available);
    p.valid=p.scaleY>0;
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
