#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Shared design tokens matching the approved mx61 Ghost Mode UI.
@interface MXSettingsStyle : NSObject
+ (UIColor *)pageBackgroundColor;
+ (UIColor *)cardBackgroundColor;
+ (UIColor *)accentCardBackgroundColor;
+ (UIEdgeInsets)separatorInset;
+ (UIEdgeInsets)masterSeparatorInset;
+ (CGFloat)leadingMargin;
+ (CGFloat)iconSlotWidth;
+ (CGFloat)iconToTextSpacing;
+ (CGFloat)trailingMargin;
+ (CGFloat)iconSizeMaster;
+ (CGFloat)iconRadiusMaster;
+ (CGFloat)iconSymbolMaster;
+ (CGFloat)iconSizeCategory;
+ (CGFloat)iconRadiusCategory;
+ (CGFloat)iconSymbolCategory;
+ (CGFloat)iconSizeRegular;
+ (CGFloat)iconRadiusRegular;
+ (CGFloat)iconSymbolRegular;
+ (UIColor *)cyanOrTealColor;
@end

#ifdef __cplusplus
extern "C" {
#endif
// Unified cached icon generator (NSCache countLimit=128, vertical gradient, Retina scale, monochrome & SF fallbacks).
UIImage *mxBadgedIconStyled(NSString *symbolName,
                            UIColor *bgColor,
                            CGFloat size,
                            CGFloat cornerRadius,
                            CGFloat symbolPointSize,
                            BOOL useGradient,
                            UITraitCollection * _Nullable traits);
UIImage *mxBadgedIcon(NSString *symbolName, UIColor *bgColor);
UIImage *mxBadgedIconWithTraits(NSString *symbolName, UIColor *bgColor, UITraitCollection * _Nullable traits);
NSString *mxSymbolFallbackName(NSString *symbolName);
UIImage * _Nullable mxJournalThumbnail(NSString * _Nullable encoded);
UIImage * _Nullable mxJournalSavedMediaThumbnail(NSString * _Nullable fileRef);
BOOL mxPresentSavedMedia(UIViewController *presenter, NSString * _Nullable fileRef, NSString * _Nullable kind);
BOOL mxPresentSavedMediaForAccount(UIViewController *presenter, NSString * _Nullable fileRef, NSString * _Nullable kind, int64_t accountId);
UIImage *mxJournalAvatar(NSString * _Nullable encoded, NSString * _Nullable name, int64_t peer);

// Apply the live Mx menu capture preference to an owned modal root before presenting it.
// The associated policy observer is released with the controller. Main-thread API.
void mxProtectMenuController(UIViewController *controller);

// Resolves Swiftgram/Telegram's active light/dark style from the presenting controller/window.
UIUserInterfaceStyle mxResolveClientInterfaceStyle(UIViewController * _Nullable presenter);
void mxApplyClientThemeToViewController(UIViewController *target, UIViewController * _Nullable presenter);
#ifdef __cplusplus
}
#endif

// Unified Auto Layout settings cell matching mx61 MXGhostRowCell.
@interface MXSettingsRowCell : UITableViewCell
@property(nonatomic, strong) UIView *iconSlot;
@property(nonatomic, strong) UIImageView *iconView;
@property(nonatomic, strong) UIStackView *textStack;
@property(nonatomic, strong) UILabel *titleLabel;
@property(nonatomic, strong) UILabel *subtitleLabel;
@property(nonatomic, strong) UIView *trailingContainer;
@property(nonatomic, strong) UISwitch *toggleSwitch;
@property(nonatomic, strong) UIStackView *linkStack;
@property(nonatomic, strong) UILabel *counterLabel;
@property(nonatomic, strong) UIImageView *chevronView;
@property(nonatomic, strong) UIImageView *checkmarkView;
@property(nonatomic, strong) NSLayoutConstraint *iconSlotWidth;
@property(nonatomic, strong) NSLayoutConstraint *iconWidth;
@property(nonatomic, strong) NSLayoutConstraint *iconHeight;
@property(nonatomic, strong) NSLayoutConstraint *minHeightConstraint;
@property(nonatomic, strong) NSLayoutConstraint *topPadConstraint;
@property(nonatomic, strong) NSLayoutConstraint *bottomPadConstraint;
@property(nonatomic, strong) NSLayoutConstraint *counterMinWidthConstraint;
@property(nonatomic, copy, nullable) NSString *currentSymbol;
@property(nonatomic, strong, nullable) UIColor *currentColor;
@property(nonatomic, assign) CGFloat currentIconSize;
@property(nonatomic, assign) CGFloat currentCornerRadius;
@property(nonatomic, assign) CGFloat currentSymbolSize;

- (void)configureIconSymbol:(NSString * _Nullable)symbol
                      color:(UIColor * _Nullable)color
                       size:(CGFloat)size
               cornerRadius:(CGFloat)cornerRadius
                 symbolSize:(CGFloat)symbolSize;
- (void)showToggleAccessory;
- (void)showLinkAccessoryWithText:(NSString * _Nullable)text expanded:(BOOL)expanded showChevron:(BOOL)showChevron;
- (void)showCheckmarkAccessory:(BOOL)selected;
- (void)showValueAccessoryWithText:(NSString * _Nullable)text minWidth:(CGFloat)minWidth;
- (void)hideAllAccessories;
- (void)setCurrentAccountIndicatorVisible:(BOOL)visible;
- (void)setChevronExpanded:(BOOL)expanded animated:(BOOL)animated;
- (void)applyStandardCardBackground;
@end

// Reusable blurred bottom Apply bar matching mx61 Ghost Mode.
@interface MXSettingsApplyBar : UIVisualEffectView
@property(nonatomic, strong) UIButton *button;
- (instancetype)initWithTitle:(NSString *)title target:(id)target action:(SEL)action;
- (void)setVisible:(BOOL)visible animated:(BOOL)animated;
@end

NS_ASSUME_NONNULL_END
