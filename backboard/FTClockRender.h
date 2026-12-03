#pragma once
// Original SystemBoxClockGlassBackboardd arm64/arm64e, independently rebuilt.
// ARC Objective-C++; no original dylib, runtime resolver, or constructor here.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdint.h>
#include <stddef.h>

#define FT_CLOCK_MASK_PATH "/var/mobile/Library/Accessibility/sbxclock-mask-shared.bin"
#define FT_CLOCK_GUARD_PATH "/var/mobile/Library/Accessibility/sbxclock-backboardd-guard.bin"
#define FT_CLOCK_PREFERENCE_DOMAIN "com.ning.sbxclockstandalone"
#define FT_CLOCK_PARAMETERS_RELOADED "com.ning.sbxclockstandalone.glass/ParametersReloaded"
#define FT_CLOCK_PREFS_CHANGED "com.ning.sbxclockstandalone/ReloadPrefs"

typedef float FTClockFloat2 __attribute__((ext_vector_type(2)));
typedef float FTClockFloat4 __attribute__((ext_vector_type(4)));

// Exactly matches struct Uniforms in FTClockGlassOriginal.metal: 176 bytes.
struct FTClockUniforms {
    FTClockFloat2 resolution;               // 0x00
    FTClockFloat2 outputResolution;         // 0x08
    FTClockFloat2 screenResolution;         // 0x10
    FTClockFloat2 cardOrigin;               // 0x18
    FTClockFloat2 wallpaperResolution;      // 0x20
    FTClockFloat2 lensOrigin;               // 0x28
    float radius;                          // 0x30
    float bezelWidth;                      // 0x34
    float glassThickness;                  // 0x38
    float refractionScale;                 // 0x3c
    float refractiveIndex;                 // 0x40; 0x44 is alignment padding
    FTClockFloat2 wallpaperOrigin;          // 0x48
    FTClockFloat2 samplingTransformX;       // 0x50
    FTClockFloat2 samplingTransformY;       // 0x58
    FTClockFloat2 samplingTransformOffset;  // 0x60
    float samplingOrientation;             // 0x68
    float backdropZoom;                    // 0x6c
    float shapeScale;                      // 0x70; 0x74 is alignment padding
    FTClockFloat2 shapeOrigin;              // 0x78
    FTClockFloat2 shapeSize;                // 0x80
    float useGlyphMask;                    // 0x88
    float dispersionStrength;              // 0x8c
    float fresnelGlareStrength;            // 0x90
    float borderWidthPixels;               // 0x94; 0x98..0x9f padding
    FTClockFloat4 tintColor;                // 0xa0
};

// Source table 0x18330, mutable copy 0x1c438, stride 0x50 in both slices.
// Ordinary float arrays here are intentional: tintLight begins at 0x2c.
struct FTClockHostParameters {
    const char *filterName;                 // 0x00
    const char *hostName;                   // 0x08 e.g. "Clock", "Keyboard"
    uint32_t atom;                         // 0x10
    float radiusRatio;                     // 0x14
    float bezelWidth;                      // 0x18 points before per-frame scaling
    float glassThickness;                  // 0x1c
    float refractionScale;                 // 0x20
    float refractiveIndex;                 // 0x24
    float dispersionStrength;              // 0x28
    float tintLight[4];                    // 0x2c
    float tintDark[4];                     // 0x3c
    uint32_t reserved;                     // 0x4c
};

// Frontend shared-memory wire layout; little-endian, payload begins at 0x38.
// Writer must update this same mapped inode, using odd/even release sequence.
struct FTClockMaskSharedHeader {
    uint32_t magic;                        // 0x00 = 0x4c474d34
    uint32_t version;                      // 0x04 = 1
    uint64_t capacity;                     // 0x08 maximum payload bytes
    uint64_t sequence;                     // 0x10 nonzero/even, acquire reads
    uint64_t generation;                   // 0x18 texture content identifier
    uint32_t width;                        // 0x20
    uint32_t height;                       // 0x24
    uint64_t payloadBytes;                 // 0x28 = width * height (R8)
    float pixelsPerPoint;                  // 0x30 finite [0.5, 4]
    float bezelWidthPoints;                // 0x34 finite [0, 100]
};

// Optional existing CoverSheet protocol. Renderer does not choose a new file
// path; the other feature's owner supplies a validated snapshot callback.
struct FTClockCoverSheetState {
    uint32_t magic;                        // 0x00 = 0x4c474353
    uint32_t sequence;                     // 0x04, even
    uint32_t active;                       // 0x08
    uint32_t orientation;                  // 0x0c
    float originRatioX;                    // 0x10
    float originRatioY;                    // 0x14
    float pixelsPerPoint;                  // 0x18
};

struct FTClockResolvedHost {
    FTClockHostParameters parameters;
    bool dark;
    float clockFresnelGlareStrength;        // original DAT_1c238 reset to 0
    float coverSheetCornerRadius;          // original DAT_1c244 default 64
};

struct FTClockRendererLayout {
    ptrdiff_t filterAtomOffset;            // iOS <15:0x14, >=15:0x18
    ptrdiff_t sourceTextureOffset;         // iOS <17:0x58, >=17:0x60
    ptrdiff_t destinationTextureOffset;    // same as sourceTextureOffset
    ptrdiff_t contextDestinationOffset;    // 14:0xf8, 15:0x108, 16:0x110,
                                          // 17:0xf8, >=18:0x108
    ptrdiff_t commandBufferOffset;         // MUST come from resolver; -1 unknown
};

// Evidence: 0x9bb8..0x9be0 / arm64e 0x9c30..0x9c58; Ghidra signature is wrong.
// Registers: x0=self, x1=filter, x2=opaque2, x3=MetalContext,
// s0=opacity, x4=sourceSurface, s1=scale, x5=flags, x6=opaque6,
// x7=opaque7, [entrySP]=opaque8. Opaque words are passed without truncation.
typedef void (*FTClockGaussianRender13)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, uintptr_t flags,
    uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8);
// iOS14: d2 is saved/restored bitwise by the original TLS bridge, no flags;
// x5,x6,x7 carry the three tail words. The meaning of d2 remains opaque.
typedef void (*FTClockGaussianRender14)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, double opaqueD2,
    uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7);
typedef void (*FTClockStopEncoders)(void *context);

struct FTClockRendererBindings {
    FTClockRendererLayout layout;
    FTClockGaussianRender13 originalRender13;
    FTClockGaussianRender14 originalRender14;
    FTClockStopEncoders stopEncoders;
    // Must copy a coherent, resolved host including tint and radius override.
    // Original order: radius-route map -> variant map -> 28 light/dark atoms
    // -> Default (index 0). Apply feature preferences before publishing.
    // Strings must remain valid for the whole render call; callback is required.
    bool (*copyResolvedHost)(uint32_t atom, FTClockResolvedHost *out);
    // Optional for non-clock CoverSheet parity; return false if unavailable.
    bool (*copyCoverSheetState)(FTClockCoverSheetState *out);
    void (*logMessage)(const char *message); // optional; no renderer file writes
};

#ifdef __cplusplus
extern "C" {
#endif
// Configure once before registering hooks; renderer is process-global just as
// the original. Do not replace bindings while any render invocation is active.
// On arm64e callbacks must already be normal callable IA/0 function pointers
// (original uses BLRAAZ); resolver owns strip/auth/resign, not this module.
bool FTClockRenderConfigure(const FTClockRendererBindings *bindings);
FTClockRendererLayout FTClockRenderLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset);

// Install these at the resolved custom render slot / custom-atom hook branch.
void FTClockRender13(void *, void *, uintptr_t, void *, float,
                     void *, float, uintptr_t, uintptr_t, uintptr_t, uintptr_t);
void FTClockRender14(void *, void *, uintptr_t, void *, float,
                     void *, float, double, uintptr_t, uintptr_t, uintptr_t);

// 0xb3b8 / arm64e 0xb45c: one compile attempt, including failure, options=nil.
bool FTClockRenderEnsureLibrary(id<MTLDevice> device);
// 0xbb9c / arm64e 0xbc60: cache key is ONLY MTLPixelFormat, like the original.
id<MTLRenderPipelineState> FTClockRenderPipeline(id<MTLDevice> device, MTLPixelFormat format);
// Returns +0 cached R8Unorm texture and latest accepted scalar metadata.
id<MTLTexture> FTClockRenderMaskTexture(id<MTLDevice> device,
                                       float *pixelsPerPoint, float *bezelWidthPoints);
// Only with all render calls quiescent; mirrors global object/mmap destruction.
void FTClockRenderShutdown(void);
#ifdef __cplusplus
}
static_assert(sizeof(FTClockUniforms) == 0xb0 && alignof(FTClockUniforms) == 16, "MSL ABI");
static_assert(sizeof(FTClockHostParameters) == 0x50, "host stride");
static_assert(offsetof(FTClockHostParameters, tintLight) == 0x2c, "host tint");
static_assert(offsetof(FTClockHostParameters, tintDark) == 0x3c, "host tint");
static_assert(sizeof(FTClockMaskSharedHeader) == 0x38, "mask header");
static_assert(sizeof(FTClockCoverSheetState) == 0x1c, "coversheet header");
#endif
