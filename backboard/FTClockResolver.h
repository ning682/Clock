#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif
// These are C call ABIs, not QuartzCore object-layout declarations.
typedef uint32_t (*FTClockInternAtomFunction)(const char *);
typedef void (*FTClockAddFilterFunction)(uint32_t atom, const void *descriptor);
typedef void (*FTClockStopEncodersFunction)(void *metalContext);

struct FTClockResolvedSymbols {
    FTClockInternAtomFunction internAtom;
    FTClockAddFilterFunction addFilter;
    FTClockStopEncodersFunction stopEncoders;
    const void *gaussianDescriptor; // address of the original vtable-pointer slot
    const uintptr_t *gaussianVtable;
    const uintptr_t *filterTableSlot;
    int renderSlot;
    int edgeInfoSlot;
    ptrdiff_t commandBufferOffset; // -1 means unresolved; never a device constant
};

// Initialization/resolution is serialized by FTClockRegister. QuartzCore must
// already be loaded; the original dylib is never loaded or consulted at runtime.
bool FTClockResolverInit(void);
const char *FTClockResolverLastError(void);
uintptr_t FTClockResolveCAInternAtomWithCString(void);
uintptr_t FTClockResolveAddFilter(void);
uintptr_t FTClockResolveGaussianCtxSlot(void);
uintptr_t FTClockResolveFilterTableSlot(void);
uintptr_t FTClockResolveStopEncoders(void);
ptrdiff_t FTClockResolveMetalCmdBufOffset(void);
int FTClockResolveRenderVtableSlot(const uintptr_t *, unsigned count);
int FTClockResolveEdgeInfoVtableSlot(const uintptr_t *, unsigned count);
bool FTClockResolveSymbols(struct FTClockResolvedSymbols *out, unsigned osMajor);
bool FTClockAddressInQuartzCore(uintptr_t address, size_t bytes);

// arm64e sample 0xe04c/e068/e078: XPACI + PACIA(IA,0), XPACI, XPACD.
// Do not authenticate a foreign vtable pointer with an invented discriminator.
uintptr_t FTClockStripCode(uintptr_t pointer);
uintptr_t FTClockStripData(uintptr_t pointer);
void *FTClockMakeCallable(uintptr_t pointer);
#ifdef __cplusplus
}
#endif
