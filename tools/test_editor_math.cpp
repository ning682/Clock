#include "../src/FTClockEditorMath.h"
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <limits>

using namespace FTClockEditorMath;

static void require(bool ok, const char *msg) {
    if (!ok) {
        std::fprintf(stderr, "FAIL: %s\n", msg);
        std::exit(1);
    }
}

static bool near(double a, double b, double eps = 1e-4) {
    return std::isfinite(a) && std::isfinite(b) && std::abs(a - b) <= eps;
}

static double effW(Parameters p) { return p.sizeScale * widthFactor(p.width); }
static double effH(Parameters p) { return p.sizeScale * heightFactor(p.height); }

int main() {
    const Parameters def = sanitize(kDefaultSizeScale, kDefaultWidth, kDefaultHeight);
    require(def.valid, "default sanitize valid");
    require(near(def.sizeScale, 1.25) && near(def.width, 100.0) && near(def.height, 300.0),
            "default values preserved");

    // 1. Identity at zero drag.
    const double startW = 240.0, startH = 215.0;
    const Parameters z = dragParameters(def, startW, startH, 0.0, 0.0);
    require(z.valid && near(z.sizeScale, def.sizeScale) && near(z.width, def.width) && near(z.height, def.height),
            "zero drag is exact identity");

    // 2. Pure horizontal RIGHT from default width=100 MUST widen clock and keep height steady.
    const Parameters right = dragParameters(def, startW, startH, 24.0, 0.0); // targetW = 288 (+20%)
    require(right.valid, "horizontal right valid");
    require(right.sizeScale > def.sizeScale + 0.1, "horizontal right increases sizeScale when width maxed");
    require(near(right.width, 100.0), "horizontal right stays at max width");
    require(right.height < def.height - 20.0, "horizontal right compensates height down");
    require(near(effW(right) / effW(def), 1.20, 1e-3), "horizontal right achieves exact +20% effective width");
    require(near(effH(right) / effH(def), 1.00, 1e-3), "horizontal right holds effective height constant");

    // 3. Pure horizontal LEFT from default width=100 shrinks width first, then sizeScale + height.
    const Parameters leftSmall = dragParameters(def, startW, startH, -12.0, 0.0); // targetW = 216 (-10%)
    require(leftSmall.valid, "horizontal left small valid");
    require(near(leftSmall.sizeScale, def.sizeScale), "small left keeps sizeScale");
    require(leftSmall.width < 85.0 && leftSmall.width > 75.0, "small left lowers width axis");
    require(near(leftSmall.height, def.height), "small left keeps height");
    require(near(effW(leftSmall) / effW(def), 0.90, 1e-3), "small left achieves -10% width");
    require(near(effH(leftSmall) / effH(def), 1.00, 1e-3), "small left holds height constant");

    const Parameters leftDeep = dragParameters(def, startW, startH, -36.0, 0.0); // targetW = 168 (-30%)
    require(leftDeep.valid, "horizontal left deep valid");
    require(near(leftDeep.width, kMinWidth), "deep left hits min width");
    require(leftDeep.sizeScale < def.sizeScale, "deep left lowers sizeScale");
    require(leftDeep.height > def.height, "deep left compensates height upward");
    require(near(effW(leftDeep) / effW(def), 0.70, 1e-3), "deep left achieves -30% width");
    require(near(effH(leftDeep) / effH(def), 1.00, 1e-3), "deep left holds height constant");

    // 4. Pure vertical DOWN and UP adjust height without shifting width.
    const Parameters down = dragParameters(def, startW, startH, 0.0, 86.0); // +40% height
    require(down.valid, "vertical down valid");
    require(near(down.sizeScale, def.sizeScale) && near(down.width, def.width), "vertical down preserves scale/width");
    require(down.height > 400.0 && down.height < 440.0, "vertical down increases height");
    require(near(effH(down) / effH(def), 1.40, 1e-3), "vertical down achieves +40% height");
    require(near(effW(down) / effW(def), 1.00, 1e-3), "vertical down holds width constant");

    const Parameters up = dragParameters(def, startW, startH, 0.0, -86.0); // -40% height
    require(up.valid, "vertical up valid");
    require(near(up.sizeScale, def.sizeScale) && near(up.width, def.width), "vertical up preserves scale/width");
    require(near(effH(up) / effH(def), 0.60, 1e-3), "vertical up achieves -40% height");

    // 5. Diagonal proportional drag scales sizeScale cleanly.
    const Parameters diagUp = dragParameters(def, startW, startH, 36.0, 64.5); // rw=1.30, rh=1.30
    require(diagUp.valid, "diagonal up valid");
    require(near(diagUp.sizeScale, def.sizeScale * 1.30, 1e-3), "diagonal up scales sizeScale");
    require(near(diagUp.width, def.width, 1e-3) && near(diagUp.height, def.height, 1e-3),
            "diagonal up preserves width and height axes");

    const Parameters midStart = sanitize(1.25, 80.0, 300.0);
    const Parameters diagDown = dragParameters(midStart, startW, startH, -24.0, -43.0); // rw=0.80, rh=0.80
    require(diagDown.valid, "diagonal down valid");
    require(near(diagDown.sizeScale, midStart.sizeScale * 0.80, 1e-3), "diagonal down scales sizeScale");
    require(near(diagDown.width, midStart.width, 1e-3) && near(diagDown.height, midStart.height, 1e-3),
            "diagonal down preserves width and height axes");

    // 6. Continuity and monotonicity across dense grid.
    int checked = 0;
    for (int iy = -200; iy <= 300; iy += 10) {
        double prevW = -1.0;
        for (int ix = -150; ix <= 150; ix += 5) {
            Parameters p = dragParameters(def, startW, startH, (double)ix, (double)iy);
            require(p.valid, "grid valid");
            require(p.sizeScale >= kMinSizeScale - 1e-9 && p.sizeScale <= kMaxSizeScale + 1e-9, "sizeScale in bounds");
            require(p.width >= kMinWidth - 1e-9 && p.width <= kMaxWidth + 1e-9, "width in bounds");
            require(p.height >= kMinHeight - 1e-9 && p.height <= kMaxHeight + 1e-9, "height in bounds");
            double cw = effW(p);
            if (prevW >= 0.0) require(cw >= prevW - 1e-6, "monotonic effective width vs dx");
            prevW = cw;
            if (ix > -150) {
                Parameters prev = dragParameters(def, startW, startH, (double)(ix - 5), (double)iy);
                require(std::abs(p.sizeScale - prev.sizeScale) < 0.25, "smooth sizeScale step");
                require(std::abs(p.width - prev.width) < 15.0, "smooth width step");
                require(std::abs(p.height - prev.height) < 60.0, "smooth height step");
            }
            checked++;
        }
    }
    for (int ix = -150; ix <= 150; ix += 15) {
        double prevH = -1.0;
        for (int iy = -200; iy <= 300; iy += 5) {
            Parameters p = dragParameters(def, startW, startH, (double)ix, (double)iy);
            require(p.valid, "vertical grid valid");
            double ch = effH(p);
            if (prevH >= 0.0) require(ch >= prevH - 1e-6, "monotonic effective height vs dy");
            prevH = ch;
            checked++;
        }
    }

    // 7. Extreme drags & invalid inputs.
    for (double d : {-10000.0, 10000.0}) {
        Parameters p = dragParameters(def, startW, startH, d, d);
        require(p.valid, "extreme drag clamped safely");
        require(p.sizeScale >= kMinSizeScale && p.sizeScale <= kMaxSizeScale, "extreme sizeScale clamped");
        require(p.width >= kMinWidth && p.width <= kMaxWidth, "extreme width clamped");
        require(p.height >= kMinHeight && p.height <= kMaxHeight, "extreme height clamped");
    }
    const double nanVal = std::numeric_limits<double>::quiet_NaN();
    const double infVal = std::numeric_limits<double>::infinity();
    require(!dragParameters(def, 0.0, startH, 10.0, 10.0).valid, "zero startW rejected");
    require(!dragParameters(def, startW, -5.0, 10.0, 10.0).valid, "negative startH rejected");
    require(!dragParameters(def, startW, startH, nanVal, 0.0).valid, "NaN dx rejected");
    require(!dragParameters(def, startW, startH, 0.0, infVal).valid, "Inf dy rejected");
    require(!sanitize(nanVal, 100.0, 300.0).valid, "NaN sanitize rejected");

    std::printf("PASS: FTClockEditorMath (%d grid/boundary checks, real-font calibrated)\n", checked);
    return 0;
}
