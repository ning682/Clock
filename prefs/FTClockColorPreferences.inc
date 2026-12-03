// Included only by SBXDesktopPrefs.mm. Original SystemBoxPrefs arm64:
// color parser 0xd3d8; swatch 0xcd1c; cells 0xc854/0xd77c;
// picker/save 0xde9c..0xe6ac. Feature uses its existing CFPreferences domain.
static CFStringRef const FTClockSettingsDomain = CFSTR("com.ning.sbxclockstandalone");
static NSString * const FTClockSettingsPalette[5] = {
    @"#3DDEFA", @"#4F80FF", @"#AD57FF", @"#FF5CB3", @"#FFBA63"
};
static NSString *FTClockSettingsColorKey(NSUInteger index) {
    return [NSString stringWithFormat:@"Clock.Rainbow.Color.%lu", (unsigned long)index];
}
static BOOL FTClockSettingsModeKey(NSString *key) {
    return [key isEqualToString:@"Clock.Rainbow.Enabled"] ||
           [key isEqualToString:@"Clock.CustomColor.Enabled"];
}
static NSDictionary *FTClockSettingsRead(void) {
    CFPreferencesAppSynchronize(FTClockSettingsDomain);
    CFDictionaryRef values=CFPreferencesCopyMultiple(NULL,FTClockSettingsDomain,
        kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    return values ? CFBridgingRelease(values) : @{};
}
static BOOL FTClockSettingsWrite(NSDictionary *changes, NSArray *removed) {
    // Update only the chosen keys. Never replace unrelated Feature preferences.
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes,(__bridge CFArrayRef)removed,
        FTClockSettingsDomain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    if (!CFPreferencesAppSynchronize(FTClockSettingsDomain)) {
        SBXPLog(@"[Clock] 保存颜色设置失败");
        return NO;
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.ning.sbxclockstandalone/ReloadPrefs"),NULL,NULL,true);
    return YES;
}
static UIColor *FTClockSettingsColor(id value, UIColor *fallback) { // 0xd3d8.
    if (![value isKindOfClass:NSString.class]) return fallback;
    NSString *text=[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL p3=[text hasPrefix:@"p3:"], srgb=[text hasPrefix:@"srgb:"];
    if (!p3 && !srgb) {
        NSString *hex=[text stringByReplacingOccurrencesOfString:@"#" withString:@""];
        if (hex.length!=6 && hex.length!=8) return fallback;
        unsigned rgba=0; NSScanner *scanner=[NSScanner scannerWithString:hex];
        if (![scanner scanHexInt:&rgba] || !scanner.isAtEnd) return fallback;
        if (hex.length==6) rgba=(rgba<<8)|255;
        return [UIColor colorWithRed:(rgba>>24)/255.0 green:((rgba>>16)&255)/255.0
            blue:((rgba>>8)&255)/255.0 alpha:(rgba&255)/255.0];
    }
    NSArray<NSString *> *parts=[[text substringFromIndex:p3?3:5] componentsSeparatedByString:@","];
    if (parts.count!=4) return fallback;
    double c[4];
    for (NSUInteger i=0;i<4;i++) {
        NSScanner *scanner=[NSScanner scannerWithString:parts[i]];
        if (![scanner scanDouble:&c[i]] || !scanner.isAtEnd || fabs(c[i])==INFINITY) return fallback;
    }
    if (!(c[3]>=0.0 && c[3]<=1.0)) return fallback;
    return p3 ? [UIColor colorWithDisplayP3Red:c[0] green:c[1] blue:c[2] alpha:c[3]]
              : [UIColor colorWithRed:c[0] green:c[1] blue:c[2] alpha:c[3]];
}
static NSString *FTClockSettingsEncodeColor(UIColor *color) { // 0xe254.
    if (!color) return nil;
    CGColorRef cg=color.CGColor;
    CGColorSpaceRef space=CGColorGetColorSpace(cg);
    const CGFloat *components=CGColorGetComponents(cg);
    if (space && components && CGColorSpaceGetModel(space)==kCGColorSpaceModelRGB &&
        CGColorGetNumberOfComponents(cg)==4) {
        BOOL acceptable=YES;
        for (NSUInteger i=0;i<4;i++) if (fabs(components[i])==INFINITY) acceptable=NO;
        if (acceptable) {
            CFStringRef name=CGColorSpaceGetName(space);
            NSString *prefix=name && CFEqual(name,kCGColorSpaceDisplayP3) ? @"p3:" : @"srgb:";
            return [NSString stringWithFormat:@"%@%.17g,%.17g,%.17g,%.17g",prefix,
                (double)components[0],(double)components[1],(double)components[2],(double)components[3]];
        }
    }
    CGFloat r=0,g=0,b=0,a=1;
    if (![color getRed:&r green:&g blue:&b alpha:&a] ||
        fabs(r)==INFINITY || fabs(g)==INFINITY || fabs(b)==INFINITY || fabs(a)==INFINITY) return nil;
    return [NSString stringWithFormat:@"srgb:%.17g,%.17g,%.17g,%.17g",(double)r,(double)g,(double)b,(double)a];
}
static UIButton *FTClockSettingsSwatch(NSInteger index, NSString *label) { // 0xcd1c.
    UIButton *button=[UIButton buttonWithType:UIButtonTypeCustom];
    button.tag=index; button.accessibilityLabel=label;
    button.translatesAutoresizingMaskIntoConstraints=NO;
    UIView *color=[UIView new]; color.tag=100; color.userInteractionEnabled=NO;
    color.translatesAutoresizingMaskIntoConstraints=NO;
    color.layer.cornerRadius=14.0; color.layer.borderWidth=1.5;
    color.layer.borderColor=UIColor.whiteColor.CGColor;
    [button addSubview:color];
    [NSLayoutConstraint activateConstraints:@[
        [button.widthAnchor constraintEqualToConstant:44],
        [button.heightAnchor constraintEqualToConstant:44],
        [color.widthAnchor constraintEqualToConstant:28],
        [color.heightAnchor constraintEqualToConstant:28],
        [color.centerXAnchor constraintEqualToAnchor:button.centerXAnchor],
        [color.centerYAnchor constraintEqualToAnchor:button.centerYAnchor]
    ]];
    return button;
}

@interface FTClockGradientCell : PSTableCell
@property(nonatomic,strong) UIStackView *colors;
- (void)colorTapped:(UIButton *)button;
@end
@interface FTClockSolidColorCell : PSTableCell
@property(nonatomic,strong) UIButton *colorButton;
- (void)openColorPicker;
@end

@implementation FTClockGradientCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    if ((self=[super initWithStyle:style reuseIdentifier:identifier specifier:specifier])) {
        self.selectionStyle=UITableViewCellSelectionStyleNone;
        self.textLabel.hidden=YES;
        _colors=[UIStackView new];
        _colors.translatesAutoresizingMaskIntoConstraints=NO;
        _colors.axis=UILayoutConstraintAxisHorizontal;
        _colors.distribution=UIStackViewDistributionFill;
        _colors.spacing=12.0;
        _colors.alignment=UIStackViewAlignmentCenter;
        [self.contentView addSubview:_colors];
        [NSLayoutConstraint activateConstraints:@[
            [_colors.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_colors.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
            [_colors.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
            [_colors.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52.0]
        ]];
        for (NSInteger index=0;index<5;index++) {
            UIButton *button=FTClockSettingsSwatch(index,[NSString stringWithFormat:@"颜色 %ld",(long)index+1]);
            [button addTarget:self action:@selector(colorTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_colors addArrangedSubview:button];
        }
        [self refreshCellContentsWithSpecifier:specifier];
    }
    return self;
}
- (void)colorTapped:(UIButton *)button { // 0xd0b8: use the specifier's target.
    id target=[[self specifier] target];
    if ([target respondsToSelector:@selector(chooseGradientColor:)])
        [(SBXClockListController *)target chooseGradientColor:button];
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    NSDictionary *values=FTClockSettingsRead();
    for (UIButton *button in self.colors.arrangedSubviews) {
        NSUInteger index=(NSUInteger)button.tag;
        if (index>=5) continue;
        UIColor *fallback=FTClockSettingsColor(FTClockSettingsPalette[index],UIColor.whiteColor);
        [button viewWithTag:100].backgroundColor=FTClockSettingsColor(values[FTClockSettingsColorKey(index)],fallback);
    }
}
@end

@implementation FTClockSolidColorCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
    if ((self=[super initWithStyle:style reuseIdentifier:identifier specifier:specifier])) {
        self.selectionStyle=UITableViewCellSelectionStyleNone;
        _colorButton=FTClockSettingsSwatch(0,@"自定义颜色");
        [self.contentView addSubview:_colorButton];
        UITapGestureRecognizer *tap=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openColorPicker)];
        [self.contentView addGestureRecognizer:tap];
        [NSLayoutConstraint activateConstraints:@[
            [_colorButton.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
            [_colorButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52.0]
        ]];
        [self refreshCellContentsWithSpecifier:specifier];
    }
    return self;
}
- (void)openColorPicker {
    id target=[[self specifier] target];
    if ([target respondsToSelector:@selector(chooseCustomClockColor)])
        [(SBXClockListController *)target chooseCustomClockColor];
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self.colorButton viewWithTag:100].backgroundColor=FTClockSettingsColor(
        FTClockSettingsRead()[@"Clock.CustomColor.Hex"],UIColor.whiteColor);
}
@end
