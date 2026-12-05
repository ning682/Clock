#include "../src/FTClockPrefSync.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>

using namespace FTClockPrefSync;

static bool approx(double a, double b, double eps) {
    return isfinite(a) && isfinite(b) && fabs(a - b) <= eps;
}

int main() {
    int checks = 0;

    // 1. Default snapshot round-trip
    {
        Snapshot s;
        s.seq = 7;
        s.enabled = true;
        s.rainbowEnabled = false;
        s.customColorEnabled = true;
        s.hideNCVisuals = true;
        s.weight = 750.0;
        s.sizeScale = 1.25;
        s.width = 100.0;
        s.height = 300.0;
        s.softness = 0.0;
        s.customColor = {true, true, 0.91, 0.27, 0.54, 0.88};
        s.rainbowColors[0] = {true, false, 0.24, 0.87, 0.98, 1.0};
        s.rainbowColors[4] = {true, true, 1.0, 0.73, 0.39, 0.95};

        PackedState p = packState(s);
        Snapshot d = unpackState(p);
        assert(d.valid);
        assert(d.seq == 7);
        assert(d.enabled == true);
        assert(d.rainbowEnabled == false);
        assert(d.customColorEnabled == true);
        assert(d.hideNCVisuals == true);
        assert(approx(d.weight, 750.0, 1e-9));
        assert(approx(d.sizeScale, 1.25, 1e-9));
        assert(approx(d.width, 100.0, 1e-9));
        assert(approx(d.height, 300.0, 1e-9));
        assert(approx(d.softness, 0.0, 1e-9));
        assert(d.customColor.valid && d.customColor.isP3);
        assert(approx(d.customColor.r, 0.91, 1e-4));
        assert(approx(d.customColor.g, 0.27, 1e-4));
        assert(approx(d.customColor.b, 0.54, 1e-4));
        assert(approx(d.customColor.a, 0.88, 1e-4));
        assert(d.rainbowColors[0].valid && !d.rainbowColors[0].isP3);
        assert(!d.rainbowColors[1].valid && !d.rainbowColors[2].valid && !d.rainbowColors[3].valid);
        assert(d.rainbowColors[4].valid && d.rainbowColors[4].isP3);
        checks += 18;

        // Content equality ignores seq only
        Snapshot s2 = s;
        s2.seq = 99;
        assert(packedContentEqual(p, packState(s2)));
        s2.enabled = false;
        assert(!packedContentEqual(p, packState(s2)));
        checks += 2;
    }

    // 2. Boundary sweeps for all 5 axes and all boolean combinations
    const double weights[] = {1.0, 100.5, 400.0, 750.0, 1000.0};
    const double scales[] = {0.8, 0.9123, 1.25, 1.6789, 2.0};
    const double widths[] = {60.0, 72.35, 85.0, 99.99, 100.0};
    const double heights[] = {100.0, 145.67, 300.0, 444.44, 500.0};
    const double softnesses[] = {0.0, 12.34, 50.0, 99.95, 100.0};
    for (int mask = 0; mask < 16; ++mask) {
        for (int i = 0; i < 5; ++i) {
            Snapshot s;
            s.seq = static_cast<uint16_t>(mask * 10 + i + 1);
            s.enabled = (mask & 1) != 0;
            s.rainbowEnabled = (mask & 2) != 0;
            s.customColorEnabled = (mask & 4) != 0;
            s.hideNCVisuals = (mask & 8) != 0;
            s.weight = weights[i];
            s.sizeScale = scales[i];
            s.width = widths[i];
            s.height = heights[i];
            s.softness = softnesses[i];
            Snapshot d = unpackState(packState(s));
            assert(d.valid);
            assert(d.enabled == s.enabled);
            assert(d.rainbowEnabled == s.rainbowEnabled);
            assert(d.customColorEnabled == s.customColorEnabled);
            assert(d.hideNCVisuals == s.hideNCVisuals);
            assert(approx(d.weight, s.weight, 0.051));
            assert(approx(d.sizeScale, s.sizeScale, 0.000051));
            assert(approx(d.width, s.width, 0.0051));
            assert(approx(d.height, s.height, 0.0051));
            assert(approx(d.softness, s.softness, 0.0051));
            checks += 10;
        }
    }

    // 3. Invalid / corrupted state rejection
    {
        PackedState zero;
        assert(!unpackState(zero).valid);

        Snapshot s;
        s.enabled = true;
        PackedState valid = packState(s);

        PackedState badMagic = valid;
        badMagic.flags ^= (1ull << 56);
        assert(!unpackState(badMagic).valid);

        PackedState badVersion = valid;
        badVersion.flags ^= (1ull << 48);
        assert(!unpackState(badVersion).valid);

        PackedState badFont1Magic = valid;
        badFont1Magic.font1 ^= (1ull << 57);
        assert(!unpackState(badFont1Magic).valid);

        PackedState outOfRangeScale = valid;
        outOfRangeScale.font0 = (outOfRangeScale.font0 & ~(0xFFFFull << 16)) | (25000ull << 16);
        assert(!unpackState(outOfRangeScale).valid);

        PackedState outOfRangeWidth = valid;
        outOfRangeWidth.font0 = (outOfRangeWidth.font0 & ~(0xFFFFull << 32)) | (5000ull << 32);
        assert(!unpackState(outOfRangeWidth).valid);

        PackedState outOfRangeHeight = valid;
        outOfRangeHeight.font0 = (outOfRangeHeight.font0 & ~(0xFFFFull << 48)) | (55000ull << 48);
        assert(!unpackState(outOfRangeHeight).valid);

        PackedState outOfRangeSoftness = valid;
        outOfRangeSoftness.font1 = (outOfRangeSoftness.font1 & ~0xFFFFull) | 10001ull;
        assert(!unpackState(outOfRangeSoftness).valid);

        checks += 8;
    }

    // 4. Editor commit round-trip sweep
    for (double sc : scales) {
        for (double wd : widths) {
            for (double ht : heights) {
                uint16_t nonce = static_cast<uint16_t>(((int)(sc * 100) + (int)wd + (int)ht) & 0x3FFF);
                if (nonce == 0) nonce = 1;
                uint64_t raw = packEditorCommit(sc, wd, ht, nonce);
                assert(raw != 0);
                EditorCommit c = unpackEditorCommit(raw);
                assert(c.valid);
                assert(c.nonce == nonce);
                assert(approx(c.sizeScale, sc, 0.000051));
                assert(approx(c.width, wd, 0.0051));
                assert(approx(c.height, ht, 0.0051));
                checks += 6;
            }
        }
    }

    // 5. Invalid editor commits rejected
    assert(packEditorCommit(1.25, 100.0, 300.0, 0) == 0);
    assert(packEditorCommit(0.79, 100.0, 300.0, 1) == 0);
    assert(packEditorCommit(2.01, 100.0, 300.0, 1) == 0);
    assert(packEditorCommit(1.25, 59.9, 300.0, 1) == 0);
    assert(packEditorCommit(1.25, 100.1, 300.0, 1) == 0);
    assert(packEditorCommit(1.25, 100.0, 99.9, 1) == 0);
    assert(packEditorCommit(1.25, 100.0, 500.1, 1) == 0);
    assert(packEditorCommit(NAN, 100.0, 300.0, 1) == 0);
    assert(packEditorCommit(1.25, INFINITY, 300.0, 1) == 0);
    assert(!unpackEditorCommit(0).valid);
    uint64_t goodCommit = packEditorCommit(1.5, 80.0, 250.0, 42);
    assert(!unpackEditorCommit(goodCommit ^ (1ull << 56)).valid);
    assert(!unpackEditorCommit((goodCommit & ~(0x3FFFull << 42))).valid); // nonce == 0
    assert(!unpackEditorCommit((goodCommit & ~(0x3FFFull << 28)) | (12001ull << 28)).valid);
    assert(!unpackEditorCommit((goodCommit & ~(0xFFFull << 16)) | (4001ull << 16)).valid);
    assert(!unpackEditorCommit((goodCommit & ~0xFFFFull) | 40001ull).valid);
    checks += 15;

    printf("PASS: FTClockPrefSync %d checks\n", checks);
    return 0;
}
