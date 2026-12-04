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
