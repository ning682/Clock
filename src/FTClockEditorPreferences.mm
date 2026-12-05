#import "FTClockEditorPreferences.h"
#import "FTRuntime.h"
#import <CoreFoundation/CoreFoundation.h>
#import <math.h>

static NSString *const FTClockPreviewPreferenceKey=@"com.ning.clock.editor.previewPreferences";
id FTClockEditorPreference(NSString *key) {
    NSDictionary *values=NSThread.currentThread.threadDictionary[FTClockPreviewPreferenceKey];
    return [values isKindOfClass:NSDictionary.class] ? values[key] : nil;
}
void FTClockWithEditorPreferences(NSDictionary<NSString *,id> *values, void (^body)(void)) {
    if (!body) return;
    NSMutableDictionary *thread=NSThread.currentThread.threadDictionary;
    id previous=thread[FTClockPreviewPreferenceKey];
    if (values) thread[FTClockPreviewPreferenceKey]=[values copy];
    else [thread removeObjectForKey:FTClockPreviewPreferenceKey];
    @try { body(); }
    @finally {
        if (previous) thread[FTClockPreviewPreferenceKey]=previous;
        else [thread removeObjectForKey:FTClockPreviewPreferenceKey];
    }
}
BOOL FTClockSaveEditorDimensions(NSDictionary<NSString *,NSNumber *> *values) {
    if (!NSThread.isMainThread || !values.count) return NO;
    NSDictionary *limits=@{@"Clock.VariableFont.SizeScale":@[@.8,@2.0],
        @"Clock.VariableFont.Width":@[@60.0,@100.0],@"Clock.VariableFont.Height":@[@100.0,@500.0]};
    NSMutableDictionary *changes=[NSMutableDictionary dictionary];
    for (NSString *key in values) {
        NSNumber *n=values[key];NSArray *range=limits[key];
        if (!range || ![n isKindOfClass:NSNumber.class] || !isfinite(n.doubleValue) ||
            n.doubleValue<[range[0] doubleValue] || n.doubleValue>[range[1] doubleValue]) return NO;
        changes[key]=n;
    }
    CFStringRef domain=CFSTR("com.ning.clock");
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes,NULL,domain,
        kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    if (!CFPreferencesAppSynchronize(domain)) {
        FTLog(@"Clock editor: dimensions synchronization failed");return NO;
    }
    FTReloadPreferences();
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.ning.clock/ReloadPrefs"),NULL,NULL,YES);
    return YES;
}
