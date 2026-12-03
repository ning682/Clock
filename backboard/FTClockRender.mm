#import "FTClockRender.h"
#import <os/lock.h>
#include <notify.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>
#include <string.h>

#define UOFF(f, n) static_assert(offsetof(FTClockUniforms, f) == n, #f)
UOFF(resolution,0x00); UOFF(outputResolution,0x08); UOFF(screenResolution,0x10);
UOFF(cardOrigin,0x18); UOFF(wallpaperResolution,0x20); UOFF(lensOrigin,0x28);
UOFF(radius,0x30); UOFF(bezelWidth,0x34); UOFF(glassThickness,0x38);
UOFF(refractionScale,0x3c); UOFF(refractiveIndex,0x40); UOFF(wallpaperOrigin,0x48);
UOFF(samplingTransformX,0x50); UOFF(samplingTransformY,0x58);
UOFF(samplingTransformOffset,0x60); UOFF(samplingOrientation,0x68);
UOFF(backdropZoom,0x6c); UOFF(shapeScale,0x70); UOFF(shapeOrigin,0x78);
UOFF(shapeSize,0x80); UOFF(useGlyphMask,0x88); UOFF(dispersionStrength,0x8c);
UOFF(fresnelGlareStrength,0x90); UOFF(borderWidthPixels,0x94); UOFF(tintColor,0xa0);
#undef UOFF
static_assert(offsetof(FTClockMaskSharedHeader,sequence)==0x10, "mask seq");
static_assert(offsetof(FTClockMaskSharedHeader,generation)==0x18, "mask generation");
static_assert(offsetof(FTClockMaskSharedHeader,payloadBytes)==0x28, "mask payload");
static_assert(offsetof(FTClockMaskSharedHeader,pixelsPerPoint)==0x30, "mask scale");

static const char kOriginalMetal[] =
#include "FTClockGlassSource.inc"
;
static_assert(sizeof(kOriginalMetal)-1 == 18619, "exact original Metal bytes");

namespace {
FTClockRendererBindings gBindings{};
bool gConfigured = false;
os_unfair_lock gLibraryLock = OS_UNFAIR_LOCK_INIT;
os_unfair_lock gUniformLock = OS_UNFAIR_LOCK_INIT;
os_unfair_lock gMaskLock = OS_UNFAIR_LOCK_INIT;
os_unfair_lock gShapeLock = OS_UNFAIR_LOCK_INIT;
bool gLibraryAttempted = false;
id<MTLLibrary> gLibrary;
NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *gPipelines;
id<MTLBuffer> gUniformBuffer;
id<MTLTexture> gMaskTexture;
NSMutableData *gMaskData;
void *gMaskMapping = MAP_FAILED;
size_t gMaskMappingSize = 0;
uint32_t gMaskWidth = 0, gMaskHeight = 0;
uint64_t gMaskGeneration = 0, gUploadedGeneration = 0;
float gMaskPixelsPerPoint = 2.0f, gMaskBezelPoints = 0.0f;
int gShapeToken[2] = {-1, -1};
bool gShapeRegistered[2] = {false, false};

struct Lock {
    os_unfair_lock *lock;
    explicit Lock(os_unfair_lock *p) : lock(p) { os_unfair_lock_lock(lock); }
    ~Lock() { os_unfair_lock_unlock(lock); }
    Lock(const Lock &) = delete;
    Lock &operator=(const Lock &) = delete;
};
void Log(const char *message) {
    if (gBindings.logMessage) gBindings.logMessage(message);
}
void LogError(NSString *prefix, NSError *error) {
    Log([[NSString stringWithFormat:@"%@: %@", prefix, error.localizedDescription] UTF8String]);
}
template<class T> T Read(const void *base, ptrdiff_t offset) {
    T value;
    memcpy(&value, static_cast<const uint8_t *>(base) + offset, sizeof(value));
    return value;
}
id ReadObject(const void *base, ptrdiff_t offset) {
    return (__bridge id)Read<void *>(base, offset);
}

// 0xb4e4 / 0xb58c. Four uint16 lanes map [0,65535] to [-0.5,1.5].
bool ReadShape(unsigned which, FTClockFloat2 &origin, FTClockFloat2 &size) {
    if (which > 1) return false;
    Lock guard(&gShapeLock);
    static const char *names[] = {
        "com.ning.sbxclockstandalone.glass.lensrect.prefssegment",
        "com.ning.sbxclockstandalone.glass.lensrect.tabbarselect"
    };
    if (!gShapeRegistered[which]) {
        int token = 0;
        if (notify_register_check(names[which], &token) != NOTIFY_STATUS_OK) return false;
        gShapeToken[which] = token;
        gShapeRegistered[which] = true;
    }
    if (gShapeToken[which] < 0) return false;
    uint64_t state = 0;
    if (notify_get_state(gShapeToken[which], &state) != NOTIFY_STATUS_OK) return false;
    auto unpack = [](uint64_t lane) {
        return fmaf(static_cast<float>(lane & 0xffffu) / 65535.0f, 2.0f, -0.5f);
    };
    origin = {unpack(state >> 48), unpack(state >> 32)};
    size = {unpack(state >> 16), unpack(state)};
    return size.x > 0.0f && size.y > 0.0f;
}

// Mirrors 0x9e30..0x9ed8 then 0x9d78..0x9e0c; buffer is a CPU template,
// never bound to the encoder. setFragmentBytes uploads the stack copy instead.
bool CopyUniformTemplate(id<MTLDevice> device, NSUInteger width, NSUInteger height,
                         FTClockUniforms &out) {
    Lock guard(&gUniformLock);
    if (!gUniformBuffer) {
        gUniformBuffer = [device newBufferWithLength:0xb0 options:0];
        if (!gUniformBuffer) return false;
        auto *u = static_cast<FTClockUniforms *>(gUniformBuffer.contents);
        memset(u, 0, sizeof(*u)); // padding is not read by MSL
        u->screenResolution = {750.0f, 1334.0f};
        u->glassThickness = 18.0f;
        u->refractionScale = 2.6f;
        u->refractiveIndex = 1.85f;
        u->samplingTransformX = {1.0f, 0.0f};
        u->samplingTransformY = {0.0f, 1.0f};
        u->samplingOrientation = 1.0f;
        u->backdropZoom = 1.0f;
        u->shapeScale = 1.0f;
        u->dispersionStrength = 5.0f;
        u->fresnelGlareStrength = 0.5f;
        u->borderWidthPixels = 2.0f;
    }
    auto *u = static_cast<FTClockUniforms *>(gUniformBuffer.contents);
    // Original UCVTF .2D then FCVTN .2S, not directly uint64 -> float.
    FTClockFloat2 dims = {float(double(width)), float(double(height))};
    u->resolution = dims;
    u->outputResolution = dims;
    u->wallpaperResolution = dims;
    u->lensOrigin = {0.0f, 0.0f};
    u->radius = fminf(dims.x, dims.y) * 0x1.04a79p-3f; // bits 0x3e0253c8
    u->bezelWidth = 34.0f;
    memcpy(&out, u, sizeof(out));
    return true;
}

// The internal NSData prefix really is packed and 0x1c bytes, generation+0x14.
struct __attribute__((packed)) MaskSnapshotHeader {
    uint32_t magic, width, height;
    float pixelsPerPoint, bezelWidthPoints;
    uint64_t generation;
};
static_assert(sizeof(MaskSnapshotHeader) == 0x1c, "mask NSData prefix");

void UpdateMaskSnapshot() {
    if (gMaskMapping == MAP_FAILED) {
        int fd = open(FT_CLOCK_MASK_PATH, O_RDONLY | O_CLOEXEC);
        if (fd < 0) return;
        struct stat st{};
        if (fstat(fd, &st) == 0 && st.st_size >= 0x38) {
            void *mapping = mmap(nullptr, size_t(st.st_size), PROT_READ, MAP_SHARED, fd, 0);
            if (mapping != MAP_FAILED) {
                gMaskMapping = mapping;
                gMaskMappingSize = size_t(st.st_size);
            }
        }
        close(fd);
    }
    if (gMaskMapping == MAP_FAILED) return;
    auto *p = static_cast<const FTClockMaskSharedHeader *>(gMaskMapping);
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        uint64_t sequence = __atomic_load_n(&p->sequence, __ATOMIC_ACQUIRE);
        if (!sequence || (sequence & 1)) break;
        FTClockMaskSharedHeader h;
        memcpy(&h, p, sizeof(h));
        if (h.magic != 0x4c474d34 || h.version != 1 || !h.width || !h.height ||
            h.capacity < h.payloadBytes || gMaskMappingSize - 0x38 < h.payloadBytes ||
            h.payloadBytes != uint64_t(h.width) * h.height ||
            !isfinite(h.pixelsPerPoint) || h.pixelsPerPoint < 0.5f || h.pixelsPerPoint > 4.0f ||
            !isfinite(h.bezelWidthPoints) || h.bezelWidthPoints < 0.0f || h.bezelWidthPoints > 100.0f)
            break;
        if (h.generation == gMaskGeneration) break;
        MaskSnapshotHeader prefix{0x4c474333, h.width, h.height,
                                   h.pixelsPerPoint, h.bezelWidthPoints, h.generation};
        NSMutableData *data = [NSMutableData dataWithBytes:&prefix length:sizeof(prefix)];
        [data appendBytes:static_cast<const uint8_t *>(gMaskMapping) + 0x38
                   length:size_t(h.payloadBytes)];
        uint64_t after = __atomic_load_n(&p->sequence, __ATOMIC_ACQUIRE);
        if (sequence != after || (after & 1)) continue;
        gMaskData = data;
        gMaskWidth = h.width;
        gMaskHeight = h.height;
        gMaskPixelsPerPoint = h.pixelsPerPoint;
        gMaskBezelPoints = h.bezelWidthPoints;
        gMaskGeneration = h.generation;
        break;
    }
}
} // namespace

FTClockRendererLayout FTClockRenderLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset) {
    FTClockRendererLayout l;
    l.filterAtomOffset = major < 15 ? 0x14 : 0x18;
    l.sourceTextureOffset = l.destinationTextureOffset = major < 17 ? 0x58 : 0x60;
    l.contextDestinationOffset = major == 16 ? 0x110 :
        ((major >= 18 || major == 15) ? 0x108 : 0xf8);
    l.commandBufferOffset = commandBufferOffset;
    return l;
}

bool FTClockRenderConfigure(const FTClockRendererBindings *bindings) {
    if (!bindings || !bindings->copyResolvedHost ||
        (!bindings->originalRender13 && !bindings->originalRender14) ||
        !bindings->stopEncoders || bindings->layout.filterAtomOffset < 0 ||
        bindings->layout.sourceTextureOffset < 0 ||
        bindings->layout.destinationTextureOffset < 0 ||
        bindings->layout.contextDestinationOffset < 0) return false;
    // Original permits registration with an unresolved command-buffer offset;
    // Render() exits before touching the context in that case.
    gBindings = *bindings;
    gPipelines = [NSMutableDictionary dictionary];
    gConfigured = true;
    return true;
}

bool FTClockRenderEnsureLibrary(id<MTLDevice> device) {
    Lock guard(&gLibraryLock);
    if (!gLibraryAttempted) {
        gLibraryAttempted = true; // failed compile is not retried by original
        NSString *source = [NSString stringWithUTF8String:kOriginalMetal];
        NSError *error = nil;
        gLibrary = [device newLibraryWithSource:source options:nil error:&error];
        if (!gLibrary) LogError(@"Metal compile failed", error);
        else Log("shader library ready");
    }
    return gLibrary != nil;
}

id<MTLRenderPipelineState> FTClockRenderPipeline(id<MTLDevice> device, MTLPixelFormat format) {
    if (!FTClockRenderEnsureLibrary(device)) return nil;
    Lock guard(&gLibraryLock);
    if (!gPipelines) return nil; // original map is allocated by constructor
    id<MTLRenderPipelineState> pipeline = gPipelines[@(format)];
    if (pipeline) return pipeline;
    id<MTLFunction> vertex = [gLibrary newFunctionWithName:@"liquidGlassVertex"];
    id<MTLFunction> fragment = [gLibrary newFunctionWithName:@"liquidGlassFragment"];
    MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.vertexFunction = vertex;
    descriptor.fragmentFunction = fragment;
    descriptor.colorAttachments[0].pixelFormat = format;
    // Other descriptor settings retain Metal's defaults, including no blending.
    NSError *error = nil;
    pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    if (pipeline) gPipelines[@(format)] = pipeline;
    else LogError([NSString stringWithFormat:@"render pipeline failed fmt=%lu", (unsigned long)format], error);
    return pipeline;
}

id<MTLTexture> FTClockRenderMaskTexture(id<MTLDevice> device,
                                       float *pixelsPerPoint, float *bezelWidthPoints) {
    Lock guard(&gMaskLock);
    UpdateMaskSnapshot();
    if (pixelsPerPoint) *pixelsPerPoint = gMaskPixelsPerPoint;
    if (bezelWidthPoints) *bezelWidthPoints = gMaskBezelPoints;
    if (!gMaskData || !gMaskWidth || !gMaskHeight) return nil;
    if (!gMaskTexture || gUploadedGeneration != gMaskGeneration || gMaskTexture.device != device) {
        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                        width:gMaskWidth height:gMaskHeight mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor];
        if (texture) {
            [texture replaceRegion:MTLRegionMake2D(0, 0, gMaskWidth, gMaskHeight)
                        mipmapLevel:0
                          withBytes:static_cast<const uint8_t *>(gMaskData.bytes) + 0x1c
                        bytesPerRow:gMaskWidth];
            gMaskTexture = texture;
            gUploadedGeneration = gMaskGeneration;
        }
        // If allocation fails, the old texture is returned, exactly as original.
    }
    return gMaskTexture;
}

namespace {
struct RenderCall {
    void *self, *filter;
    uintptr_t opaque2;
    void *context;
    float opacity;
    void *surface;
    float scale;
    uintptr_t flags, tail0, tail1, tail2;
    bool legacy;
    double opaqueD2;
};

void RunStock(const RenderCall &a) {
    if (a.legacy && gBindings.originalRender14) {
        gBindings.originalRender14(a.self,a.filter,a.opaque2,a.context,a.opacity,
            a.surface,0.0f,a.opaqueD2,a.tail0,a.tail1,a.tail2);
    } else if (gBindings.originalRender13) {
        gBindings.originalRender13(a.self,a.filter,a.opaque2,a.context,a.opacity,
            a.surface,0.0f,a.flags,a.tail0,a.tail1,a.tail2);
    }
}

// 0x9ff4..0xa594: every geometry branch of the real render function.
id<MTLTexture> ApplyHost(FTClockUniforms &u, const FTClockResolvedHost &resolved,
                          float scale, id<MTLDevice> device) {
    const FTClockHostParameters &h = resolved.parameters;
    float shortest = fminf(u.resolution.x, u.resolution.y);
    float factor = fmaxf(scale + scale, 0.1f); // FMAXNM, not NaN-propagating max
    u.radius = shortest * h.radiusRatio;
    u.bezelWidth = fminf(factor * h.bezelWidth, shortest * 0.5f);
    u.glassThickness = h.glassThickness;
    u.refractionScale = h.refractionScale;
    u.refractiveIndex = h.refractiveIndex;
    u.dispersionStrength = h.dispersionStrength;
    u.borderWidthPixels = factor;
    bool clock = strcmp(h.hostName, "Clock") == 0;
    u.fresnelGlareStrength = clock ? resolved.clockFresnelGlareStrength : 0.0f;
    const float *tint = resolved.dark ? h.tintDark : h.tintLight;
    memcpy(&u.tintColor, tint, sizeof(u.tintColor));
    u.backdropZoom = strcmp(h.hostName, "PrefsSwitch") == 0 ? 0.75f : 1.0f;
    u.shapeScale = 1.0f;
    FTClockFloat2 origin{}, size{};
    auto applyShape = [&](float minimum) {
        u.radius = h.radiusRatio * minimum;
        u.bezelWidth = fminf(factor * h.bezelWidth, minimum * 0.5f);
    };
    if (strcmp(h.hostName, "TabBarSelection") == 0 && ReadShape(1, origin, size)) {
        u.backdropZoom = 0.8f;
        u.shapeScale = 1.0f;
        u.shapeOrigin = origin * u.resolution;
        u.shapeSize = size * u.resolution;
        applyShape(fminf(u.shapeSize.x, u.shapeSize.y));
    }
    if (strcmp(h.hostName, "PrefsSegment") == 0) {
        u.backdropZoom = 0.7f;
        if (ReadShape(0, origin, size)) {
            u.shapeScale = 1.0f;
            u.shapeOrigin = origin * u.resolution;
            u.shapeSize = size * u.resolution;
            applyShape(fminf(u.shapeSize.x, u.shapeSize.y));
        } else {
            u.shapeScale = 0.75f;
            applyShape(shortest * 0.75f);
        }
    }
    if (clock) {
        float ppp, bezelPoints;
        id<MTLTexture> mask = FTClockRenderMaskTexture(device, &ppp, &bezelPoints);
        u.useGlyphMask = mask ? 1.0f : 0.0f;
        if (mask) {
            float pointsW = float(mask.width) / ppp;
            float pointsH = float(mask.height) / ppp;
            float x = pointsW > 0.0f ? u.resolution.x / pointsW : 1.0f;
            float y = pointsH > 0.0f ? u.resolution.y / pointsH : 1.0f;
            u.bezelWidth = fmaxf(bezelPoints * fminf(x,y), 0.0f);
        }
        return mask;
    }
    if (strcmp(h.hostName, "Keyboard") == 0) {
        u.useGlyphMask = 0.25f;
    } else if (strcmp(h.hostName, "CoverSheet") == 0) {
        u.useGlyphMask = -1.0f;
        u.radius = resolved.coverSheetCornerRadius + resolved.coverSheetCornerRadius;
        FTClockCoverSheetState state{};
        bool valid = gBindings.copyCoverSheetState && gBindings.copyCoverSheetState(&state);
        if (valid && state.active) {
            if (state.orientation == 4) {
                u.lensOrigin = {state.originRatioX * u.resolution.y,
                                state.originRatioY * u.resolution.x};
                u.useGlyphMask = -4.0f;
            } else if (state.orientation == 3 || state.orientation == 2) {
                u.lensOrigin = {0.0f, 0.0f};
                u.useGlyphMask = -float(state.orientation);
            } else {
                u.lensOrigin = {state.originRatioX * u.resolution.x,
                                state.originRatioY * u.resolution.y};
            }
            if (state.pixelsPerPoint >= 1.0f && state.pixelsPerPoint <= 4.0f) {
                u.radius = resolved.coverSheetCornerRadius * state.pixelsPerPoint;
                u.bezelWidth = fminf(state.pixelsPerPoint * h.bezelWidth, shortest * 0.5f);
            }
        }
    }
    return nil;
}

bool DimensionMatches(NSUInteger source, NSUInteger destination) {
    // 0xa724..0xa778: allow CA padding +64 and cropping -8, independently.
    return destination >= source ? destination - source <= 64 : source - destination <= 8;
}

void Render(const RenderCall &a) {
    if (!gConfigured) { Log("renderer bindings unavailable"); return; }
    const FTClockRendererLayout &layout = gBindings.layout;
    // Original exits before stock if any of these resources are unavailable.
    if (layout.commandBufferOffset < 0 || layout.sourceTextureOffset < 0) return;
    id<MTLCommandBuffer> initialCommand = ReadObject(a.context, layout.commandBufferOffset);
    id<MTLTexture> source = ReadObject(a.surface, layout.sourceTextureOffset);
    if (!initialCommand || !source) return;
    id<MTLDevice> device = source.device;
    if (!device) return;
    NSUInteger width = source.width, height = source.height;
    if (!width || !height) return;
    if (!FTClockRenderEnsureLibrary(device)) return;
    FTClockUniforms uniforms;
    if (!CopyUniformTemplate(device, width, height, uniforms)) return;
    uint32_t atom = a.filter ? Read<uint32_t>(a.filter, layout.filterAtomOffset) : 0;
    FTClockResolvedHost host{};
    if (!gBindings.copyResolvedHost(atom, &host) || !host.parameters.hostName) {
        Log("resolved host missing; renderer integration is incomplete");
        return;
    }
    id<MTLTexture> mask = ApplyHost(uniforms, host, a.scale, device);
    // Original scale=0 stock pass prepares the CA-owned destination surface.
    RunStock(a);
    if (layout.contextDestinationOffset < 0 || layout.destinationTextureOffset < 0) return;
    void *destinationSurface = Read<void *>(a.context, layout.contextDestinationOffset);
    if (reinterpret_cast<uintptr_t>(destinationSurface) < 0x10000) return;
    id<MTLTexture> destination = ReadObject(destinationSurface, layout.destinationTextureOffset);
    if (!destination) return;
    id<MTLCommandBuffer> command = ReadObject(a.context, layout.commandBufferOffset);
    if (!command || !DimensionMatches(width,destination.width) ||
        !DimensionMatches(height,destination.height) || destination.device != device ||
        !(destination.usage & MTLTextureUsageRenderTarget)) {
        Log("unusable CA destination; kept stock pass");
        return;
    }
    uniforms.outputResolution = {float(destination.width), float(destination.height)};
    if (!gBindings.stopEncoders) { Log("null stopEncoders; kept stock pass"); return; }
    gBindings.stopEncoders(a.context);
    // stopEncoders can change the context's command buffer. Do not reuse above.
    command = ReadObject(a.context, layout.commandBufferOffset);
    if (!command) { Log("command buffer unavailable after stopEncoders"); return; }
    id<MTLRenderPipelineState> pipeline = FTClockRenderPipeline(device, destination.pixelFormat);
    if (!pipeline) { Log("no render pipeline; kept stock pass"); return; }
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = destination;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare; // 0
    pass.colorAttachments[0].storeAction = MTLStoreActionStore; // 1
    id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
    if (!encoder) { Log("nil render encoder"); return; }
    [encoder setRenderPipelineState:pipeline];
    [encoder setFragmentTexture:source atIndex:0];
    [encoder setFragmentTexture:mask atIndex:1];
    [encoder setFragmentBytes:&uniforms length:0xb0 atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    // Command buffer belongs to CA; original does not commit/wait or allocate
    // a destination, copy back pixels, bind vertex buffers, or dispatch compute.
}
} // namespace

void FTClockRender13(void *self, void *filter, uintptr_t opaque2, void *context,
                     float opacity, void *surface, float scale, uintptr_t flags,
                     uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8) {
    Render({self,filter,opaque2,context,opacity,surface,scale,flags,
            opaque6,opaque7,opaque8,false,0.0});
}

void FTClockRender14(void *self, void *filter, uintptr_t opaque2, void *context,
                     float opacity, void *surface, float scale, double opaqueD2,
                     uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7) {
    // Replaces 0xaf5c/0xafe0 TLS bridge without recursive hook dispatch.
    Render({self,filter,opaque2,context,opacity,surface,scale,0,
            opaque5,opaque6,opaque7,true,opaqueD2});
}

void FTClockRenderShutdown(void) {
    // Caller must have removed/quiesced hook calls before teardown.
    gConfigured = false;
    gUniformBuffer = nil;
    gLibrary = nil;
    gPipelines = nil;
    gMaskTexture = nil;
    gMaskData = nil;
    if (gMaskMapping != MAP_FAILED) munmap(gMaskMapping,gMaskMappingSize);
    gMaskMapping = MAP_FAILED;
    gMaskMappingSize = 0;
    // Original also releases resources on image unload; this explicit API
    // additionally supports a later configure in this independent component.
    gLibraryAttempted = false;
    gMaskWidth = gMaskHeight = 0;
    gMaskGeneration = gUploadedGeneration = 0;
    gMaskPixelsPerPoint = 2.0f;
    gMaskBezelPoints = 0.0f;
    for (unsigned i=0; i<2; ++i) {
        if (gShapeRegistered[i] && gShapeToken[i] >= 0) notify_cancel(gShapeToken[i]);
        gShapeRegistered[i] = false;
        gShapeToken[i] = -1;
    }
    gBindings = {};
}
