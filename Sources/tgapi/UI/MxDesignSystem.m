#import "MxDesignSystem.h"
#import "Headers.h"
#import <objc/runtime.h>
#import <ImageIO/ImageIO.h>
#import "../Constants.h"
#import "../Headers.h"
#import "../Logger/Logger.h"

// A presented controller owns its layer independently of its presenting menu.
// Keep this state on that controller, without retaining the controller from its observer.
@interface MxMenuCapturePolicy : NSObject
@property(nonatomic, weak) UIViewController *controller;
@property(nonatomic, weak) CALayer *protectedLayer;
@property(nonatomic, strong) id settingsObserver;
@property(nonatomic, assign) BOOL applied;
@property(nonatomic, assign) BOOL refreshing;
- (void)refresh;
@end

@implementation MxMenuCapturePolicy
- (void)refresh {
    if (!NSThread.isMainThread || self.refreshing) return;
    UIViewController *controller = self.controller;
    if (!controller) return;
    self.refreshing = YES;
    [controller loadViewIfNeeded];
    CALayer *layer = controller.view.layer;
    BOOL enabled = [NSUserDefaults.standardUserDefaults boolForKey:kProtectMxMenuCapture];
    if (layer != self.protectedLayer && self.applied) {
        mxSetMenuCaptureProtection(self.protectedLayer, NO);
        self.applied = NO;
    }
    self.protectedLayer = layer;
    if (enabled != self.applied) {
        if (mxSetMenuCaptureProtection(layer, enabled)) {
            self.applied = enabled;
        } else {
            MX_LOG_DEBUG(MxLogCatUI, "Modal menu capture protection unavailable");
            // A failed opt-in must not leave the preference claiming protection.
            // The guard prevents synchronous defaults notifications re-entering this policy.
            [NSUserDefaults.standardUserDefaults setBool:NO forKey:kProtectMxMenuCapture];
            BOOL russian = [MxEffectiveLanguageCode() isEqualToString:@"ru"];
            MxShowToast(russian ? @"Защита меню недоступна на этой версии iOS"
                               : @"Menu protection is unavailable on this iOS version");
        }
    }
    self.refreshing = NO;
}
- (void)dealloc {
    if (_settingsObserver) [NSNotificationCenter.defaultCenter removeObserver:_settingsObserver];
    // UIKit layers may only be restored on main; a vanished layer needs no teardown.
    if (_applied && NSThread.isMainThread && _protectedLayer) {
        mxSetMenuCaptureProtection(_protectedLayer, NO);
    }
}
@end

static const void *kMxMenuCapturePolicyKey = &kMxMenuCapturePolicyKey;
void mxProtectMenuController(UIViewController *controller) {
    if (!controller) return;
    if (!NSThread.isMainThread) {
        __weak UIViewController *weakController = controller;
        dispatch_async(dispatch_get_main_queue(), ^{ mxProtectMenuController(weakController); });
        return;
    }
    MxMenuCapturePolicy *policy = objc_getAssociatedObject(controller, kMxMenuCapturePolicyKey);
    if (!policy) {
        policy = [MxMenuCapturePolicy new];
        policy.controller = controller;
        objc_setAssociatedObject(controller, kMxMenuCapturePolicyKey, policy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak MxMenuCapturePolicy *weakPolicy = policy;
        policy.settingsObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:NSUserDefaultsDidChangeNotification object:NSUserDefaults.standardUserDefaults
            queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                [weakPolicy refresh];
            }];
    }
    [policy refresh];
}

// Decode only bounded thumbnails. Never fetch media or retain full-sized images.
static NSString *mxPhotoPreviewsDir(void) {
    NSString *appSup = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    if (!appSup.length) return nil;
    return [[appSup stringByAppendingPathComponent:@"mx_data"] stringByAppendingPathComponent:@"photo_previews"];
}

static UIImage *mxDecodeThumbnail(NSString *encoded, NSInteger maxPixelSize) {
    if (![encoded isKindOfClass:NSString.class] || !encoded.length) return nil;
    BOOL isFileRef = [encoded hasPrefix:@"file:"];
    BOOL isPostboxRef = [encoded hasPrefix:@"postbox:"];
    if (!isFileRef && !isPostboxRef && encoded.length > 131072) return nil;
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 96;
        cache.totalCostLimit = 12 * 1024 * 1024;
    });
    NSString *cacheKey = maxPixelSize <= 128 ? [@"av:" stringByAppendingString:encoded] : encoded;
    UIImage *cached = [cache objectForKey:cacheKey];
    if (cached) return cached;
    CGImageSourceRef source = NULL;
    if (isPostboxRef) {
        NSString *path = [encoded substringFromIndex:8];
        if (!path.length || path.length > 512 || ![path containsString:@"/postbox/media/"] || [path containsString:@".."]) {
            return nil;
        }
        source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    } else if (isFileRef) {
        NSString *name = [encoded substringFromIndex:5];
        if (!name.length || name.length > 160 || [name containsString:@"/"] || [name containsString:@"\\"] || [name containsString:@".."]) {
            return nil;
        }
        NSString *dir = mxPhotoPreviewsDir();
        if (!dir.length) return nil;
        NSString *fullPath = [dir stringByAppendingPathComponent:name];
        NSURL *url = [NSURL fileURLWithPath:fullPath];
        source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    } else {
        NSData *data = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
        if (!data.length) return nil;
        source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    }
    if (!source) return nil;
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(maxPixelSize > 0 ? maxPixelSize : 512),
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!image) return nil;
    UIImage *result = [UIImage imageWithCGImage:image];
    [cache setObject:result forKey:cacheKey cost:CGImageGetBytesPerRow(image) * CGImageGetHeight(image)];
    CGImageRelease(image);
    return result;
}

UIImage *mxJournalThumbnail(NSString *encoded) {
    return mxDecodeThumbnail(encoded, 512);
}

UIImage *mxJournalSavedMediaThumbnail(NSString *fileRef) {
    if (![fileRef isKindOfClass:NSString.class] || !fileRef.length) return nil;
    if (![fileRef hasPrefix:@"file:"]) return nil;
    NSString *path = [TLParser savedMediaPathForFileRef:fileRef];
    if (!path.length) return nil;
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 48;
        cache.totalCostLimit = 8 * 1024 * 1024;
    });
    NSString *cacheKey = [@"media:" stringByAppendingString:fileRef];
    UIImage *cached = [cache objectForKey:cacheKey];
    if (cached) return cached;
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return nil;
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @512,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!image) return nil;
    UIImage *result = [UIImage imageWithCGImage:image];
    [cache setObject:result forKey:cacheKey cost:CGImageGetBytesPerRow(image) * CGImageGetHeight(image)];
    CGImageRelease(image);
    return result;
}

@interface MxAccountMediaActivityController : UIActivityViewController
@property(nonatomic, assign) int64_t ownerAccountId;
@property(nonatomic, strong) id accountObserver;
@end
@implementation MxAccountMediaActivityController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.accessibilityIdentifier = @"MxJournalSavedMediaShare";
    __weak typeof(self) weakSelf = self;
    self.accountObserver = [NSNotificationCenter.defaultCenter addObserverForName:@"MxAccountDidChange"
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            MxAccountMediaActivityController *owner = weakSelf;
            if (owner && ([note.userInfo[@"invalidated"] boolValue] ||
                          owner.ownerAccountId != [TLParser confirmedActiveAccountId])) {
                [owner dismissViewControllerAnimated:NO completion:nil];
            }
        }];
}
- (void)dealloc {
    if (_accountObserver) [NSNotificationCenter.defaultCenter removeObserver:_accountObserver];
}
@end

BOOL mxPresentSavedMedia(UIViewController *presenter, NSString *fileRef, NSString *kind) {
    return mxPresentSavedMediaForAccount(presenter, fileRef, kind, [TLParser confirmedActiveAccountId]);
}

BOOL mxPresentSavedMediaForAccount(UIViewController *presenter, NSString *fileRef, NSString *kind, int64_t accountId) {
    if (!NSThread.isMainThread || accountId <= 0 || accountId != [TLParser confirmedActiveAccountId]) return NO;
    if (!presenter || ![fileRef isKindOfClass:NSString.class] || !fileRef.length) return NO;
    NSString *path = [TLParser savedMediaPathForFileRef:fileRef];
    if (!path.length) return NO;
    NSURL *url = [NSURL fileURLWithPath:path];
    (void)kind;
    MxAccountMediaActivityController *activity = [[MxAccountMediaActivityController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    activity.ownerAccountId = accountId;
    if (activity.popoverPresentationController) {
        activity.popoverPresentationController.sourceView = presenter.view;
        activity.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds),
                                                                       CGRectGetMidY(presenter.view.bounds), 1, 1);
    }
    mxProtectMenuController(activity);
    [presenter presentViewController:activity animated:YES completion:nil];
    return YES;
}

UIImage *mxJournalAvatar(NSString *encoded, NSString *name, int64_t peer) {
    UIImage *image = mxDecodeThumbnail(encoded, 128);
    if (image) return image;
    NSArray *colors = @[UIColor.systemBlueColor, UIColor.systemIndigoColor, UIColor.systemTealColor,
                        UIColor.systemPurpleColor, UIColor.systemOrangeColor, UIColor.systemGreenColor];
    UIColor *color = colors[(uint64_t)peer % colors.count];
    NSMutableString *initials = [NSMutableString string];
    for (NSString *word in [name componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
        if (!word.length) continue;
        [initials appendString:[word substringWithRange:[word rangeOfComposedCharacterSequenceAtIndex:0]]];
        if (initials.length >= 2) break;
    }
    NSString *text = initials.length ? initials.uppercaseString : @"?";
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(34, 34)];
    return [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
        [color setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 34, 34)] fill];
        NSDictionary *attributes = @{NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
                                     NSForegroundColorAttributeName: UIColor.whiteColor};
        CGSize size = [text sizeWithAttributes:attributes];
        [text drawAtPoint:CGPointMake((34 - size.width) / 2, (34 - size.height) / 2) withAttributes:attributes];
    }];
}

@implementation MXSettingsStyle

+ (UIColor *)pageBackgroundColor {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return (tc.userInterfaceStyle == UIUserInterfaceStyleDark)
            ? [UIColor colorWithRed:0.06 green:0.06 blue:0.07 alpha:1.0]
            : UIColor.systemGroupedBackgroundColor;
    }];
}

+ (UIColor *)cardBackgroundColor {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return (tc.userInterfaceStyle == UIUserInterfaceStyleDark)
            ? [UIColor colorWithRed:0.11 green:0.11 blue:0.125 alpha:1.0]
            : UIColor.secondarySystemGroupedBackgroundColor;
    }];
}

+ (UIColor *)accentCardBackgroundColor {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return (tc.userInterfaceStyle == UIUserInterfaceStyleDark)
            ? [UIColor colorWithRed:0.15 green:0.125 blue:0.205 alpha:1.0]
            : [UIColor colorWithRed:0.94 green:0.925 blue:1.0 alpha:1.0];
    }];
}

+ (UIEdgeInsets)separatorInset { return UIEdgeInsetsMake(0, 56.0, 0, 0); }
+ (UIEdgeInsets)masterSeparatorInset { return UIEdgeInsetsMake(0, 62.0, 0, 0); }
+ (CGFloat)leadingMargin { return 16.0; }
+ (CGFloat)iconSlotWidth { return 28.0; }
+ (CGFloat)iconToTextSpacing { return 12.0; }
+ (CGFloat)trailingMargin { return 16.0; }
+ (CGFloat)iconSizeMaster { return 34.0; }
+ (CGFloat)iconRadiusMaster { return 9.0; }
+ (CGFloat)iconSymbolMaster { return 17.5; }
+ (CGFloat)iconSizeCategory { return 28.0; }
+ (CGFloat)iconRadiusCategory { return 7.0; }
+ (CGFloat)iconSymbolCategory { return 15.0; }
+ (CGFloat)iconSizeRegular { return 26.0; }
+ (CGFloat)iconRadiusRegular { return 6.5; }
+ (CGFloat)iconSymbolRegular { return 14.0; }

+ (UIColor *)cyanOrTealColor {
    if (@available(iOS 15.0, *)) {
        return UIColor.systemCyanColor;
    }
    return UIColor.systemTealColor;
}

@end

static NSCache<NSString *, UIImage *> *mxSharedIconCache(void) {
    static NSCache<NSString *, UIImage *> *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 128;
    });
    return cache;
}

NSString *mxSymbolFallbackName(NSString *symbolName) {
    static NSDictionary<NSString *, NSString *> *fallbacks = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fallbacks = @{
            @"checkmark.circle.fill": @"checkmark.circle",
            @"record.circle.fill": @"smallcircle.fill.circle.fill",
            @"play.circle.fill": @"play.fill",
            @"sparkles": @"star.fill",
            @"hand.thumbsup.fill": @"hand.thumbsup",
            @"gamecontroller.fill": @"gamecontroller",
            @"person.crop.circle.fill": @"person.fill",
            @"eye.slash.fill": @"eye.slash",
            @"ellipsis.bubble.fill": @"bubble.left.fill",
            @"arrowshape.turn.up.left.fill": @"arrowshape.turn.up.left",
            @"arrow.up.circle.fill": @"arrow.up.circle",
            @"wifi.slash": @"wifi",
            @"doc.fill": @"doc",
            @"photo.fill": @"photo",
            @"video.fill": @"video",
            @"mic.fill": @"mic",
            @"phone.fill": @"phone",
            @"location.fill": @"location",
            @"person.2.fill": @"person.2",
            @"person.2.circle.fill": @"person.2.fill",
            @"face.smiling": @"face.smiling.fill",
            @"slider.horizontal.3": @"line.3.horizontal.decrease.circle.fill",
            @"person.crop.circle.badge.clock": @"person.crop.circle",
            @"bubble.left.and.bubble.right.fill": @"bubble.left.fill",
            @"wrench.and.screwdriver.fill": @"wrench.fill",
            @"waveform.path.ecg": @"waveform",
            @"clock.arrow.circlepath": @"clock.fill",
            @"lock.shield.fill": @"shield.fill",
            @"shield.lefthalf.filled": @"shield.fill",
            @"eye.trianglebadge.exclamationmark": @"exclamationmark.triangle.fill",
            @"trash.fill": @"trash",
            @"pencil.circle.fill": @"pencil",
            @"bell.badge.fill": @"bell.fill",
            @"camera.fill": @"camera",
            @"internaldrive.fill": @"folder.fill",
            @"arrow.up.arrow.down.circle.fill": @"arrow.up.arrow.down",
            @"arrow.counterclockwise.circle.fill": @"arrow.counterclockwise",
            @"globe": @"network",
            @"megaphone.fill": @"megaphone",
            @"person.3.fill": @"person.2.fill",
        };
    });
    return fallbacks[symbolName] ?: @"circle.fill";
}

static UIImage *mxResolveSharedSymbol(NSString *symbolName, UIImageSymbolConfiguration *cfg) {
    UIImage *sym = [UIImage systemImageNamed:symbolName withConfiguration:cfg];
    if (sym) return sym;
    NSString *fb = mxSymbolFallbackName(symbolName);
    sym = [UIImage systemImageNamed:fb withConfiguration:cfg];
    if (sym) return sym;
    if ([fb isEqualToString:@"smallcircle.fill.circle.fill"]) {
        sym = [UIImage systemImageNamed:@"circle.fill" withConfiguration:cfg];
        if (sym) return sym;
    }
    return [UIImage systemImageNamed:@"circle.fill" withConfiguration:cfg];
}

UIImage *mxBadgedIconStyled(NSString *symbolName,
                            UIColor *bgColor,
                            CGFloat size,
                            CGFloat cornerRadius,
                            CGFloat symbolPointSize,
                            BOOL useGradient,
                            UITraitCollection *traits) {
    BOOL monochrome = [[NSUserDefaults standardUserDefaults] boolForKey:kMonochromeIcons];
    UITraitCollection *effTraits = traits ?: [UITraitCollection currentTraitCollection];
    BOOL isDark = (effTraits.userInterfaceStyle == UIUserInterfaceStyleDark);
    UIColor *resolvedBg = bgColor ? [bgColor resolvedColorWithTraitCollection:effTraits] : UIColor.systemBlueColor;
    CGFloat r = 0, g = 0, b = 0, a = 1;
    if (![resolvedBg getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat w = 0.5;
        [resolvedBg getWhite:&w alpha:&a];
        r = g = b = w;
    }
    CGFloat scale = UIScreen.mainScreen.scale;
    NSString *cacheKey = [NSString stringWithFormat:@"%@|%.2f,%.2f,%.2f,%.2f|%.1f|%.1f|%.1f|%d|%d|%d|%.1f",
                          symbolName ?: @"", r, g, b, a,
                          size, cornerRadius, symbolPointSize,
                          useGradient ? 1 : 0, isDark ? 1 : 0, monochrome ? 1 : 0, scale];
    UIImage *cached = [mxSharedIconCache() objectForKey:cacheKey];
    if (cached) return cached;

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size) format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        if (!monochrome) {
            CGRect rect = CGRectMake(0, 0, size, size);
            UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:rect
                                                            cornerRadius:cornerRadius];
            [path addClip];
            if (useGradient) {
                CGFloat topR = MIN(1.0, r + 0.08), topG = MIN(1.0, g + 0.08), topB = MIN(1.0, b + 0.08);
                CGFloat botR = MAX(0.0, r - 0.07), botG = MAX(0.0, g - 0.07), botB = MAX(0.0, b - 0.07);
                UIColor *topColor = [UIColor colorWithRed:topR green:topG blue:topB alpha:a];
                UIColor *botColor = [UIColor colorWithRed:botR green:botG blue:botB alpha:a];
                CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
                CFArrayRef colors = (__bridge CFArrayRef)@[(__bridge id)topColor.CGColor, (__bridge id)botColor.CGColor];
                CGFloat locs[2] = {0.0, 1.0};
                CGGradientRef grad = CGGradientCreateWithColors(cs, colors, locs);
                CGContextDrawLinearGradient(ctx.CGContext, grad, CGPointMake(0, 0), CGPointMake(0, size), 0);
                if (grad) CGGradientRelease(grad);
                if (cs) CGColorSpaceRelease(cs);
            } else {
                [resolvedBg setFill];
                [path fill];
            }
        }

        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration
            configurationWithPointSize:(monochrome ? symbolPointSize + 1.5 : symbolPointSize)
                                weight:(monochrome ? UIImageSymbolWeightMedium : UIImageSymbolWeightSemibold)];
        UIImage *sym = mxResolveSharedSymbol(symbolName ?: @"circle.fill", cfg);
        if (sym) {
            UIColor *tint = monochrome
                ? (isDark ? [UIColor colorWithWhite:0.78 alpha:1.0] : [UIColor colorWithWhite:0.25 alpha:1.0])
                : [UIColor whiteColor];
            UIImage *tinted = [sym imageWithTintColor:tint
                                        renderingMode:UIImageRenderingModeAlwaysOriginal];
            CGSize s = tinted.size;
            [tinted drawInRect:CGRectMake((size - s.width) / 2.0,
                                          (size - s.height) / 2.0, s.width, s.height)];
        }
    }];
    if (img) [mxSharedIconCache() setObject:img forKey:cacheKey];
    return img;
}

UIImage *mxBadgedIcon(NSString *symbolName, UIColor *bgColor) {
    return mxBadgedIconStyled(symbolName, bgColor, 26.0, 6.5, 14.5, YES, nil);
}

UIImage *mxBadgedIconWithTraits(NSString *symbolName, UIColor *bgColor, UITraitCollection *traits) {
    return mxBadgedIconStyled(symbolName, bgColor, 26.0, 6.5, 14.5, YES, traits);
}

static BOOL mxColorLuminance(UIColor *color, UITraitCollection *traits, CGFloat *outLum) {
    if (!color) return NO;
    UIColor *resolved = traits ? [color resolvedColorWithTraitCollection:traits] : color;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (![resolved getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat w = 0;
        if (![resolved getWhite:&w alpha:&a]) return NO;
        r = g = b = w;
    }
    if (a < 0.5) return NO;
    if (outLum) *outLum = (0.2126 * r + 0.7152 * g + 0.0722 * b);
    return YES;
}

static UIUserInterfaceStyle mxStyleFromBarsInView(UIView *view, int depth) {
    if (!view || depth > 8) return UIUserInterfaceStyleUnspecified;
    if ([view isKindOfClass:[UINavigationBar class]] || [view isKindOfClass:[UITabBar class]]) {
        CGFloat lum = 0;
        if (mxColorLuminance(view.backgroundColor, view.traitCollection, &lum)) {
            if (lum < 0.40) return UIUserInterfaceStyleDark;
            if (lum > 0.60) return UIUserInterfaceStyleLight;
        }
        UIColor *barTint = [view isKindOfClass:[UINavigationBar class]]
            ? ((UINavigationBar *)view).barTintColor
            : ((UITabBar *)view).barTintColor;
        if (mxColorLuminance(barTint, view.traitCollection, &lum)) {
            if (lum < 0.40) return UIUserInterfaceStyleDark;
            if (lum > 0.60) return UIUserInterfaceStyleLight;
        }
    }
    for (UIView *sub in view.subviews) {
        UIUserInterfaceStyle found = mxStyleFromBarsInView(sub, depth + 1);
        if (found != UIUserInterfaceStyleUnspecified) return found;
    }
    return UIUserInterfaceStyleUnspecified;
}

static UIUserInterfaceStyle mxStyleFromLabelLuminanceInView(UIView *view, int depth, int *outSamples, int *outLightText, int *outDarkText) {
    if (!view || depth > 12 || view.hidden || view.alpha < 0.1 || *outSamples >= 24) return UIUserInterfaceStyleUnspecified;
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *lbl = (UILabel *)view;
        if (lbl.text.length > 0 && lbl.textColor) {
            CGFloat lum = 0;
            if (mxColorLuminance(lbl.textColor, lbl.traitCollection, &lum)) {
                (*outSamples)++;
                if (lum > 0.70) (*outLightText)++;
                else if (lum < 0.30) (*outDarkText)++;
            }
        }
    }
    for (UIView *sub in view.subviews) {
        mxStyleFromLabelLuminanceInView(sub, depth + 1, outSamples, outLightText, outDarkText);
    }
    if (depth == 0) {
        if (*outDarkText > *outLightText && *outDarkText >= 2) return UIUserInterfaceStyleLight;
        if (*outLightText > *outDarkText && *outLightText >= 2) return UIUserInterfaceStyleDark;
    }
    return UIUserInterfaceStyleUnspecified;
}

static UIViewController *mxDeepestStatusBarController(UIViewController *vc) {
    UIViewController *cur = vc;
    for (int i = 0; i < 8 && cur; i++) {
        UIViewController *child = cur.childViewControllerForStatusBarStyle;
        if (!child || child == cur) break;
        cur = child;
    }
    return cur;
}

static NSString *mxStyleToken(UIUserInterfaceStyle style) {
    if (style == UIUserInterfaceStyleDark) return @"dark";
    if (style == UIUserInterfaceStyleLight) return @"light";
    return @"unspecified";
}

static UIUserInterfaceStyle mxResolveClientInterfaceStyleDetailed(UIViewController *presenter,
                                                                  NSString **outSource,
                                                                  BOOL *outEstimated) {
    // 1. Explicit overrideUserInterfaceStyle on presenter, ancestors, or window.
    UIViewController *vc = presenter;
    for (int i = 0; i < 8 && vc; i++) {
        if (vc.overrideUserInterfaceStyle != UIUserInterfaceStyleUnspecified) {
            if (outSource) *outSource = @"explicit_override";
            if (outEstimated) *outEstimated = NO;
            return vc.overrideUserInterfaceStyle;
        }
        if (vc.isViewLoaded && vc.view.overrideUserInterfaceStyle != UIUserInterfaceStyleUnspecified) {
            if (outSource) *outSource = @"explicit_override";
            if (outEstimated) *outEstimated = NO;
            return vc.view.overrideUserInterfaceStyle;
        }
        vc = vc.parentViewController;
    }
    UIWindow *win = (presenter && presenter.isViewLoaded) ? presenter.view.window : nil;
    if (win && win.overrideUserInterfaceStyle != UIUserInterfaceStyleUnspecified) {
        if (outSource) *outSource = @"explicit_override";
        if (outEstimated) *outEstimated = NO;
        return win.overrideUserInterfaceStyle;
    }

    // 2. Status bar style from Swiftgram's active controller (NOT fooled by dark container underlayers).
    if (presenter) {
        UIViewController *sbVC = mxDeepestStatusBarController(presenter);
        UIStatusBarStyle sb = sbVC.preferredStatusBarStyle;
        if (sb == UIStatusBarStyleLightContent) {
            if (outSource) *outSource = @"status_bar";
            if (outEstimated) *outEstimated = NO;
            return UIUserInterfaceStyleDark;
        }
        if (@available(iOS 13.0, *)) {
            if (sb == UIStatusBarStyleDarkContent) {
                if (outSource) *outSource = @"status_bar";
                if (outEstimated) *outEstimated = NO;
                return UIUserInterfaceStyleLight;
            }
        }
    }

    // 3. Visible label text color voting (dark text => Light theme, light text => Dark theme).
    if (presenter && presenter.isViewLoaded) {
        int samples = 0, lightText = 0, darkText = 0;
        UIUserInterfaceStyle lblStyle = mxStyleFromLabelLuminanceInView(presenter.view, 0, &samples, &lightText, &darkText);
        if (lblStyle != UIUserInterfaceStyleUnspecified) {
            if (outSource) *outSource = @"luminance_estimate";
            if (outEstimated) *outEstimated = YES;
            return lblStyle;
        }
    }

    // 4. Visible NavigationBar / TabBar background luminance.
    if (presenter && presenter.isViewLoaded) {
        if (presenter.navigationController.navigationBar) {
            UIUserInterfaceStyle s = mxStyleFromBarsInView(presenter.navigationController.navigationBar, 0);
            if (s != UIUserInterfaceStyleUnspecified) {
                if (outSource) *outSource = @"luminance_estimate";
                if (outEstimated) *outEstimated = YES;
                return s;
            }
        }
        UIUserInterfaceStyle s = mxStyleFromBarsInView(presenter.view, 0);
        if (s != UIUserInterfaceStyleUnspecified) {
            if (outSource) *outSource = @"luminance_estimate";
            if (outEstimated) *outEstimated = YES;
            return s;
        }
    }

    // 5. Presenter traitCollection or system iOS fallback.
    if (presenter && presenter.traitCollection.userInterfaceStyle != UIUserInterfaceStyleUnspecified) {
        if (outSource) *outSource = @"trait_collection";
        if (outEstimated) *outEstimated = NO;
        return presenter.traitCollection.userInterfaceStyle;
    }

    if (outSource) *outSource = @"system_fallback";
    if (outEstimated) *outEstimated = NO;
    if (UIScreen.mainScreen.traitCollection.userInterfaceStyle != UIUserInterfaceStyleUnspecified) {
        return UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    }
    return UIUserInterfaceStyleUnspecified;
}

UIUserInterfaceStyle mxResolveClientInterfaceStyle(UIViewController *presenter) {
    return mxResolveClientInterfaceStyleDetailed(presenter, NULL, NULL);
}

void mxApplyClientThemeToViewController(UIViewController *target, UIViewController *presenter) {
    if (!target) return;
    UIUserInterfaceStyle beforeStyle = target.overrideUserInterfaceStyle;
    NSString *source = nil;
    BOOL estimated = NO;
    UIUserInterfaceStyle style = mxResolveClientInterfaceStyleDetailed(presenter, &source, &estimated);
    if (style != UIUserInterfaceStyleUnspecified) {
        target.overrideUserInterfaceStyle = style;
    }
    if (MxTestRecorderIsActive()) {
        NSString *op = MxTestRecorderNewOpId();
        UIUserInterfaceStyle iosStyle = UIScreen.mainScreen.traitCollection.userInterfaceStyle;
        UIUserInterfaceStyle actual = target.traitCollection.userInterfaceStyle;
        MxTestRecorderRecordEvent("theme_resolve",
                                  (style != UIUserInterfaceStyleUnspecified) ? "confirmed" : "skipped",
                                  op.UTF8String,
                                  @{
                                      @"iosStyle": mxStyleToken(iosStyle),
                                      @"source": source ?: @"unknown",
                                      @"estimated": @(estimated),
                                      @"beforeStyle": mxStyleToken(beforeStyle),
                                      @"afterStyle": mxStyleToken(target.overrideUserInterfaceStyle),
                                      @"applied": @(style != UIUserInterfaceStyleUnspecified),
                                      @"expected": mxStyleToken(style),
                                      @"actual": mxStyleToken(actual),
                                  });
    }
}

// MARK: - MXSettingsRowCell

@interface MXSettingsRowCell ()
@property(nonatomic, copy) NSArray<NSLayoutConstraint *> *activeAccessoryConstraints;
@property(nonatomic, strong) NSArray<NSLayoutConstraint *> *toggleConstraints;
@property(nonatomic, strong) NSArray<NSLayoutConstraint *> *linkConstraints;
@property(nonatomic, strong) NSArray<NSLayoutConstraint *> *checkmarkConstraints;
@property(nonatomic, strong) NSArray<NSLayoutConstraint *> *emptyAccessoryConstraints;
@property(nonatomic, strong) UIView *currentAccountDot;
@end

@implementation MXSettingsRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) return nil;
    self.preservesSuperviewLayoutMargins = NO;
    self.layoutMargins = UIEdgeInsetsZero;
    self.contentView.layoutMargins = UIEdgeInsetsZero;
    self.separatorInset = [MXSettingsStyle separatorInset];
    [self applyStandardCardBackground];

    _iconSlot = [UIView new];
    _iconSlot.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_iconSlot];

    _iconView = [UIImageView new];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    [_iconSlot addSubview:_iconView];

    _titleLabel = [UILabel new];
    _titleLabel.numberOfLines = 0;
    _titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightRegular]];
    _titleLabel.adjustsFontForContentSizeCategory = YES;
    [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];

    _subtitleLabel = [UILabel new];
    _subtitleLabel.numberOfLines = 0;
    _subtitleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular]];
    _subtitleLabel.textColor = UIColor.secondaryLabelColor;
    _subtitleLabel.adjustsFontForContentSizeCategory = YES;
    _subtitleLabel.hidden = YES;
    [_subtitleLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];

    _textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _subtitleLabel]];
    _textStack.translatesAutoresizingMaskIntoConstraints = NO;
    _textStack.axis = UILayoutConstraintAxisVertical;
    _textStack.spacing = 2.0;
    _textStack.alignment = UIStackViewAlignmentFill;
    [self.contentView addSubview:_textStack];

    _trailingContainer = [UIView new];
    _trailingContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_trailingContainer];

    _toggleSwitch = [UISwitch new];
    _toggleSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    _toggleSwitch.hidden = YES;
    [_trailingContainer addSubview:_toggleSwitch];
    [_toggleSwitch setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_toggleSwitch setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _counterLabel = [UILabel new];
    _counterLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular]];
    _counterLabel.textColor = UIColor.secondaryLabelColor;
    _counterLabel.textAlignment = NSTextAlignmentRight;
    _counterLabel.adjustsFontForContentSizeCategory = YES;
    [_counterLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _counterMinWidthConstraint = [_counterLabel.widthAnchor constraintGreaterThanOrEqualToConstant:0.0];

    UIImageSymbolConfiguration *chevCfg = [UIImageSymbolConfiguration configurationWithPointSize:12.0 weight:UIImageSymbolWeightSemibold];
    _chevronView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward" withConfiguration:chevCfg]];
    _chevronView.tintColor = UIColor.tertiaryLabelColor;
    _chevronView.contentMode = UIViewContentModeScaleAspectFit;
    _chevronView.translatesAutoresizingMaskIntoConstraints = NO;
    [_chevronView.widthAnchor constraintEqualToConstant:11.0].active = YES;
    [_chevronView.heightAnchor constraintEqualToConstant:13.0].active = YES;

    _linkStack = [[UIStackView alloc] initWithArrangedSubviews:@[_counterLabel, _chevronView]];
    _linkStack.translatesAutoresizingMaskIntoConstraints = NO;
    _linkStack.axis = UILayoutConstraintAxisHorizontal;
    _linkStack.spacing = 7.0;
    _linkStack.alignment = UIStackViewAlignmentCenter;
    _linkStack.hidden = YES;
    [_trailingContainer addSubview:_linkStack];

    UIImageSymbolConfiguration *chkCfg = [UIImageSymbolConfiguration configurationWithPointSize:15.5 weight:UIImageSymbolWeightSemibold];
    _checkmarkView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark" withConfiguration:chkCfg]];
    _checkmarkView.tintColor = UIColor.systemBlueColor;
    _checkmarkView.contentMode = UIViewContentModeScaleAspectFit;
    _checkmarkView.translatesAutoresizingMaskIntoConstraints = NO;
    _checkmarkView.hidden = YES;
    [_trailingContainer addSubview:_checkmarkView];

    _iconSlotWidth = [_iconSlot.widthAnchor constraintEqualToConstant:28.0];
    _iconWidth = [_iconView.widthAnchor constraintEqualToConstant:26.0];
    _iconHeight = [_iconView.heightAnchor constraintEqualToConstant:26.0];
    _minHeightConstraint = [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:50.0];
    _minHeightConstraint.priority = 999;
    _topPadConstraint = [_textStack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:10.0];
    _bottomPadConstraint = [_textStack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10.0];

    [NSLayoutConstraint activateConstraints:@[
        _minHeightConstraint,
        _counterMinWidthConstraint,
        [_iconSlot.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16.0],
        [_iconSlot.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        _iconSlotWidth,
        [_iconSlot.heightAnchor constraintEqualToAnchor:_iconView.heightAnchor],

        [_iconView.centerXAnchor constraintEqualToAnchor:_iconSlot.centerXAnchor],
        [_iconView.centerYAnchor constraintEqualToAnchor:_iconSlot.centerYAnchor],
        _iconWidth,
        _iconHeight,

        [_textStack.leadingAnchor constraintEqualToAnchor:_iconSlot.trailingAnchor constant:12.0],
        [_textStack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        _topPadConstraint,
        _bottomPadConstraint,
        [_textStack.trailingAnchor constraintEqualToAnchor:_trailingContainer.leadingAnchor constant:-10.0],

        [_trailingContainer.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16.0],
        [_trailingContainer.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],

    ]];

    // Hidden views still participate in Auto Layout. Only the visible
    // accessory may determine the container's width and height.
    _toggleConstraints = [self constraintsForAccessory:_toggleSwitch];
    _linkConstraints = [self constraintsForAccessory:_linkStack];
    _checkmarkConstraints = [[self constraintsForAccessory:_checkmarkView] arrayByAddingObjectsFromArray:@[
        [_checkmarkView.widthAnchor constraintEqualToConstant:20.0],
        [_checkmarkView.heightAnchor constraintEqualToConstant:20.0],
    ]];
    _emptyAccessoryConstraints = @[
        [_trailingContainer.widthAnchor constraintEqualToConstant:0.0],
        [_trailingContainer.heightAnchor constraintEqualToConstant:0.0],
    ];
    [self hideAllAccessories];
    return self;
}

- (NSArray<NSLayoutConstraint *> *)constraintsForAccessory:(UIView *)view {
    return @[
        [view.leadingAnchor constraintEqualToAnchor:self.trailingContainer.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:self.trailingContainer.trailingAnchor],
        [view.topAnchor constraintEqualToAnchor:self.trailingContainer.topAnchor],
        [view.bottomAnchor constraintEqualToAnchor:self.trailingContainer.bottomAnchor],
    ];
}

- (void)activateAccessoryConstraints:(NSArray<NSLayoutConstraint *> *)constraints {
    if (self.activeAccessoryConstraints == constraints) return;
    if (self.activeAccessoryConstraints) {
        [NSLayoutConstraint deactivateConstraints:self.activeAccessoryConstraints];
    }
    self.activeAccessoryConstraints = constraints;
    [NSLayoutConstraint activateConstraints:constraints];
}

- (void)setCurrentAccountIndicatorVisible:(BOOL)visible {
    if (visible && !self.currentAccountDot) {
        UIView *dot = [UIView new];
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        dot.backgroundColor = [MXSettingsStyle cardBackgroundColor];
        dot.layer.cornerRadius = 6;
        dot.userInteractionEnabled = NO;
        UIView *fill = [[UIView alloc] initWithFrame:CGRectMake(2, 2, 8, 8)];
        fill.backgroundColor = UIColor.systemGreenColor;
        fill.layer.cornerRadius = 4;
        [dot addSubview:fill];
        [self.iconSlot addSubview:dot];
        [NSLayoutConstraint activateConstraints:@[
            [dot.trailingAnchor constraintEqualToAnchor:self.iconView.trailingAnchor constant:4.0],
            [dot.bottomAnchor constraintEqualToAnchor:self.iconView.bottomAnchor constant:4.0],
            [dot.widthAnchor constraintEqualToConstant:12.0],
            [dot.heightAnchor constraintEqualToConstant:12.0],
        ]];
        self.currentAccountDot = dot;
    }
    self.currentAccountDot.hidden = !visible;
}

- (void)applyStandardCardBackground {
    self.backgroundColor = [MXSettingsStyle cardBackgroundColor];
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.currentSymbol = nil;
    self.currentColor = nil;
    self.currentIconSize = 26.0;
    self.currentCornerRadius = 6.5;
    self.currentSymbolSize = 14.0;
    self.iconView.image = nil;
    self.iconView.contentMode = UIViewContentModeScaleAspectFit;
    self.iconView.clipsToBounds = NO;
    self.iconView.layer.cornerRadius = 0;
    self.iconView.hidden = NO;
    self.iconSlotWidth.constant = [MXSettingsStyle iconSlotWidth];
    self.iconWidth.constant = [MXSettingsStyle iconSizeRegular];
    self.iconHeight.constant = [MXSettingsStyle iconSizeRegular];
    self.titleLabel.text = nil;
    self.titleLabel.textColor = UIColor.labelColor;
    self.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightRegular]];
    self.subtitleLabel.text = nil;
    self.subtitleLabel.textColor = UIColor.secondaryLabelColor;
    self.subtitleLabel.hidden = YES;
    self.counterLabel.text = nil;
    self.counterLabel.hidden = YES;
    self.counterMinWidthConstraint.constant = 0.0;
    self.chevronView.transform = CGAffineTransformIdentity;
    self.chevronView.hidden = NO;
    self.checkmarkView.hidden = YES;
    [self.toggleSwitch.layer removeAllAnimations];
    [self.toggleSwitch removeTarget:nil action:NULL forControlEvents:UIControlEventValueChanged];
    [self.toggleSwitch setOn:NO animated:NO];
    self.toggleSwitch.enabled = YES;
    self.toggleSwitch.alpha = 1.0;
    self.toggleSwitch.onTintColor = UIColor.systemGreenColor;
    self.toggleSwitch.thumbTintColor = nil;
    self.titleLabel.alpha = self.subtitleLabel.alpha = 1.0;
    [self hideAllAccessories];
    [self setCurrentAccountIndicatorVisible:NO];
    self.accessoryType = UITableViewCellAccessoryNone;
    self.accessibilityValue = nil;
    self.separatorInset = [MXSettingsStyle separatorInset];
    self.selectionStyle = UITableViewCellSelectionStyleDefault;
    [self applyStandardCardBackground];
}

- (void)configureIconSymbol:(NSString *)symbol
                      color:(UIColor *)color
                       size:(CGFloat)size
               cornerRadius:(CGFloat)cornerRadius
                 symbolSize:(CGFloat)symbolSize {
    self.currentSymbol = symbol;
    self.currentColor = color;
    self.currentIconSize = size;
    self.currentCornerRadius = cornerRadius;
    self.currentSymbolSize = symbolSize;
    self.iconWidth.constant = size;
    self.iconHeight.constant = size;
    if (symbol.length > 0) {
        self.iconView.image = mxBadgedIconStyled(symbol, color ?: UIColor.systemBlueColor, size, cornerRadius, symbolSize, YES, self.traitCollection);
        self.iconView.hidden = NO;
    } else {
        self.iconView.image = nil;
        self.iconView.hidden = YES;
    }
}

- (void)hideAllAccessories {
    if (!self.toggleSwitch.hidden) {
        [self.toggleSwitch.layer removeAllAnimations];
    }
    self.toggleSwitch.hidden = YES;
    self.linkStack.hidden = YES;
    self.checkmarkView.hidden = YES;
    self.counterMinWidthConstraint.constant = 0.0;
    [self activateAccessoryConstraints:self.emptyAccessoryConstraints];
}

- (void)showToggleAccessory {
    [self hideAllAccessories];
    self.toggleSwitch.hidden = NO;
    self.toggleSwitch.accessibilityLabel = self.titleLabel.text;
    self.toggleSwitch.accessibilityHint = self.subtitleLabel.hidden ? nil : self.subtitleLabel.text;
    [self activateAccessoryConstraints:self.toggleConstraints];
    self.selectionStyle = UITableViewCellSelectionStyleNone;
}

- (void)showLinkAccessoryWithText:(NSString *)text expanded:(BOOL)expanded showChevron:(BOOL)showChevron {
    [self hideAllAccessories];
    self.linkStack.hidden = NO;
    [self activateAccessoryConstraints:self.linkConstraints];
    self.counterLabel.text = text ?: @"";
    self.counterLabel.hidden = (text.length == 0);
    self.chevronView.hidden = !showChevron;
    [self setChevronExpanded:expanded animated:NO];
    self.selectionStyle = UITableViewCellSelectionStyleDefault;
}

- (void)showCheckmarkAccessory:(BOOL)selected {
    [self hideAllAccessories];
    self.checkmarkView.hidden = !selected;
    if (selected) [self activateAccessoryConstraints:self.checkmarkConstraints];
    self.selectionStyle = UITableViewCellSelectionStyleDefault;
}

- (void)showValueAccessoryWithText:(NSString *)text minWidth:(CGFloat)minWidth {
    [self hideAllAccessories];
    self.linkStack.hidden = NO;
    [self activateAccessoryConstraints:self.linkConstraints];
    self.counterLabel.text = text ?: @"";
    self.counterLabel.hidden = NO;
    self.counterMinWidthConstraint.constant = minWidth;
    self.chevronView.hidden = YES;
}

- (void)setChevronExpanded:(BOOL)expanded animated:(BOOL)animated {
    CGAffineTransform target = expanded ? CGAffineTransformMakeRotation((CGFloat)M_PI_2) : CGAffineTransformIdentity;
    if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
        self.chevronView.transform = target;
        return;
    }
    [UIView animateWithDuration:0.24
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self.chevronView.transform = target;
                     }
                     completion:nil];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (!self.currentSymbol.length) return;
    if (@available(iOS 13.0, *)) {
        if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
            self.iconView.image = mxBadgedIconStyled(self.currentSymbol,
                                                     self.currentColor ?: UIColor.systemBlueColor,
                                                     self.currentIconSize,
                                                     self.currentCornerRadius,
                                                     self.currentSymbolSize,
                                                     YES,
                                                     self.traitCollection);
        }
    }
}

@end

// MARK: - MXSettingsApplyBar

@implementation MXSettingsApplyBar

- (instancetype)initWithTitle:(NSString *)title target:(id)target action:(SEL)action {
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
    if (!(self = [super initWithEffect:blur])) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *topLine = [UIView new];
    topLine.translatesAutoresizingMaskIntoConstraints = NO;
    topLine.backgroundColor = UIColor.separatorColor;
    [self.contentView addSubview:topLine];

    _button = [UIButton buttonWithType:UIButtonTypeSystem];
    [_button setTitle:title forState:UIControlStateNormal];
    [_button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    _button.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    _button.backgroundColor = UIColor.systemIndigoColor;
    _button.layer.cornerRadius = 24.0;
    _button.layer.cornerCurve = kCACornerCurveContinuous;
    _button.translatesAutoresizingMaskIntoConstraints = NO;
    [_button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:_button];

    UILayoutGuide *safe = self.contentView.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [topLine.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
        [topLine.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [topLine.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
        [topLine.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale],

        [_button.heightAnchor constraintEqualToConstant:48.0],
        [_button.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10.0],
        [_button.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [_button.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
        [_button.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-8.0],
    ]];
    return self;
}

- (void)setVisible:(BOOL)visible animated:(BOOL)animated {
    if (!visible) {
        if (self.hidden) return;
        if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
            self.hidden = YES;
            self.alpha = 0.0;
            return;
        }
        [UIView animateWithDuration:0.2 animations:^{
            self.alpha = 0.0;
        } completion:^(BOOL finished) {
            if (finished && self.alpha == 0.0) self.hidden = YES;
        }];
        return;
    }

    BOOL wasHidden = self.hidden;
    self.hidden = NO;
    if (wasHidden && animated && !UIAccessibilityIsReduceMotionEnabled()) {
        self.alpha = 0.0;
        self.transform = CGAffineTransformMakeTranslation(0, 12.0);
        [UIView animateWithDuration:0.24
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseOut
                         animations:^{
                             self.alpha = 1.0;
                             self.transform = CGAffineTransformIdentity;
                         }
                         completion:nil];
    } else {
        self.alpha = 1.0;
        self.transform = CGAffineTransformIdentity;
    }
}

@end
