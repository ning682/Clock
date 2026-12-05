#pragma once
#import <Foundation/Foundation.h>
// In-memory, current-thread preview only. No preference is persisted until
// the owning wallpaper editor has actually accepted its edit session.
FOUNDATION_EXPORT id FTClockEditorPreference(NSString *key);
FOUNDATION_EXPORT void FTClockWithEditorPreferences(NSDictionary<NSString *, id> *values, void (^body)(void));
FOUNDATION_EXPORT BOOL FTClockSaveEditorDimensions(NSDictionary<NSString *, NSNumber *> *values);
