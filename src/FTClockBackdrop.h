#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// Independent source translation of SystemBoxClockGlass arm64 0x16278..0x183b0.
// All calls, including the two reload entry points below, belong on the main thread.
// A registered custom CAFilter implementation is a separate renderer dependency.
FOUNDATION_EXPORT NSString * const FTClockBackdropFilterDidAttachNotification;
FOUNDATION_EXPORT void FTClockBackdropReloadParameters(void);
FOUNDATION_EXPORT void FTClockBackdropReloadPreferences(void);

@interface FTClockBackdropView : UIView
@property(nonatomic, copy) NSString *lgFilterType;
@property(nonatomic, copy) NSNumber *lgSpecularEnabledOverride;
@property(nonatomic) CGRect lgShapeRect;
@property(nonatomic) double lgShapeCornerRadius;
@property(nonatomic) double lgBackdropZoom;
@property(nonatomic, readonly) BOOL lgFilterAttached;
- (instancetype)initWithFrame:(CGRect)frame;
- (instancetype)initWithFrame:(CGRect)frame groupName:(NSString *)groupName;
- (instancetype)initWithFrame:(CGRect)frame groupName:(NSString *)groupName
                  filterType:(NSString *)filterType;
- (NSString *)lgEffectiveFilterType;
- (void)applyFilters;
- (void)reapplyFilterForParameterReload;
- (void)lgInvalidateFilterContents;
- (void)updateSpecular;
- (void)applySpecularAngle:(double)angle;
- (void)updateNativeBlurOverlayWithRadius:(double)radius;
@end
