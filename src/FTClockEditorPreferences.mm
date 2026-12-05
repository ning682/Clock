#import "FTClockEditorPreferences.h"
#include "FTClockPrefSync.h"
#import "FTRuntime.h"
#import <CoreFoundation/CoreFoundation.h>
#import <notify.h>
#import <math.h>
#import <unistd.h>

static NSString *const FTClockPreviewPreferenceKey=@"com.ning.clock.editor.previewPreferences";
static int gFTClockCommitWriteToken=-1;
static uint32_t gFTClockCommitWriteSeq=0;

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
    if (FTIsSpringBoardProcess()) {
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
    double sizeScale=changes[@"Clock.VariableFont.SizeScale"]
        ? [changes[@"Clock.VariableFont.SizeScale"] doubleValue]
        : FTNumber(@"Clock.VariableFont.SizeScale",1.25,0.8,2.0);
    double width=changes[@"Clock.VariableFont.Width"]
        ? [changes[@"Clock.VariableFont.Width"] doubleValue]
        : FTNumber(@"Clock.VariableFont.Width",100.0,60.0,100.0);
    double height=changes[@"Clock.VariableFont.Height"]
        ? [changes[@"Clock.VariableFont.Height"] doubleValue]
        : FTNumber(@"Clock.VariableFont.Height",300.0,100.0,500.0);
    uint16_t nonce=(uint16_t)((((uint32_t)getpid()*257u)+(++gFTClockCommitWriteSeq)) & 0x3FFFu);
    if (nonce==0) nonce=1;
    uint64_t packed=FTClockPrefSync::packEditorCommit(sizeScale,width,height,nonce);
    if (packed==0) {
        FTLog(@"Clock editor: failed to pack editor commit payload");
        return NO;
    }
    if (gFTClockCommitWriteToken<0) {
        int token=-1;
        uint32_t st=notify_register_check("com.ning.clock.editor.commit",&token);
        if (st!=NOTIFY_STATUS_OK || token<0) {
            FTLog(@"Clock editor: notify_register_check commit failed status=%u",(unsigned)st);
            return NO;
        }
        gFTClockCommitWriteToken=token;
    }
    uint32_t setStatus=notify_set_state(gFTClockCommitWriteToken,packed);
    if (setStatus!=NOTIFY_STATUS_OK) {
        FTLog(@"Clock editor: notify_set_state commit failed status=%u",(unsigned)setStatus);
        return NO;
    }
    uint32_t postStatus=notify_post("com.ning.clock/EditorCommit");
    if (postStatus!=NOTIFY_STATUS_OK) {
        FTLog(@"Clock editor: notify_post EditorCommit failed status=%u",(unsigned)postStatus);
        return NO;
    }
    FTApplyLocalPreferenceOverrides(changes);
    FTLog(@"Clock editor: committed dimensions via Darwin IPC (scale=%.4f width=%.2f height=%.2f nonce=%u)",
          sizeScale,width,height,(unsigned)nonce);
    return YES;
}
