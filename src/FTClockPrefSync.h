#pragma once
#include <math.h>
#include <stdint.h>

namespace FTClockPrefSync {

static constexpr uint8_t kStateMagic = 0xC1u;
static constexpr uint8_t kStateVersion = 0x01u;
static constexpr uint8_t kColorMagic = 0x2Au;
static constexpr uint8_t kCommitMagic = 0xE7u;

static constexpr uint64_t kFlagEnabled = 1ull << 0;
static constexpr uint64_t kFlagRainbowEnabled = 1ull << 1;
static constexpr uint64_t kFlagCustomColorEnabled = 1ull << 2;
static constexpr uint64_t kFlagHideNCVisuals = 1ull << 3;
static constexpr uint64_t kFlagHasCustomColor = 1ull << 4;
static constexpr unsigned kFlagRainbowColorShift = 5u;

static constexpr double kWeightMin = 1.0, kWeightMax = 1000.0;
static constexpr double kSizeScaleMin = 0.8, kSizeScaleMax = 2.0;
static constexpr double kWidthMin = 60.0, kWidthMax = 100.0;
static constexpr double kHeightMin = 100.0, kHeightMax = 500.0;
static constexpr double kSoftnessMin = 0.0, kSoftnessMax = 100.0;

static constexpr uint64_t kColorScale = 16383ull;

struct ColorSpec {
    bool valid = false;
    bool isP3 = false;
    double r = 1.0;
    double g = 1.0;
    double b = 1.0;
    double a = 1.0;
};

struct Snapshot {
    bool valid = false;
    uint16_t seq = 0;
    bool enabled = false;
    bool rainbowEnabled = false;
    bool customColorEnabled = false;
    bool hideNCVisuals = true;
    double weight = 750.0;
    double sizeScale = 1.25;
    double width = 100.0;
    double height = 300.0;
    double softness = 0.0;
    ColorSpec customColor;
    ColorSpec rainbowColors[5];
};

struct PackedState {
    uint64_t flags = 0;
    uint64_t font0 = 0;
    uint64_t font1 = 0;
    uint64_t customColor = 0;
    uint64_t rainbowColors[5] = {0, 0, 0, 0, 0};
};

struct EditorCommit {
    bool valid = false;
    uint16_t nonce = 0;
    double sizeScale = 1.25;
    double width = 100.0;
    double height = 300.0;
};

inline double clampFinite(double value, double lo, double hi, double fallback) {
    if (!isfinite(value)) return fallback;
    if (value < lo) return lo;
    if (value > hi) return hi;
    return value;
}

inline uint64_t quantizeUnit14(double value) {
    double clamped = clampFinite(value, 0.0, 1.0, 0.0);
    long long q = llround(clamped * static_cast<double>(kColorScale));
    if (q < 0) q = 0;
    if (q > static_cast<long long>(kColorScale)) q = static_cast<long long>(kColorScale);
    return static_cast<uint64_t>(q);
}

inline uint64_t packColor(const ColorSpec &color) {
    if (!color.valid || !isfinite(color.r) || !isfinite(color.g) ||
        !isfinite(color.b) || !isfinite(color.a)) {
        return 0;
    }
    return (1ull << 63) |
           ((color.isP3 ? 1ull : 0ull) << 62) |
           ((static_cast<uint64_t>(kColorMagic) & 0x3Full) << 56) |
           (quantizeUnit14(color.r) << 42) |
           (quantizeUnit14(color.g) << 28) |
           (quantizeUnit14(color.b) << 14) |
           quantizeUnit14(color.a);
}

inline ColorSpec unpackColor(uint64_t raw) {
    ColorSpec out;
    if ((raw >> 63) != 1ull) return out;
    if (((raw >> 56) & 0x3Full) != static_cast<uint64_t>(kColorMagic)) return out;
    out.valid = true;
    out.isP3 = ((raw >> 62) & 1ull) != 0ull;
    out.r = static_cast<double>((raw >> 42) & kColorScale) / static_cast<double>(kColorScale);
    out.g = static_cast<double>((raw >> 28) & kColorScale) / static_cast<double>(kColorScale);
    out.b = static_cast<double>((raw >> 14) & kColorScale) / static_cast<double>(kColorScale);
    out.a = static_cast<double>(raw & kColorScale) / static_cast<double>(kColorScale);
    return out;
}

inline PackedState packState(const Snapshot &s) {
    PackedState out;
    uint64_t flags = (static_cast<uint64_t>(kStateMagic) << 56) |
                     (static_cast<uint64_t>(kStateVersion) << 48) |
                     (static_cast<uint64_t>(s.seq) << 32);
    if (s.enabled) flags |= kFlagEnabled;
    if (s.rainbowEnabled) flags |= kFlagRainbowEnabled;
    if (s.customColorEnabled) flags |= kFlagCustomColorEnabled;
    if (s.hideNCVisuals) flags |= kFlagHideNCVisuals;

    out.customColor = packColor(s.customColor);
    if (out.customColor != 0) flags |= kFlagHasCustomColor;
    for (unsigned i = 0; i < 5; ++i) {
        out.rainbowColors[i] = packColor(s.rainbowColors[i]);
        if (out.rainbowColors[i] != 0) flags |= (1ull << (kFlagRainbowColorShift + i));
    }
    out.flags = flags;

    uint64_t w = static_cast<uint64_t>(llround(clampFinite(s.weight, kWeightMin, kWeightMax, 750.0) * 10.0));
    uint64_t sc = static_cast<uint64_t>(llround(clampFinite(s.sizeScale, kSizeScaleMin, kSizeScaleMax, 1.25) * 10000.0));
    uint64_t wd = static_cast<uint64_t>(llround(clampFinite(s.width, kWidthMin, kWidthMax, 100.0) * 100.0));
    uint64_t ht = static_cast<uint64_t>(llround(clampFinite(s.height, kHeightMin, kHeightMax, 300.0) * 100.0));
    out.font0 = (ht << 48) | (wd << 32) | (sc << 16) | w;

    uint64_t sf = static_cast<uint64_t>(llround(clampFinite(s.softness, kSoftnessMin, kSoftnessMax, 0.0) * 100.0));
    out.font1 = (static_cast<uint64_t>(kStateMagic) << 56) |
                (static_cast<uint64_t>(kStateVersion) << 48) |
                sf;
    return out;
}

inline bool packedContentEqual(const PackedState &a, const PackedState &b) {
    constexpr uint64_t kSeqMask = 0x0000FFFF00000000ull;
    if ((a.flags & ~kSeqMask) != (b.flags & ~kSeqMask)) return false;
    if (a.font0 != b.font0 || a.font1 != b.font1 || a.customColor != b.customColor) return false;
    for (unsigned i = 0; i < 5; ++i) {
        if (a.rainbowColors[i] != b.rainbowColors[i]) return false;
    }
    return true;
}

inline Snapshot unpackState(const PackedState &p) {
    Snapshot out;
    if ((p.flags >> 56) != kStateMagic || ((p.flags >> 48) & 0xFFu) != kStateVersion) return out;
    if ((p.font1 >> 56) != kStateMagic || ((p.font1 >> 48) & 0xFFu) != kStateVersion) return out;

    uint64_t w = p.font0 & 0xFFFFull;
    uint64_t sc = (p.font0 >> 16) & 0xFFFFull;
    uint64_t wd = (p.font0 >> 32) & 0xFFFFull;
    uint64_t ht = (p.font0 >> 48) & 0xFFFFull;
    uint64_t sf = p.font1 & 0xFFFFull;

    if (w < 10ull || w > 10000ull) return out;
    if (sc < 8000ull || sc > 20000ull) return out;
    if (wd < 6000ull || wd > 10000ull) return out;
    if (ht < 10000ull || ht > 50000ull) return out;
    if (sf > 10000ull) return out;

    out.valid = true;
    out.seq = static_cast<uint16_t>((p.flags >> 32) & 0xFFFFu);
    out.enabled = (p.flags & kFlagEnabled) != 0;
    out.rainbowEnabled = (p.flags & kFlagRainbowEnabled) != 0;
    out.customColorEnabled = (p.flags & kFlagCustomColorEnabled) != 0;
    out.hideNCVisuals = (p.flags & kFlagHideNCVisuals) != 0;
    out.weight = static_cast<double>(w) / 10.0;
    out.sizeScale = static_cast<double>(sc) / 10000.0;
    out.width = static_cast<double>(wd) / 100.0;
    out.height = static_cast<double>(ht) / 100.0;
    out.softness = static_cast<double>(sf) / 100.0;

    if (p.flags & kFlagHasCustomColor) {
        ColorSpec c = unpackColor(p.customColor);
        if (c.valid) out.customColor = c;
    }
    for (unsigned i = 0; i < 5; ++i) {
        if (p.flags & (1ull << (kFlagRainbowColorShift + i))) {
            ColorSpec c = unpackColor(p.rainbowColors[i]);
            if (c.valid) out.rainbowColors[i] = c;
        }
    }
    return out;
}

inline uint64_t packEditorCommit(double sizeScale, double width, double height, uint16_t nonce) {
    uint16_t maskedNonce = static_cast<uint16_t>(nonce & 0x3FFFu);
    if (maskedNonce == 0) return 0;
    if (!isfinite(sizeScale) || sizeScale < kSizeScaleMin || sizeScale > kSizeScaleMax) return 0;
    if (!isfinite(width) || width < kWidthMin || width > kWidthMax) return 0;
    if (!isfinite(height) || height < kHeightMin || height > kHeightMax) return 0;

    uint64_t sc = static_cast<uint64_t>(llround((sizeScale - kSizeScaleMin) * 10000.0));
    uint64_t wd = static_cast<uint64_t>(llround((width - kWidthMin) * 100.0));
    uint64_t ht = static_cast<uint64_t>(llround((height - kHeightMin) * 100.0));
    if (sc > 12000ull || wd > 4000ull || ht > 40000ull) return 0;

    return (static_cast<uint64_t>(kCommitMagic) << 56) |
           (static_cast<uint64_t>(maskedNonce) << 42) |
           (sc << 28) |
           (wd << 16) |
           ht;
}

inline EditorCommit unpackEditorCommit(uint64_t raw) {
    EditorCommit out;
    if ((raw >> 56) != kCommitMagic) return out;
    uint16_t nonce = static_cast<uint16_t>((raw >> 42) & 0x3FFFu);
    if (nonce == 0) return out;
    uint64_t sc = (raw >> 28) & 0x3FFFull;
    uint64_t wd = (raw >> 16) & 0xFFFull;
    uint64_t ht = raw & 0xFFFFull;
    if (sc > 12000ull || wd > 4000ull || ht > 40000ull) return out;

    double sizeScale = kSizeScaleMin + static_cast<double>(sc) / 10000.0;
    double width = kWidthMin + static_cast<double>(wd) / 100.0;
    double height = kHeightMin + static_cast<double>(ht) / 100.0;
    if (!isfinite(sizeScale) || sizeScale < kSizeScaleMin || sizeScale > kSizeScaleMax) return out;
    if (!isfinite(width) || width < kWidthMin || width > kWidthMax) return out;
    if (!isfinite(height) || height < kHeightMin || height > kHeightMax) return out;

    out.valid = true;
    out.nonce = nonce;
    out.sizeScale = sizeScale;
    out.width = width;
    out.height = height;
    return out;
}

} // namespace FTClockPrefSync
