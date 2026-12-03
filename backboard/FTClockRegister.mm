#import "FTClockRegister.h"
#import "FTClockResolver.h"
#import "FTClockRender.h"
#import <CoreFoundation/CoreFoundation.h>
#import <os/lock.h>
#include <dlfcn.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <math.h>
#include <unordered_map>
#include <unordered_set>

#define IDENTITY_PATH "/var/mobile/Library/Accessibility/sbxclock-gaussian-identity-state.bin"
#define SAFE_WIRE "com.ning.sbxclockstandalone.glass/BackboarddSafeMode"
#include "FTClockHostTable.inc"

// Assembly passthrough for the private edge-info ABI: preserve all incoming
// x0-x7/v0-v7 and stack words, just like original 0xaf44 / arm64e 0xafc8.
extern "C" {
void *FTClockOriginalEdge=nullptr;
__attribute__((naked,noinline,used)) uintptr_t FTClockEdgeForward(void) {
#if __has_feature(ptrauth_calls)
    __asm__ volatile("adrp x16, _FTClockOriginalEdge@PAGE\nldr x16, [x16, _FTClockOriginalEdge@PAGEOFF]\ncbz x16, 1f\nbraaz x16\n1: mov x0, #0\nret");
#else
    __asm__ volatile("adrp x16, _FTClockOriginalEdge@PAGE\nldr x16, [x16, _FTClockOriginalEdge@PAGEOFF]\ncbz x16, 1f\nbr x16\n1: mov x0, #0\nret");
#endif
}
}
namespace {
FTClockResolvedSymbols Symbols{};
FTClockHostParameters Hosts[29];
struct Route { uint32_t index; float radius; bool dark; bool radiusOverride; };
// First-use construction also covers the Mach-O constructor entry; it must
// not rely on C++ global initializers having run before the constructor.
static std::unordered_map<uint32_t,Route> &Routes(void) {
    static auto *value=new std::unordered_map<uint32_t,Route>(); return *value;
}
static std::unordered_set<uint32_t> &Registered(void) {
    static auto *value=new std::unordered_set<uint32_t>(); return *value;
}
os_unfair_lock HostLock=OS_UNFAIR_LOCK_INIT;
bool Installed=false,HooksAttempted=false,HooksInstalled=false;
bool Debug=false;
unsigned Major=0;
float CoverCorner=64.0f;
using IdentityFunction=uintptr_t(*)(void *,void *);
IdentityFunction OriginalIdentity=nullptr;
FTClockGaussianRender13 OriginalRender13=nullptr;
FTClockGaussianRender14 OriginalRender14=nullptr;
using HookFunction=void(*)(void *,void *,void **);
HookFunction Hook=nullptr;
void RegisterFilters(void);
void Log(const char *s) {
    if (!Debug) return;
    FILE *f=fopen("/var/mobile/Library/Accessibility/sbxclock-backboardd.log","a");
    if (f) { fprintf(f,"[FeatureClock] %s\n",s); fclose(f); }
}
bool HexColor(id value,float out[4]) { // 0xd280: no extra scanner-isAtEnd gate.
    if (![value isKindOfClass:NSString.class]) return false;
    NSString *text=[[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                   stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (text.length!=6 && text.length!=8) return false;
    unsigned v=0; if (![[NSScanner scannerWithString:text] scanHexInt:&v]) return false;
    if (text.length==6) { out[0]=((v>>16)&255)/255.f; out[1]=((v>>8)&255)/255.f; out[2]=(v&255)/255.f; out[3]=1.f; }
    else { out[0]=(v>>24)/255.f; out[1]=((v>>16)&255)/255.f; out[2]=((v>>8)&255)/255.f; out[3]=(v&255)/255.f; }
    return true;
}
NSDictionary *Preferences(void) {
    // Feature adaptation of original jbroot(com.wkk.systembox.plist), still a
    // mobile preference file; backboardd's CF current-user would be root.
    const char *plain="/var/mobile/Library/Preferences/com.ning.sbxclockstandalone.plist";
    using Root=const char *(*)(const char *);
    Root root=(Root)dlsym(RTLD_DEFAULT,"jbroot");
    const char *path=root?root(plain):plain;
    NSDictionary *values=path?[NSDictionary dictionaryWithContentsOfFile:[NSString stringWithUTF8String:path]]:nil;
    return [values isKindOfClass:NSDictionary.class]?values:@{};
}
void LoadPreferences(void) { // 0xc8e0. Clock index 16 skips optical/tint overrides.
    NSDictionary *prefs=Preferences();
    id logging=prefs[@"Debug.Logging.Enabled"];
    Debug=[logging isKindOfClass:NSNumber.class] && [logging boolValue];
    os_unfair_lock_lock(&HostLock);
    id corner=prefs[@"CoverSheet.CornerRadius"];
    CoverCorner=[corner isKindOfClass:NSNumber.class] ? [corner floatValue] : 64.f;
    if (CoverCorner<=0) CoverCorner=0;
    for (unsigned i=0;i<29;i++) {
        uint32_t atom=Hosts[i].atom;
        Hosts[i]=OriginalHosts[i]; Hosts[i].atom=atom;
        if (i) { HexColor([NSString stringWithUTF8String:OriginalTint[i][0]],Hosts[i].tintLight); HexColor([NSString stringWithUTF8String:OriginalTint[i][1]],Hosts[i].tintDark); }
        if (i==16) continue;
        NSString *host=[NSString stringWithUTF8String:Hosts[i].hostName];
        const char *names[]={".BezelWidth",".GlassThickness",".RefractionScale",".RefractiveIndex",".DispersionStrength",".TintR",".TintG",".TintB",".TintStrength"};
        float *fields[]={&Hosts[i].bezelWidth,&Hosts[i].glassThickness,&Hosts[i].refractionScale,&Hosts[i].refractiveIndex,&Hosts[i].dispersionStrength,&Hosts[i].tintLight[0],&Hosts[i].tintLight[1],&Hosts[i].tintLight[2],&Hosts[i].tintLight[3]};
        for (unsigned n=0;n<9;n++) { id v=prefs[[host stringByAppendingString:[NSString stringWithUTF8String:names[n]]]]; if ([v isKindOfClass:NSNumber.class]) *fields[n]=[v floatValue]; }
        id dispersion=prefs[[host stringByAppendingString:@".DispersionEnabled"]];
        if ([dispersion isKindOfClass:NSNumber.class] && ![dispersion boolValue]) Hosts[i].dispersionStrength=0;
        HexColor(prefs[[host stringByAppendingString:@".LightTintColor"]],Hosts[i].tintLight);
        HexColor(prefs[[host stringByAppendingString:@".DarkTintColor"]],Hosts[i].tintDark);
    }
    os_unfair_lock_unlock(&HostLock);
}
bool CopyHost(uint32_t atom,FTClockResolvedHost *out) {
    if (!out) return false;
    os_unfair_lock_lock(&HostLock);
    auto it=Routes().find(atom);
    Route route=it==Routes().end()?Route{0,0,false,false}:it->second;
    out->parameters=Hosts[route.index]; out->dark=route.dark;
    if (route.radiusOverride) out->parameters.radiusRatio=route.radius;
    out->clockFresnelGlareStrength=0.0f; out->coverSheetCornerRadius=CoverCorner;
    os_unfair_lock_unlock(&HostLock);
    return true;
}
uint32_t Atom(void *filter) { uint32_t atom=0; if (filter) memcpy(&atom,(char *)filter+(Major<15?0x14:0x18),4); return atom; }
bool Custom(void *filter) {
    uint32_t atom=Atom(filter); os_unfair_lock_lock(&HostLock);
    bool found=Registered().find(atom)!=Registered().end(); os_unfair_lock_unlock(&HostLock); return found;
}
uintptr_t Identity(void *self,void *filter) { return Custom(filter)?0:(OriginalIdentity?OriginalIdentity(self,filter):0); }
uintptr_t DirectIdentity(void *,void *) { return 0; } // Original 0x9b34.
void Render13(void *s,void *f,uintptr_t o,void *c,float a,void *surf,float scale,uintptr_t flags,uintptr_t x,uintptr_t y,uintptr_t z) {
    if (Custom(f)) FTClockRender13(s,f,o,c,a,surf,scale,flags,x,y,z);
    else if (OriginalRender13) OriginalRender13(s,f,o,c,a,surf,scale,flags,x,y,z);
}
void Render14(void *s,void *f,uintptr_t o,void *c,float a,void *surf,float scale,double d,uintptr_t x,uintptr_t y,uintptr_t z) {
    if (Custom(f)) FTClockRender14(s,f,o,c,a,surf,scale,d,x,y,z);
    else if (OriginalRender14) OriginalRender14(s,f,o,c,a,surf,scale,d,x,y,z);
}

struct Guard { uint32_t magic,version; int64_t boot; uint64_t lastMillis; uint32_t starts,disabled; };
static_assert(sizeof(Guard)==32,"guard protocol");
bool ReadGuard(Guard &g) {
    int fd=open(FT_CLOCK_GUARD_PATH,O_RDONLY|O_CLOEXEC); if (fd<0) return false;
    ssize_t n=read(fd,&g,sizeof(g)); close(fd);
    return n==sizeof(g) && g.magic==0x4c47534d && g.version==1;
}
bool AtomicFile(const char *path,const void *bytes,size_t count) {
    char tmp[1024]; snprintf(tmp,sizeof(tmp),"%s.%d.tmp",path,getpid());
    int fd=open(tmp,O_WRONLY|O_CREAT|O_TRUNC|O_CLOEXEC,0644); if (fd<0) return false;
    bool ok=write(fd,bytes,count)==(ssize_t)count;
    if (ok) fsync(fd);
    close(fd);
    if (ok && rename(tmp,path)==0) return true;
    unlink(tmp); return false;
}
bool StartGuard(void) { // 0x808c, reset block 0x9494.
    struct timeval boot={}; size_t size=sizeof(boot); int name[]={CTL_KERN,KERN_BOOTTIME};
    int64_t epoch=sysctl(name,2,&boot,&size,NULL,0)==0?boot.tv_sec:0;
    struct timespec uptime={}; uint64_t now=0;
    if (clock_gettime(CLOCK_MONOTONIC,&uptime)==0) now=uptime.tv_sec*1000ull+uptime.tv_nsec/1000000ull;
    Guard g{};
    if (!ReadGuard(g) || !epoch || g.boot!=epoch) g={0x4c47534d,1,epoch,0,0,0};
    else if (g.disabled) return false;
    g.starts=(!g.lastMillis || now<g.lastMillis || now-g.lastMillis>60000)?1:g.starts+1;
    g.lastMillis=now;
    if (g.starts>2) {
        g.disabled=1; AtomicFile(FT_CLOCK_GUARD_PATH,&g,sizeof(g));
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),CFSTR(SAFE_WIRE),NULL,NULL,true);
        Log("disabled after three rapid backboardd starts"); return false;
    }
    AtomicFile(FT_CLOCK_GUARD_PATH,&g,sizeof(g));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,45000000000ll),dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        Guard current{};
        if (ReadGuard(current) && current.boot==epoch && !current.disabled) {
            current.starts=0; current.lastMillis=0; AtomicFile(FT_CLOCK_GUARD_PATH,&current,sizeof(current));
        }
    });
    return true;
}
struct IdentityProbe { uint32_t magic,version; uint64_t fingerprint; uint32_t stage,reserved; };
static_assert(sizeof(IdentityProbe)==24,"identity probe protocol");
bool WriteProbe(uintptr_t target,uint32_t stage) {
    uintptr_t raw=FTClockStripCode(target);
    uint64_t hash=raw?0x14650fb0739d0383ull:0;
    if (raw) for (unsigned i=0;i<32;i++) hash=(hash^((const unsigned char *)raw)[i])*0x100000001b3ull;
    IdentityProbe p{0x4c474749,1,hash,stage,0};
    return AtomicFile(IDENTITY_PATH,&p,sizeof(p));
}
bool LoadHookBackend(void) {
    Hook=(HookFunction)dlsym(RTLD_DEFAULT,"MSHookFunction");
    if (Hook) return true;
    const char *paths[]={"/usr/lib/libellekit.dylib","/usr/lib/libsubstrate.dylib",
        "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate","/var/jb/usr/lib/libellekit.dylib","/var/jb/usr/lib/libsubstrate.dylib","libellekit.dylib","libsubstrate.dylib"};
    using Root=const char *(*)(const char *);
    Root root=(Root)dlsym(RTLD_DEFAULT,"jbroot");
    for (const char *path:paths) {
        const char *resolved=(path[0]=='/' && root)?root(path):path;
        if (!resolved) continue;
        void *handle=dlopen(resolved,RTLD_NOW|RTLD_GLOBAL);
        if (handle) Hook=(HookFunction)dlsym(handle,"MSHookFunction");
        if (Hook) return true;
    }
    return false;
}
bool InstallGaussianHooks(void) { // 0x9528; do not overwrite orig on retry.
    if (HooksAttempted) return HooksInstalled;
    HooksAttempted=true;
    if (!LoadHookBackend()) { Log("MSHookFunction unavailable"); return false; }
    uintptr_t identity=Symbols.gaussianVtable[0];
    uintptr_t edge=Symbols.gaussianVtable[Symbols.edgeInfoSlot];
    uintptr_t render=Symbols.gaussianVtable[Symbols.renderSlot];
    bool skipAll=access(IDENTITY_PATH,F_OK)==0;
    if (skipAll) {
        IdentityProbe previous{};
        int fd=open(IDENTITY_PATH,O_RDONLY|O_CLOEXEC);
        if (fd>=0) {
            ssize_t length=read(fd,&previous,sizeof(previous)); close(fd);
            if (length==sizeof(previous) && previous.magic==0x4c474749 &&
                previous.version==1 && previous.stage==0) WriteProbe(identity,1);
        }
    }
    void *original=nullptr;
    if (!skipAll && WriteProbe(identity,0)) {
        Hook((void *)FTClockStripCode(identity),(void *)FTClockStripCode((uintptr_t)&Identity),&original);
        unlink(IDENTITY_PATH);
        OriginalIdentity=(IdentityFunction)FTClockMakeCallable((uintptr_t)original);
    } else OriginalIdentity=(IdentityFunction)FTClockMakeCallable(identity);
    if (!OriginalIdentity) return false;
    original=nullptr;
    if (!skipAll && WriteProbe(edge,2)) {
        Hook((void *)FTClockStripCode(edge),(void *)FTClockStripCode((uintptr_t)&FTClockEdgeForward),&original);
        unlink(IDENTITY_PATH); FTClockOriginalEdge=FTClockMakeCallable((uintptr_t)original);
    } else FTClockOriginalEdge=FTClockMakeCallable(edge);
    if (!FTClockOriginalEdge) return false;
    original=nullptr;
    if (!skipAll && WriteProbe(render,2)) {
        uintptr_t replacement=Major<15?(uintptr_t)&Render14:(uintptr_t)&Render13;
        Hook((void *)FTClockStripCode(render),(void *)FTClockStripCode(replacement),&original);
        unlink(IDENTITY_PATH); original=FTClockMakeCallable((uintptr_t)original);
    } else original=FTClockMakeCallable(render);
    if (Major<15) OriginalRender14=(FTClockGaussianRender14)original;
    else OriginalRender13=(FTClockGaussianRender13)original;
    HooksInstalled=original!=nullptr;
    return HooksInstalled;
}
void PreferencesChanged(CFNotificationCenterRef,void *,CFStringRef,const void *,CFDictionaryRef) {
    LoadPreferences();
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),CFSTR(FT_CLOCK_PARAMETERS_RELOADED),NULL,NULL,true);
}
void Add(uint32_t atom,const void *descriptor,Route route) {
    if (!atom || !descriptor) return;
    os_unfair_lock_lock(&HostLock);
    Routes()[atom]=route;
    bool first=Registered().insert(atom).second;
    os_unfair_lock_unlock(&HostLock);
    if (first) Symbols.addFilter(atom,descriptor);
}
void AddName(NSString *name,const void *descriptor,Route route) {
    Add(Symbols.internAtom(name.UTF8String),descriptor,route);
}

void RegisterFilters(void) { // 0x88b8.
    if (Installed) return;
    if (!Symbols.filterTableSlot || !Symbols.gaussianVtable) return;
#if __has_feature(ptrauth_calls)
    const bool hookMode=true; // arm64e ctor 0x1c3cc is always 1.
#else
    const bool hookMode=Major<15 || Major>=17 ||
        access("/var/mobile/Library/Accessibility/lg_force_hook",F_OK)==0;
#endif
    if (hookMode && !InstallGaussianHooks()) { Log("Gaussian hooks unavailable"); return; }
    if (!*Symbols.filterTableSlot) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250000000),dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{RegisterFilters();});
        return;
    }
    const void *descriptor=Symbols.gaussianDescriptor;
    if (!hookMode) {
        OriginalRender13=(FTClockGaussianRender13)FTClockMakeCallable(Symbols.gaussianVtable[Symbols.renderSlot]);
        FTClockOriginalEdge=FTClockMakeCallable(Symbols.gaussianVtable[Symbols.edgeInfoSlot]);
        if (!OriginalRender13 || !FTClockOriginalEdge) return;
        uintptr_t *vtable=(uintptr_t *)mmap(NULL,0xb0,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANON,-1,0);
        if (vtable==MAP_FAILED) return;
        memcpy(vtable,Symbols.gaussianVtable,0xb0);
        vtable[0]=FTClockStripCode((uintptr_t)&DirectIdentity);
        vtable[Symbols.edgeInfoSlot]=FTClockStripCode((uintptr_t)&FTClockEdgeForward);
        vtable[Symbols.renderSlot]=FTClockStripCode((uintptr_t)&FTClockRender13);
        uintptr_t *context=(uintptr_t *)mmap(NULL,0x100,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANON,-1,0);
        if (context==MAP_FAILED) { munmap(vtable,0xb0); return; }
        context[0]=(uintptr_t)vtable; descriptor=context;
    }
    FTClockRendererBindings bindings{};
    bindings.layout=FTClockRenderLayoutForOS(Major,Symbols.commandBufferOffset);
    bindings.originalRender13=OriginalRender13;
    bindings.originalRender14=OriginalRender14;
    bindings.stopEncoders=Symbols.stopEncoders;
    bindings.copyResolvedHost=CopyHost;
    bindings.logMessage=Log;
    if (!FTClockRenderConfigure(&bindings)) { Log("renderer binding failed; no custom filters registered"); return; }
    LoadPreferences();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),NULL,PreferencesChanged,
        CFSTR("com.ning.sbxclockstandalone/ReloadPrefs"),NULL,CFNotificationSuspensionBehaviorCoalesce);
    uint32_t base=Symbols.internAtom(OriginalHosts[0].filterName);
    Hosts[0].atom=base;
    Add(base,descriptor,{0,0,false,false});
    AddName([[NSString stringWithUTF8String:OriginalHosts[0].filterName] stringByAppendingString:@".refresh"],descriptor,{0,0,false,false});
    for (unsigned i=1;i<29;i++) {
        // Standalone scope: index 16 is the original Clock host.
        if (i != 16) continue;
        NSString *name=[NSString stringWithUTF8String:OriginalHosts[i].filterName];
        uint32_t atom=Symbols.internAtom(name.UTF8String);
        Hosts[i].atom=atom;
        if (atom!=base) Add(atom,descriptor,{i,0,false,false});
        AddName([name stringByAppendingString:@".refresh"],descriptor,{i,0,false,false});
        NSString *dark=[name stringByAppendingString:@".dark"];
        uint32_t darkAtom=Symbols.internAtom(dark.UTF8String);
        if (darkAtom!=atom) Add(darkAtom,descriptor,{i,0,true,false});
        AddName([dark stringByAppendingString:@".refresh"],descriptor,{i,0,true,false});
        if (!strcmp(OriginalHosts[i].hostName,"Clock")) continue;
        for (unsigned step=0;step<=16;step++) {
            NSString *radius=[name stringByAppendingFormat:@".r%u",step];
            AddName(radius,descriptor,{i,step*.03125f,false,true});
            AddName([radius stringByAppendingString:@".refresh"],descriptor,{i,step*.03125f,false,true});
            NSString *radiusDark=[radius stringByAppendingString:@".dark"];
            AddName(radiusDark,descriptor,{i,step*.03125f,true,true});
            AddName([radiusDark stringByAppendingString:@".refresh"],descriptor,{i,step*.03125f,true,true});
        }
    }
    Installed=true;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),CFSTR(FT_CLOCK_PARAMETERS_RELOADED),NULL,NULL,true);
    Log("custom clock filters registered");
}
} // namespace

void FTClockInstallBackboard(void) {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        @autoreleasepool {
            if (![NSProcessInfo.processInfo.processName isEqualToString:@"backboardd"]) return;
            Major=(unsigned)NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
            if (!StartGuard()) return;
            if (!FTClockResolveSymbols(&Symbols,Major)) { Log(FTClockResolverLastError()); return; }
            if (Symbols.commandBufferOffset<0) Log("command-buffer offset unresolved; custom render pass skipped");
            RegisterFilters();
        }
    });
}
__attribute__((constructor)) static void FTClockBackboardInit(void) { FTClockInstallBackboard(); }
