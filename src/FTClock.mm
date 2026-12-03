#import "FTRuntime.h"
#import "FTClockIntegration.h"

// The installer owns the original class/method gates and independent orig slots.
void FTInstallClock(void) {
    FTInstallOriginalClock();
}
