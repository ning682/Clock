// Standalone settings adaptation; not a claim of original UI pixel parity.
@interface SBXClockSliderCell : PSTableCell
@property(nonatomic,strong) UISlider *slider;
@property(nonatomic,strong) UILabel *caption;
- (void)changed:(UISlider *)sender;
@end
@implementation SBXClockSliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier specifier:(PSSpecifier *)specifier {
 if ((self=[super initWithStyle:style reuseIdentifier:identifier specifier:specifier])) {
  self.selectionStyle=UITableViewCellSelectionStyleNone;
  _slider=[UISlider new]; _caption=[UILabel new]; _caption.font=[UIFont systemFontOfSize:13];
  _slider.translatesAutoresizingMaskIntoConstraints=NO; _caption.translatesAutoresizingMaskIntoConstraints=NO;
  [self.contentView addSubview:_slider]; [self.contentView addSubview:_caption];
  [_slider addTarget:self action:@selector(changed:) forControlEvents:UIControlEventValueChanged];
  [NSLayoutConstraint activateConstraints:@[
   [_caption.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],
   [_caption.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
   [_caption.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
   [_slider.topAnchor constraintEqualToAnchor:_caption.bottomAnchor constant:3],
   [_slider.leadingAnchor constraintEqualToAnchor:_caption.leadingAnchor],
   [_slider.trailingAnchor constraintEqualToAnchor:_caption.trailingAnchor],
   [_slider.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-6],
   [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:70]]];
  [self refreshCellContentsWithSpecifier:specifier];
 } return self;
}
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)spec {
 [super refreshCellContentsWithSpecifier:spec];
 self.slider.minimumValue=[[spec propertyForKey:@"min"] floatValue];
 self.slider.maximumValue=[[spec propertyForKey:@"max"] floatValue];
 self.slider.value=[(FTClockSettingsRead()[[spec propertyForKey:@"key"]] ?: [spec propertyForKey:@"default"]) floatValue];
 self.caption.text=[NSString stringWithFormat:@"%@: %.*f%@",[spec propertyForKey:@"sliderTitle"] ?: @"",[[spec propertyForKey:@"valueDecimals"] intValue],self.slider.value,[spec propertyForKey:@"valueSuffix"] ?: @""];
}
- (void)changed:(UISlider *)sender {
 PSSpecifier *spec=[self specifier]; NSString *key=[spec propertyForKey:@"key"];
 if (!key.length || !isfinite(sender.value)) return;
 FTClockSettingsWrite(@{key:@(sender.value)},@[]);
 self.caption.text=[NSString stringWithFormat:@"%@: %.*f%@",[spec propertyForKey:@"sliderTitle"] ?: @"",[[spec propertyForKey:@"valueDecimals"] intValue],sender.value,[spec propertyForKey:@"valueSuffix"] ?: @""];
}
@end
