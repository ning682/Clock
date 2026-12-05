#pragma once
#import <UIKit/UIKit.h>
@class FTClockState;
void FTInstallClockEditor(void);
BOOL FTClockEditorContainsView(UIView *view);
FTClockState *FTClockEditorStateForHost(UIView *host);
