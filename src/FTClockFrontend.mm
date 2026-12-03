#import "FTRuntime.h"

__attribute__((constructor)) static void FTClockFrontendInit(void) {
    @autoreleasepool {
        FTInitializeRuntime();
        FTInstallClock();
    }
}
