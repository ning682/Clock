#pragma once
 
 
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdint.h>
#include <stddef.h>

#define FT_CLOCK_MASK_PATH "/var/mobile/Library/Accessibility/clock-mask-shared.bin"
#define FT_CLOCK_GUARD_PATH "/var/mobile/Library/Accessibility/clock-backboardd-guard.bin"
#define FT_CLOCK_PREFERENCE_DOMAIN "com.ning.clock"
#define FT_CLOCK_PARAMETERS_RELOADED "com.ning.clock.glass/ParametersReloaded"
#define FT_CLOCK_PREFS_CHANGED "com.ning.clock/ReloadPrefs"

typedef float FTClockFloat2 __attribute__((ext_vector_type(2)));
typedef float FTClockFloat4 __attribute__((ext_vector_type(4)));

 
struct FTClockUniforms {
    FTClockFloat2 resolution;                
    FTClockFloat2 outputResolution;          
    FTClockFloat2 screenResolution;          
    FTClockFloat2 cardOrigin;                
    FTClockFloat2 wallpaperResolution;       
    FTClockFloat2 lensOrigin;                
    float radius;                           
    float bezelWidth;                       
    float glassThickness;                   
    float refractionScale;                  
    float refractiveIndex;                  
    FTClockFloat2 wallpaperOrigin;           
    FTClockFloat2 samplingTransformX;        
    FTClockFloat2 samplingTransformY;        
    FTClockFloat2 samplingTransformOffset;   
    float samplingOrientation;              
    float backdropZoom;                     
    float shapeScale;                       
    FTClockFloat2 shapeOrigin;               
    FTClockFloat2 shapeSize;                 
    float useGlyphMask;                     
    float dispersionStrength;               
    float fresnelGlareStrength;             
    float borderWidthPixels;                
    FTClockFloat4 tintColor;                 
};

struct FTClockHostParameters {
    const char *filterName;                  
    const char *hostName;                    
    uint32_t atom;                          
    float radiusRatio;                      
    float bezelWidth;                       
    float glassThickness;                   
    float refractionScale;                  
    float refractiveIndex;                  
    float dispersionStrength;               
    float tintLight[4];                     
    float tintDark[4];                      
    uint32_t reserved;                      
};

struct FTClockMaskSharedHeader {
    uint32_t magic;                         
    uint32_t version;                       
    uint64_t capacity;                      
    uint64_t sequence;                      
    uint64_t generation;                    
    uint32_t width;                         
    uint32_t height;                        
    uint64_t payloadBytes;                  
    float pixelsPerPoint;                   
    float bezelWidthPoints;                 
};

struct FTClockCoverSheetState {
    uint32_t magic;                         
    uint32_t sequence;                      
    uint32_t active;                        
    uint32_t orientation;                   
    float originRatioX;                     
    float originRatioY;                     
    float pixelsPerPoint;                   
};

struct FTClockResolvedHost {
    FTClockHostParameters parameters;
    bool dark;
    float clockFresnelGlareStrength;         
    float coverSheetCornerRadius;           
};

struct FTClockRendererLayout {
    ptrdiff_t filterAtomOffset;             
    ptrdiff_t sourceTextureOffset;          
    ptrdiff_t destinationTextureOffset;     
    ptrdiff_t contextDestinationOffset;     
                                           
    ptrdiff_t commandBufferOffset;          
};

typedef void (*FTClockGaussianRender13)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, uintptr_t flags,
    uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8);
 
 
typedef void (*FTClockGaussianRender14)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, double opaqueD2,
    uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7);
typedef void (*FTClockStopEncoders)(void *context);

struct FTClockRendererBindings {
    FTClockRendererLayout layout;
    FTClockGaussianRender13 previousRender13;
    FTClockGaussianRender14 previousRender14;
    FTClockStopEncoders stopEncoders;

    bool (*copyResolvedHost)(uint32_t atom, FTClockResolvedHost *out);
     
    bool (*copyCoverSheetState)(FTClockCoverSheetState *out);
    void (*logMessage)(const char *message);  
};

#ifdef __cplusplus
extern "C" {
#endif

bool FTClockRenderConfigure(const FTClockRendererBindings *bindings);
FTClockRendererLayout FTClockRenderLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset);

 
void FTClockRender13(void *, void *, uintptr_t, void *, float,
                     void *, float, uintptr_t, uintptr_t, uintptr_t, uintptr_t);
void FTClockRender14(void *, void *, uintptr_t, void *, float,
                     void *, float, double, uintptr_t, uintptr_t, uintptr_t);

 
bool FTClockRenderEnsureLibrary(id<MTLDevice> device);
 
id<MTLRenderPipelineState> FTClockRenderPipeline(id<MTLDevice> device, MTLPixelFormat format);
 
id<MTLTexture> FTClockRenderMaskTexture(id<MTLDevice> device,
                                       float *pixelsPerPoint, float *bezelWidthPoints);
 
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
