#import "FTRuntime.h"

// Same UIKit process scope as SystemBoxClockGlass: artwork publishing is
// available outside SpringBoard; FTInstallClock gates the remaining hooks.
__attribute__((constructor)) static void FTClockFrontendInit(void) {
    @autoreleasepool {
        FTInitializeRuntime();
        FTInstallClock();
    }
}
