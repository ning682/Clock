#pragma once
#include <algorithm>
#include <cmath>

namespace FTClockEditorMath {

constexpr double kMinSizeScale = 0.8;
constexpr double kMaxSizeScale = 2.0;
constexpr double kDefaultSizeScale = 1.25;

constexpr double kMinWidth = 60.0;
constexpr double kMaxWidth = 100.0;
constexpr double kDefaultWidth = 100.0;

constexpr double kMinHeight = 100.0;
constexpr double kMaxHeight = 500.0;
constexpr double kDefaultHeight = 300.0;

// Calibrated linearly against the packaged Clock-SFAdaptiveSoftNumeric.ttf
// variation axes (wdth 60..100 -> ~0.808..1.000 width; HGHT 100..500 -> ~1.000..4.892 height).
constexpr double kWidthIntercept = 0.52;
constexpr double kWidthSlope = 0.0048;
constexpr double kHeightIntercept = 0.027;
constexpr double kHeightSlope = 0.00973;

struct Parameters {
    double sizeScale = kDefaultSizeScale;
    double width = kDefaultWidth;
    double height = kDefaultHeight;
    bool valid = false;
};

inline double widthFactor(double width) {
    return kWidthIntercept + kWidthSlope * width;
}

inline double widthFromFactor(double factor) {
    return (factor - kWidthIntercept) / kWidthSlope;
}

inline double heightFactor(double height) {
    return kHeightIntercept + kHeightSlope * height;
}

inline double heightFromFactor(double factor) {
    return (factor - kHeightIntercept) / kHeightSlope;
}

inline Parameters sanitize(double sizeScale, double width, double height) {
    Parameters out;
    if (!std::isfinite(sizeScale) || !std::isfinite(width) || !std::isfinite(height)) return out;
    out.sizeScale = std::clamp(sizeScale, kMinSizeScale, kMaxSizeScale);
    out.width = std::clamp(width, kMinWidth, kMaxWidth);
    out.height = std::clamp(height, kMinHeight, kMaxHeight);
    out.valid = true;
    return out;
}

// Map cumulative drag translation (dx, dy) of the bottom-right resize handle into
// font parameters (SizeScale, Width, Height).
// Because the clock is horizontally centered and top-anchored in FTClockFit::place:
// - horizontal drag dx changes total width by 2 * dx
// - vertical drag dy changes total height by dy
inline Parameters dragParameters(Parameters start, double startWidth, double startHeight,
                                 double dx, double dy) {
    Parameters out;
    if (!std::isfinite(startWidth) || !std::isfinite(startHeight) ||
        !(startWidth >= 1.0) || !(startHeight >= 1.0) ||
        !std::isfinite(dx) || !std::isfinite(dy)) {
        return out;
    }
    const Parameters base = sanitize(start.sizeScale, start.width, start.height);
    if (!base.valid) return out;
    if (dx == 0.0 && dy == 0.0) return base;

    const double minTargetW = std::max(1.0, startWidth * 0.2);
    const double minTargetH = std::max(1.0, startHeight * 0.2);
    const double targetW = std::max(minTargetW, startWidth + 2.0 * dx);
    const double targetH = std::max(minTargetH, startHeight + dy);
    const double rw = targetW / startWidth;
    const double rh = targetH / startHeight;

    const double wf0 = widthFactor(base.width);
    const double hf0 = heightFactor(base.height);
    const double targetSW = base.sizeScale * wf0 * rw;
    const double targetSH = base.sizeScale * hf0 * rh;

    double rCommon = 1.0;
    if (rw >= 1.0 && rh >= 1.0) rCommon = std::min(rw, rh);
    else if (rw <= 1.0 && rh <= 1.0) rCommon = std::max(rw, rh);
    const double sPref = base.sizeScale * rCommon;

    const double wfMin = widthFactor(kMinWidth);
    const double wfMax = widthFactor(kMaxWidth);
    const double hfMin = heightFactor(kMinHeight);
    const double hfMax = heightFactor(kMaxHeight);

    const double sMinW = targetSW / wfMax;
    const double sMaxW = targetSW / wfMin;
    const double sMinH = targetSH / hfMax;
    const double sMaxH = targetSH / hfMin;

    const double overlapLo = std::max(sMinW, sMinH);
    const double overlapHi = std::min(sMaxW, sMaxH);

    double s = sPref;
    if (overlapLo <= overlapHi) {
        s = std::clamp(std::clamp(sPref, overlapLo, overlapHi), kMinSizeScale, kMaxSizeScale);
    } else if (sMinW > sMaxH) {
        s = std::clamp(std::sqrt(sMinW * sMaxH), kMinSizeScale, kMaxSizeScale);
    } else {
        s = std::clamp(std::sqrt(sMinH * sMaxW), kMinSizeScale, kMaxSizeScale);
    }

    const double w = std::clamp(widthFromFactor(targetSW / s), kMinWidth, kMaxWidth);
    const double h = std::clamp(heightFromFactor(targetSH / s), kMinHeight, kMaxHeight);
    return sanitize(s, w, h);
}

} // namespace FTClockEditorMath
