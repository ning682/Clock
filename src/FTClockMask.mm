#import "FTClockIntegration.h"
#import "FTRuntime.h"
#import <sys/mman.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>

// 0xd058..0xd2b8 and 0x12334. Front/server share the exact 56-byte header.
struct FTClockMaskHeader {
    uint32_t magic, version;
    uint64_t capacity;
    uint64_t sequence;
    uint64_t generation;
    uint32_t width,height;
    uint64_t length;
    float scale;
    uint32_t reserved;
};
static_assert(sizeof(FTClockMaskHeader)==56,"mask protocol header size");
static_assert(offsetof(FTClockMaskHeader,sequence)==16,"mask sequence offset");
static constexpr size_t MaskCapacity=0x2000000;
static FTClockMaskHeader *Mapping;
static void *Alpha;
static size_t AlphaCapacity;
static uint64_t Generation;
static void MapMask(void) {
    int descriptor=open(FT_CLOCK_MASK_PATH,O_RDWR|O_CREAT|O_CLOEXEC,0666);
    if (descriptor<0) { FTLog(@"Clock mask open failed"); return; }
    if (ftruncate(descriptor,(off_t)(MaskCapacity+sizeof(FTClockMaskHeader)))==0) {
        fchmod(descriptor,0666);
        void *p=mmap(NULL,MaskCapacity+sizeof(FTClockMaskHeader),PROT_READ|PROT_WRITE,MAP_SHARED,descriptor,0);
        if (p!=MAP_FAILED) Mapping=(FTClockMaskHeader *)p;
    }
    close(descriptor);
}
BOOL FTClockPublishMask(CGPathRef path,CGSize size) {
    if (!path || !(size.width>0) || !(size.height>0)) return NO;
    // 0xd078/0xd07c FCVTPU: positive dimensions round upward. Reject before
    // the C cast if even one dimension already exceeds the total capacity.
    double roundedWidth=ceil(size.width),roundedHeight=ceil(size.height);
    if (roundedWidth>MaskCapacity || roundedHeight>MaskCapacity) return NO;
    uint32_t width=(uint32_t)roundedWidth,height=(uint32_t)roundedHeight;
    uint64_t length=(uint64_t)width*height;
    if (!length || length>MaskCapacity) return NO;
    if (AlphaCapacity<length) {
        void *p=realloc(Alpha,(size_t)length); if (!p) return NO;
        Alpha=p; AlphaCapacity=(size_t)length;
    }
    memset(Alpha,0,(size_t)length);
    CGContextRef context=CGBitmapContextCreate(Alpha,width,height,8,width,NULL,kCGImageAlphaOnly);
    if (!context) return NO;
    CGContextTranslateCTM(context,0,height); CGContextScaleCTM(context,1,-1);
    CGContextAddPath(context,path); CGContextSetGrayFillColor(context,1,1); CGContextFillPath(context);
    CGContextRelease(context);
    static dispatch_once_t once; dispatch_once(&once,^{MapMask();});
    if (!Mapping) return NO;
    uint64_t sequence=Mapping->sequence+(Mapping->sequence&1);
    __atomic_store_n(&Mapping->sequence,sequence+1,__ATOMIC_RELEASE); // STLR 0xdcbc.
    Mapping->magic=0x4c474d34; Mapping->version=1; Mapping->capacity=MaskCapacity;
    Mapping->generation=++Generation; Mapping->width=width; Mapping->height=height;
    Mapping->length=length; Mapping->scale=1.0f; Mapping->reserved=0;
    memcpy(Mapping+1,Alpha,(size_t)length);
    __atomic_store_n(&Mapping->sequence,sequence+2,__ATOMIC_RELEASE); // STLR 0xdd14.
    return YES;
}
