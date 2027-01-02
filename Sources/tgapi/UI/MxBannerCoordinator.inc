// Included by UIHooks.xm. All coordinator state belongs to the main thread.
#import <float.h>
#import <math.h>
#import <ImageIO/ImageIO.h>

static const NSTimeInterval mxDeleteBatchWindow = 2.5;
static const NSUInteger mxBannerQueueLimit = 6;
static NSMutableArray<NSDictionary *> *mxQueuedBanners;
static BOOL mxStartupBannerConsumed;
static CGRect mxBannerKeyboardScreenFrame = CGRectNull;

@interface MxDeleteBannerView : MxIslandBannerView
@property(nonatomic) int64_t peerId;
@property(nonatomic) int64_t accountId;
@property(nonatomic) uint64_t accountStateVersion;
@property(nonatomic, copy) NSString *chatTitle;
@property(nonatomic, copy) NSString *batchAuthor;
@property(nonatomic, strong) NSMutableSet<NSNumber *> *messageIds;
@property(nonatomic) NSTimeInterval lastEventUptime;
@property(nonatomic) NSUInteger expiryGeneration;
@property(nonatomic) NSUInteger thumbnailGeneration;
@property(nonatomic) BOOL islandStyle;
@property(nonatomic) BOOL isDismissing;
@property(nonatomic) BOOL isPreview;
@property(nonatomic, copy) NSString *previewToken;
@property(nonatomic, copy) NSString *testOperation;
- (void)mxDismissWithReason:(NSString *)reason;
- (void)mxScheduleTimeout:(NSTimeInterval)duration;
- (void)mxLayoutInWindow;
- (void)mxLoadThumbnailForMessage:(NSNumber *)messageId;
@end

static __weak MxDeleteBannerView *mxPreviewBanner;
static __weak MxDeleteBannerView *mxActiveDeleteBanner;
static void MxShowDeleteBannerFromInfo(NSDictionary *info);
static void mxShowEventBanner(NSDictionary *info, MxIslandBannerKind kind);
static void mxDrainBannerQueue(void);

@interface MxBannerHostController : UIViewController
@property(nonatomic, weak) MxDeleteBannerView *banner;
@end
@implementation MxBannerHostController
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self.banner mxLayoutInWindow];
}
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.banner mxLayoutInWindow];
}
@end

static NSString *mxBannerText(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}

// ImageIO does bounded decoding off main; UIImage/UIView objects are created on main.
static CGImageRef mxCreateBannerThumbnail(NSString *encoded) CF_RETURNS_RETAINED {
    if (!encoded.length) return NULL;
    CGImageSourceRef source = NULL;
    if ([encoded hasPrefix:@"file:"]) {
        NSString *name = [encoded substringFromIndex:5];
        if (!name.length || name.length > 160 || [name containsString:@"/"] ||
            [name containsString:@"\\"] || [name containsString:@".."]) return NULL;
        NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
        if (!support.length) return NULL;
        NSString *directory = [support stringByAppendingPathComponent:@"mx_data/photo_previews"];
        NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:name]];
        source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    } else {
        if (encoded.length > 131072) return NULL;
        NSData *data = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
        if (data.length) source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    }
    if (!source) return NULL;
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @192,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES
    };
    CGImageRef result = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    return result;
}

static NSString *mxBannerSingleLine(id value) {
    return [[mxBannerText(value) componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
        componentsJoinedByString:@" "];
}

static NSString *mxDeletionBannerTitle(NSUInteger count, NSString *name) {
    NSString *key = @"MX84_DELETED_ONE";
    if (count != 1) {
        NSUInteger last = count % 10, lastTwo = count % 100;
        key = (last == 1 && lastTwo != 11) ? @"MX84_DELETED_MANY_ONE" :
            ((last >= 2 && last <= 4 && (lastTwo < 12 || lastTwo > 14)) ?
                @"MX84_DELETED_FEW" : @"MX84_DELETED_MANY");
    }
    NSString *title = [NSString stringWithFormat:[MxLocalization localizedStringForKey:key], (unsigned long)count];
    return name.length ? [title stringByAppendingFormat:@" • %@", name] : title;
}

static NSTimeInterval mxDeleteBannerDuration(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if ([d objectForKey:@"MxDeleteBannerDuration"] == nil) return 3.0;
    double val = [d doubleForKey:@"MxDeleteBannerDuration"];
    if (!isfinite(val)) return 3.0;
    if (val <= 0.0) return 0.0;
    return MAX(1.0, MIN(30.0, val));
}

@implementation MxDeleteBannerView
- (void)mxTapped:(id)sender {
    if (self.isDismissing || !self.superview) return;
    if (self.isPreview || self.kind == MxIslandBannerKindStartup) {
        [self mxDismissWithReason:@"tap"];
        return;
    }
    int64_t account = self.accountId;
    if (account <= 0 || account != [TLParser confirmedActiveAccountId] ||
        self.accountStateVersion != [TLParser accountStateVersion]) {
        [self mxDismissWithReason:@"account_mismatch"];
        return;
    }
    int64_t peer = self.peerId;
    NSString *title = self.chatTitle;
    BOOL edited = self.kind == MxIslandBannerKindEdit;
    int32_t messageId = self.messageIds.anyObject.intValue;
    MxHapticLight();
    [self mxDismissWithReason:@"tap"];
    if (edited) MxPresentJournalForMessage(account, peer, title, messageId, YES);
    else MxPresentJournalForChat(account, peer, title);
}

- (void)mxLayoutInWindow {
    UIWindow *window = self.window;
    if (!window) return;
    UIEdgeInsets safe = window.safeAreaInsets;
    CGFloat available = CGRectGetWidth(window.bounds) - safe.left - safe.right - 24.0;
    CGFloat width = MIN(MAX(1.0, available), self.kind == MxIslandBannerKindStartup ? 360.0 : 520.0);
    CGFloat height = [self sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height;
    CGFloat y = CGRectGetMinY(window.bounds) + safe.top + 6.0;
    BOOL bottom = self.kind != MxIslandBannerKindStartup &&
        [NSUserDefaults.standardUserDefaults integerForKey:kBannerPosition] == 1;
    if (bottom) {
        CGFloat edge = CGRectGetMaxY(window.bounds) - safe.bottom;
        // Keyboard frame is stored in screen coordinates; floating iPad keyboards
        // only reserve space when they intersect this banner's horizontal span.
        if (!CGRectIsNull(mxBannerKeyboardScreenFrame)) {
            CGRect keyboard = [window convertRect:mxBannerKeyboardScreenFrame fromCoordinateSpace:window.screen.coordinateSpace];
            CGRect span = CGRectMake(CGRectGetMidX(window.bounds) - width * 0.5, 0, width, CGRectGetHeight(window.bounds));
            if (CGRectIntersectsRect(span, keyboard)) edge = MIN(edge, CGRectGetMinY(keyboard));
        }
        y = MAX(y, edge - height - 8.0);
    }
    CGRect frame = CGRectMake(CGRectGetMidX(window.bounds) - width * 0.5, y, width, height);
    if (!CGRectEqualToRect(self.frame, frame)) self.frame = frame;
    [self setNeedsLayout];
}

- (void)mxLoadThumbnailForMessage:(NSNumber *)messageId {
    if (self.kind != MxIslandBannerKindDelete || self.isPreview || !messageId ||
        ![NSUserDefaults.standardUserDefaults boolForKey:kSavePhotoPreviews]) return;
    NSUInteger generation = ++self.thumbnailGeneration;
    int64_t account = self.accountId, peer = self.peerId;
    uint64_t version = self.accountStateVersion;
    NSSet<NSNumber *> *batchIds = [self.messageIds copy];
    __weak MxDeleteBannerView *weakBanner = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *encoded = nil;
        NSTimeInterval newest = -DBL_MAX;
        for (NSDictionary *row in [TLParser deletedMessagesLogForAccountId:account]) {
            NSString *candidate = mxBannerText(row[@"photoPreview"]);
            NSTimeInterval detected = [row[@"deletionTimestamp"] doubleValue];
            if ([row[@"accountId"] longLongValue] == account && [row[@"peer"] longLongValue] == peer &&
                [batchIds containsObject:row[@"id"]] && candidate.length && detected >= newest) {
                encoded = candidate;
                newest = detected;
            }
        }
        CGImageRef decoded = mxCreateBannerThumbnail(encoded);
        dispatch_async(dispatch_get_main_queue(), ^{
            MxDeleteBannerView *banner = weakBanner;
            UIImage *thumbnail = decoded ? [UIImage imageWithCGImage:decoded] : nil;
            if (decoded) CGImageRelease(decoded);
            if (!thumbnail || !banner.superview || banner.isDismissing ||
                banner.thumbnailGeneration != generation || banner.accountId != account ||
                banner.peerId != peer || version != [TLParser accountStateVersion] ||
                account != [TLParser confirmedActiveAccountId] ||
                ![NSUserDefaults.standardUserDefaults boolForKey:kSavePhotoPreviews]) return;
            banner.thumbnail = thumbnail;
            [banner mxLayoutInWindow];
        });
    });
}

- (void)mxScheduleTimeout:(NSTimeInterval)duration {
    NSUInteger generation = ++self.expiryGeneration;
    CFTimeInterval t0 = CACurrentMediaTime();
    [self startTimelineAtTime:t0 duration:duration];
    if (duration > 0.0) {
        __weak MxDeleteBannerView *weakBanner = self;
        // The contour, glow, capsule fade and removal share this same deadline.
        NSTimeInterval remaining = MAX(0.0, t0 + duration - CACurrentMediaTime());
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            MxDeleteBannerView *banner = weakBanner;
            if (banner.superview && !banner.isDismissing && banner.expiryGeneration == generation)
                [banner mxDismissWithReason:@"timeout"];
        });
    }
}

- (void)mxDismissWithReason:(NSString *)reason {
    if (self.isDismissing || !self.superview) return;
    self.isDismissing = YES;
    self.expiryGeneration++;
    self.thumbnailGeneration++;
    [self.messageIds removeAllObjects];
    [self cancelAnimations];
    self.tapHandler = nil;
    self.dismissHandler = nil;
    if (mxActiveDeleteBanner == self) mxActiveDeleteBanner = nil;
    if (mxPreviewBanner == self) mxPreviewBanner = nil;
    [self removeFromSuperview];
    if (mxBannerWindow.banner == self) {
        mxBannerWindow.hidden = YES;
        mxBannerWindow = nil;
    }
    if (!self.isPreview && ([reason isEqualToString:@"tap"] || [reason isEqualToString:@"swipe"] ||
        [reason isEqualToString:@"accessibility"])) mxDismissedCount++;
    if (self.testOperation.length && MxTestRecorderIsActive())
        MxTestRecorderRecordEvent("banner_dismissed", "confirmed", self.testOperation.UTF8String, @{@"reason": reason});
    if ([reason isEqualToString:@"timeout"] || [reason isEqualToString:@"swipe"] ||
        [reason isEqualToString:@"accessibility"] || [reason isEqualToString:@"tap"])
        dispatch_async(dispatch_get_main_queue(), ^{ mxDrainBannerQueue(); });
}
@end

void MxDismissDeleteBannerPreview(NSString *token) {
    if (!token.length) return;
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ MxDismissDeleteBannerPreview(token); });
        return;
    }
    MxDeleteBannerView *banner = mxPreviewBanner;
    if (banner.isPreview && [banner.previewToken isEqualToString:token])
        [banner mxDismissWithReason:@"preview_closed"];
}

static BOOL mxBannerEventAllowed(NSDictionary *info, MxIslandBannerKind kind) {
    int64_t account = [info[@"accountId"] longLongValue], peer = [info[@"peer"] longLongValue];
    if (account <= 0 || !peer || account != [TLParser confirmedActiveAccountId] ||
        [info[@"accountStateVersion"] unsignedLongLongValue] != [TLParser accountStateVersion] ||
        MxProtectionIsChatSilent(account, peer)) return NO;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    return kind == MxIslandBannerKindEdit ?
        ([d boolForKey:kEditBanner] && MxProtectionShouldProtectEdit(account, peer)) :
        ([d boolForKey:kDeleteBanner] && MxProtectionShouldProtectDelete(account, peer));
}

static void mxDrainBannerQueue(void) {
    if (mxActiveDeleteBanner.superview || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    while (mxQueuedBanners.count) {
        NSDictionary *info = mxQueuedBanners.firstObject;
        [mxQueuedBanners removeObjectAtIndex:0];
        MxIslandBannerKind kind = (MxIslandBannerKind)[info[@"bannerKind"] integerValue];
        if (mxBannerEventAllowed(info, kind)) { mxShowEventBanner(info, kind); break; }
    }
}

static void mxShowEventBanner(NSDictionary *rawInfo, MxIslandBannerKind kind) {
    if (!NSThread.isMainThread) {
        NSDictionary *copy = [rawInfo copy];
        dispatch_async(dispatch_get_main_queue(), ^{ mxShowEventBanner(copy, kind); });
        return;
    }
    NSMutableDictionary *info = [rawInfo mutableCopy];
    // Explicit owned records/events reach this method; the active ID is only a
    // visibility guard, never a replacement for missing event ownership.
    if (!info[@"accountStateVersion"]) info[@"accountStateVersion"] = @([TLParser accountStateVersion]);
    info[@"bannerKind"] = @(kind);
    BOOL isPreview = [info[@"preview"] boolValue];
    BOOL startup = kind == MxIslandBannerKindStartup;
    UIWindow *window = mxActiveKeyWindow();
    NSString *skipReason = nil;
    if (!window) skipReason = @"no_window";
    else if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) skipReason = @"inactive";
    else if (mxRecordingHidesOverlays(window)) skipReason = @"screen_capture";
    else if (!startup && !isPreview && !mxBannerEventAllowed(info, kind))
        skipReason = [info[@"accountId"] longLongValue] != [TLParser confirmedActiveAccountId] ? @"account_mismatch" : @"banner_disabled";
    NSString *testOpId = !startup && !isPreview && MxTestRecorderIsActive() ? MxTestRecorderNewOpId() : nil;
    if (skipReason) {
        if ([skipReason isEqualToString:@"no_window"]) MX_LOG_DEBUG(MxLogCatUI, "BannerFailed");
        else MX_LOG_DEBUG(MxLogCatUI, "BannerSuppressed");
        if (testOpId) MxTestRecorderRecordEvent("banner_skipped", "skipped", testOpId.UTF8String, @{@"reason": skipReason});
        return;
    }
    MX_LOG_DEBUG(MxLogCatUI, "BannerRequested");
    if (testOpId) MxTestRecorderRecordEvent("banner_requested", "confirmed", testOpId.UTF8String, @{@"requested": @YES});
    int64_t expectedAccount = [info[@"accountId"] longLongValue], peerId = [info[@"peer"] longLongValue];
    uint64_t stateVersion = [TLParser accountStateVersion];
    NSTimeInterval duration = startup ? 2.5 : (isPreview ? 3.0 : mxDeleteBannerDuration());
    NSNumber *messageId = info[@"id"];
    BOOL validMessage = [messageId isKindOfClass:NSNumber.class] && messageId.intValue > 0;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    MxDeleteBannerView *current = mxActiveDeleteBanner;
    if (!isPreview && kind == MxIslandBannerKindDelete && current.kind == kind &&
        current.accountId == expectedAccount && current.peerId == peerId &&
        current.accountStateVersion == stateVersion && [current.messageIds containsObject:messageId]) return;
    if (!startup && !isPreview && validMessage && kind == MxIslandBannerKindDelete &&
        current.kind == MxIslandBannerKindDelete && current.superview && !current.isDismissing &&
        current.accountId == expectedAccount && current.peerId == peerId &&
        current.accountStateVersion == stateVersion && current.messageIds.count > 0 &&
        now - current.lastEventUptime <= mxDeleteBatchWindow) {
        if ([current.messageIds containsObject:messageId]) return;
        [current.messageIds addObject:messageId];
        current.lastEventUptime = now;
        NSString *author = mxBannerText(info[@"authorName"]);
        if (![current.batchAuthor isEqualToString:author]) current.batchAuthor = @"";
        current.titleText = mxDeletionBannerTitle(current.messageIds.count,
            current.batchAuthor.length ? current.batchAuthor : current.chatTitle);
        current.bodyText = mxBannerSingleLine(info[@"text"]);
        current.accessibilityLabel = current.titleLabel.text;
        current.accessibilityValue = current.bodyLabel.text;
        [current mxLoadThumbnailForMessage:messageId];
        [current mxLayoutInWindow];
        [current mxScheduleTimeout:duration];
        return;
    }
    if (current.superview) {
        if (startup) return;
        if (current.kind != MxIslandBannerKindStartup && !isPreview && !current.isPreview) {
            if (!mxQueuedBanners) mxQueuedBanners = [NSMutableArray array];
            for (NSDictionary *queued in mxQueuedBanners) {
                if ([queued[@"accountId"] isEqual:info[@"accountId"]] &&
                    [queued[@"peer"] isEqual:info[@"peer"]] && [queued[@"id"] isEqual:messageId] &&
                    [queued[@"bannerKind"] isEqual:@(kind)] &&
                    (kind == MxIslandBannerKindDelete ||
                     ([queued[@"ts"] isEqual:info[@"ts"]] &&
                      [mxBannerText(queued[@"oldText"]) isEqualToString:mxBannerText(info[@"oldText"])] &&
                      [mxBannerText(queued[@"newText"]) isEqualToString:mxBannerText(info[@"newText"])]))) return;
            }
            if (mxQueuedBanners.count == mxBannerQueueLimit) [mxQueuedBanners removeObjectAtIndex:0];
            [mxQueuedBanners addObject:[info copy]];
            return;
        }
        [current mxDismissWithReason:@"replaced"];
    }
    mxStartupBannerConsumed = YES; // Startup never resumes after a real event.
    MxDeleteBannerView *banner = [[MxDeleteBannerView alloc] initWithKind:kind];
    banner.tag = 998877;
    banner.isPreview = isPreview;
    banner.previewToken = isPreview ? mxBannerText(info[@"previewToken"]) : nil;
    banner.accountId = expectedAccount;
    banner.peerId = peerId;
    banner.accountStateVersion = stateVersion;
    banner.chatTitle = mxBannerText(info[@"chatTitle"]);
    if (!banner.chatTitle.length) banner.chatTitle = mxBannerText(info[@"peerName"]);
    banner.batchAuthor = mxBannerText(info[@"authorName"]);
    banner.messageIds = [NSMutableSet set];
    if (validMessage) [banner.messageIds addObject:messageId];
    banner.lastEventUptime = now;
    banner.islandStyle = startup || kind == MxIslandBannerKindEdit ||
        [NSUserDefaults.standardUserDefaults integerForKey:@"MxDeleteBannerStyle"] == 1;
    banner.showsContour = banner.islandStyle;
    UIUserInterfaceStyle style = mxResolveClientInterfaceStyle(mxTopViewController());
    banner.overrideUserInterfaceStyle = style;
    if (startup) {
        banner.titleText = [NSString stringWithFormat:[MxLocalization localizedStringForKey:@"MX84_STARTUP_ACTIVE"], MxBuildDisplayVersion()];
    } else if (kind == MxIslandBannerKindEdit) {
        NSString *name = banner.batchAuthor.length ? banner.batchAuthor : banner.chatTitle;
        banner.titleText = name.length ? [NSString stringWithFormat:[MxLocalization localizedStringForKey:@"MX84_EDITED_BY"], name] :
            [MxLocalization localizedStringForKey:@"MX84_EDITED"];
        NSString *oldText = [info[@"oldText"] isKindOfClass:NSString.class] ? mxBannerSingleLine(info[@"oldText"]) :
            [MxLocalization localizedStringForKey:@"MX84_NOT_SAVED"];
        banner.bodyText = [NSString stringWithFormat:@"%@: %@\n%@: %@",
            [MxLocalization localizedStringForKey:@"JOURNAL_BEFORE"], oldText,
            [MxLocalization localizedStringForKey:@"JOURNAL_AFTER"], mxBannerSingleLine(info[@"newText"])];
    } else {
        banner.titleText = mxDeletionBannerTitle(1, banner.batchAuthor.length ? banner.batchAuthor : banner.chatTitle);
        banner.bodyText = mxBannerSingleLine(info[@"text"]);
    }
    banner.dismissAccessibilityLabel = [MxLocalization localizedStringForKey:@"MX84_BANNER_DISMISS"];
    banner.accessibilityHint = [MxLocalization localizedStringForKey:@"DELETE_BANNER_OPEN_JOURNAL"];
    __weak MxDeleteBannerView *weakBanner = banner;
    banner.tapHandler = ^{ [weakBanner mxTapped:nil]; };
    banner.dismissHandler = ^{ [weakBanner mxDismissWithReason:@"swipe"]; };
    MxBannerWindow *overlay = window.windowScene ?
        [[MxBannerWindow alloc] initWithWindowScene:window.windowScene] :
        [[MxBannerWindow alloc] initWithFrame:window.frame];
    overlay.frame = window.frame;
    overlay.windowLevel = window.windowLevel + 1;
    overlay.backgroundColor = UIColor.clearColor;
    MxBannerHostController *host = [MxBannerHostController new];
    host.view.backgroundColor = UIColor.clearColor;
    host.banner = banner;
    overlay.rootViewController = host;
    overlay.banner = banner;
    mxBannerWindow = overlay;
    [host.view addSubview:banner];
    mxSetOverlayHidden(banner, NO);
    overlay.hidden = NO;
    [host.view layoutIfNeeded];
    [banner mxLayoutInWindow];
    [banner layoutIfNeeded];
    MX_LOG_DEBUG(MxLogCatUI, "BannerAttached");
    MX_LOG_DEBUG(MxLogCatUI, "BannerDisplayed");
    if ([info[@"deferred"] boolValue]) MX_LOG_DEBUG(MxLogCatUI, "DeferredBannerDisplayed");
    mxActiveDeleteBanner = banner;
    if (isPreview) mxPreviewBanner = banner;
    else if (!startup) mxShownCount++;
    if (!startup && !isPreview && MxTestRecorderIsActive()) {
        banner.testOperation = testOpId;
        MxTestRecorderRecordEvent("banner_attached", "confirmed", banner.testOperation.UTF8String, @{@"attached": @YES});
    }
    [banner mxLoadThumbnailForMessage:messageId];
    [banner mxScheduleTimeout:duration];
}

static void MxShowDeleteBannerFromInfo(NSDictionary *info) {
    mxShowEventBanner(info, MxIslandBannerKindDelete);
}

static void mxCancelEventBanners(NSString *reason) {
    [mxQueuedBanners removeAllObjects];
    [mxActiveDeleteBanner mxDismissWithReason:reason];
}

static void mxTryStartupBanner(void) {
    if (mxStartupBannerConsumed || mxIsSafeModeThisLaunch()) return;
    if (![NSUserDefaults.standardUserDefaults boolForKey:kStartupBanner]) { mxStartupBannerConsumed = YES; return; }
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !mxActiveKeyWindow()) return;
    mxStartupBannerConsumed = YES;
    mxShowEventBanner(@{}, MxIslandBannerKindStartup);
}
