#pragma once
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// All Feature modules share this one preference domain and ABI-checked hook installer.
id FTPreference(NSString *key, id fallback);
BOOL FTEnabled(NSString *key);
double FTNumber(NSString *key, double fallback, double minimum, double maximum);
NSString *FTString(NSString *key, NSString *fallback);
NSString *FTProcess(void);
id FTGet(id object, NSString *key);
void FTLog(NSString *format, ...) NS_FORMAT_FUNCTION(1,2);
BOOL FTHookInstance(const char *className, const char *selector, IMP replacement, IMP *original, const char *encoding);
BOOL FTHookClass(const char *className, const char *selector, IMP replacement, IMP *original, const char *encoding);
void FTReloadPreferences(void);
void FTInitializeRuntime(void);

// Feature-owned modules. Each installer is guarded internally and never loads SystemBox.
void FTInstallHome(void);
void FTInstallLock(void);
void FTInstallApplications(void);
void FTInstallStatus(void);
void FTInstallClock(void);
