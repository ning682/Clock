#pragma once
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

 
id FTPreference(NSString *key, id fallback);
BOOL FTEnabled(NSString *key);
double FTNumber(NSString *key, double fallback, double minimum, double maximum);
NSString *FTString(NSString *key, NSString *fallback);
NSString *FTProcess(void);
BOOL FTIsSpringBoardProcess(void);
BOOL FTIsEditorEligibleProcess(void);
NSDictionary<NSString *, id> *FTStoredGeometryPreferences(void);
void FTApplyLocalPreferenceOverrides(NSDictionary<NSString *, id> *overrides);
void FTEnsurePreferenceMirrorObserver(void);
id FTGet(id object, NSString *key);
void FTLog(NSString *format, ...) NS_FORMAT_FUNCTION(1,2);
BOOL FTHookInstance(const char *className, const char *selector, IMP replacement, IMP *previous, const char *encoding);
BOOL FTHookClass(const char *className, const char *selector, IMP replacement, IMP *previous, const char *encoding);
void FTReloadPreferences(void);
void FTInitializeRuntime(void);

 
void FTInstallHome(void);
void FTInstallLock(void);
void FTInstallApplications(void);
void FTInstallStatus(void);
void FTInstallClock(void);
