#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreFoundation/CoreFoundation.h>
#import <math.h>
#import <spawn.h>
#import <signal.h>
#import <sys/sysctl.h>
#import <dlfcn.h>
#import <string.h>

@interface PSSpecifier : NSObject
- (id)objectForKeyedSubscript:(id)key;
- (id)propertyForKey:(NSString *)key;
- (id)target;
@end

@interface PSTableCell : UITableViewCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier;
- (PSSpecifier *)specifier;
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier;
@end

static void SBXPLog(NSString *fmt, ...) { (void)fmt; }
@interface PSListController : UIViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)reloadSpecifiers;
@end
@interface SBXClockListController : PSListController <UIColorPickerViewControllerDelegate>
@property(nonatomic) NSInteger pickerGradientIndex;
- (NSString *)sbxSpecifierPlistName;

- (void)chooseGradientColor:(UIButton *)button;
- (void)chooseCustomClockColor;
- (void)presentClockColorPicker:(UIColor *)color title:(NSString *)title alpha:(BOOL)alpha;
- (void)savePickerColor:(UIColor *)color;
@end

#import "FTClockColorPreferences.inc"
#import "ClockSlider.inc"


@implementation SBXClockListController
- (NSString *)sbxSpecifierPlistName { return @"Clock"; }

// Original clock mode exclusivity (0xdc90), scoped to the two color switches.
- (id)readPreferenceValue:(PSSpecifier *)specifier {
 NSString *key=[specifier propertyForKey:@"key"];
 return FTClockSettingsRead()[key] ?: [specifier propertyForKey:@"default"];
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
 NSString *key=[specifier propertyForKey:@"key"];
 if (!key.length) return;
 NSMutableDictionary *changes=[NSMutableDictionary dictionary];
 if (value) changes[key]=value;
 if (FTClockSettingsModeKey(key) && [value boolValue]) changes[[key isEqualToString:@"Clock.Rainbow.Enabled"] ? @"Clock.CustomColor.Enabled" : @"Clock.Rainbow.Enabled"]=@NO;
 if (FTClockSettingsWrite(changes,value?@[]:@[key]) && FTClockSettingsModeKey(key)) [self reloadSpecifiers];
}
- (void)presentClockColorPicker:(UIColor *)color title:(NSString *)title alpha:(BOOL)alpha {
    UIColorPickerViewController *picker=[UIColorPickerViewController new];
    picker.delegate=self;
    picker.selectedColor=color;
    picker.supportsAlpha=alpha;
    picker.title=title;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)chooseGradientColor:(UIButton *)button {
    NSInteger index=button.tag;
    if (index<0 || index>=5 || self.presentedViewController) return;
    self.pickerGradientIndex=index;
    UIColor *fallback=FTClockSettingsColor(FTClockSettingsPalette[index],UIColor.whiteColor);
    UIColor *selected=FTClockSettingsColor(FTClockSettingsRead()[FTClockSettingsColorKey((NSUInteger)index)],fallback);
    [self presentClockColorPicker:selected title:[NSString stringWithFormat:@"颜色 %ld",(long)index+1] alpha:NO];
}
- (void)chooseCustomClockColor {
    if (self.presentedViewController) return;
    self.pickerGradientIndex=-1;
    UIColor *selected=FTClockSettingsColor(FTClockSettingsRead()[@"Clock.CustomColor.Hex"],UIColor.whiteColor);
    [self presentClockColorPicker:selected title:@"自定义颜色" alpha:YES];
}
- (void)savePickerColor:(UIColor *)color {
    NSString *encoded=FTClockSettingsEncodeColor(color);
    if (!encoded) return;
    NSUInteger index=(NSUInteger)self.pickerGradientIndex;
    BOOL gradient=index<5;
    NSString *key=gradient?FTClockSettingsColorKey(index):@"Clock.CustomColor.Hex";
    FTClockSettingsWrite(@{key:encoded,
        @"Clock.Rainbow.Enabled":@(gradient),
        @"Clock.CustomColor.Enabled":@(!gradient)},@[]);
}
- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)picker {
    [self savePickerColor:picker.selectedColor];
}
- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)picker {
    [self savePickerColor:picker.selectedColor];
    [self reloadSpecifiers];
}

- (NSArray *)specifiers {
 NSArray *items=[self valueForKey:@"_specifiers"];
 if (!items) { items=[self loadSpecifiersFromPlistName:@"Clock" target:self]; [self setValue:items forKey:@"_specifiers"]; }
 return items;
}
@end
