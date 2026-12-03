#pragma once
#import "FTClockState.h"

// Feature-owned storage; both front and render-server ports use these paths.
#define FT_CLOCK_MASK_PATH "/var/mobile/Library/Accessibility/sbxclock-mask-shared.bin"
#define FT_CLOCK_GUARD_PATH "/var/mobile/Library/Accessibility/sbxclock-backboardd-guard.bin"
void FTInstallOriginalClock(void);
