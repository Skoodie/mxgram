#import <UIKit/UIKit.h>
#import "Headers.h"
#import "MxDesignSystem.h"
#import "MxMessageProtectionViewController.h"
#import "../Headers.h"
#import "../Logger/Logger.h"
#import "../MxProtectionPolicy.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#include <stdatomic.h>

static atomic_bool sMxDisableAllAds = false;
static atomic_bool sMxHideStories = false;
static atomic_bool sMxAntiRevokeAny = false;
static atomic_bool sMxAntiEdit = false;
static atomic_bool sMxAntiSelfDestruct = false;
static atomic_bool sMxHideMxBadge = true;
static atomic_bool sMxDisableForwardRestriction = false;
static atomic_bool sMxConfirmCalls = true;
static atomic_bool sMxDownloadStories = false;
static atomic_bool sMxShowPeerInfo = false;
static atomic_bool sMxIsRu = false;
static atomic_llong sMxLastKnownUserId = 0;

// Keep each overlay's requested visibility separate from its temporary
// capture state. Weak keys let removed chat nodes and banners deallocate.
static NSMapTable<UIView *, NSNumber *> *mxCaptureOverlays;
static atomic_bool sMxHideDuringCapture = false;
static BOOL mxTakingChatSnapshot;
// Mounted profile headers only; weak membership cannot keep an old account UI alive.
static NSHashTable *mxVisibleProfileHeaders;

static BOOL mxRecordingHidesOverlays(UIView *view) {
    if (!atomic_load(&sMxHideDuringCapture)) return NO;
    UIScreen *screen = view.window.windowScene.screen ?: UIScreen.mainScreen;
    return screen.isCaptured;
}

static void mxApplyOverlayVisibility(UIView *view, BOOL hidden) {
    BOOL hide = hidden || mxTakingChatSnapshot || mxRecordingHidesOverlays(view);
    if (view.hidden != hide) [UIView performWithoutAnimation:^{ view.hidden = hide; }];
}

static void mxSetOverlayHidden(UIView *view, BOOL hidden) {
    if (!view) return;
    if (!NSThread.isMainThread) {
        __weak UIView *weakView = view;
        dispatch_async(dispatch_get_main_queue(), ^{ mxSetOverlayHidden(weakView, hidden); });
        return;
    }
    if (!mxCaptureOverlays) mxCaptureOverlays = [NSMapTable weakToStrongObjectsMapTable];
    NSNumber *requested = [mxCaptureOverlays objectForKey:view];
    if (!requested || requested.boolValue != hidden) [mxCaptureOverlays setObject:@(hidden) forKey:view];
    mxApplyOverlayVisibility(view, hidden);
}

static void mxRefreshCaptureVisibility(void) {
    for (UIView *view in mxCaptureOverlays.keyEnumerator.allObjects) {
        mxApplyOverlayVisibility(view, [[mxCaptureOverlays objectForKey:view] boolValue]);
    }
}

static void mxRefreshUIPrefs(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    atomic_store(&sMxDisableAllAds, [defaults boolForKey:kDisableAllAds]);
    atomic_store(&sMxHideStories, [defaults boolForKey:kHideStories]);
    atomic_store(&sMxAntiRevokeAny, [defaults boolForKey:kAntiRevoke] || [defaults boolForKey:kAntiAutoDelete]);
    atomic_store(&sMxAntiEdit, [defaults boolForKey:kAntiEdit]);
    atomic_store(&sMxAntiSelfDestruct, [defaults boolForKey:kAntiSelfDestruct]);
    atomic_store(&sMxHideMxBadge, [defaults boolForKey:kHideMxBadge]);
    BOOL hideDuringCapture = [defaults boolForKey:kHideMxDuringCapture];
    if (atomic_exchange(&sMxHideDuringCapture, hideDuringCapture) != hideDuringCapture) {
        dispatch_async(dispatch_get_main_queue(), ^{ mxRefreshCaptureVisibility(); });
    }
    atomic_store(&sMxDisableForwardRestriction, [defaults boolForKey:kDisableForwardRestriction]);
    atomic_store(&sMxConfirmCalls, [defaults boolForKey:kConfirmCalls]);
    atomic_store(&sMxDownloadStories, [defaults boolForKey:kDownloadStories]);
    atomic_store(&sMxShowPeerInfo, [defaults boolForKey:kShowPeerInfo]);
    atomic_store(&sMxLastKnownUserId, (long long)[defaults integerForKey:@"MxLastKnownUserId"]);

    NSString *lang = [defaults stringForKey:@"MxLanguage"];
    if (!lang.length) {
        NSString *pref = [NSLocale preferredLanguages].firstObject;
        lang = [[pref lowercaseString] hasPrefix:@"ru"] ? @"ru" : @"en";
    }
    atomic_store(&sMxIsRu, [lang isEqualToString:@"ru"]);
}

enum {
    kMxNodeFlagProfileHeader     = 1 << 0,
    kMxNodeFlagChatMessage       = 1 << 1,
    kMxNodeFlagStory             = 1 << 2,
    kMxNodeFlagAdClass           = 1 << 3,
    kMxNodeFlagAccessibilityArea = 1 << 4,
    kMxNodeFlagPinnedPanel       = 1 << 5,
    kMxNodeFlagChatAvatar        = 1 << 6,
    kMxNodeFlagTitleContainer    = 1 << 7,
};

static __thread uintptr_t sMxTLLastNodeClass = 0;
static __thread uint32_t sMxTLLastNodeFlags = 0;

static uint32_t mxNodeFlagsForClass(Class cls) {
    uintptr_t clsBits = (uintptr_t)(__bridge void *)cls;
    if (sMxTLLastNodeClass == clsBits) {
        return sMxTLLastNodeFlags;
    }
    static CFMutableDictionaryRef cache = NULL;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    os_unfair_lock_lock(&lock);
    if (!cache) {
        cache = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, NULL, NULL);
    }
    uintptr_t cached = 0;
    if (CFDictionaryGetValueIfPresent(cache, (__bridge const void *)cls, (const void **)&cached)) {
        os_unfair_lock_unlock(&lock);
        uint32_t flags = (uint32_t)(cached - 1);
        sMxTLLastNodeClass = clsBits;
        sMxTLLastNodeFlags = flags;
        return flags;
    }
    os_unfair_lock_unlock(&lock);

    NSString *name = NSStringFromClass(cls);
    uint32_t flags = 0;
    if (name) {
        if ([name containsString:@"PeerInfoHeaderNode"]) flags |= kMxNodeFlagProfileHeader;
        if ([name containsString:@"ChatMessage"] && [name containsString:@"ItemNode"]) flags |= kMxNodeFlagChatMessage;
        if ([name containsString:@"StoryPeerList"] ||
            [name containsString:@"StoryContainer"] ||
            [name containsString:@"StorySetIndicator"] ||
            [name containsString:@"AvatarStoryIndicator"]) flags |= kMxNodeFlagStory;
        if ([name containsString:@"ChatSponsoredMessage"] ||
            [name containsString:@"ChatChannelAdItemNode"]) flags |= kMxNodeFlagAdClass;
        if ([name containsString:@"AccessibilityAreaNode"]) flags |= kMxNodeFlagAccessibilityArea;
        if ([name containsString:@"ChatPinnedMessageTitlePanelNode"] ||
            [name containsString:@"ChatReportPeerTitlePanelNode"] ||
            [name containsString:@"ChatControllerTitlePanelNodeContainer"] ||
            [name containsString:@"TitlePanelNode"]) flags |= kMxNodeFlagPinnedPanel;
        if ([name containsString:@"ChatAvatarNavigationNode"]) flags |= kMxNodeFlagChatAvatar;
        if ([name containsString:@"TitlePanelNodeContainer"]) flags |= kMxNodeFlagTitleContainer;
    }

    os_unfair_lock_lock(&lock);
    CFDictionarySetValue(cache, (__bridge const void *)cls, (const void *)(uintptr_t)(flags + 1));
    os_unfair_lock_unlock(&lock);
    sMxTLLastNodeClass = clsBits;
    sMxTLLastNodeFlags = flags;
    return flags;
}

static const void *kMxNodeHasOverlayKey = &kMxNodeHasOverlayKey;
static const void *kMxScrollScanSigKey = &kMxScrollScanSigKey;

@interface ASDisplayNode : NSObject
@property (atomic, assign, readonly) UIView *view;
@property (atomic, copy, readonly) NSArray *subnodes;
@property (atomic, copy, readwrite) NSString *accessibilityLabel;
@property (nonatomic, strong) UILongPressGestureRecognizer *mxLongPressGesture;
- (ASDisplayNode *)supernode;
- (void)setNeedsLayout;
- (void)layoutIfNeeded;
@end

@interface ASControlNode : ASDisplayNode
- (void)sendActionsForControlEvents:(NSUInteger)controlEvents withEvent:(UIEvent *)event;
@end

@interface _TtC18MultiScaleTextNode18MultiScaleTextNode : ASDisplayNode
@end

@interface _TtCC20StoryContainerScreen30StoryItemSetContainerComponent4View : UIView
- (void)requestSave;
@end

@interface _TtCC22StoryPeerListComponent22StoryPeerListComponent4View : UIView
@end

@interface _TtC14PeerInfoScreen18PeerInfoHeaderNode : ASDisplayNode
@property (nonatomic, strong) id peer;
@end

@interface LegacyComponentsGlobals : NSObject
+ (id)provider;
@end

@protocol LegacyComponentsGlobalsProvider
- (TGLocalization *)effectiveLocalization;
@end

// Mx's own translations, not the host's. Deliberately not called TGLoc the way
// Mx.m calls it: this file talks to both localisations and they answer
// different questions — MxLoc for the tweak's own wording, and
// getActiveTGLocalization() below for what the host app named a row on screen.
#define MxLoc(key) [MxLocalization localizedStringForKey:(key)]

static TGLocalization *TGLocalizationShared = nil;

static TGLocalization *getActiveTGLocalization(void) {
    if (TGLocalizationShared) return TGLocalizationShared;
    @try {
        Class cls = objc_getClass("LegacyComponentsGlobals");
        if (cls && [cls respondsToSelector:@selector(provider)]) {
            id provider = [cls performSelector:@selector(provider)];
            if ([provider respondsToSelector:@selector(effectiveLocalization)]) {
                TGLocalization *loc = [provider performSelector:@selector(effectiveLocalization)];
                if (loc) { TGLocalizationShared = loc; return loc; }
            }
        }
    } @catch (...) {}
    return nil;
}

// Does this label say what the host's own localisation says for `key`?
//
// Asking the host beats listing phrases: a fork ships whatever languages it
// ships, and a phrase list only covers the ones somebody thought to write down.
//
// `twoWay` additionally accepts a label the localised string *contains*, which
// is how a fork that shortens a row ("Support" under "Support & FAQ") still
// gets recognised. It is only safe where a false match costs nothing. The
// one-way form guards itself with a length floor instead: a language that
// renders the key as one short word would otherwise swallow every row that
// happens to contain that word.
static BOOL mxLabelMatchesLocalizedKey(NSString *lower, NSString *key, BOOL twoWay) {
    TGLocalization *loc = getActiveTGLocalization();
    if (!loc) return NO;
    NSString *str = [loc get:key];
    // TGLocalization hands the key straight back when it has no entry for it.
    if (str.length == 0 || [str isEqualToString:key]) return NO;
    NSString *needle = [str lowercaseString];
    if ([lower isEqualToString:needle]) return YES;
    if (twoWay) {
        return [lower containsString:needle] || [needle containsString:lower];
    }
    return needle.length >= 6 && [lower containsString:needle];
}

// Is this accessibility label the "Ask a Question" row in Settings?
//
// That row is the one and only way into the tweak's own menu, so a label this
// function fails to recognise means a host app whose settings cannot be opened
// at all. Turrit renames the row to "About Turrit"; the brand name stays in
// Latin script in every localisation it ships, Chinese included (关于Turrit), so
// a bare "turrit" substring covers all of them at once. Matching the full
// English and Russian phrases — which is what this used to do — left the Chinese
// build with no way in.
static BOOL mxLabelIsSupportRow(NSString *label) {
    if (label.length == 0) return NO;
    NSString *lower = [label lowercaseString];

    // Forks that rename the row. Brand names are not translated.
    if ([lower containsString:@"turrit"]) return YES;
    if ([lower containsString:@"leadgram"]) return YES;
    if ([lower containsString:@"swiftgram"]) return YES;

    // iMe does not reuse Telegram's wording: measured on 12.2.7 its row reads
    // "Support", which matches neither the phrases below nor Settings.Support
    // ("Ask a Question") that the lookup at the bottom compares against.
    if ([lower isEqualToString:@"support"]) return YES;
    if ([lower isEqualToString:@"помощь"]) return YES;

    // A second way in, because the first one does not always work.
    //
    // iMe's Support row opens a context menu of its own on long press, and that
    // menu is not built on a UILongPressGestureRecognizer — measured, the only
    // long-press recogniser within five levels of the row is the scroll bar's.
    // So there is nothing to make yield, and the tweak never sees the gesture.
    //
    // The gift row carries no such menu. Both rows stay recognised: whichever
    // one the host leaves alone is the one that works.
    //
    // These two literals are only what was measured on an English and a
    // Vietnamese build. Listing them is not enough — an iMe running in Russian
    // or Chinese would have had no way into the tweak at all — so the real
    // test is the Settings.SendGift lookup further down, which covers every
    // language the host ships. The literals stay as a floor for the case where
    // LegacyComponentsGlobals is not reachable and the lookup returns nothing.
    if ([lower isEqualToString:@"send a gift"]) return YES;
    if ([lower isEqualToString:@"tặng quà"]) return YES;

    // Telegram's own wording, for the languages worth not paying a lookup for.
    static NSArray *known = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        known = @[
            @"ask a question", @"задать вопрос",
            @"hacer una pregunta", @"poser une question",
            @"stellen sie eine frage", @"fai una domanda", @"bir soru sor",
            @"질문하기", @"提问", @"提問",
            @"質問する", @"đặt câu hỏi"
        ];
    });
    for (NSString *s in known) {
        if ([lower containsString:s]) return YES;
    }

    // The gift row in whatever language the host is running in. One-way, because
    // a match here only needs to be right — nothing is lost by missing a row
    // that some fork shortened, and a great deal is lost by claiming a row that
    // merely contains the word for "gift".
    if (mxLabelMatchesLocalizedKey(lower, @"Settings.SendGift", NO)) return YES;

    // Anything else: ask the running localisation. Compared both ways because a
    // fork may shorten the row ("Support" under "Support & FAQ") or pad it.
    return mxLabelMatchesLocalizedKey(lower, @"Settings.Support", YES);
}

// Which app is this dylib running inside? Only the first-run instructions need
// to know: iMe's Support row opens a context menu of its own, so telling an iMe
// user to long-press it sends them to a dead end, and Turrit renames the row
// outright.
static BOOL mxHostBundleIs(NSString *bundleId) {
    return [[[NSBundle mainBundle] bundleIdentifier] isEqualToString:bundleId];
}

// The row name as the user will actually read it on screen, falling back to
// English when the host has no entry. Naming a row in a language the user does
// not have in front of them is worse than not naming it.
static NSString *mxLocalizedRowName(NSString *key, NSString *fallback) {
    TGLocalization *loc = getActiveTGLocalization();
    NSString *str = loc ? [loc get:key] : nil;
    if (str.length == 0 || [str isEqualToString:key]) return fallback;
    return str;
}

// Reports every settings row that carries an accessibility label, with the node
// it hangs off. The one thing that decides whether the tweak can be opened at
// all is what that label actually says in the host app — guessing at it is what
// left the Chinese Turrit build and iMe with no way in.
//
// os_log, not customLog2: customLog2 writes to a file inside the app sandbox
// that a tethered Mac cannot read, so a probe written with it reports nothing
// and its silence looks like a negative result.
//
// Bounded, because settings screens set labels on every scroll pass.
static void mxDiagSettingsRow(NSString *label, NSString *parentClass) {
#if MX_DIAG
    static NSMutableSet *seen = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ seen = [NSMutableSet set]; });
    @synchronized(seen) {
        if (seen.count >= 80 || [seen containsObject:label]) return;
        [seen addObject:label];
    }
    mxDiag("settings-row label=%{public}s parent=%{public}s",
           label.UTF8String, parentClass.UTF8String);
#endif
}

void showUI();

// Defined further down, next to the rest of the edit-history code. Declared
// here so the notification observer above it can refresh a badge directly
// instead of asking for a layout pass that AsyncDisplayKit may never schedule.
static void updateMxEditBadge(ASDisplayNode *node, NSNumber *msgId, NSNumber *peerKey);

%hook _TtC10TelegramUI30ChatPresentationInterfaceState
- (BOOL)copyProtectionEnabled {
    if (atomic_load(&sMxDisableForwardRestriction)) {
        return NO;
    }
    return %orig;
}
%end

%hook _TtC30ChatPresentationInterfaceState30ChatPresentationInterfaceState
- (BOOL)copyProtectionEnabled {
    if (atomic_load(&sMxDisableForwardRestriction)) {
        return NO;
    }
    return %orig;
}
%end

// Postbox.Message used to be hooked here, overriding -isCopyProtected and
// -adAttribute. Checked against release-12.9.2: neither can ever have run.
//
// `Message` is `public final class Message` with no NSObject anywhere in
// Postbox/Sources/Message.swift, so there is no Objective-C class to hook, and
// both properties are computed in TelegramCore extensions
// (Utils/MessageUtils.swift, TelegramEngine/Messages/Message.swift) without
// @objc — Swift dispatches them directly, never through objc_msgSend.
//
// Both features are already served where they actually work: copy protection is
// cleared off the wire in TLParser.stripNoForwards, and sponsored messages are
// blocked at the request layer in FunctionHandler.m.

// Send as Voice used to live here, as a %hook on
// _TtC12TelegramCore16TelegramMediaFile overriding -isVoice. It never ran, for
// two independent reasons:
//
//   * the mangled name is wrong — "TelegramMediaFile" is 17 characters, not 16,
//     so the class was never found and %hook quietly did nothing;
//   * even spelled correctly it would not have fired. TelegramMediaFile is a
//     plain Swift class and isVoice is a computed property, so the call never
//     goes through objc_msgSend and there is no method to swap out.
//
// The voice flag is set on the outgoing request instead — see
// TLParser.rewriteVoiceUpload. That reaches the recipient as well, which the
// local override never could.

// ChatMessageItem and ApiChat carried the same -noForwards override, and they
// are gone for the same kind of reason. In release-12.9.2 ChatMessageItem is a
// *protocol* (Components/Chat/ChatMessageItem/Sources/ChatMessageItem.swift)
// with no noForwards member at all, and the string "ApiChat" does not occur
// anywhere in the tree. objc_getClass returned nil for both, so %init simply
// skipped them.

static atomic_bool sMxGestureAttached = false;

// Helper target object for late-attached gestures
@interface MxGestureTarget : NSObject
@end
@implementation MxGestureTarget
- (void)handleLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan) showUI();
}
- (void)handleBadgeTap:(UITapGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateEnded) showUI();
}
@end
static MxGestureTarget *_mxGestureTarget = nil;

static void tryAttachMxGesture(void);

%hook TGLocalization
- (id)get:(id)key {
    TGLocalizationShared = self;
    if (!atomic_load(&sMxGestureAttached)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            tryAttachMxGesture();
        });
    }
    return %orig;
}

- (id)initWithVersion:(int)a code:(id)b dict:(id)c isActive:(BOOL)d {
    TGLocalization *instance = %orig;
    if (instance) {
        TGLocalizationShared = instance;
        // Settings may already be rendered — try to attach gesture now
        if (!atomic_load(&sMxGestureAttached)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                tryAttachMxGesture();
            });
        }
    }
    return instance;
}
%end

static void tryAttachMxGestureInView(UIView *view) {
    if (!view) return;
    if ([NSStringFromClass([view class]) isEqualToString:@"Display.AccessibilityAreaNode"]) {
        NSString *label = view.accessibilityLabel;
        if (mxLabelIsSupportRow(label)) {
            UIView *parent = view.superview;
            if (parent) {
                BOOL alreadyHas = NO;
                for (UIGestureRecognizer *g in parent.gestureRecognizers) {
                    if ([g isKindOfClass:[UILongPressGestureRecognizer class]]) {
                        alreadyHas = YES; break;
                    }
                }
                if (!alreadyHas) {
                    if (!_mxGestureTarget) _mxGestureTarget = [MxGestureTarget new];
                    UILongPressGestureRecognizer *gr = [[UILongPressGestureRecognizer alloc]
                        initWithTarget:_mxGestureTarget action:@selector(handleLongPress:)];
                    gr.cancelsTouchesInView = YES;
                    [parent addGestureRecognizer:gr];
                    atomic_store(&sMxGestureAttached, true);
                    MX_LOG_DEBUG(MxLogCatUI, "Settings gesture late-attached");
                }
            }
        }
        return;
    }
    for (UIView *sub in view.subviews) {
        tryAttachMxGestureInView(sub);
        if (atomic_load(&sMxGestureAttached)) return;
    }
}

static UIWindow *mxActiveKeyWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        BOOL isActive = (scene.activationState == UISceneActivationStateForegroundActive);
        for (UIWindow *w in ws.windows) {
            if (w.hidden || w.windowLevel != UIWindowLevelNormal) continue;
            if (isActive && w.isKeyWindow) return w;
            if (isActive && !fallback) fallback = w;
            if (!fallback && w.rootViewController) fallback = w;
        }
    }
    if (fallback) return fallback;
    return nil;
}

static void tryAttachMxGesture(void) {
    if (atomic_load(&sMxGestureAttached)) return;
    UIWindow *window = mxActiveKeyWindow();
    if (window) tryAttachMxGestureInView(window);
}

static UIViewController *mxTopViewController(void);

// Inspect only the visible controller path. Never walk hidden account tabs.
static BOOL mxProbeVisibleAccount(UIViewController *vc, NSUInteger depth) {
    if (!vc || depth >= 10 || !vc.viewIfLoaded.window || vc.viewIfLoaded.hidden) return NO;
    UIViewController *child = nil;
    if ([vc isKindOfClass:UINavigationController.class]) {
        child = ((UINavigationController *)vc).topViewController;
    } else if ([vc isKindOfClass:UITabBarController.class]) {
        child = ((UITabBarController *)vc).selectedViewController;
    } else {
        for (UIViewController *candidate in vc.childViewControllers) {
            UIView *v = candidate.viewIfLoaded;
            if (!v.window || v.hidden || v.alpha < 0.01 || candidate.isMovingFromParentViewController) continue;
            if (child) { child = nil; break; }
            child = candidate;
        }
    }
    if (mxProbeVisibleAccount(child, depth + 1)) return YES;
    return [TLParser confirmVisibleAccountFromHost:vc];
}

static void mxRefreshVisibleAccount(void) {
    if (!NSThread.isMainThread) return;
    @try {
        UIViewController *top = mxTopViewController();
        if (!mxProbeVisibleAccount(top, 0) && top.presentingViewController)
            mxProbeVisibleAccount(top.presentingViewController, 0);
    } @catch (NSException *exception) {
        MX_LOG_DEBUG(MxLogCatUI, "Visible account lookup unavailable");
    }
}

static void mxResolveLaunchAccount(void) {
    mxRefreshVisibleAccount();
    if ([TLParser confirmedActiveAccountId] > 0) return;
    uint64_t version = [TLParser accountStateVersion];
    for (NSNumber *wait in @[@0.35, @1.2, @3.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
                [TLParser accountStateVersion] == version && [TLParser confirmedActiveAccountId] == 0)
                mxRefreshVisibleAccount();
        });
    }
}

// Protect the navigation bar and all pages pushed onto the Mx menu.
@interface MxMenuNavigationController : UINavigationController
@property(nonatomic, strong) id captureSettingsObserver;
@property(nonatomic, assign) BOOL menuProtectionApplied;
@end

@implementation MxMenuNavigationController

- (void)refreshMenuCaptureProtection {
    BOOL enabled = [NSUserDefaults.standardUserDefaults boolForKey:kProtectMxMenuCapture];
    if (enabled == self.menuProtectionApplied || !self.isViewLoaded) return;
    if (mxSetMenuCaptureProtection(self.view.layer, enabled)) {
        self.menuProtectionApplied = enabled;
    } else {
        MX_LOG_DEBUG(MxLogCatUI, "Menu capture protection unavailable");
        MxShowToast(atomic_load(&sMxIsRu) ? @"Защита меню недоступна на этой версии iOS"
                                         : @"Menu protection is unavailable on this iOS version");
        [NSUserDefaults.standardUserDefaults setBool:self.menuProtectionApplied forKey:kProtectMxMenuCapture];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    __weak typeof(self) weakSelf = self;
    self.captureSettingsObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:NSUserDefaultsDidChangeNotification object:NSUserDefaults.standardUserDefaults
                     queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        [weakSelf refreshMenuCaptureProtection];
    }];
    [self refreshMenuCaptureProtection];
}

- (void)dealloc {
    if (_captureSettingsObserver) [NSNotificationCenter.defaultCenter removeObserver:_captureSettingsObserver];
}
@end

void showUI() {
	// Attaching the gesture and the menu actually appearing are two different
	// claims, and only the first one used to leave a trace.
	MX_LOG_INFO(MxLogCatUI, "Mx menu opened");
	dispatch_async(dispatch_get_main_queue(), ^{
		mxResolveLaunchAccount();
		Mx *ui = [Mx new];
		MxMenuNavigationController *navVC = [[MxMenuNavigationController alloc] initWithRootViewController:ui];
		UIViewController *topVC = mxTopViewController();
		if (topVC) {
			mxApplyClientThemeToViewController(navVC, topVC);
			[topVC presentViewController:navVC animated:YES completion:nil];
		}
	});
}



// ============================================================
// Long-press to open Mx menu on "Ask a Question" row.
//
// Root cause of the language bug: didEnterHierarchy fires BEFORE
// update() sets accessibilityLabel, so the label is always empty
// at that point. The fix: hook setAccessibilityLabel: on
// AccessibilityAreaNode — it's called from update() with the
// correct localized text, regardless of language.
//
// "Ask a Question" is always id:0 in the .support section —
// its parent is always PeerInfoScreenDisclosureItemNode.
// We identify it by checking the parent node class + label;
// mxLabelIsSupportRow() owns the label half of that test and
// is shared with the late-attach path.
// ============================================================

%hook ASDisplayNode

%property (nonatomic, strong) UILongPressGestureRecognizer *mxLongPressGesture;

- (void)setAccessibilityLabel:(NSString *)label {
    %orig;

    if (!label || label.length == 0) return;
    if ((mxNodeFlagsForClass([self class]) & kMxNodeFlagAccessibilityArea) == 0) return;

    ASDisplayNode *parent = [self supernode];
    if (!parent) return;
    const char *parentCName = class_getName([parent class]);
    if (parentCName && strstr(parentCName, "ChatMessage")) return;

    mxDiagSettingsRow(label, parentCName ? [NSString stringWithUTF8String:parentCName] : @"");

    if (!mxLabelIsSupportRow(label)) {
#if MX_DIAG
        MX_LOG_VERBOSE(MxLogCatUI, "Settings row unmatched");
#endif
        return;
    }

    if (!parent.mxLongPressGesture) {
        UILongPressGestureRecognizer *gr = [[UILongPressGestureRecognizer alloc]
            initWithTarget:parent
                    action:@selector(__handleMxLongPress:)];
        // The row may already long-press into a context menu of its own —
        // Display.ContextControllerSourceNode exists for exactly that. Let the
        // touch through so whatever the host wanted to do still happens.
        gr.cancelsTouchesInView = YES;
        gr.delaysTouchesBegan = NO;
        gr.delaysTouchesEnded = NO;
        parent.mxLongPressGesture = gr;
    }

    UIView *pv = parent.view;
    if (pv && ![pv.gestureRecognizers containsObject:parent.mxLongPressGesture]) {
        // The row usually long-presses into a context menu of its own. Two
        // recognizers watching the same gesture means the host's wins and ours
        // never fires — measured on iMe, where the gesture attached and showUI
        // was never called once.
        //
        // Making the host's wait on ours, rather than adding ours and hoping,
        // is the only arrangement where a long press reliably reaches the tweak.
        // Taps are left alone so the row still opens on a normal press.
        // Walk up as well as across: the context menu recogniser is not
        // necessarily on the row's own view.
        UIView *scan = pv;
        for (int depth = 0; scan && depth < 5; depth++, scan = scan.superview) {
            for (UIGestureRecognizer *existing in scan.gestureRecognizers) {
                if (existing == parent.mxLongPressGesture) continue;
                if (![existing isKindOfClass:[UILongPressGestureRecognizer class]]) continue;
                [existing requireGestureRecognizerToFail:parent.mxLongPressGesture];
                MX_LOG_DEBUG(MxLogCatUI, "Host long-press yielded");
            }
        }

        [pv addGestureRecognizer:parent.mxLongPressGesture];
        MX_LOG_INFO(MxLogCatUI, "Settings gesture attached");
        // What actually competes for a long press is often a UIInteraction, not
        // a recogniser — that is why the yield above found nothing on the row
        // itself, and why the Support row opens iMe's menu instead of ours while
        // the gift row, which carries none, works. Name them so the next
        // investigation does not have to guess either.
#if MX_DIAG
        for (id<UIInteraction> interaction in pv.interactions) {
            mxDiag("  row %{public}s carries interaction %{public}s",
                   label.UTF8String, NSStringFromClass([interaction class]).UTF8String);
        }
#endif
    }
}

%new(v@:@)
- (void)__handleMxLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        @try {
            UIResponder *responder = gesture.view;
            for (NSUInteger i = 0; responder && i < 32; i++, responder = responder.nextResponder) {
                if ([responder isKindOfClass:UIViewController.class] &&
                    [TLParser confirmVisibleAccountFromHost:responder]) break;
            }
        } @catch (NSException *ignored) {}
        showUI();
    }
}

%end



// // ============================================================
// // Mx nav bar button — liquid glass shield, injected into
// // GlassContextExtractableContainer (rightButtonsBackground).
// //
// // GlassContextExtractableContainer is a public UIView subclass
// // from GlassBackgroundComponent module. It wraps rightButtonsContainer
// // which holds the Edit button. We hook its layoutSubviews and add
// // our button to its contentView (normalContentView).
// // ============================================================
// 
// @interface _TtC24GlassBackgroundComponent31GlassContextExtractableContainer : UIView
// @property (nonatomic, strong, readonly) UIView *contentView;
// @end
// 
// %hook _TtC24GlassBackgroundComponent31GlassContextExtractableContainer
// 
// - (void)layoutSubviews {
//     %orig;
//     @try {
//         // Already injected
//         if ([self viewWithTag:9876]) return;
// 
//         // contentView holds rightButtonsContainer
//         UIView *cv = self.contentView;
//         if (!cv) return;
// 
//         // rightButtonsContainer must have a NavigationButton subview
//         BOOL hasNavBtn = NO;
//         for (UIView *sub in cv.subviews) {
//             NSString *cls = NSStringFromClass([sub class]);
//             if ([cls containsString:@"NavigationButton"] || [cls containsString:@"HighlightableButton"]) {
//                 hasNavBtn = YES; break;
//             }
//         }
//         if (!hasNavBtn) return;
// 
//         CGFloat h = cv.bounds.size.height;
//         if (h < 20 || h > 60) return;
// 
//         // Build liquid glass button
//         CGFloat btnW = h;
//         UIButton *mxBtn = [UIButton buttonWithType:UIButtonTypeSystem];
//         mxBtn.tag = 9876;
//         mxBtn.frame = CGRectMake(-(btnW + 8), 0, btnW, h);
//         mxBtn.layer.cornerRadius = h * 0.5;
//         mxBtn.clipsToBounds = YES;
// 
//         // Blur background (liquid glass)
//         UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
//         UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:blur];
//         glass.frame = mxBtn.bounds;
//         glass.layer.cornerRadius = h * 0.5;
//         glass.clipsToBounds = YES;
//         glass.userInteractionEnabled = NO;
//         [mxBtn insertSubview:glass atIndex:0];
// 
//         // Shield icon
//         UIImage *icon = [UIImage systemImageNamed:@"shield.lefthalf.filled"];
//         if (!icon) icon = [UIImage systemImageNamed:@"shield.fill"];
//         UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration
//             configurationWithPointSize:15 weight:UIImageSymbolWeightMedium];
//         if (cfg) icon = [icon imageByApplyingSymbolConfiguration:cfg];
//         [mxBtn setImage:icon forState:UIControlStateNormal];
//         mxBtn.tintColor = [UIColor labelColor];
// 
//         [mxBtn addTarget:self action:@selector(__mxShieldTap)
//               forControlEvents:UIControlEventTouchUpInside];
// 
//         // Widen contentView to show the button
//         CGRect cvf = cv.frame;
//         cvf.origin.x -= (btnW + 8);
//         cvf.size.width += (btnW + 8);
//         cv.frame = cvf;
//         cv.clipsToBounds = NO;
// 
//         [cv addSubview:mxBtn];
//         customLog2(@"[Mx] shield button injected h=%.0f", h);
//     } @catch (NSException *e) {
//         customLog2(@"[Mx] shield inject error: %@", e);
//     }
// }
// 
// %new
// - (void)__mxShieldTap {
//     showUI();
// }
// 
// %end
// 


static inline NSString *MxHookTxt(NSString *ru, NSString *en) {
    return atomic_load(&sMxIsRu) ? ru : en;
}

static void showWelcomeAlertIfNeeded() {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:@"MxWelcomeShown"]) return;

    // Spelling out the row by name, in the host's own language, because this is
    // the only screen that tells a new user how to get in at all — and the way
    // in is not the same in every client.
    //
    // What this used to say was wrong twice over: it named a shield button in
    // the navigation bar that has been commented out for as long as this alert
    // has existed, and it named the "Ask a Question" row in English on hosts
    // that neither render it in English nor respond to it.
    // The sentence comes from Mx's own translations; the row name inside it
    // comes from the host's, because that is the string the user has in front
    // of them. Mixing the two on purpose is the point — a row named in a
    // language that is not on screen is worse than no name at all.
    NSString *howTo;
    if (mxHostBundleIs(@"com.olcorporation.olai")) {
        // iMe answers a long press on its Support row with a context menu of its
        // own, built on a UIContextMenuInteraction that cannot be made to yield.
        // The gift row carries no such menu, so it is the way in here.
        //
        // Two substitutions, gift row first: every translation of this key was
        // written to that order.
        howTo = [NSString stringWithFormat:MxLoc(@"WELCOME_HOWTO_IME"),
            mxLocalizedRowName(@"Settings.SendGift", @"Send a Gift"),
            mxLocalizedRowName(@"Settings.Support", @"Ask a Question")];
    } else if (mxHostBundleIs(@"com.seastar.turrit")) {
        // Turrit renames the row after itself and keeps the brand in Latin
        // script in every localisation, Chinese included (关于Turrit), so this
        // one carries no substitution at all.
        howTo = MxLoc(@"WELCOME_HOWTO_TURRIT");
    } else {
        howTo = [NSString stringWithFormat:MxLoc(@"WELCOME_HOWTO"),
            mxLocalizedRowName(@"Settings.Support", @"Ask a Question")];
    }

    UIViewController *presenter = mxTopViewController();
    if (!presenter) return;

    void (^markShown)(void) = ^{
        [defaults setBool:YES forKey:@"MxWelcomeShown"];
        [defaults synchronize];
    };

    UIViewController *welcomeVC = [[UIViewController alloc] init];
    welcomeVC.modalPresentationStyle = UIModalPresentationOverFullScreen;
    welcomeVC.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    welcomeVC.view.backgroundColor = [UIColor clearColor];

    UIVisualEffectView *blurBg = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    blurBg.frame = welcomeVC.view.bounds;
    blurBg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    blurBg.alpha = 0.0;
    [welcomeVC.view addSubview:blurBg];

    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 24.0;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.25;
    card.layer.shadowRadius = 24.0;
    card.layer.shadowOffset = CGSizeMake(0, 10);
    card.alpha = 0.0;
    card.transform = CGAffineTransformMakeScale(0.84, 0.84);
    [welcomeVC.view addSubview:card];

    UIView *badge = [[UIView alloc] init];
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    badge.layer.cornerRadius = 16.0;
    badge.clipsToBounds = YES;
    CAGradientLayer *grad = [CAGradientLayer layer];
    grad.frame = CGRectMake(0, 0, 56, 56);
    grad.colors = @[
        (id)[[UIColor colorWithRed:0.04 green:0.52 blue:1.0 alpha:1.0] CGColor],
        (id)[[UIColor colorWithRed:0.37 green:0.36 blue:0.90 alpha:1.0] CGColor]
    ];
    grad.startPoint = CGPointMake(0, 0);
    grad.endPoint = CGPointMake(1, 1);
    [badge.layer insertSublayer:grad atIndex:0];

    UIImageView *sparkle = [[UIImageView alloc] init];
    sparkle.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *sCfg = [UIImageSymbolConfiguration configurationWithPointSize:26 weight:UIImageSymbolWeightSemibold];
    sparkle.image = [[UIImage systemImageNamed:@"sparkles" withConfiguration:sCfg] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    sparkle.tintColor = [UIColor whiteColor];
    [badge addSubview:sparkle];
    [card addSubview:badge];

    UILabel *titleLbl = [[UILabel alloc] init];
    titleLbl.translatesAutoresizingMaskIntoConstraints = NO;
    titleLbl.text = MxHookTxt(@"Добро пожаловать в Mx", @"Welcome to Mx");
    titleLbl.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    titleLbl.textColor = [UIColor labelColor];
    titleLbl.textAlignment = NSTextAlignmentCenter;
    [card addSubview:titleLbl];

    UIStackView *featuresStack = [[UIStackView alloc] init];
    featuresStack.translatesAutoresizingMaskIntoConstraints = NO;
    featuresStack.axis = UILayoutConstraintAxisVertical;
    featuresStack.spacing = 10.0;
    [card addSubview:featuresStack];

    NSArray<NSArray *> *items = @[
        @[@"theatermasks.fill", [UIColor systemIndigoColor], MxHookTxt(@"Режим невидимки и голосовые без отметки", @"Ghost Mode & unplayed voice notes")],
        @[@"trash.slash.fill", [UIColor systemPinkColor], MxHookTxt(@"Сохранение удалённых, редактирований и 18+", @"Save deleted messages, edits & 18+ content")],
        @[@"checkmark.shield.fill", [UIColor systemGreenColor], MxHookTxt(@"Встроенная проверка совместимости и журналы", @"Built-in compatibility check & message log")]
    ];
    NSMutableArray<UIView *> *rowViews = [NSMutableArray array];
    for (NSArray *it in items) {
        UIView *row = [[UIView alloc] init];
        row.alpha = 0.0;
        row.transform = CGAffineTransformMakeTranslation(0, 10);

        UIImageView *iv = [[UIImageView alloc] init];
        iv.translatesAutoresizingMaskIntoConstraints = NO;
        iv.image = [[UIImage systemImageNamed:it[0]] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        iv.tintColor = it[1];
        iv.contentMode = UIViewContentModeScaleAspectFit;

        UILabel *lbl = [[UILabel alloc] init];
        lbl.translatesAutoresizingMaskIntoConstraints = NO;
        lbl.text = it[2];
        lbl.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
        lbl.textColor = [UIColor labelColor];
        lbl.numberOfLines = 0;

        [row addSubview:iv];
        [row addSubview:lbl];
        [NSLayoutConstraint activateConstraints:@[
            [iv.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
            [iv.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [iv.widthAnchor constraintEqualToConstant:22],
            [iv.heightAnchor constraintEqualToConstant:22],
            [lbl.leadingAnchor constraintEqualToAnchor:iv.trailingAnchor constant:10],
            [lbl.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
            [lbl.topAnchor constraintEqualToAnchor:row.topAnchor constant:2],
            [lbl.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-2]
        ]];
        [featuresStack addArrangedSubview:row];
        [rowViews addObject:row];
    }

    UILabel *howToLbl = [[UILabel alloc] init];
    howToLbl.translatesAutoresizingMaskIntoConstraints = NO;
    howToLbl.text = howTo;
    howToLbl.font = [UIFont systemFontOfSize:12.5];
    howToLbl.textColor = [UIColor secondaryLabelColor];
    howToLbl.textAlignment = NSTextAlignmentCenter;
    howToLbl.numberOfLines = 0;
    [card addSubview:howToLbl];

    UIButton *startBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    startBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [startBtn setTitle:MxHookTxt(@"Начать", @"Get Started") forState:UIControlStateNormal];
    startBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    startBtn.backgroundColor = [UIColor systemBlueColor];
    [startBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    startBtn.layer.cornerRadius = 12.0;
    __weak UIViewController *weakWelcomeVC = welcomeVC;
    __weak UIView *weakCard = card;
    __weak UIView *weakBlur = blurBg;
    [startBtn addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        markShown();
        [UIView animateWithDuration:0.22 animations:^{
            weakBlur.alpha = 0.0;
            weakCard.alpha = 0.0;
            weakCard.transform = CGAffineTransformMakeScale(0.92, 0.92);
        } completion:^(BOOL finished) {
            [weakWelcomeVC dismissViewControllerAnimated:NO completion:nil];
        }];
    }] forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:startBtn];

    [NSLayoutConstraint activateConstraints:@[
        [card.centerYAnchor constraintEqualToAnchor:welcomeVC.view.centerYAnchor],
        [card.leadingAnchor constraintEqualToAnchor:welcomeVC.view.leadingAnchor constant:24],
        [card.trailingAnchor constraintEqualToAnchor:welcomeVC.view.trailingAnchor constant:-24],

        [badge.topAnchor constraintEqualToAnchor:card.topAnchor constant:22],
        [badge.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [badge.widthAnchor constraintEqualToConstant:56],
        [badge.heightAnchor constraintEqualToConstant:56],
        [sparkle.centerXAnchor constraintEqualToAnchor:badge.centerXAnchor],
        [sparkle.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor],

        [titleLbl.topAnchor constraintEqualToAnchor:badge.bottomAnchor constant:14],
        [titleLbl.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:18],
        [titleLbl.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-18],

        [featuresStack.topAnchor constraintEqualToAnchor:titleLbl.bottomAnchor constant:16],
        [featuresStack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
        [featuresStack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20],

        [howToLbl.topAnchor constraintEqualToAnchor:featuresStack.bottomAnchor constant:14],
        [howToLbl.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:18],
        [howToLbl.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-18],

        [startBtn.topAnchor constraintEqualToAnchor:howToLbl.bottomAnchor constant:18],
        [startBtn.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:18],
        [startBtn.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-18],
        [startBtn.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-18],
        [startBtn.heightAnchor constraintEqualToConstant:46]
    ]];

    mxProtectMenuController(welcomeVC);

    [presenter presentViewController:welcomeVC animated:NO completion:^{
        [UIView animateWithDuration:0.28 animations:^{
            blurBg.alpha = 1.0;
        }];
        [UIView animateWithDuration:0.52
                              delay:0.05
             usingSpringWithDamping:0.78
              initialSpringVelocity:0.6
                            options:UIViewAnimationOptionCurveEaseOut
                         animations:^{
            card.alpha = 1.0;
            card.transform = CGAffineTransformIdentity;
        } completion:nil];

        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        pulse.fromValue = @(1.0);
        pulse.toValue = @(1.07);
        pulse.duration = 1.1;
        pulse.autoreverses = YES;
        pulse.repeatCount = HUGE_VALF;
        pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [badge.layer addAnimation:pulse forKey:@"mxWelcomePulse"];

        for (NSUInteger idx = 0; idx < rowViews.count; idx++) {
            UIView *rv = rowViews[idx];
            [UIView animateWithDuration:0.35
                                  delay:0.18 + idx * 0.09
                                options:UIViewAnimationOptionCurveEaseOut
                             animations:^{
                rv.alpha = 1.0;
                rv.transform = CGAffineTransformIdentity;
            } completion:nil];
        }
    }];
}


@interface ASDisplayNode (TGExtra)
@property (nonatomic, readonly) UIView *view;
@property (nonatomic, copy, readonly) NSArray *subnodes;
- (id)peer;
- (void)setNeedsLayout;
@end

static ASDisplayNode *findNodeByClassNamePrefix(ASDisplayNode *root, NSString *prefix) {
    if (!root) return nil;
    if ([NSStringFromClass([root class]) containsString:prefix]) {
        return root;
    }
    @try {
        NSArray *subs = root.subnodes;
        for (ASDisplayNode *child in subs) {
            ASDisplayNode *found = findNodeByClassNamePrefix(child, prefix);
            if (found) return found;
        }
    } @catch (NSException *e) {}
    return nil;
}

static void mxTrackProfileHeader(ASDisplayNode *node, BOOL visible) {
    if (!NSThread.isMainThread) {
        __weak ASDisplayNode *weakNode = node;
        dispatch_async(dispatch_get_main_queue(), ^{ if (weakNode) mxTrackProfileHeader(weakNode, visible); });
        return;
    }
    if (!mxVisibleProfileHeaders) mxVisibleProfileHeaders = [NSHashTable weakObjectsHashTable];
    if (visible) [mxVisibleProfileHeaders addObject:node];
    else [mxVisibleProfileHeaders removeObject:node];
}

static void mxRelayoutProfileOverlays(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ mxRelayoutProfileOverlays(); });
        return;
    }
    // Reuse the normal node layout hook for peer/account validation and injection.
    for (ASDisplayNode *header in mxVisibleProfileHeaders.allObjects) {
        if (header.view.window) [header setNeedsLayout];
    }
}

static BOOL mxHideAllOverlaysEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kHideAllOverlays];
}

static BOOL injectBadgeToNode(ASDisplayNode *textNode, ASDisplayNode *headerNode, long long peerId) {
    @try {
        if (!textNode.view || !headerNode.view) return NO;

        if (atomic_load(&sMxHideMxBadge) || mxHideAllOverlaysEnabled() ||
            [[NSUserDefaults standardUserDefaults] boolForKey:kHideProfileIdBadge]) {
            UIView *oldBadge = [headerNode.view viewWithTag:9988];
            if (oldBadge) [oldBadge removeFromSuperview];
            return NO;
        }

        if (peerId == 0) {
            const char *cname = class_getName([headerNode class]);
            if (cname && (strstr(cname, "Settings") || strstr(cname, "Profile"))) {
                peerId = atomic_load(&sMxLastKnownUserId);
            }
        }

        if (peerId == 0) return NO;

        NSString *prefix = nil;
        UIColor *badgeColor = [UIColor colorWithRed:0.0 green:0.5 blue:1.0 alpha:1.0]; // Mx Blue

        // Add your IDs here
        if (peerId == 5576711589 || peerId == 7846965839) {
            prefix = @"👑 Mx Owner";
            badgeColor = [UIColor colorWithRed:1.0 green:0.75 blue:0.0 alpha:1.0]; // Gold
        } else {
            NSNumber *currId = [NSClassFromString(@"TLParser") performSelector:@selector(getCurrentUserId)];
            if (currId && [currId longLongValue] == peerId) {
                prefix = @"✨ Mx User";
            }
        }
        
        if (!prefix) {
            UIView *oldBadge = [headerNode.view viewWithTag:9988];
            if (oldBadge) [oldBadge removeFromSuperview];
            return NO;
        }

        UILabel *badge = (UILabel *)[headerNode.view viewWithTag:9988];
        if (!badge) {
            badge = [[UILabel alloc] init];
            badge.tag = 9988;
            badge.font = [UIFont boldSystemFontOfSize:10];
            badge.textColor = [UIColor whiteColor];
            badge.layer.cornerRadius = 4;
            badge.layer.masksToBounds = YES;
            badge.layer.zPosition = 9999;
            badge.userInteractionEnabled = YES;
            if (!_mxGestureTarget) _mxGestureTarget = [MxGestureTarget new];
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
                initWithTarget:_mxGestureTarget
                        action:@selector(handleBadgeTap:)];
            [badge addGestureRecognizer:tap];
            mxSetOverlayHidden(badge, NO);
            [headerNode.view addSubview:badge];
        }
        
        badge.backgroundColor = badgeColor;
        badge.text = [NSString stringWithFormat:@" %@ ", prefix];
        [badge sizeToFit];
        
        CGRect textFrame = [textNode.view convertRect:textNode.view.bounds toView:headerNode.view];
        if (textFrame.size.width > 0) {
            badge.frame = CGRectMake(textFrame.origin.x + textFrame.size.width + 6, 
                                     textFrame.origin.y + (textFrame.size.height - badge.frame.size.height) / 2.0, 
                                     badge.frame.size.width, badge.frame.size.height);
        } else {
            badge.frame = CGRectMake(headerNode.view.frame.size.width - badge.frame.size.width - 15, 45, badge.frame.size.width, badge.frame.size.height);
        }
        // Anything landing outside the header is a text node that is not laid
        // out yet, or not on screen at all. Placing the badge there is what put
        // it above the top edge; better to leave it for the next layout pass.
        if (!CGRectContainsRect(headerNode.view.bounds, CGRectInset(badge.frame, -1, -1))) {
            mxSetOverlayHidden(badge, YES);
            return NO;
        }

        mxSetOverlayHidden(badge, NO);
        [headerNode.view bringSubviewToFront:badge];
        return YES;
    } @catch (NSException *e) {}
    return NO;
}

/// Returns YES once the badge has been placed, so the walk can stop.
///
/// A header holds several text nodes — name, status, sometimes more. Every one
/// of them used to be handed to injectBadgeToNode, and since they all address
/// the same tagged label the badge ended up wherever the *last* node happened to
/// be, which is how it came to sit off the top of the screen. The name comes
/// first in the tree, so the first match is the one worth keeping.
static BOOL recursiveSearchAndInject(ASDisplayNode *node, ASDisplayNode *header, long long peerId) {
    if (!node) return NO;
    NSString *cls = NSStringFromClass([node class]);

    if ([cls containsString:@"TextNode"] && ![cls containsString:@"Accessibility"] && ![cls containsString:@"Button"]) {
        if (injectBadgeToNode(node, header, peerId)) return YES;
    }
    @try {
        NSArray *subs = node.subnodes;
        for (ASDisplayNode *sub in subs) {
            if (recursiveSearchAndInject(sub, header, peerId)) return YES;
        }
    } @catch (NSException *e) {}
    return NO;
}

// ============================================================
// Ghost Mode exception button, injected into a peer's profile header.
//
// Tapping it puts that user on the Ghost Exceptions list, so they keep seeing
// your real typing indicators and read receipts while Ghost Mode stays on for
// everybody else.
// ============================================================

#import "../GhostExceptions.h"

#define kMxGhostExceptionButtonTag 9977
#define kMxPeerInfoButtonTag 9978

static const void *kMxGhostPeerIdKey = &kMxGhostPeerIdKey;
static const void *kMxGhostNodeBoxKey = &kMxGhostNodeBoxKey;

// Holds the header node weakly. Associating the node directly would form a
// retain cycle (node -> view -> button -> node) and leak every profile opened.
@interface MxWeakBox : NSObject
@property (nonatomic, weak) id object;
@end
@implementation MxWeakBox
@end

// Brief self-dismissing confirmation. The button's only state is a small icon,
// which is too subtle on its own to tell the user what just happened.
void MxOpenTelegramURL(NSURL *url) {
    if (!url) return;
    NSURL *tgURL = url;
    NSURL *sgURL = nil;
    if ([[url.scheme lowercaseString] isEqualToString:@"tg"]) {
        BOOL hasSgScheme = NO;
        NSArray *urlTypes = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"];
        if ([urlTypes isKindOfClass:[NSArray class]]) {
            for (NSDictionary *entry in urlTypes) {
                NSArray *schemes = [entry isKindOfClass:[NSDictionary class]] ? entry[@"CFBundleURLSchemes"] : nil;
                if ([schemes isKindOfClass:[NSArray class]] && [schemes containsObject:@"sg"]) {
                    hasSgScheme = YES;
                    break;
                }
            }
        }
        if (hasSgScheme) {
            NSString *raw = url.absoluteString;
            if ([raw hasPrefix:@"tg://"]) {
                sgURL = [NSURL URLWithString:[@"sg://" stringByAppendingString:[raw substringFromIndex:5]]];
            }
        }
    }
    id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
    if ([delegate respondsToSelector:@selector(application:openURL:options:)]) {
        if (sgURL && [delegate application:UIApplication.sharedApplication openURL:sgURL options:@{}]) {
            return;
        }
        if ([delegate application:UIApplication.sharedApplication openURL:tgURL options:@{}]) {
            return;
        }
    }
    NSURL *primary = sgURL ?: tgURL;
    [UIApplication.sharedApplication openURL:primary options:@{} completionHandler:^(BOOL success) {
        if (!success && primary != tgURL) {
            [UIApplication.sharedApplication openURL:tgURL options:@{} completionHandler:nil];
        }
    }];
}

void MxHapticLight(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ MxHapticLight(); });
        return;
    }
    UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [gen prepare];
    [gen impactOccurred];
}

void MxHapticMedium(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ MxHapticMedium(); });
        return;
    }
    UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [gen prepare];
    [gen impactOccurred];
}

void MxShowToast(NSString *text) {
    // Audio extraction reports progress from a background queue, so callers
    // cannot be trusted to already be on main.
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ MxShowToast(text); });
        return;
    }

    UIWindow *window = mxActiveKeyWindow();
    if (!window || mxRecordingHidesOverlays(window)) return;

    UILabel *toast = [[UILabel alloc] init];
    toast.text = text;
    toast.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    toast.textColor = [UIColor whiteColor];
    toast.textAlignment = NSTextAlignmentCenter;
    toast.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.82];
    toast.numberOfLines = 0;
    toast.layer.cornerRadius = 14;
    toast.layer.masksToBounds = YES;
    toast.layer.zPosition = 99999;
    toast.alpha = 0.0;

    CGFloat maxWidth = window.bounds.size.width - 80;
    CGSize fitted = [toast sizeThatFits:CGSizeMake(maxWidth, CGFLOAT_MAX)];
    CGFloat width = MIN(maxWidth, fitted.width + 32);
    CGFloat height = fitted.height + 20;
    toast.frame = CGRectMake((window.bounds.size.width - width) / 2.0,
                             window.bounds.size.height - height - 120,
                             width, height);

    mxSetOverlayHidden(toast, NO);
    [window addSubview:toast];
    [UIView animateWithDuration:0.2 animations:^{ toast.alpha = 1.0; } completion:^(BOOL done) {
        [UIView animateWithDuration:0.3 delay:1.6 options:0 animations:^{
            toast.alpha = 0.0;
        } completion:^(BOOL finished) {
            [toast removeFromSuperview];
        }];
    }];
}

// Only the banner receives touches. Keep the Swiftgram window key for the keyboard.
@interface MxBannerWindow : UIWindow
@property(nonatomic, weak) UIView *banner;
@end

@implementation MxBannerWindow
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *banner = self.banner;
    return banner && !banner.hidden && [banner pointInside:[banner convertPoint:point fromView:self] withEvent:event];
}
@end

static MxBannerWindow *mxBannerWindow;
static NSUInteger mxInfoButtons;
NSUInteger mxProfileButtonsAttached(void) { return mxInfoButtons; }
static NSUInteger mxShownCount;
static NSUInteger mxDismissedCount;
NSUInteger mxBannersShown(void) { return mxShownCount; }
NSUInteger mxBannersDismissedManually(void) { return mxDismissedCount; }

@interface MxDeleteBannerView : UIVisualEffectView <UIGestureRecognizerDelegate>
@property(nonatomic, assign) int64_t peerId;
@property(nonatomic, assign) int64_t accountId;
@property(nonatomic, assign) uint64_t accountStateVersion;
@property(nonatomic, copy) NSString *chatTitle;
@property(nonatomic, copy) NSString *batchAuthor;
@property(nonatomic, strong) NSMutableSet<NSNumber *> *messageIds;
@property(nonatomic, assign) NSTimeInterval lastEventUptime;
@property(nonatomic, assign) NSUInteger expiryGeneration;
@property(nonatomic, strong) UILabel *titleLabel;
@property(nonatomic, strong) UILabel *bodyLabel;
@property(nonatomic, copy) NSString *username;
@property(nonatomic, assign) BOOL islandStyle;
@property(nonatomic, assign) CGRect collapsedFrame;
@property(nonatomic, assign) CGRect expandedFrame;
@property(nonatomic, assign) BOOL isDismissing;
@property(nonatomic, copy) NSString *testOperation;
@property(nonatomic, copy) NSString *previewToken;
@property(nonatomic, assign) BOOL isPreview;
- (void)mxDismissWithReason:(NSString *)reason;
- (void)mxScheduleTimeout:(NSTimeInterval)duration;
@end

static __weak MxDeleteBannerView *mxPreviewBanner;
static __weak MxDeleteBannerView *mxActiveDeleteBanner;
static const NSTimeInterval mxDeleteBatchWindow = 2.5;

void MxDismissDeleteBannerPreview(NSString *token) {
    if (!token.length) return;
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ MxDismissDeleteBannerPreview(token); });
        return;
    }
    MxDeleteBannerView *banner = mxPreviewBanner;
    if (!banner.isPreview || ![banner.previewToken isEqualToString:token]) return;
    mxPreviewBanner = nil;
    if (mxBannerWindow.banner == banner) {
        mxBannerWindow.hidden = YES;
        mxBannerWindow = nil;
    }
    [banner removeFromSuperview];
}

@implementation MxDeleteBannerView
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    if (self.isDismissing) return NO;
    if ([recognizer isKindOfClass:UITapGestureRecognizer.class]) {
        for (UIView *view = touch.view; view && view != self; view = view.superview) {
            if ([view isKindOfClass:UIControl.class]) return NO;
        }
    }
    return YES;
}

- (void)mxTapped:(UITapGestureRecognizer *)gr {
    if (self.isDismissing || !self.superview) return;
    if (self.isPreview) { [self mxDismissWithReason:@"tap"]; return; }
    int64_t account = self.accountId;
    if (account <= 0 || account != [TLParser confirmedActiveAccountId] ||
        self.accountStateVersion != [TLParser accountStateVersion]) {
        [self mxDismissWithReason:@"account_mismatch"];
        return;
    }
    MxHapticLight();
    int64_t peer = self.peerId;
    NSString *title = self.chatTitle;
    [self mxDismissWithReason:@"tap"];
    MxPresentJournalForChat(account, peer, title);
}
- (BOOL)accessibilityActivate {
    if (self.isDismissing || !self.superview) return NO;
    [self mxTapped:nil];
    return YES;
}

- (BOOL)mxAccessibilityDismiss:(UIAccessibilityCustomAction *)action {
    if (self.isDismissing || !self.superview) return NO;
    [self mxDismissWithReason:@"accessibility"];
    return YES;
}

- (void)mxCloseTapped:(UIButton *)btn {
    MxHapticLight();
    [self mxDismissWithReason:@"close_button"];
}
- (void)mxHandlePan:(UIPanGestureRecognizer *)pan {
    if (self.isDismissing || !self.superview) return;
    CGPoint tr = [pan translationInView:self.superview];
    CGPoint vel = [pan velocityInView:self.superview];
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        CGFloat dx = tr.x * 0.85;
        CGFloat dy = tr.y < 0 ? tr.y : (tr.y * 0.65);
        self.transform = CGAffineTransformMakeTranslation(dx, dy);
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        BOOL shouldDismiss = pan.state == UIGestureRecognizerStateEnded &&
            (fabs(tr.y) > 16.0 || fabs(vel.y) > 200.0 || fabs(tr.x) > 18.0 || fabs(vel.x) > 220.0);
        if (shouldDismiss) {
            [self mxDismissWithReason:@"swipe"];
        } else {
            [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.4 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{
                self.transform = CGAffineTransformIdentity;
            } completion:nil];
        }
    }
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return NO;
}
- (void)mxScheduleTimeout:(NSTimeInterval)duration {
    NSUInteger generation = ++self.expiryGeneration;
    if (duration > 0.0) {
        __weak MxDeleteBannerView *weakBanner = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(duration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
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
    [self.messageIds removeAllObjects];
    if (mxActiveDeleteBanner == self) mxActiveDeleteBanner = nil;
    self.userInteractionEnabled = NO;
    void (^removeBanner)(void) = ^{
        if (mxBannerWindow.banner == self) {
            mxBannerWindow.hidden = YES;
            mxBannerWindow = nil;
        }
        [self removeFromSuperview];
        if (!self.isPreview && ([reason isEqualToString:@"tap"] || [reason isEqualToString:@"swipe"] ||
            [reason isEqualToString:@"close_button"] || [reason isEqualToString:@"accessibility"])) {
            mxDismissedCount++;
        }
        if (self.testOperation.length && MxTestRecorderIsActive()) {
            MxTestRecorderRecordEvent("banner_dismissed", "confirmed", self.testOperation.UTF8String,
                                      @{@"reason": reason});
        }
    };
    if (UIAccessibilityIsReduceMotionEnabled()) {
        removeBanner();
        return;
    }
    if (self.islandStyle) {
        [UIView animateWithDuration:0.24 delay:0.0 options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState animations:^{
            self.transform = CGAffineTransformIdentity;
            self.frame = self.collapsedFrame;
            self.layer.cornerRadius = CGRectGetHeight(self.collapsedFrame) * 0.5;
            self.contentView.alpha = 0.0;
            self.alpha = 0.0;
        } completion:^(BOOL finished) {
            removeBanner();
        }];
    } else {
        [UIView animateWithDuration:0.22 animations:^{
            self.alpha = 0.0;
            self.transform = CGAffineTransformMakeTranslation(0, -24);
        } completion:^(BOOL finished) {
            removeBanner();
        }];
    }
}
@end

static NSTimeInterval mxDeleteBannerDuration(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:@"MxDeleteBannerDuration"] == nil) return 3.0;
    double val = [d doubleForKey:@"MxDeleteBannerDuration"];
    if (val <= 0.0) return 0.0; // Until dismissed
    return MAX(1.0, MIN(30.0, val));
}

static void MxShowDeleteBannerFromInfo(NSDictionary *info) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ MxShowDeleteBannerFromInfo(info); });
        return;
    }
    UIWindow *window = mxActiveKeyWindow();
    BOOL isPreview = [info[@"preview"] boolValue];
    NSString *testOpId = (!isPreview && MxTestRecorderIsActive()) ? MxTestRecorderNewOpId() : nil;
    if (!window) {
        MX_LOG_DEBUG(MxLogCatUI, "BannerFailed");
        if (testOpId) MxTestRecorderRecordEvent("banner_skipped", "skipped", testOpId.UTF8String, @{@"reason": @"no_window"});
        return;
    }
    if (!isPreview && mxRecordingHidesOverlays(window)) {
        if (testOpId) MxTestRecorderRecordEvent("banner_skipped", "skipped", testOpId.UTF8String, @{@"reason": @"screen_capture"});
        return;
    }
    NSNumber *expectedAccNum = info[@"accountId"];
    int64_t expectedAccount = [expectedAccNum isKindOfClass:NSNumber.class] ? expectedAccNum.longLongValue : 0;
    int64_t peerId = [info[@"peer"] longLongValue];
    if (!isPreview && (expectedAccount <= 0 || !peerId ||
        expectedAccount != [TLParser confirmedActiveAccountId])) {
        MX_LOG_DEBUG(MxLogCatUI, "BannerSuppressed");
        if (testOpId) MxTestRecorderRecordEvent("banner_skipped", "skipped", testOpId.UTF8String, @{@"reason": @"account_mismatch"});
        return;
    }
    // A silent chat still follows the normal journal/storage path; only UI is suppressed.
    if (!isPreview && MxProtectionIsChatSilent(expectedAccount, peerId)) return;
    if (!isPreview && ![[NSUserDefaults standardUserDefaults] boolForKey:@"MxDeleteBanner"]) {
        MX_LOG_DEBUG(MxLogCatUI, "BannerSuppressed");
        if (testOpId) MxTestRecorderRecordEvent("banner_skipped", "skipped", testOpId.UTF8String, @{@"reason": @"banner_disabled"});
        return;
    }
    BOOL isDeferred = [info[@"deferred"] boolValue];
    BOOL useIsland = ([[NSUserDefaults standardUserDefaults] integerForKey:@"MxDeleteBannerStyle"] == 1);
    NSTimeInterval duration = isPreview ? 3.0 : mxDeleteBannerDuration();
    if (testOpId) {
        MxTestRecorderRecordEvent("banner_requested", "confirmed", testOpId.UTF8String, @{
            @"requested": @YES,
            @"stageDetail": useIsland ? @"island" : (isDeferred ? @"deferred" : @"card"),
        });
    }

    MxDeleteBannerView *current = mxActiveDeleteBanner;
    NSNumber *messageId = info[@"id"];
    BOOL validMessage = [messageId isKindOfClass:NSNumber.class] && messageId.intValue > 0;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    uint64_t stateVersion = [TLParser accountStateVersion];
    if (!isPreview && validMessage && current.superview && !current.isDismissing &&
        current.accountId == expectedAccount && current.peerId == peerId &&
        current.accountStateVersion == stateVersion && current.messageIds.count > 0 &&
        now - current.lastEventUptime <= mxDeleteBatchWindow) {
        // Replayed notifications never inflate the deletion count or prolong the banner.
        if ([current.messageIds containsObject:messageId]) return;
        [current.messageIds addObject:messageId];
        current.lastEventUptime = now;
        NSString *author = [info[@"authorName"] isKindOfClass:NSString.class] ? info[@"authorName"] : @"";
        if (![current.batchAuthor isEqualToString:author]) current.batchAuthor = @"";
        NSString *key = current.batchAuthor.length ? @"DELETE_BANNER_BATCH_BY" : @"DELETE_BANNER_BATCH_IN";
        NSString *name = current.batchAuthor.length ? current.batchAuthor : current.chatTitle;
        current.titleLabel.text = current.chatTitle;
        current.bodyLabel.text = [NSString stringWithFormat:[MxLocalization localizedStringForKey:key],
            (unsigned long)current.messageIds.count, name];
        current.accessibilityLabel = current.titleLabel.text;
        current.accessibilityValue = current.bodyLabel.text;
        [current mxScheduleTimeout:duration];
        return;
    }
    if (current.superview) [current mxDismissWithReason:@"replaced"];
    mxActiveDeleteBanner = nil;
    mxPreviewBanner = nil;
    mxBannerWindow.hidden = YES;
    mxBannerWindow = nil;
    UIView *old = [window viewWithTag:998877];
    if (old) [old removeFromSuperview];

    NSString *peerName = info[@"peerName"] ?: @"Telegram";
    NSString *text = info[@"text"] ?: @"";
    NSString *username = info[@"username"] ?: @"";

    MX_LOG_DEBUG(MxLogCatUI, "BannerRequested");
    UIVisualEffect *effect = useIsland ? nil : [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
    MxDeleteBannerView *banner = [[MxDeleteBannerView alloc] initWithEffect:effect];
    banner.tag = 998877;
    banner.testOperation = testOpId;
    banner.isPreview = isPreview;
    banner.previewToken = isPreview ? info[@"previewToken"] : nil;
    if (isPreview) mxPreviewBanner = banner;
    banner.peerId = peerId;
    banner.accountId = expectedAccount;
    banner.accountStateVersion = stateVersion;
    banner.chatTitle = [info[@"chatTitle"] isKindOfClass:NSString.class] ? info[@"chatTitle"] : peerName;
    banner.batchAuthor = [info[@"authorName"] isKindOfClass:NSString.class] ? info[@"authorName"] : @"";
    banner.messageIds = [NSMutableSet set];
    if (validMessage) [banner.messageIds addObject:messageId];
    banner.lastEventUptime = now;
    banner.username = username;
    banner.islandStyle = useIsland;
    UIUserInterfaceStyle style = mxResolveClientInterfaceStyle(mxTopViewController());
    if (style == UIUserInterfaceStyleUnspecified) style = window.traitCollection.userInterfaceStyle;
    banner.overrideUserInterfaceStyle = style;
    banner.layer.masksToBounds = YES;
    banner.layer.zPosition = 99998;
    banner.layer.cornerCurve = kCACornerCurveContinuous;

    CGFloat topInset = window.safeAreaInsets.top;
    BOOL hasDynamicIsland = (topInset >= 54.0);
    CGFloat maxW = MIN(window.bounds.size.width - (useIsland ? 20.0 : 24.0), 420.0);
    CGFloat bannerX = (window.bounds.size.width - maxW) / 2.0;

    UIImageView *iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"trash.circle.fill"]];
    iconView.tintColor = [UIColor systemRedColor];
    iconView.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *titleLbl = [[UILabel alloc] init];
    titleLbl.text = [NSString stringWithFormat:@"%@ · %@", peerName,
                     MxHookTxt(@"удалено", @"deleted")];
    titleLbl.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    titleLbl.lineBreakMode = NSLineBreakByTruncatingTail;

    UILabel *bodyLbl = [[UILabel alloc] init];
    bodyLbl.text = text;
    bodyLbl.font = [UIFont systemFontOfSize:13.0];
    bodyLbl.numberOfLines = 2;
    banner.titleLabel = titleLbl;
    banner.bodyLabel = bodyLbl;
    BOOL showCloseBtn = duration <= 0.0;
    CGFloat rightPad = showCloseBtn ? 54.0 : 16.0;
    CGFloat textMaxW = maxW - 56.0 - rightPad;

    CGSize bodySize = [bodyLbl sizeThatFits:CGSizeMake(textMaxW, 40)];
    CGFloat bodyH = isPreview ? MAX(16.0, MIN(36.0, bodySize.height)) : 36.0;

    CGFloat bannerH = MAX(useIsland ? 62.0 : 56.0, (useIsland ? 44.0 : 38.0) + bodyH);
    if (useIsland) {
        BOOL light = style == UIUserInterfaceStyleLight;
        banner.backgroundColor = light ? UIColor.systemBackgroundColor : UIColor.blackColor;
        banner.layer.borderWidth = 0.75;
        banner.layer.borderColor = [UIColor colorWithWhite:light ? 0.0 : 1.0 alpha:0.16].CGColor;
        banner.layer.cornerRadius = 24.0;
        iconView.frame = CGRectMake(16, (bannerH - 30.0) * 0.5, 30, 30);
        titleLbl.textColor = light ? UIColor.labelColor : UIColor.whiteColor;
        titleLbl.frame = CGRectMake(56, 12, textMaxW, 18);
        bodyLbl.textColor = light ? UIColor.secondaryLabelColor : [UIColor colorWithWhite:0.78 alpha:1.0];
        bodyLbl.frame = CGRectMake(56, 32, textMaxW, bodyH);
        [banner.contentView addSubview:iconView];
        [banner.contentView addSubview:titleLbl];
        [banner.contentView addSubview:bodyLbl];

        // Position strictly BELOW the status bar / hardware Dynamic Island cutout so
        // time, battery, and text are never occluded.
        CGFloat safeTop = topInset + 4.0;
        CGRect expanded = CGRectMake(bannerX, safeTop, maxW, bannerH);
        CGFloat pillW = 126.0, pillH = 34.0;
        CGRect collapsed = CGRectMake((window.bounds.size.width - pillW) * 0.5,
                                      hasDynamicIsland ? (topInset - 14.0) : (topInset - 8.0),
                                      pillW,
                                      pillH);
        banner.collapsedFrame = collapsed;
        banner.expandedFrame = expanded;
        banner.frame = collapsed;
        banner.layer.cornerRadius = pillH * 0.5;
        banner.contentView.alpha = 0.0;
        banner.alpha = 0.0;
    } else {
        banner.layer.cornerRadius = 16;
        banner.layer.borderWidth = 0.5;
        banner.layer.borderColor = [UIColor colorWithWhite:0.5 alpha:0.25].CGColor;
        iconView.frame = CGRectMake(16, 14, 28, 28);
        titleLbl.textColor = [UIColor labelColor];
        titleLbl.frame = CGRectMake(52, 10, textMaxW + 4.0, 18);
        bodyLbl.textColor = [UIColor secondaryLabelColor];
        bodyLbl.frame = CGRectMake(52, 30, textMaxW + 4.0, bodyH);
        UIView *accentBar = [[UIView alloc] initWithFrame:CGRectMake(6, 10, 3.5, bannerH - 20)];
        accentBar.backgroundColor = [UIColor systemRedColor];
        accentBar.layer.cornerRadius = 1.75;
        [banner.contentView addSubview:accentBar];
        [banner.contentView addSubview:iconView];
        [banner.contentView addSubview:titleLbl];
        [banner.contentView addSubview:bodyLbl];
        banner.frame = CGRectMake(bannerX, topInset + 6.0, maxW, bannerH);
        banner.alpha = 0.0;
        banner.transform = CGAffineTransformMakeTranslation(0, -32);
    }

    if (banner) {
        banner.isAccessibilityElement = YES;
        banner.accessibilityTraits = UIAccessibilityTraitButton;
        banner.accessibilityLabel = titleLbl.text;
        banner.accessibilityValue = bodyLbl.text;
        banner.accessibilityHint = [MxLocalization localizedStringForKey:@"DELETE_BANNER_OPEN_JOURNAL"];
        banner.accessibilityCustomActions = @[
            [[UIAccessibilityCustomAction alloc] initWithName:MxHookTxt(@"Закрыть", @"Dismiss")
                target:banner selector:@selector(mxAccessibilityDismiss:)]
        ];
    }

    if (showCloseBtn) {
        UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImageSymbolConfiguration *xCfg = [UIImageSymbolConfiguration configurationWithPointSize:12.0 weight:UIImageSymbolWeightBold];
        [closeBtn setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:xCfg] forState:UIControlStateNormal];
        closeBtn.tintColor = UIColor.secondaryLabelColor;
        closeBtn.frame = CGRectMake(maxW - 48.0, (bannerH - 44.0) * 0.5, 44.0, 44.0);
        closeBtn.accessibilityLabel = MxHookTxt(@"Закрыть баннер", @"Dismiss banner");
        UIView *circle = [[UIView alloc] initWithFrame:CGRectMake(9, 9, 26, 26)];
        circle.backgroundColor = useIsland ? [UIColor colorWithWhite:1.0 alpha:0.12] : [UIColor colorWithWhite:0.5 alpha:0.15];
        circle.layer.cornerRadius = 13;
        circle.userInteractionEnabled = NO;
        [closeBtn insertSubview:circle atIndex:0];
        [closeBtn addTarget:banner action:@selector(mxCloseTapped:) forControlEvents:UIControlEventTouchUpInside];
        [banner.contentView addSubview:closeBtn];
    }

    banner.userInteractionEnabled = YES;
    banner.contentView.userInteractionEnabled = YES;

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:banner action:@selector(mxTapped:)];
    tap.delegate = banner;
    [banner addGestureRecognizer:tap];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:banner action:@selector(mxHandlePan:)];
    pan.delegate = banner;
    pan.maximumNumberOfTouches = 1;
    [banner addGestureRecognizer:pan];

    [tap requireGestureRecognizerToFail:pan];

    if (showCloseBtn && window.windowScene) {
        MxBannerWindow *overlay = [[MxBannerWindow alloc] initWithWindowScene:window.windowScene];
        overlay.frame = window.frame;
        overlay.windowLevel = window.windowLevel + 1;
        overlay.backgroundColor = UIColor.clearColor;
        overlay.rootViewController = [[UIViewController alloc] init];
        overlay.rootViewController.view.backgroundColor = UIColor.clearColor;
        overlay.banner = banner;
        mxBannerWindow = overlay;
        window = overlay;
        overlay.hidden = NO;
    }
    mxSetOverlayHidden(banner, NO);
    [window addSubview:banner];
    if (banner.superview == window) {
        if (!isPreview) mxShownCount++;
        if (!isPreview) mxActiveDeleteBanner = banner;
        MX_LOG_DEBUG(MxLogCatUI, "BannerAttached");
        MX_LOG_DEBUG(MxLogCatUI, "BannerDisplayed");
        MX_LOG_DEBUG(MxLogCatUI, "Delete banner displayed");
        if (isDeferred) {
            MX_LOG_DEBUG(MxLogCatUI, "DeferredBannerDisplayed");
        }
        if (testOpId) {
            MxTestRecorderRecordEvent("banner_attached", "confirmed", testOpId.UTF8String, @{
                @"attached": @YES,
                @"windowVisible": @(!window.hidden && window.alpha > 0.01),
            });
        }
    } else {
        if (mxBannerWindow.banner == banner) {
            mxBannerWindow.hidden = YES;
            mxBannerWindow = nil;
        }
        MX_LOG_DEBUG(MxLogCatUI, "BannerFailed");
        if (testOpId) {
            MxTestRecorderRecordEvent("banner_attached", "error", testOpId.UTF8String, @{
                @"attached": @NO,
                @"reason": @"superview_mismatch",
            });
        }
        return;
    }

    if (UIAccessibilityIsReduceMotionEnabled()) {
        if (useIsland) {
            banner.frame = banner.expandedFrame;
            banner.layer.cornerRadius = 24.0;
            banner.contentView.alpha = 1.0;
        }
        banner.alpha = 1.0;
        banner.transform = CGAffineTransformIdentity;
    } else if (useIsland) {
        [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.6 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{
            banner.frame = banner.expandedFrame;
            banner.layer.cornerRadius = 24.0;
            banner.alpha = 1.0;
        } completion:nil];
        [UIView animateWithDuration:0.24 delay:0.10 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
            banner.contentView.alpha = 1.0;
        } completion:nil];
    } else {
        [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.5 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{
            banner.alpha = 1.0;
            banner.transform = CGAffineTransformIdentity;
        } completion:nil];
    }

    [banner mxScheduleTimeout:duration];
}

static void updateGhostExceptionButtonAppearance(UIButton *button, BOOL isException) {
    UIImage *icon = [UIImage systemImageNamed:isException ? @"eye.fill" : @"eye.slash.fill"];
    UIImageSymbolConfiguration *cfg =
        [UIImageSymbolConfiguration configurationWithPointSize:16
                                                        weight:UIImageSymbolWeightSemibold];
    if (cfg && icon) icon = [icon imageByApplyingSymbolConfiguration:cfg];
    [button setImage:icon forState:UIControlStateNormal];
    button.tintColor = isException ? [UIColor systemGreenColor] : [UIColor systemGrayColor];
    button.accessibilityLabel = MxHookTxt(@"Исключение невидимки", @"Ghost mode exception");
    button.accessibilityValue = isException ? MxHookTxt(@"Включено", @"On") : MxHookTxt(@"Выключено", @"Off");
    button.accessibilityHint = MxHookTxt(@"Нажмите, чтобы изменить исключение для этого пользователя", @"Tap to toggle the exception for this user");
}

@interface MxGhostExceptionButtonTarget : NSObject
+ (instancetype)shared;
@end

@implementation MxGhostExceptionButtonTarget

+ (instancetype)shared {
    static MxGhostExceptionButtonTarget *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [self new]; });
    return instance;
}

- (void)handleTap:(UIButton *)sender {
    MxHapticLight();
    NSNumber *peerId = objc_getAssociatedObject(sender, kMxGhostPeerIdKey);
    if (!peerId || peerId.longLongValue == 0) return;

    BOOL wasException = [MxGhostExceptions containsPeerId:peerId.longLongValue];

    if (wasException) {
        [MxGhostExceptions removePeerId:peerId.longLongValue];
        mxDiag("exception REMOVE peer=%{public}@", peerId);
        MxShowToast([MxLocalization localizedStringForKey:@"GHOST_EXCEPTION_REMOVED_TOAST"]);
    } else {
        // The name lookup is deliberately deferred to this point: it builds a
        // full description of the node, far too slow to do during layout.
        NSString *name = nil;
        NSString *username = nil;
        MxWeakBox *box = objc_getAssociatedObject(sender, kMxGhostNodeBoxKey);
        if (box.object) {
            @try {
                NSDictionary *info = [TLParser getPeerDisplayInfoFromNode:box.object];
                name = info[@"name"];
                username = info[@"username"];
            } @catch (NSException *e) {}
        }

        // Reflecting over the header node only works when the host hands the
        // tweak a peer object it can walk, which this fork does not — entries
        // ended up filed with no name and the list showed a bare numeric ID.
        // The same two fields came off the wire when the profile was opened.
        if (!name.length && !username.length) {
            @try {
                NSDictionary *cached = [TLParser cachedPeerInfoForId:peerId];
                name = cached[@"name"];
                username = cached[@"username"];
            } @catch (NSException *e) {}
        }

        [MxGhostExceptions addPeerId:peerId.longLongValue name:name username:username];
        mxDiag("exception ADD peer=%{public}@ name=%{public}@ username=%{public}@", peerId,
                 name ?: @"(none)", username ?: @"(none)");
        MxShowToast([MxLocalization localizedStringForKey:@"GHOST_EXCEPTION_ADDED_TOAST"]);
    }

    updateGhostExceptionButtonAppearance(sender, !wasException);

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc]
        initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic impactOccurred];
}

@end

static UIViewController *mxTopViewController(void) {
    UIWindow *win = mxActiveKeyWindow();
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) {
        vc = vc.presentedViewController;
    }
    return vc;
}

#include "MxPeerDetails.inc"

@interface MxPeerInfoButtonTarget : NSObject
+ (instancetype)shared;
@end

@implementation MxPeerInfoButtonTarget

+ (instancetype)shared {
    static MxPeerInfoButtonTarget *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [self new]; });
    return instance;
}

- (void)handleTap:(UIButton *)sender {
    uint64_t accountVersion = [TLParser accountStateVersion];
    int64_t accountId = [TLParser confirmedActiveAccountId];
    if (accountId <= 0) return;
    MxHapticLight();
    NSNumber *peerId = objc_getAssociatedObject(sender, kMxGhostPeerIdKey);
    if (!peerId || peerId.longLongValue == 0) return;

    NSDictionary *summary = [TLParser peerInfoSummaryForId:peerId];
    NSString *name = summary[@"name"];
    NSString *username = summary[@"username"];
    NSString *dcRegion = summary[@"dcRegion"];
    if (!name.length || !username.length || !dcRegion.length) {
        MxWeakBox *box = objc_getAssociatedObject(sender, kMxGhostNodeBoxKey);
        if (box.object) {
            @try {
                NSDictionary *info = [TLParser getPeerDisplayInfoFromNode:box.object];
                if (!name.length) name = info[@"name"];
                if (!username.length) username = info[@"username"];
                if (!dcRegion.length) dcRegion = info[@"dcRegion"];
            } @catch (NSException *e) {}
            if (!dcRegion.length) {
                @try {
                    NSNumber *dc = [TLParser findDcIdInObject:box.object forPeerId:peerId];
                    if (dc && dc.intValue > 0) {
                        dcRegion = [TLParser peerInfoSummaryForId:peerId][@"dcRegion"];
                    }
                } @catch (NSException *e) {}
            }
            // Fallback: inspect owning PeerInfoScreen VC (holds peerView/peers)
            if (!dcRegion.length && [box.object respondsToSelector:@selector(view)]) {
                @try {
                    UIView *v = [box.object performSelector:@selector(view)];
                    UIResponder *r = v.nextResponder;
                    int hops = 0;
                    while (r && hops < 10 && !dcRegion.length) {
                        if ([r isKindOfClass:[UIViewController class]]) {
                            NSNumber *dc = [TLParser findDcIdInObject:r forPeerId:peerId];
                            if (dc && dc.intValue > 0) {
                                dcRegion = [TLParser peerInfoSummaryForId:peerId][@"dcRegion"];
                                break;
                            }
                        }
                        r = r.nextResponder;
                        hops++;
                    }
                } @catch (NSException *e) {}
            }
        }
    }

    NSString *idStr = summary[@"id"] ?: [NSString stringWithFormat:@"%lld", peerId.longLongValue];
    NSString *regEst = summary[@"regEstimate"];

    NSMutableArray<NSArray *> *rows = [NSMutableArray arrayWithObject:
        @[@"number", UIColor.systemBlueColor, @"ID", idStr, idStr, @"PROFILE_ID_COPIED"]];
    if (username.length) {
        NSString *handle = [username hasPrefix:@"@"] ? username : [@"@" stringByAppendingString:username];
        [rows addObject:@[@"at", UIColor.systemTealColor, MxHookTxt(@"Имя пользователя", @"Username"), handle, handle, @"PROFILE_USERNAME_COPIED"]];
    }
    if (peerId.longLongValue > 0) {
        [rows addObject:@[@"calendar", UIColor.systemIndigoColor,
            MxHookTxt(@"Примерная регистрация", @"Estimated registration"),
            regEst.length ? regEst : MxHookTxt(@"Нет данных", @"Unknown"),
            regEst ?: @"", @"PROFILE_DATE_COPIED"]];
        [rows addObject:@[@"server.rack", UIColor.systemOrangeColor, MxHookTxt(@"Дата-центр", @"Data center"),
            dcRegion.length ? dcRegion : MxHookTxt(@"Не определён", @"Unknown")]];
    }

    UIViewController *presenter = mxTopViewController();
    if (!presenter) return;
    if ([TLParser confirmedActiveAccountId] != accountId || [TLParser accountStateVersion] != accountVersion) return;
    MXPeerDetailsController *details = [[MXPeerDetailsController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    details.title = name.length ? name : MxHookTxt(@"Профиль", @"Profile");
    details.details = rows;
    details.peerIdText = idStr;
    details.accountId = accountId;
    details.accountVersion = accountVersion;
    __weak MXPeerDetailsController *weakDetails = details;
    details.showChanges = ^{
        if ([TLParser confirmedActiveAccountId] != accountId || [TLParser accountStateVersion] != accountVersion) return;
        NSArray<NSDictionary *> *changes = [TLParser profileChangesForPeerId:peerId];
        NSMutableString *body = [NSMutableString string];
        if (changes.count == 0) {
            [body appendString:MxHookTxt(@"Для этого профиля изменений пока не записано.", @"No changes recorded for this profile yet.")];
        } else {
            static NSDateFormatter *df = nil;
            static dispatch_once_t dfOnce;
            dispatch_once(&dfOnce, ^{
                df = [[NSDateFormatter alloc] init];
                df.dateFormat = @"dd.MM.yy HH:mm:ss";
            });
            NSUInteger limit = MIN(changes.count, (NSUInteger)20);
            for (NSUInteger i = 0; i < limit; i++) {
                NSDictionary *entry = changes[i];
                NSDate *dt = [NSDate dateWithTimeIntervalSince1970:[entry[@"ts"] doubleValue]];
                [body appendFormat:@"[%@]\n%@\n\n", [df stringFromDate:dt], entry[@"detail"] ?: @""];
            }
        }
        UIAlertController *logAlert = [UIAlertController
            alertControllerWithTitle:MxHookTxt(@"Изменения профиля", @"Profile Changes")
                             message:body
                      preferredStyle:UIAlertControllerStyleAlert];
        [logAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        mxProtectMenuController(logAlert);
        [weakDetails presentViewController:logAlert animated:YES completion:nil];
    };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:details];
    navigation.modalPresentationStyle = UIModalPresentationPageSheet;
    mxApplyClientThemeToViewController(navigation, presenter);
    mxProtectMenuController(navigation);
    [presenter presentViewController:navigation animated:YES completion:nil];
}

@end

// Hops to the main thread: AsyncDisplayKit runs -layout off-main, and this adds
// a subview and reads its geometry.
// Reports each distinct (class, peerId) pair once, plus a one-shot structural
// dump of the first header node whose peer failed to resolve. Purely diagnostic
// — compiled out with MX_DIAG.
static void mxDiagProfileNode(NSString *cls, long long peerId, ASDisplayNode *node) {
#if MX_DIAG
    static NSMutableSet *seen = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ seen = [NSMutableSet new]; });

    NSString *key = [NSString stringWithFormat:@"%@|%lld", cls, peerId];
    BOOL isNew = NO;
    @synchronized(seen) {
        if (![seen containsObject:key]) {
            [seen addObject:key];
            isNew = YES;
        }
    }
    if (!isNew) return;

    mxDiag("profile-node cls=%{public}@ peerId=%lld", cls, peerId);

    // Only the header node is worth dumping, and only when its peer came back
    // empty — that dump is what says whether the peer is absent or just unread.
    static BOOL dumped = NO;
    if (!dumped && peerId == 0 && [cls containsString:@"Header"]) {
        dumped = YES;
        @try {
            mxDiag("header-dump %{public}@", [TLParser debugPeerCandidates:node]);
        } @catch (NSException *e) {
            mxDiag("header-dump failed: %{public}@", e);
        }
    }
#endif
}

static UIView *mxProfileRootContainer(UIView *headerView) {
    UIWindow *win = headerView.window ?: mxActiveKeyWindow();
    CGFloat minH = win ? (CGRectGetHeight(win.bounds) * 0.7) : 400.0;
    UIResponder *r = headerView.nextResponder;
    while (r) {
        NSString *cls = NSStringFromClass([r class]);
        if ([r isKindOfClass:[UINavigationController class]] ||
            [r isKindOfClass:[UITabBarController class]] ||
            [cls containsString:@"NavigationController"] ||
            [cls containsString:@"RootController"] ||
            [cls containsString:@"TabBar"]) {
            break;
        }
        if ([r isKindOfClass:[UIViewController class]]) {
            UIView *v = ((UIViewController *)r).view;
            if (v && ![v isKindOfClass:[UIScrollView class]] && CGRectGetHeight(v.bounds) >= minH) {
                return v;
            }
        }
        r = r.nextResponder;
    }
    return nil;
}

static const void *kMxScrolledHiddenKey = &kMxScrolledHiddenKey;
static const void *kMxGlassEffectSigKey = &kMxGlassEffectSigKey;
static const void *kMxNavRetryScheduledKey = &kMxNavRetryScheduledKey;

static BOOL mxIsGlassBackgroundView(UIView *view) {
    if (!view) return NO;
    const char *cname = class_getName([view class]);
    return (cname &&
            strstr(cname, "GlassBackgroundView") != NULL &&
            strstr(cname, "Container") == NULL);
}

static BOOL mxIsGlassEffectView(UIView *view) {
    if (!view || ![view isKindOfClass:[UIVisualEffectView class]]) return NO;
    UIVisualEffect *eff = ((UIVisualEffectView *)view).effect;
    if (!eff) return NO;
    Class glassCls = NSClassFromString(@"UIGlassEffect");
    return (glassCls && [eff isKindOfClass:glassCls]);
}

static UIVisualEffectView *mxFindGlassViewInSubtree(UIView *view, int depth, int maxDepth) {
    if (!view || depth > maxDepth) return nil;
    if (view.tag == kMxPeerInfoButtonTag || view.tag == kMxGhostExceptionButtonTag) return nil;
    if (mxIsGlassEffectView(view)) return (UIVisualEffectView *)view;
    for (UIView *sub in view.subviews) {
        UIVisualEffectView *found = mxFindGlassViewInSubtree(sub, depth + 1, maxDepth);
        if (found) return found;
    }
    return nil;
}

static UIVisualEffect *mxCreateGlassEffect(void) {
    Class glassCls = NSClassFromString(@"UIGlassEffect");
    if (glassCls) {
        // Exact match to Swiftgram/Telegram-iOS GlassBackgroundComponent.swift:
        // UIGlassEffect(style: .regular), no tintColor, isInteractive = false.
        // Prefer +effectWithStyle: (returns autoreleased object under ARC).
        id eff = nil;
        SEL classEffSel = NSSelectorFromString(@"effectWithStyle:");
        Method cm = class_getClassMethod(glassCls, classEffSel);
        if (cm) {
            eff = ((id (*)(id, SEL, NSInteger))method_getImplementation(cm))(glassCls, classEffSel, 0);
        }
        if (!eff) {
            eff = [[glassCls alloc] init];
        }
        if (eff) {
            SEL intSel = NSSelectorFromString(@"setInteractive:");
            Method sm = class_getInstanceMethod(glassCls, intSel);
            if (sm) {
                ((void (*)(id, SEL, BOOL))method_getImplementation(sm))(eff, intSel, NO);
            }
            return (UIVisualEffect *)eff;
        }
    }
    return nil;
}

static UIUserInterfaceStyle mxGlassOverrideStyle(UIVisualEffectView *refView) {
    UIView *v = refView;
    for (int i = 0; i < 32 && v; i++) {
        if (v.overrideUserInterfaceStyle != UIUserInterfaceStyleUnspecified) {
            return v.overrideUserInterfaceStyle;
        }
        v = v.superview;
    }
    if (refView && refView.traitCollection.userInterfaceStyle != UIUserInterfaceStyleUnspecified) {
        return refView.traitCollection.userInterfaceStyle;
    }
    return UIUserInterfaceStyleUnspecified;
}

static UIColor *mxTranslucentColor(UIColor *color) {
    if (!color) return nil;
    CGFloat a = 0.0;
    if ([color getRed:NULL green:NULL blue:NULL alpha:&a]) {
        if (a > 0.01 && a < 0.99) return color;
    } else if ([color getWhite:NULL alpha:&a]) {
        if (a > 0.01 && a < 0.99) return color;
    }
    return nil;
}

static UIColor *mxExtractGlassOverlayTint(UIVisualEffectView *refView, BOOL effectHasTint) {
    if (!refView || effectHasTint) return nil;
    UIColor *found = mxTranslucentColor(refView.backgroundColor);
    if (found) return found;
    found = mxTranslucentColor(refView.contentView.backgroundColor);
    if (found) return found;

    CGRect refBounds = refView.bounds;
    // Check sibling/contentView full-bounds tint overlays inside GlassBackgroundView.
    NSArray<UIView *> *parents = @[refView.contentView ?: refView, refView.superview ?: refView];
    for (UIView *parent in parents) {
        if (!parent) continue;
        for (UIView *sub in parent.subviews) {
            if (sub == refView || sub.hidden || sub.alpha <= 0.01) continue;
            if ([sub isKindOfClass:[UILabel class]] ||
                [sub isKindOfClass:[UIImageView class]] ||
                [sub isKindOfClass:[UIControl class]] ||
                [sub isKindOfClass:[UIVisualEffectView class]]) continue;
            if (fabs(CGRectGetWidth(sub.bounds) - CGRectGetWidth(refBounds)) <= 6.0 &&
                fabs(CGRectGetHeight(sub.bounds) - CGRectGetHeight(refBounds)) <= 6.0) {
                UIColor *subBg = mxTranslucentColor(sub.backgroundColor);
                if (subBg) {
                    CGFloat r = 0, g = 0, b = 0, a = 0;
                    if ([subBg getRed:&r green:&g blue:&b alpha:&a]) {
                        return [UIColor colorWithRed:r green:g blue:b alpha:a * sub.alpha];
                    }
                    return [subBg colorWithAlphaComponent:a * sub.alpha];
                }
            }
        }
    }

    UIView *p = refView.superview;
    for (int i = 0; i < 3 && p; i++) {
        found = mxTranslucentColor(p.backgroundColor);
        if (found) return found;
        if (mxIsGlassBackgroundView(p)) break;
        p = p.superview;
    }
    return nil;
}

static BOOL mxGlassEffectHasTint(UIVisualEffect *eff) {
    if (!eff) return NO;
    SEL tintGetSel = NSSelectorFromString(@"tintColor");
    if (![eff respondsToSelector:tintGetSel]) return NO;
    Method tm = class_getInstanceMethod([eff class], tintGetSel);
    if (!tm) return NO;
    UIColor *tc = ((id (*)(id, SEL))method_getImplementation(tm))(eff, tintGetSel);
    return (tc != nil);
}

static UIVisualEffect *mxCloneGlassEffectFrom(UIVisualEffectView *refView,
                                              UIUserInterfaceStyle effectiveStyle,
                                              UIColor *__autoreleasing *outOverlayTint,
                                              NSString **outSig) {
    Class glassCls = NSClassFromString(@"UIGlassEffect");
    BOOL hasTint = NO;
    UIVisualEffect *result = nil;
    NSString *tintDesc = @"nil";
    if (refView && glassCls && refView.effect && [refView.effect isKindOfClass:glassCls]) {
        id copied = nil;
        if ([refView.effect conformsToProtocol:@protocol(NSCopying)]) {
            copied = [refView.effect copy];
        }
        if (copied) {
            SEL intSel = NSSelectorFromString(@"setInteractive:");
            Method sm = class_getInstanceMethod(glassCls, intSel);
            if (sm) {
                ((void (*)(id, SEL, BOOL))method_getImplementation(sm))(copied, intSel, NO);
            }
            SEL tintGetSel = NSSelectorFromString(@"tintColor");
            if ([copied respondsToSelector:tintGetSel]) {
                Method tm = class_getInstanceMethod(glassCls, tintGetSel);
                if (tm) {
                    UIColor *tc = ((id (*)(id, SEL))method_getImplementation(tm))(copied, tintGetSel);
                    if (tc) {
                        hasTint = YES;
                        tintDesc = [tc description];
                    }
                }
            }
            result = (UIVisualEffect *)copied;
        }
    }
    if (!result) {
        result = mxCreateGlassEffect();
        hasTint = mxGlassEffectHasTint(result);
    }
    UIColor *overlayTint = mxExtractGlassOverlayTint(refView, hasTint);
    if (outOverlayTint) *outOverlayTint = overlayTint;
    if (outSig) {
        NSString *ovDesc = overlayTint ? [overlayTint description] : @"none";
        *outSig = [NSString stringWithFormat:@"ref:%@:ov:%@:st:%ld:cls:%@",
                   tintDesc, ovDesc, (long)effectiveStyle, refView ? @"match" : @"def"];
    }
    return result;
}

static void mxFindProfileNavPills(UIView *view,
                                  UIWindow *win,
                                  CGFloat topIn,
                                  CGFloat winW,
                                  int depth,
                                  CGRect *editLabelRect,
                                  UIVisualEffectView *__autoreleasing *editLabelGlass,
                                  BOOL *foundEditLabel,
                                  CGRect *rightGlassRect,
                                  UIVisualEffectView *__autoreleasing *rightGlassView,
                                  CGRect *backGlassRect,
                                  UIVisualEffectView *__autoreleasing *backGlassView) {
    if (!view || view.hidden || view.alpha < 0.05 || depth > 24) return;
    if (view.tag == kMxPeerInfoButtonTag || view.tag == kMxGhostExceptionButtonTag) return;

    if (!*foundEditLabel && [view isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)view).text;
        if (t && ([t isEqualToString:@"Изм."] || [t isEqualToString:@"Edit"])) {
            // Walk ALL matching ancestors so we get the outermost GlassBackgroundView /
            // UIVisualEffectView instead of stopping at a smaller inner text wrapper.
            CGRect bestAncestorRect = CGRectZero;
            UIVisualEffectView *bestGlass = nil;
            CGRect bestGlassRect = CGRectZero;
            UIView *p = view.superview;
            for (int up = 0; up < 8 && p; up++) {
                CGRect pr = [p convertRect:p.bounds toView:win];
                CGFloat pw = CGRectGetWidth(pr);
                CGFloat ph = CGRectGetHeight(pr);
                if (pw >= 48.0 && pw <= 125.0 &&
                    ph >= 30.0 && ph <= 58.0 &&
                    CGRectGetMinX(pr) > winW * 0.50 &&
                    CGRectGetMaxX(pr) <= winW + 4.0 &&
                    CGRectGetMinY(pr) >= topIn - 10.0 &&
                    CGRectGetMaxY(pr) <= topIn + 76.0) {
                    bestAncestorRect = pr;
                    UIVisualEffectView *gv = mxFindGlassViewInSubtree(p, 0, 4);
                    if (gv) {
                        CGRect gr = [gv convertRect:gv.bounds toView:win];
                        if (CGRectGetWidth(gr) >= 48.0 && CGRectGetWidth(gr) <= 125.0 &&
                            CGRectGetHeight(gr) >= 32.0 && CGRectGetHeight(gr) <= 58.0 &&
                            CGRectGetMaxX(gr) <= winW + 4.0) {
                            bestGlass = gv;
                            bestGlassRect = gr;
                        }
                    }
                }
                p = p.superview;
            }
            if (!CGRectIsEmpty(bestGlassRect)) {
                *editLabelRect = bestGlassRect;
                *editLabelGlass = bestGlass;
                *foundEditLabel = YES;
                return;
            }
            if (!CGRectIsEmpty(bestAncestorRect)) {
                *editLabelRect = bestAncestorRect;
                *editLabelGlass = bestGlass;
                *foundEditLabel = YES;
                return;
            }
        }
    }

    // Match Swiftgram's NavigationBarComponent pills directly via GlassBackgroundView
    // (works even when the text is an ImmediateTextNode/TextNode instead of UILabel,
    // or when the native UIGlassEffect is mid-transition) as well as pure UIKit glass views.
    BOOL isGlassBg = mxIsGlassBackgroundView(view);
    BOOL isGlassEff = !isGlassBg && mxIsGlassEffectView(view);
    if (isGlassBg || isGlassEff) {
        CGRect r = [view convertRect:view.bounds toView:win];
        CGFloat rw = CGRectGetWidth(r);
        CGFloat rh = CGRectGetHeight(r);
        if (rh >= 34.0 && rh <= 58.0 &&
            CGRectGetMinY(r) >= topIn - 10.0 && CGRectGetMaxY(r) <= topIn + 76.0) {
            UIVisualEffectView *gv = isGlassEff ? (UIVisualEffectView *)view : mxFindGlassViewInSubtree(view, 0, 4);
            if (!*foundEditLabel && rw >= 38.0 && rw <= 140.0 &&
                CGRectGetMinX(r) > winW * 0.55 && CGRectGetMaxX(r) <= winW + 4.0) {
                if (CGRectIsEmpty(*rightGlassRect) ||
                    CGRectGetMaxY(r) > CGRectGetMaxY(*rightGlassRect) + 1.0 ||
                    (fabs(CGRectGetMaxY(r) - CGRectGetMaxY(*rightGlassRect)) <= 1.0 &&
                     rw > CGRectGetWidth(*rightGlassRect))) {
                    *rightGlassRect = r;
                    if (gv) *rightGlassView = gv;
                }
            } else if (rw >= 36.0 && rw <= 84.0 &&
                       CGRectGetMinX(r) >= -4.0 && CGRectGetMinX(r) < winW * 0.25) {
                if (CGRectIsEmpty(*backGlassRect) ||
                    CGRectGetMinX(r) < CGRectGetMinX(*backGlassRect)) {
                    *backGlassRect = r;
                    if (gv) *backGlassView = gv;
                }
            }
            if (isGlassBg) return;
        }
    }

    for (UIView *sub in view.subviews) {
        mxFindProfileNavPills(sub, win, topIn, winW, depth + 1,
                              editLabelRect, editLabelGlass, foundEditLabel,
                              rightGlassRect, rightGlassView,
                              backGlassRect, backGlassView);
    }
}

static void mxApplyCapsuleCorner(UIView *view, CGFloat height) {
    Class cfgCls = NSClassFromString(@"UICornerConfiguration");
    SEL capSel = NSSelectorFromString(@"capsuleConfiguration");
    SEL setCfgSel = NSSelectorFromString(@"setCornerConfiguration:");
    if (cfgCls && [view respondsToSelector:setCfgSel]) {
        Method cm = class_getClassMethod(cfgCls, capSel);
        if (cm) {
            id capCfg = ((id (*)(id, SEL))method_getImplementation(cm))(cfgCls, capSel);
            Method sm = class_getInstanceMethod([view class], setCfgSel);
            if (capCfg && sm) {
                ((void (*)(id, SEL, id))method_getImplementation(sm))(view, setCfgSel, capCfg);
                view.clipsToBounds = NO;
                return;
            }
        }
    }
    view.layer.cornerRadius = height / 2.0;
    view.clipsToBounds = YES;
}

static void injectGhostExceptionButton(ASDisplayNode *headerNode, long long peerId) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            injectGhostExceptionButton(headerNode, peerId);
        });
        return;
    }

    @try {
        UIView *headerView = headerNode.view;
        if (!headerView) return;
        UIView *container = mxProfileRootContainer(headerView);
        if (!container) return;

        UIButton *staleEye = (UIButton *)[headerView viewWithTag:kMxGhostExceptionButtonTag];
        if (staleEye && staleEye.superview != container) [staleEye removeFromSuperview];
        UIButton *staleInfo = (UIButton *)[headerView viewWithTag:kMxPeerInfoButtonTag];
        if (staleInfo && staleInfo.superview != container) [staleInfo removeFromSuperview];

        UIButton *existing = (UIButton *)[container viewWithTag:kMxGhostExceptionButtonTag];
        UIButton *existingInfo = (UIButton *)[container viewWithTag:kMxPeerInfoButtonTag];

        BOOL hideAll = mxHideAllOverlaysEnabled();
        BOOL hideGhostBtn = hideAll || [[NSUserDefaults standardUserDefaults] boolForKey:kHideProfileGhostButton];
        BOOL hideInfoBtn = hideAll || [[NSUserDefaults standardUserDefaults] boolForKey:kHideProfileIdBadge];
        if (hideGhostBtn && existing) {
            [existing removeFromSuperview];
            existing = nil;
        }
        if (hideInfoBtn && existingInfo) {
            [existingInfo removeFromSuperview];
            existingInfo = nil;
        }
        if (hideGhostBtn && hideInfoBtn) return;

        // Users only — GhostExceptions.h explains why groups and channels are
        // out of scope. Your own profile gets nothing either.
        BOOL isOwnProfile = NO;
        if (peerId > 0) {
            NSNumber *currentUserId = [TLParser getCurrentUserId];
            if (!currentUserId || currentUserId.longLongValue == 0) {
                long long savedId = atomic_load(&sMxLastKnownUserId);
                if (savedId > 0) currentUserId = @(savedId);
            }
            isOwnProfile = (currentUserId != nil && currentUserId.longLongValue == peerId);
            mxDiag("ghost-button peer=%lld me=%lld own=%d",
                     peerId, currentUserId ? currentUserId.longLongValue : -1, isOwnProfile);
        }
        if (!isOwnProfile && [headerNode respondsToSelector:@selector(peer)] && [headerNode performSelector:@selector(peer)] == nil) {
            isOwnProfile = YES;
        }
        if (!isOwnProfile) {
            UIResponder *pr = container.nextResponder;
            while (pr) {
                NSString *pcls = NSStringFromClass([pr class]);
                if ([pcls containsString:@"NavigationController"]) break;
                if ([pcls containsString:@"RootController"] || [pcls containsString:@"TabBar"]) {
                    isOwnProfile = YES;
                    break;
                }
                pr = pr.nextResponder;
            }
        }

        CGFloat buttonW = 44.0;
        CGFloat buttonH = 44.0;
        CGFloat topStart = 4.0;
        const CGFloat rowGap = 8.0;
        CGFloat rightMargin = 16.0;
        UIVisualEffectView *refGlassView = nil;
        UIWindow *window = headerView.window ?: mxActiveKeyWindow();
        if (window) {
            CGRect editLabelRect = CGRectZero;
            UIVisualEffectView *editLabelGlass = nil;
            BOOL foundEditLabel = NO;
            CGRect rightGlassRect = CGRectZero;
            UIVisualEffectView *rightGlassView = nil;
            CGRect backGlassRect = CGRectZero;
            UIVisualEffectView *backGlassView = nil;

            CGFloat topIn = window.safeAreaInsets.top;
            CGFloat winW = CGRectGetWidth(window.bounds);
            mxFindProfileNavPills(container, window, topIn, winW, 0,
                                  &editLabelRect, &editLabelGlass, &foundEditLabel,
                                  &rightGlassRect, &rightGlassView,
                                  &backGlassRect, &backGlassView);
            if (!foundEditLabel && CGRectIsEmpty(rightGlassRect)) {
                mxFindProfileNavPills(window, window, topIn, winW, 0,
                                      &editLabelRect, &editLabelGlass, &foundEditLabel,
                                      &rightGlassRect, &rightGlassView,
                                      &backGlassRect, &backGlassView);
            }

            CGRect topRightRect = !CGRectIsEmpty(editLabelRect) ? editLabelRect : rightGlassRect;
            UIVisualEffectView *topRightGlass = !CGRectIsEmpty(editLabelRect) ? editLabelGlass : rightGlassView;
            if (!CGRectIsEmpty(topRightRect)) {
                // Contact / admin profile with "Edit"/"Изм." (or another top-right glass pill):
                // match exact outer pill size, right edge, and glass tint, stacked directly below.
                buttonW = CGRectGetWidth(topRightRect);
                buttonH = CGRectGetHeight(topRightRect);
                rightMargin = MAX(4.0, winW - CGRectGetMaxX(topRightRect));
                topStart = (CGRectGetMaxY(topRightRect) - topIn) + rowGap;
                refGlassView = topRightGlass ?: backGlassView;
            } else if (!CGRectIsEmpty(backGlassRect)) {
                // Non-contact profile (no right-side pill): move up to align with the "<" back button.
                buttonH = CGRectGetHeight(backGlassRect);
                buttonW = buttonH;
                rightMargin = MAX(8.0, CGRectGetMinX(backGlassRect));
                topStart = CGRectGetMinY(backGlassRect) - topIn;
                refGlassView = backGlassView;
                if (!objc_getAssociatedObject(container, kMxNavRetryScheduledKey)) {
                    objc_setAssociatedObject(container, kMxNavRetryScheduledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    __weak ASDisplayNode *weakHeader = headerNode;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        ASDisplayNode *strongHeader = weakHeader;
                        if (strongHeader && strongHeader.view.window) {
                            injectGhostExceptionButton(strongHeader, peerId);
                        }
                    });
                }
            }
        }
        BOOL hideOnScroll = NO;
        NSNumber *scrollHidden = objc_getAssociatedObject(container, kMxScrolledHiddenKey);
        if (scrollHidden && scrollHidden.boolValue) {
            hideOnScroll = YES;
        } else if (window) {
            CGRect hdrWin = [headerView convertRect:headerView.bounds toView:window];
            hideOnScroll = (CGRectGetMaxY(hdrWin) < window.safeAreaInsets.top + 135.0);
        }

        void (^applyGlassPill)(UIButton *) = ^(UIButton *btn) {
            btn.clipsToBounds = NO;
            UIUserInterfaceStyle ovStyle = mxGlassOverrideStyle(refGlassView);
            NSString *sig = nil;
            UIColor *overlayTint = nil;
            UIVisualEffect *glass = mxCloneGlassEffectFrom(refGlassView, ovStyle, &overlayTint, &sig);

            // Prevent layer accumulation on repeated profile opens: keep at most one backdrop (887766)
            // and at most one tint overlay (887767).
            UIView *oldBlur = nil;
            UIView *oldTint = nil;
            for (UIView *sub in [btn.subviews copy]) {
                if (sub.tag == 887766) {
                    if (!oldBlur) {
                        oldBlur = sub;
                    } else {
                        [sub removeFromSuperview];
                    }
                } else if (sub.tag == 887767) {
                    if (!oldTint) {
                        oldTint = sub;
                    } else {
                        [sub removeFromSuperview];
                    }
                }
            }

            if (oldBlur) {
                BOOL typeMatches = (glass != nil)
                    ? [oldBlur isKindOfClass:[UIVisualEffectView class]]
                    : ![oldBlur isKindOfClass:[UIVisualEffectView class]];
                if (!typeMatches) {
                    [oldBlur removeFromSuperview];
                    oldBlur = nil;
                }
            }

            UIView *backdrop = oldBlur;
            if (backdrop) {
                backdrop.frame = CGRectMake(0, 0, buttonW, buttonH);
                backdrop.overrideUserInterfaceStyle = ovStyle;
                if ([backdrop isKindOfClass:[UIVisualEffectView class]] && glass) {
                    NSString *prevSig = objc_getAssociatedObject(backdrop, kMxGlassEffectSigKey);
                    if (!prevSig || ![prevSig isEqualToString:sig]) {
                        ((UIVisualEffectView *)backdrop).effect = glass;
                        objc_setAssociatedObject(backdrop, kMxGlassEffectSigKey, sig, OBJC_ASSOCIATION_COPY_NONATOMIC);
                    }
                }
                mxApplyCapsuleCorner(backdrop, buttonH);
            } else if (glass) {
                UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:glass];
                blur.tag = 887766;
                blur.frame = CGRectMake(0, 0, buttonW, buttonH);
                blur.userInteractionEnabled = NO;
                blur.overrideUserInterfaceStyle = ovStyle;
                objc_setAssociatedObject(blur, kMxGlassEffectSigKey, sig, OBJC_ASSOCIATION_COPY_NONATOMIC);
                mxApplyCapsuleCorner(blur, buttonH);
                [btn insertSubview:blur atIndex:0];
                [btn sendSubviewToBack:blur];
                backdrop = blur;
            } else {
                UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, buttonW, buttonH)];
                pill.tag = 887766;
                pill.userInteractionEnabled = NO;
                pill.overrideUserInterfaceStyle = ovStyle;
                pill.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
                    return (tc.userInterfaceStyle == UIUserInterfaceStyleDark)
                        ? [UIColor colorWithWhite:1.0 alpha:0.12]
                        : [UIColor colorWithWhite:0.0 alpha:0.06];
                }];
                pill.layer.cornerRadius = buttonH / 2.0;
                pill.clipsToBounds = YES;
                pill.layer.borderWidth = 0.5;
                pill.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.24].CGColor;
                [btn insertSubview:pill atIndex:0];
                [btn sendSubviewToBack:pill];
                backdrop = pill;
            }

            if (glass && overlayTint) {
                UIView *tintView = oldTint;
                if (!tintView) {
                    tintView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, buttonW, buttonH)];
                    tintView.tag = 887767;
                    tintView.userInteractionEnabled = NO;
                    [btn insertSubview:tintView aboveSubview:backdrop];
                } else {
                    tintView.frame = CGRectMake(0, 0, buttonW, buttonH);
                }
                tintView.backgroundColor = overlayTint;
                tintView.overrideUserInterfaceStyle = ovStyle;
                mxApplyCapsuleCorner(tintView, buttonH);
            } else if (oldTint) {
                [oldTint removeFromSuperview];
            }

            if (btn.imageView) [btn bringSubviewToFront:btn.imageView];
        };

        // Peer Info (#) button on TOP, matching Telegram's "Edit" pill size
        BOOL showInfoBtn = (peerId != 0) && atomic_load(&sMxShowPeerInfo) && !hideInfoBtn;
        if (!showInfoBtn) {
            if (existingInfo) [existingInfo removeFromSuperview];
        } else {
            UIButton *infoBtn = existingInfo;
            if (!infoBtn) {
                infoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
                infoBtn.tag = kMxPeerInfoButtonTag;
                infoBtn.layer.zPosition = 9999;
                infoBtn.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                                           UIViewAutoresizingFlexibleBottomMargin;
                UIImage *icon = [UIImage systemImageNamed:@"number"];
                UIImageSymbolConfiguration *cfg =
                    [UIImageSymbolConfiguration configurationWithPointSize:15
                                                                    weight:UIImageSymbolWeightSemibold];
                if (cfg && icon) icon = [icon imageByApplyingSymbolConfiguration:cfg];
                [infoBtn setImage:icon forState:UIControlStateNormal];
                infoBtn.tintColor = [UIColor systemBlueColor];
                infoBtn.accessibilityLabel = MxHookTxt(@"Информация о пользователе", @"User information");
                infoBtn.accessibilityHint = MxHookTxt(@"Показать ID и год регистрации", @"Show ID and registration year");
                [infoBtn addTarget:[MxPeerInfoButtonTarget shared]
                            action:@selector(handleTap:)
                  forControlEvents:UIControlEventTouchUpInside];
                mxSetOverlayHidden(infoBtn, NO);
                [container addSubview:infoBtn];
                if (infoBtn.superview == container) mxInfoButtons++;
            }
            applyGlassPill(infoBtn);
            if (infoBtn.imageView) [infoBtn bringSubviewToFront:infoBtn.imageView];

            objc_setAssociatedObject(infoBtn, kMxGhostPeerIdKey, @(peerId),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            MxWeakBox *box = [MxWeakBox new];
            box.object = headerNode;
            objc_setAssociatedObject(infoBtn, kMxGhostNodeBoxKey, box,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);

            if (window) {
                CGPoint desired = CGPointMake(
                    CGRectGetWidth(window.bounds) - buttonW - rightMargin,
                    window.safeAreaInsets.top + topStart);
                CGPoint local = [container convertPoint:desired fromView:nil];
                infoBtn.transform = CGAffineTransformIdentity;
                infoBtn.frame = CGRectMake(local.x, local.y, buttonW, buttonH);
                infoBtn.alpha = hideOnScroll ? 0.0 : 1.0;
                infoBtn.transform = hideOnScroll ? CGAffineTransformMakeScale(0.88, 0.88) : CGAffineTransformIdentity;
                infoBtn.userInteractionEnabled = !hideOnScroll;
                mxSetOverlayHidden(infoBtn, NO);
            } else {
                CGFloat topInset = container.safeAreaInsets.top > 0 ? container.safeAreaInsets.top : 44.0;
                infoBtn.frame = CGRectMake(CGRectGetWidth(container.bounds) - buttonW - rightMargin,
                                           topInset + topStart,
                                           buttonW, buttonH);
                infoBtn.alpha = 1.0;
                infoBtn.transform = CGAffineTransformIdentity;
                infoBtn.userInteractionEnabled = YES;
                mxSetOverlayHidden(infoBtn, NO);
            }
            [container bringSubviewToFront:infoBtn];
        }

        // Ghost Eye button BELOW # (or at topStart if # is disabled)
        BOOL showEye = (peerId > 0 && !isOwnProfile) && !hideGhostBtn;
        if (!showEye) {
            if (existing) [existing removeFromSuperview];
        } else {
            BOOL isException = [MxGhostExceptions containsPeerId:peerId];

            UIButton *button = existing;
            if (!button) {
                button = [UIButton buttonWithType:UIButtonTypeSystem];
                button.tag = kMxGhostExceptionButtonTag;
                button.layer.zPosition = 9999;
                button.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                                          UIViewAutoresizingFlexibleBottomMargin;
                [button addTarget:[MxGhostExceptionButtonTarget shared]
                           action:@selector(handleTap:)
                 forControlEvents:UIControlEventTouchUpInside];
                mxSetOverlayHidden(button, NO);
                [container addSubview:button];
            }
            applyGlassPill(button);

            objc_setAssociatedObject(button, kMxGhostPeerIdKey, @(peerId),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);

            MxWeakBox *box = [MxWeakBox new];
            box.object = headerNode;
            objc_setAssociatedObject(button, kMxGhostNodeBoxKey, box,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);

            CGFloat eyeTop = topStart + (showInfoBtn ? (buttonH + rowGap) : 0.0);
            if (window) {
                CGPoint desired = CGPointMake(
                    CGRectGetWidth(window.bounds) - buttonW - rightMargin,
                    window.safeAreaInsets.top + eyeTop);
                CGPoint local = [container convertPoint:desired fromView:nil];
                button.transform = CGAffineTransformIdentity;
                button.frame = CGRectMake(local.x, local.y, buttonW, buttonH);
                button.alpha = hideOnScroll ? 0.0 : 1.0;
                button.transform = hideOnScroll ? CGAffineTransformMakeScale(0.88, 0.88) : CGAffineTransformIdentity;
                button.userInteractionEnabled = !hideOnScroll;
                mxSetOverlayHidden(button, NO);
            } else {
                CGFloat topInset = container.safeAreaInsets.top > 0 ? container.safeAreaInsets.top : 44.0;
                button.frame = CGRectMake(CGRectGetWidth(container.bounds) - buttonW - rightMargin,
                                          topInset + eyeTop,
                                          buttonW, buttonH);
                button.alpha = 1.0;
                button.transform = CGAffineTransformIdentity;
                button.userInteractionEnabled = YES;
                mxSetOverlayHidden(button, NO);
            }
            updateGhostExceptionButtonAppearance(button, isException);
            if (button.imageView) [button bringSubviewToFront:button.imageView];
            [container bringSubviewToFront:button];
        }
    } @catch (NSException *e) {}
}

static NSHashTable *activeMessageNodes = nil;

static void mxTrackMessageNode(ASDisplayNode *node) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        activeMessageNodes = [NSHashTable weakObjectsHashTable];
    });
    @synchronized (activeMessageNodes) {
        [activeMessageNodes addObject:node];
    }
}

// A journal entry or a deletion marker alone does not prove that the chat still has the message.
UIView *MxVisibleJournalMessage(int64_t account, int64_t peer, int32_t messageId, BOOL deleted) {
    if (account <= 0 || account != [TLParser confirmedActiveAccountId] || !peer || messageId <= 0) return nil;
    if (deleted && (![TLParser isDeleted:@(messageId) peer:@(peer)] ||
                    ![TLParser shouldKeepDeletedId:messageId peer:peer])) return nil;
    NSHashTable *nodes;
    @synchronized (activeMessageNodes) {
        nodes = [activeMessageNodes copy];
    }
    for (ASDisplayNode *node in nodes) {
        UIView *view = node.view;
        if (!view.window || view.hidden || view.window.hidden || !CGRectIntersectsRect(
                view.window.bounds, [view convertRect:view.bounds toView:view.window])) continue;
        if ([[TLParser getMessageIdFromNode:node] intValue] == messageId &&
            [[TLParser getMessagePeerKeyFromNode:node] longLongValue] == peer) return view;
    }
    return nil;
}

void MxHighlightJournalMessage(int64_t account, int64_t peer, int32_t messageId, BOOL deleted) {
    UIView *view = MxVisibleJournalMessage(account, peer, messageId, deleted);
    if (!view) {
        MxShowToast(MxHookTxt(@"Сообщение не найдено на экране чата", @"Message not visible in chat"));
        return;
    }
    UIView *highlight = [[UIView alloc] initWithFrame:view.bounds];
    highlight.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.22];
    highlight.userInteractionEnabled = NO;
    highlight.layer.cornerRadius = 12;
    mxSetOverlayHidden(highlight, NO);
    [view addSubview:highlight];
    [UIView animateWithDuration:0.45 delay:0.5 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        highlight.alpha = 0;
    } completion:^(__unused BOOL finished) {
        [highlight removeFromSuperview];
    }];
}

// Diagnostic-only cold-delete chat state probe. Records whether a journal
// entry still has a node in the active list, whether that node is visible,
// and whether the trash marker (tag 8898) is attached. Never records text.
static NSMutableDictionary<NSString *, NSString *> *sMxTraceChatLast = nil;
static NSString *sMxTraceChatOpenKey = nil;

static void mxTraceChatOpen(int64_t account, int64_t peer, NSUInteger journalCount) {
    if (!MxTestRecorderIsActive() || account <= 0 || peer == 0) return;
    NSString *key = [NSString stringWithFormat:@"%lld|%lld|%lu", (long long)account, (long long)peer, (unsigned long)journalCount];
    if ([sMxTraceChatOpenKey isEqualToString:key]) return;
    sMxTraceChatOpenKey = [key copy];
    MxTestRecorderRecordEvent("chat_open", "observed", NULL,
                              @{@"source": @"ui", @"journal": @(journalCount)});
}

static void mxTraceChatRecord(int64_t account, int64_t peer, int32_t msgId,
                              NSString *stage, NSString *nodeState, NSString *markerState) {
    if (!MxTestRecorderIsActive() || account <= 0 || peer == 0 || msgId <= 0) return;
    NSString *op = MxTestRecorderRegisterMessage(account, peer, msgId, NULL);
    if (!op.length) return;
    NSString *state = [NSString stringWithFormat:@"%@|%@", nodeState, markerState];
    static NSObject *traceLock = nil;
    static dispatch_once_t traceOnce;
    dispatch_once(&traceOnce, ^{ traceLock = [NSObject new]; });
    @synchronized(traceLock) {
        if (!sMxTraceChatLast) sMxTraceChatLast = [NSMutableDictionary dictionary];
        NSString *key = [NSString stringWithFormat:@"%@|%@", op, stage ?: @"chat_state"];
        NSString *prev = sMxTraceChatLast[key];
        if ([prev isEqualToString:state]) return;
        sMxTraceChatLast[key] = state;
    }
    MxTestRecorderTraceChat(op.UTF8String, stage.UTF8String, nodeState.UTF8String, markerState.UTF8String, 1);
}

static void mxTraceChatStateForChat(int64_t account, int64_t peer, NSArray *items) {
    if (!MxTestRecorderIsActive() || account <= 0 || peer == 0 || !items.count) return;
    for (NSDictionary *item in items) {
        int32_t msgId = [item[@"id"] intValue];
        if (msgId <= 0) continue;
        BOOL found = NO, visible = NO, marker = NO;
        if (activeMessageNodes) {
            @synchronized(activeMessageNodes) {
                for (ASDisplayNode *node in activeMessageNodes) {
                    NSNumber *mid = [TLParser getMessageIdFromNode:node];
                    NSNumber *mp = [TLParser getMessagePeerKeyFromNode:node];
                    if (mid.intValue != msgId || mp.longLongValue != peer) continue;
                    found = YES;
                    UIView *v = node.view;
                    if (v && v.window && !v.hidden && !v.window.hidden) visible = YES;
                    for (UIView *sub in v.subviews) {
                        if (sub.tag == 8898 && !sub.hidden) { marker = YES; break; }
                    }
                    if (visible && marker) break;
                }
            }
        }
        NSString *nodeState = !found ? @"absent" : (visible ? @"visible" : @"offscreen");
        NSString *markerState = !found ? @"absent" : (marker ? @"shown" : @"absent");
        mxTraceChatRecord(account, peer, msgId, @"chat_state", nodeState, markerState);
    }
}

static void mxTraceMarkerForNode(ASDisplayNode *node, BOOL isDeletedMsg) {
    if (!isDeletedMsg || !MxTestRecorderIsActive() || !node) return;
    int64_t account = [TLParser confirmedActiveAccountId];
    NSNumber *msgId = [TLParser getMessageIdFromNode:node];
    NSNumber *peer = [TLParser getMessagePeerKeyFromNode:node];
    if (account <= 0 || !msgId || !peer) return;
    BOOL visible = NO, marker = NO;
    UIView *v = node.view;
    if (v && v.window && !v.hidden && !v.window.hidden) visible = YES;
    for (UIView *sub in v.subviews) {
        if (sub.tag == 8898 && !sub.hidden) { marker = YES; break; }
    }
    mxTraceChatRecord(account, peer.longLongValue, msgId.intValue, @"chat_marker",
                      visible ? @"visible" : @"offscreen", marker ? @"shown" : @"absent");
}

static void mxRenderMessageStatus(ASDisplayNode *node, BOOL isDeletedMsg, BOOL isSelfDestructMsg) {
    if (isDeletedMsg || isSelfDestructMsg) {
        UIImageView *statusIcon = nil;
        for (UIView *v in node.view.subviews) {
            if (v.tag == 8898) {
                statusIcon = (UIImageView *)v;
                break;
            }
        }

        BOOL isNewlyCreated = NO;
        if (!statusIcon) {
            statusIcon = [[UIImageView alloc] init];
            statusIcon.tag = 8898;
            mxSetOverlayHidden(statusIcon, NO);
            [node.view addSubview:statusIcon];
            isNewlyCreated = YES;
        }

        if (isDeletedMsg) {
            statusIcon.image = [UIImage systemImageNamed:@"trash.fill"];
            statusIcon.tintColor = [UIColor systemRedColor];
        } else {
            statusIcon.image = [UIImage systemImageNamed:@"timer"];
            statusIcon.tintColor = [UIColor systemOrangeColor];
        }

        ASDisplayNode *statusNode = findNodeByClassNamePrefix(node, @"ChatMessageDateAndStatusNode");
        if (statusNode && statusNode.view) {
            CGRect statusFrame = [node.view convertRect:statusNode.view.bounds fromView:statusNode.view];
            statusIcon.frame = CGRectMake(statusFrame.origin.x - 18, statusFrame.origin.y + (statusFrame.size.height / 2.0) - 7, 14, 14);
            statusIcon.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        } else {
            statusIcon.frame = CGRectMake(node.view.bounds.size.width - 34, node.view.bounds.size.height - 32, 14, 14);
            statusIcon.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;
        }

        BOOL wasHidden = [[mxCaptureOverlays objectForKey:statusIcon] boolValue];
        mxSetOverlayHidden(statusIcon, NO);
        [node.view bringSubviewToFront:statusIcon];

        if (wasHidden || isNewlyCreated) {
            statusIcon.transform = CGAffineTransformMakeScale(0.1, 0.1);
            statusIcon.alpha = 0.0;
            [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.5 initialSpringVelocity:0.8 options:UIViewAnimationOptionCurveEaseOut animations:^{
                statusIcon.transform = CGAffineTransformIdentity;
                statusIcon.alpha = 1.0;
            } completion:nil];
        }
    } else {
        for (UIView *v in node.view.subviews) {
            if (v.tag == 8898) {
                mxSetOverlayHidden(v, YES);
            }
        }
    }
    mxTraceMarkerForNode(node, isDeletedMsg);
}

@interface MxAntiRevokeUpdater : NSObject
@property(nonatomic, copy) NSDictionary *pendingBanner;
@property(nonatomic, assign) uint64_t pendingBannerAccountVersion;
@end
@implementation MxAntiRevokeUpdater
+ (instancetype)shared {
    static id instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [self new];
        [[NSNotificationCenter defaultCenter] addObserver:instance selector:@selector(mxAppBecameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:instance selector:@selector(mxAccountSwitched:) name:@"MxAccountDidChange" object:nil];
        [[NSNotificationCenter defaultCenter] addObserverForName:@"MxProtectionPolicyDidChange" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            MxDeleteBannerView *banner = mxActiveDeleteBanner;
            if (banner && MxProtectionIsChatSilent(banner.accountId, banner.peerId))
                [banner mxDismissWithReason:@"silent_chat"];
        }];
        // Both notifications carry the same payload and need the same reaction:
        // the badge for those ids is drawn during -layout, and layout will not
        // run again on its own just because a message changed underneath.
        [[NSNotificationCenter defaultCenter] addObserver:instance selector:@selector(handleMessagesChanged:) name:@"MxMessageDeletedRealtime" object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:instance selector:@selector(handleMessagesChanged:) name:@"MxMessageEditedRealtime" object:nil];
        [[NSNotificationCenter defaultCenter] addObserverForName:@"MxShowDeleteBanner" object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            MxAntiRevokeUpdater *updater = instance;
            if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
                updater.pendingBanner = note.userInfo;
                updater.pendingBannerAccountVersion = [TLParser accountStateVersion];
                return;
            }
            MxShowDeleteBannerFromInfo(note.userInfo);
        }];
    });
    return instance;
}
- (void)mxAccountSwitched:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        MxDeleteBannerView *banner = mxActiveDeleteBanner;
        if (banner.accountStateVersion != [TLParser accountStateVersion] ||
            banner.accountId != [TLParser confirmedActiveAccountId]) {
            [banner mxDismissWithReason:@"account_changed"];
            // Remove direct-window banners too; an animation must not expose old-account text.
            [banner removeFromSuperview];
            if (mxBannerWindow.banner == banner) {
                mxBannerWindow.hidden = YES;
                mxBannerWindow = nil;
            }
        }
        MxDismissDeleteBannerPreview(mxPreviewBanner.previewToken);
        if (self.pendingBannerAccountVersion != [TLParser accountStateVersion] ||
            [self.pendingBanner[@"accountId"] longLongValue] != [TLParser confirmedActiveAccountId])
            self.pendingBanner = nil;
    });
}
- (void)mxAppBecameActive:(NSNotification *)note {
    mxResolveLaunchAccount();
    NSDictionary *info = self.pendingBannerAccountVersion == [TLParser accountStateVersion] ? self.pendingBanner : nil;
    self.pendingBanner = nil;
    int64_t account = [TLParser confirmedActiveAccountId];
    int64_t peer = [info[@"peer"] longLongValue];
    if (account > 0 && peer && account == [info[@"accountId"] longLongValue] &&
        [[NSUserDefaults standardUserDefaults] boolForKey:@"MxDeleteBanner"] &&
        MxProtectionShouldProtectDelete(account, peer)) {
        MxShowDeleteBannerFromInfo(info);
    }
    [self handleMessagesChanged:note];
}
- (void)handleMessagesChanged:(NSNotification *)note {
    // MxMessageDeletedRealtime / MxMessageEditedRealtime may arrive from the
    // network parsing thread; this handler touches ASDisplayNode/UIView and must
    // run on the main thread.
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self handleMessagesChanged:note];
        });
        return;
    }
    BOOL resume = [note.name isEqualToString:UIApplicationDidBecomeActiveNotification];
    NSArray *deletedIds = note.userInfo[@"ids"];
    if (!resume && !deletedIds.count) return;
    
    NSMutableArray<ASDisplayNode *> *nodesCopy = [NSMutableArray array];
    @synchronized(activeMessageNodes) {
        // Scan all live message nodes. A single msgId -> node index dropped
        // other representations and could mark the wrong channel; matching is
        // verified again by TLParser using the node's own peer below.
        for (ASDisplayNode *n in activeMessageNodes) [nodesCopy addObject:n];
    }
    
    for (ASDisplayNode *node in nodesCopy) {
        NSNumber *msgId = [TLParser getMessageIdFromNode:node];
        if (!msgId || (!resume && ![deletedIds containsObject:msgId])) continue;
        if (resume && !node.view.window) continue;

        [node setNeedsLayout];
        [node.view setNeedsLayout];

        // setNeedsLayout alone was not enough for the pencil: AsyncDisplayKit
        // reuses a cached layout when the size has not changed, so -layout —
        // where the badge is drawn — never ran again and the badge only turned
        // up after the chat was reopened. Draw it here instead.
        ASDisplayNode *n = node;
        NSNumber *identifier = msgId;
        NSNumber *peerKey = [TLParser getMessagePeerKeyFromNode:node];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![[TLParser getMessageIdFromNode:n] isEqual:identifier] ||
                ![[TLParser getMessagePeerKeyFromNode:n] isEqual:peerKey]) return;
            BOOL deleted = atomic_load(&sMxAntiRevokeAny) && [TLParser isDeleted:identifier peer:peerKey];
            BOOL timed = atomic_load(&sMxAntiSelfDestruct) && [TLParser isMessageSelfDestructing:identifier];
            if (deleted || timed) objc_setAssociatedObject(n, kMxNodeHasOverlayKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            mxRenderMessageStatus(n, deleted, timed);
            if (resume && deleted) MX_LOG_DEBUG(MxLogCatChatUI, "Visible deletion badge refreshed");
            updateMxEditBadge(n, identifier, peerKey);
        });
    }
}
@end

// ============================================================
// Edit history: a pencil badge on any message Anti-Edit has more than one
// recorded version of. Tapping it lists every version, oldest first, so the
// original stays in the bubble while the edits remain reachable.
// ============================================================
static const NSInteger kMxEditBadgeTag = 8899;
static char kMxEditMsgIdKey;
static char kMxEditPeerKey;

@interface MxEditHistoryButtonTarget : NSObject
+ (instancetype)shared;
@end

@implementation MxEditHistoryButtonTarget

+ (instancetype)shared {
    static MxEditHistoryButtonTarget *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [self new]; });
    return instance;
}

- (void)handleTap:(UIButton *)sender {
    NSNumber *msgId = objc_getAssociatedObject(sender, &kMxEditMsgIdKey);
    if (!msgId) return;
    NSNumber *peerKey = objc_getAssociatedObject(sender, &kMxEditPeerKey);

    NSArray<NSString *> *versions = [TLParser editHistoryForId:msgId peer:peerKey];
    if (versions.count < 2) return;

    NSMutableString *body = [NSMutableString string];
    for (NSUInteger i = 0; i < versions.count; i++) {
        NSString *label = (i == 0) ? [MxLocalization localizedStringForKey:@"EDIT_HISTORY_ORIGINAL"]
                                   : [NSString stringWithFormat:@"%@ %lu",
                                        [MxLocalization localizedStringForKey:@"EDIT_HISTORY_EDIT"],
                                        (unsigned long)i];
        [body appendFormat:@"%@\n%@", label, versions[i]];
        if (i < versions.count - 1) [body appendString:@"\n\n"];
    }

    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:[MxLocalization localizedStringForKey:@"EDIT_HISTORY_TITLE"]
                         message:body
                  preferredStyle:UIAlertControllerStyleAlert];

    // The newest version is what the user came for, so that is what Copy takes.
    [sheet addAction:[UIAlertAction
        actionWithTitle:[MxLocalization localizedStringForKey:@"EDIT_HISTORY_COPY_LATEST"]
                  style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *action) {
                    UIPasteboard.generalPasteboard.string = versions.lastObject;
                }]];
    [sheet addAction:[UIAlertAction
        actionWithTitle:[MxLocalization localizedStringForKey:@"CLOSE"]
                  style:UIAlertActionStyleCancel
                handler:nil]];

    UIViewController *top = mxTopViewController();
    if (!top) return;
    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = top.view;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(top.view.bounds), CGRectGetMidY(top.view.bounds), 1, 1);
    }
    mxProtectMenuController(sheet);
    [top presentViewController:sheet animated:YES completion:nil];
}

@end

/// Places, or hides, the pencil badge on one message node.
static void updateMxEditBadge(ASDisplayNode *node, NSNumber *msgId, NSNumber *peerKey) {
    UIButton *badge = nil;
    for (UIView *v in node.view.subviews) {
        if (v.tag == kMxEditBadgeTag) { badge = (UIButton *)v; break; }
    }

    NSUInteger versions = (msgId != nil)
        ? [TLParser editHistoryForId:msgId peer:peerKey].count
        : 0;
    BOOL hasHistory = (versions > 1);

    // The pencil survives while the chat is on screen and is gone after leaving
    // and coming back. Both paths end here, so the three things that decide it
    // — the id, the conversation, and how many versions the lookup returns —
    // are worth naming rather than inferring from whether a glyph appeared.
#if MX_DIAG
    {
        static NSMutableSet *seen = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{ seen = [NSMutableSet set]; });
        NSString *key = [NSString stringWithFormat:@"%@/%@/%lu", msgId, peerKey,
                         (unsigned long)versions];
        BOOL report = NO;
        @synchronized(seen) {
            if (seen.count < 40 && ![seen containsObject:key]) {
                [seen addObject:key];
                report = YES;
            }
        }
        if (report) {
            mxDiag("edit-badge id=%{public}s peer=%{public}s versions=%lu drawn=%d",
                   msgId ? msgId.stringValue.UTF8String : "nil",
                   peerKey ? peerKey.stringValue.UTF8String : "nil",
                   (unsigned long)versions, hasHistory);
        }
    }
#endif

    if (!hasHistory) {
        mxSetOverlayHidden(badge, YES);
        return;
    }

    if (!badge) {
        badge = [UIButton buttonWithType:UIButtonTypeSystem];
        badge.tag = kMxEditBadgeTag;
        [badge setImage:[UIImage systemImageNamed:@"pencil.circle.fill"]
               forState:UIControlStateNormal];
        badge.tintColor = [UIColor systemBlueColor];
        // The glyph stays small enough not to crowd the timestamp, but the
        // button itself is a full touch target — 22pt next to a message tap
        // area of its own was more miss than hit.
        badge.contentEdgeInsets = UIEdgeInsetsMake(9, 9, 9, 9);
        [badge addTarget:[MxEditHistoryButtonTarget shared]
                  action:@selector(handleTap:)
        forControlEvents:UIControlEventTouchUpInside];
        mxSetOverlayHidden(badge, NO);
        [node.view addSubview:badge];
    }
    objc_setAssociatedObject(badge, &kMxEditMsgIdKey, msgId, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(badge, &kMxEditPeerKey, peerKey, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Keep the parent interactive; some bubble nodes ship with taps disabled on
    // their backing view, which would swallow every touch aimed at the badge.
    node.view.userInteractionEnabled = YES;

    // Placed just past the trailing edge of the bubble rather than inside it.
    // The status node sits at the bubble's bottom corner, so clearing its width
    // puts the badge in empty row space: nothing to compete with for touches,
    // and no crowding of the timestamp.
    static const CGFloat kBadgeSide = 40.0;
    ASDisplayNode *statusNode = findNodeByClassNamePrefix(node, @"ChatMessageDateAndStatusNode");
    if (statusNode && statusNode.view) {
        CGRect statusFrame = [node.view convertRect:statusNode.view.bounds fromView:statusNode.view];
        CGFloat x = CGRectGetMaxX(statusFrame) + 4.0;
        // Keep it on screen even for a bubble that already reaches the edge.
        CGFloat maxX = node.view.bounds.size.width - kBadgeSide;
        if (maxX > 0 && x > maxX) x = maxX;
        badge.frame = CGRectMake(x,
                                 CGRectGetMidY(statusFrame) - (kBadgeSide / 2.0),
                                 kBadgeSide, kBadgeSide);
        badge.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                                 UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    } else {
        badge.frame = CGRectMake(node.view.bounds.size.width - kBadgeSide,
                                 node.view.bounds.size.height - kBadgeSide - 4,
                                 kBadgeSide, kBadgeSide);
        badge.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;
    }

    mxSetOverlayHidden(badge, NO);
    [node.view bringSubviewToFront:badge];
    MX_LOG_VERBOSE(MxLogCatUI, "Edit badge updated");
}

static const NSInteger kMxChatDeletedPillTag = 998811;
static const NSInteger kMxChatProtectionTag = 998812;

// The visual size can shrink while the touch target stays at least 44 points.
static CGRect mxChatControlHitBounds(UIView *view) {
    return CGRectInset(view.bounds, -MAX(0.0, (44.0 - CGRectGetWidth(view.bounds)) * 0.5),
                       -MAX(0.0, (44.0 - CGRectGetHeight(view.bounds)) * 0.5));
}
@interface MxChatControlButton : UIButton
@end
@implementation MxChatControlButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(mxChatControlHitBounds(self), point);
}
@end
@interface MxChatControlPill : UIVisualEffectView
@end
@implementation MxChatControlPill
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(mxChatControlHitBounds(self), point);
}
@end
static const NSInteger kMxChatDeletedCardTag = 998813;

static void mxLayoutChatDeletedCardContent(UIView *card) {
    if (!card) return;
    CGFloat width = CGRectGetWidth(card.bounds);
    if (width <= 0) return;
    UIImageView *thumb = (UIImageView *)[card viewWithTag:10];
    UILabel *header = (UILabel *)[card viewWithTag:11];
    UIButton *close = (UIButton *)[card viewWithTag:12];
    UILabel *text = (UILabel *)[card viewWithTag:13];
    UILabel *badge = (UILabel *)[card viewWithTag:14];
    UIButton *open = (UIButton *)[card viewWithTag:15];
    BOOL hasThumb = thumb && !thumb.hidden && thumb.image != nil;
    CGFloat contentX = hasThumb ? 72.0 : 12.0;
    CGFloat contentRight = width - 12.0;
    if (thumb) thumb.frame = CGRectMake(10.0, 10.0, 52.0, 52.0);
    if (close) close.frame = CGRectMake(width - 36.0, 6.0, 30.0, 30.0);
    if (header) header.frame = CGRectMake(contentX, 8.0, MAX(0.0, contentRight - contentX - 38.0), 16.0);
    if (text) text.frame = CGRectMake(contentX, 26.0, MAX(0.0, contentRight - contentX), 42.0);
    CGFloat openW = MIN(126.0, MAX(88.0, width * 0.36));
    if (open) open.frame = CGRectMake(contentRight - openW, 72.0, openW, 28.0);
    if (badge) badge.frame = CGRectMake(contentX, 74.0, MAX(0.0, contentRight - contentX - openW - 8.0), 18.0);
}

static BOOL mxViewIsVisibleInRoot(UIView *view, UIView *root) {
    if (!view || view.hidden || view.alpha <= 0.01 || ![view isDescendantOfView:root]) return NO;
    UIView *cur = view.superview;
    while (cur && cur != root) {
        if (cur.hidden || cur.alpha <= 0.01) return NO;
        cur = cur.superview;
    }
    return YES;
}

// A current-context GalleryController is a sibling view, not a UIKit modal.
// Return the root child that contains it, without relying on modal presentation.
static UIView *mxChatGallerySurface(UIView *root) {
    // Upstream PresentationContext inserts the gallery root directly here.
    // Inspect only root children/responder chains, never the message view tree.
    for (UIView *child in root.subviews) {
        if (child.hidden) continue;
        UIResponder *responder = child;
        for (NSUInteger i = 0; responder && i < 8; i++, responder = responder.nextResponder) {
            if ([responder isKindOfClass:UIViewController.class]) {
                if ([NSStringFromClass(responder.class) containsString:@"GalleryController"]) return child;
                break;
            }
        }
    }
    return nil;
}

static void mxRaiseChatControl(UIViewController *vc, UIView *control) {
    if (!control || control.superview != vc.view) return;
    UIView *gallery = mxChatGallerySurface(vc.view);
    if (gallery && gallery != control) {
        [vc.view insertSubview:control belowSubview:gallery];
    } else if (!vc.presentedViewController) {
        [vc.view bringSubviewToFront:control];
    }
}

// Keep the panels and avatar weak and scoped to the chat that owns them.
// Panel heights change with pinned messages, add-contact/report banners,
// font sizes, and the current Swiftgram layout.
static void mxLayoutChatControls(UIView *root) {
    if (!root) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL compact = [defaults boolForKey:kChatButtonsCompact];
    BOOL onLeft = [defaults boolForKey:kChatButtonsOnLeft];
    CGFloat buttonHeight = compact ? 28.0 : 32.0;
    CGFloat pillWidth = compact ? 56.0 : 64.0;
    CGFloat safeTop = root.safeAreaInsets.top > 0 ? root.safeAreaInsets.top : 44.0;
    __block CGFloat top = safeTop + 56.0;
    CGFloat safeLeft = CGRectGetMinX(root.bounds) + root.safeAreaInsets.left;
    CGFloat safeRight = CGRectGetMaxX(root.bounds) - root.safeAreaInsets.right;
    CGFloat shieldCenterX = safeRight - 28.0;
    CGFloat midY = CGRectGetMidY(root.bounds);

    MxWeakBox *avatarBox = objc_getAssociatedObject(root, "mxChatAvatar");
    UIView *avatarView = avatarBox.object;
    if (avatarView && mxViewIsVisibleInRoot(avatarView, root)) {
        CGRect avatarRect = [avatarView convertRect:avatarView.bounds toView:root];
        CGFloat midX = CGRectGetMidX(root.bounds);
        if (!CGRectIsEmpty(avatarRect) && CGRectGetMidX(avatarRect) > midX &&
            CGRectGetMaxY(avatarRect) <= midY) {
            // Read current geometry, not a cached frame. The same center works
            // for both control sizes and after a navigation/rotation layout.
            shieldCenterX = CGRectGetMidX(avatarRect);
            top = MAX(top, CGRectGetMaxY(avatarRect) + 8.0);
        }
    }

    void (^applyPanelBottom)(UIView *) = ^(UIView *panel) {
        if (!mxViewIsVisibleInRoot(panel, root)) return;
        if ([objc_getAssociatedObject(panel, "mxTitlePanelIsContainer") boolValue]) {
            for (UIView *sub in panel.subviews) {
                if (!mxViewIsVisibleInRoot(sub, root)) continue;
                CGRect bounds = [sub convertRect:sub.bounds toView:root];
                if (!CGRectIsEmpty(bounds) && CGRectIntersectsRect(bounds, root.bounds) &&
                    CGRectGetMaxY(bounds) <= midY) {
                    top = MAX(top, CGRectGetMaxY(bounds) + 8.0);
                }
            }
            return;
        }
        CGRect bounds = [panel convertRect:panel.bounds toView:root];
        if (!CGRectIsEmpty(bounds) && CGRectIntersectsRect(bounds, root.bounds) &&
            CGRectGetMaxY(bounds) <= midY) {
            top = MAX(top, CGRectGetMaxY(bounds) + 8.0);
        }
    };

    MxWeakBox *box = objc_getAssociatedObject(root, "mxPinnedPanel");
    UIView *panel = box.object;
    if (panel) {
        applyPanelBottom(panel);
    }
    NSHashTable *panels = objc_getAssociatedObject(root, "mxTitlePanels");
    if (panels) {
        for (UIView *p in [panels allObjects]) {
            if (p != panel) applyPanelBottom(p);
        }
    }

    UIView *shield = [root viewWithTag:kMxChatProtectionTag];
    UIView *pill = [root viewWithTag:kMxChatDeletedPillTag];
    // Mirror the actual avatar inset in the safe navigation area on the left.
    if (onLeft) shieldCenterX = safeLeft + safeRight - shieldCenterX;
    CGRect shieldFrame = CGRectMake(shieldCenterX - buttonHeight * 0.5, top, buttonHeight, buttonHeight);
    CGFloat pillX = onLeft ? CGRectGetMaxX(shieldFrame) + 8.0
                          : CGRectGetMinX(shieldFrame) - 8.0 - pillWidth;
    CGRect pillFrame = CGRectMake(pillX, top, pillWidth, buttonHeight);
    if (shield && !CGRectEqualToRect(shield.frame, shieldFrame)) shield.frame = shieldFrame;
    if (pill && !CGRectEqualToRect(pill.frame, pillFrame)) pill.frame = pillFrame;
    shield.layer.cornerRadius = buttonHeight * 0.5;
    pill.layer.cornerRadius = buttonHeight * 0.5;
    if ([shield isKindOfClass:UIButton.class]) {
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:compact ? 14.0 : 17.0
            weight:UIImageSymbolWeightRegular];
        [(UIButton *)shield setPreferredSymbolConfiguration:config forImageInState:UIControlStateNormal];
    }
    if ([pill isKindOfClass:UIVisualEffectView.class]) {
        UIView *content = ((UIVisualEffectView *)pill).contentView;
        UIImageView *icon = (UIImageView *)[content viewWithTag:1];
        CGFloat iconSize = compact ? 14.0 : 16.0;
        CGFloat iconLeft = compact ? 8.0 : 10.0;
        icon.frame = CGRectMake(iconLeft, (buttonHeight - iconSize) * 0.5, iconSize, iconSize);
        UILabel *count = (UILabel *)[content viewWithTag:2];
        CGFloat textLeft = compact ? 25.0 : 30.0;
        count.frame = CGRectMake(textLeft, 0, pillWidth - textLeft - 2.0, buttonHeight);
        count.font = [UIFont monospacedDigitSystemFontOfSize:compact ? 12.0 : 13.0 weight:UIFontWeightSemibold];
    }
    UIView *card = [root viewWithTag:kMxChatDeletedCardTag];
    UIView *gallery = mxChatGallerySurface(root);
    if (gallery) {
        if (shield.superview == root && shield != gallery) [root insertSubview:shield belowSubview:gallery];
        if (pill.superview == root && pill != gallery) [root insertSubview:pill belowSubview:gallery];
        if (card.superview == root && card != gallery) [root insertSubview:card belowSubview:gallery];
    }
    if (card && !card.hidden) {
        CGFloat left = root.safeAreaInsets.left + 12.0;
        CGFloat width = MAX(0.0, CGRectGetWidth(root.bounds) - root.safeAreaInsets.left - root.safeAreaInsets.right - 24.0);
        CGRect cardFrame = CGRectMake(left, top + buttonHeight + 8.0, width, 104.0);
        if (!CGRectEqualToRect(card.frame, cardFrame)) card.frame = cardFrame;
        mxLayoutChatDeletedCardContent(card);
    }
}

static void mxUpdateChatAvatar(ASDisplayNode *node, BOOL attached) {
    if (!NSThread.isMainThread) {
        __weak ASDisplayNode *weakNode = node;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakNode) mxUpdateChatAvatar(weakNode, attached);
        });
        return;
    }
    MxWeakBox *host = objc_getAssociatedObject(node, "mxChatAvatarHost");
    UIView *root = host.object;
    if (attached) {
        UIView *avatarView = node.view;
        UIResponder *responder = avatarView;
        while (responder && ![responder isKindOfClass:UIViewController.class]) responder = responder.nextResponder;
        UIViewController *controller = (UIViewController *)responder;
        if (!controller.isViewLoaded || ![avatarView isDescendantOfView:controller.view]) return;
        root = controller.view;
        if (!host) {
            host = [MxWeakBox new];
            objc_setAssociatedObject(node, "mxChatAvatarHost", host, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        host.object = root;
        MxWeakBox *box = objc_getAssociatedObject(root, "mxChatAvatar");
        if (!box) {
            box = [MxWeakBox new];
            objc_setAssociatedObject(root, "mxChatAvatar", box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        // 25c6e3b6: ChatAvatarNavigationNode owns a 44pt source container,
        // with AvatarNode inset inside it. Track the actual image's view;
        // a status replacement has the same wrapper center as a fallback.
        ASDisplayNode *imageNode = findNodeByClassNamePrefix(node, @"AvatarNode");
        UIView *imageView = imageNode.view;
        box.object = imageView && !imageView.hidden ? imageView : avatarView;
    } else {
        MxWeakBox *box = objc_getAssociatedObject(root, "mxChatAvatar");
        UIView *cachedAvatar = box.object;
        if (cachedAvatar == node.view || [cachedAvatar isDescendantOfView:node.view]) box.object = nil;
        host.object = nil;
    }
    mxLayoutChatControls(root);
}

static void mxUpdatePinnedPanel(ASDisplayNode *node, BOOL attached) {
    if (!NSThread.isMainThread) {
        __weak ASDisplayNode *weakNode = node;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakNode) mxUpdatePinnedPanel(weakNode, attached);
        });
        return;
    }
    MxWeakBox *host = objc_getAssociatedObject(node, "mxPinnedHost");
    UIView *root = host.object;
    if (attached) {
        UIView *panel = node.view;
        // The backing UIView is _ASDisplayView; retain only the node's type bit.
        BOOL isContainer = (mxNodeFlagsForClass(node.class) & kMxNodeFlagTitleContainer) != 0;
        objc_setAssociatedObject(panel, "mxTitlePanelIsContainer", @(isContainer), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIResponder *responder = panel;
        while (responder && ![responder isKindOfClass:UIViewController.class]) responder = responder.nextResponder;
        UIViewController *controller = (UIViewController *)responder;
        if (!controller.isViewLoaded || ![panel isDescendantOfView:controller.view]) return;
        root = controller.view;
        if (!host) {
            host = [MxWeakBox new];
            objc_setAssociatedObject(node, "mxPinnedHost", host, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        host.object = root;
        MxWeakBox *box = objc_getAssociatedObject(root, "mxPinnedPanel");
        if (!box) {
            box = [MxWeakBox new];
            objc_setAssociatedObject(root, "mxPinnedPanel", box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        box.object = panel;
        NSHashTable *panels = objc_getAssociatedObject(root, "mxTitlePanels");
        if (!panels) {
            panels = [NSHashTable weakObjectsHashTable];
            objc_setAssociatedObject(root, "mxTitlePanels", panels, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [panels addObject:panel];
    } else {
        MxWeakBox *box = objc_getAssociatedObject(root, "mxPinnedPanel");
        if (box.object == node.view) box.object = nil;
        NSHashTable *panels = objc_getAssociatedObject(root, "mxTitlePanels");
        if (panels && node.view) [panels removeObject:node.view];
        host.object = nil;
    }
    mxLayoutChatControls(root);
}

%hook ASDisplayNode
- (void)didEnterHierarchy {
    %orig;
    uint32_t flags = mxNodeFlagsForClass([self class]);
    if (flags & kMxNodeFlagPinnedPanel) mxUpdatePinnedPanel(self, YES);
    if (flags & kMxNodeFlagChatAvatar) mxUpdateChatAvatar(self, YES);
    if (flags & kMxNodeFlagProfileHeader) mxTrackProfileHeader(self, YES);
    // Include visible messages for snapshot masking even with protection off.
    if (flags & kMxNodeFlagChatMessage) mxTrackMessageNode(self);
}
- (void)didExitHierarchy {
    %orig;
    uint32_t flags = mxNodeFlagsForClass([self class]);
    if (flags & kMxNodeFlagPinnedPanel) mxUpdatePinnedPanel(self, NO);
    if (flags & kMxNodeFlagChatAvatar) mxUpdateChatAvatar(self, NO);
    if (flags & kMxNodeFlagProfileHeader) mxTrackProfileHeader(self, NO);
    if (flags & kMxNodeFlagChatMessage) {
        @synchronized (activeMessageNodes) { [activeMessageNodes removeObject:self]; }
    }
}
- (void)layout {
    %orig;

    uint32_t nodeFlags = mxNodeFlagsForClass([self class]);
    if (nodeFlags & kMxNodeFlagPinnedPanel) mxUpdatePinnedPanel(self, YES);
    if (nodeFlags & kMxNodeFlagChatAvatar) mxUpdateChatAvatar(self, YES);

    BOOL disableAds = atomic_load(&sMxDisableAllAds);
    if (disableAds) {
        if (nodeFlags & kMxNodeFlagAdClass) {
            self.view.hidden = YES;
            self.view.alpha = 0.0;
            return;
        }
        if (nodeFlags & kMxNodeFlagChatMessage) {
            @try {
                if ([self respondsToSelector:NSSelectorFromString(@"item")]) {
                    id item = [self valueForKey:@"item"];
                    if (item && [item respondsToSelector:NSSelectorFromString(@"message")]) {
                        id message = [item valueForKey:@"message"];
                        if (message && [message respondsToSelector:NSSelectorFromString(@"adAttribute")]) {
                            if ([message valueForKey:@"adAttribute"] != nil) {
                                self.view.hidden = YES;
                                self.view.alpha = 0.0;
                                return;
                            }
                        }
                    }
                }
            } @catch (NSException *e) {}
        }
    }

    if (atomic_load(&sMxHideStories) && (nodeFlags & kMxNodeFlagStory)) {
        self.view.hidden = YES;
        self.view.alpha = 0.0;
    }

    if (nodeFlags & kMxNodeFlagProfileHeader) {
        mxTrackProfileHeader(self, YES);
        NSString *cls = NSStringFromClass([self class]);
        long long peerId = 0;
        peerId = [[NSClassFromString(@"TLParser") performSelector:@selector(getPeerIdFromNode:) withObject:self] longLongValue];

        BOOL headerHasNoPeer = NO;
        if ([self respondsToSelector:@selector(peer)]) {
            headerHasNoPeer = ([self peer] == nil);
        }
        if (peerId == 0 && headerHasNoPeer) {
            peerId = atomic_load(&sMxLastKnownUserId);
        }
        if (!atomic_load(&sMxHideMxBadge)) {
            recursiveSearchAndInject(self, self, peerId);
        } else {
            UIView *oldBadge = [self.view viewWithTag:9988];
            if (oldBadge) [oldBadge removeFromSuperview];
        }
        mxDiagProfileNode(cls, peerId, self);
        injectGhostExceptionButton(self, peerId);
    }

    if ((nodeFlags & kMxNodeFlagChatMessage) == 0) {
        return;
    }

    BOOL needRevoke = atomic_load(&sMxAntiRevokeAny);
    BOOL needSelfDestruct = atomic_load(&sMxAntiSelfDestruct);
    BOOL needEdit = atomic_load(&sMxAntiEdit);
    if (!needRevoke && !needSelfDestruct && !needEdit && !objc_getAssociatedObject(self, kMxNodeHasOverlayKey)) {
        return;
    }

    // A chat already on screen at hook installation can miss didEnterHierarchy.
    mxTrackMessageNode(self);

    NSNumber *msgId = [TLParser getMessageIdFromNode:self];
    NSNumber *nodePeerKey = msgId ? [TLParser getMessagePeerKeyFromNode:self] : nil;
    BOOL isDeletedMsg = (needRevoke && msgId && [TLParser isDeleted:msgId peer:nodePeerKey]);
    BOOL isSelfDestructMsg = (needSelfDestruct && msgId && [TLParser isMessageSelfDestructing:msgId]);
    BOOL hasEditBadge = (needEdit && msgId && [TLParser hasEditHistoryForId:msgId peer:nodePeerKey]);

    if (!isDeletedMsg && !isSelfDestructMsg && !hasEditBadge && !objc_getAssociatedObject(self, kMxNodeHasOverlayKey)) {
        return;
    }
    objc_setAssociatedObject(self, kMxNodeHasOverlayKey,
                             (isDeletedMsg || isSelfDestructMsg || hasEditBadge) ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    ASDisplayNode *node = (ASDisplayNode *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (msgId && (![[TLParser getMessageIdFromNode:node] isEqual:msgId] ||
                      (nodePeerKey && ![[TLParser getMessagePeerKeyFromNode:node] isEqual:nodePeerKey]))) return;
        mxRenderMessageStatus(node, isDeletedMsg, isSelfDestructMsg);
        updateMxEditBadge(node, msgId, nodePeerKey);
    });
}
%end

/// The chat screen's class, whichever of the two names this client uses.
static Class mxChatControllerClass(void) {
    Class cls = objc_getClass("_TtC10TelegramUI18ChatControllerImpl");
    return cls ?: objc_getClass("_TtC10TelegramUI14ChatController");
}

// The chat screen's concrete class is TelegramUI.ChatControllerImpl; plain
// ChatController is a protocol declared in AccountContext, and objc_getClass on
// its mangled name has been returning nil for as long as this hook has existed.
// %init below resolves Impl first and keeps the old name as a fallback for any
// client still shipping it.
static NSString *mxDeletedSourceLabel(NSString *source) {
    if ([source isEqualToString:@"network"]) return MxHookTxt(@"Сеть", @"Network");
    if ([source isEqualToString:@"notification"]) return MxHookTxt(@"Из уведомления", @"From notification");
    if ([source isEqualToString:@"edit_history"]) return MxHookTxt(@"История правок", @"Edit history");
    return MxHookTxt(@"Ожидание / недоступно", @"Pending / unavailable");
}

static NSString *mxDeletedMediaKindLabel(NSString *kind) {
    if ([kind isEqualToString:@"photo"] || [kind isEqualToString:@"image"]) return MxHookTxt(@"Фото", @"Photo");
    if ([kind isEqualToString:@"video"]) return MxHookTxt(@"Видео", @"Video");
    if ([kind isEqualToString:@"voice"]) return MxHookTxt(@"Голосовое", @"Voice");
    if ([kind isEqualToString:@"audio"]) return MxHookTxt(@"Аудио", @"Audio");
    if ([kind isEqualToString:@"sticker"]) return MxHookTxt(@"Стикер", @"Sticker");
    return MxHookTxt(@"Файл", @"File");
}

static NSString *mxDeletedMediaBadge(NSDictionary *item) {
    NSString *mediaFile = [item[@"mediaFile"] isKindOfClass:NSString.class] ? item[@"mediaFile"] : @"";
    if (!mediaFile.length) return nil;
    NSString *kind = [item[@"mediaKind"] isKindOfClass:NSString.class] ? item[@"mediaKind"] : @"document";
    return [NSString stringWithFormat:MxHookTxt(@"Сохранено: %@", @"Saved: %@"), mxDeletedMediaKindLabel(kind)];
}

@interface MxChatDeletedSheetController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, assign) int64_t peerId;
@property (nonatomic, assign) int64_t accountId;
@property (nonatomic, assign) uint64_t lastStateVersion;
@property (nonatomic, strong) NSArray<NSDictionary *> *entries;
@property (nonatomic, strong) UITableView *tableView;
@end

@implementation MxChatDeletedSheetController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = MxHookTxt(@"Удалённые сообщения (локально)", @"Deleted messages (local)");
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"shield.fill"]
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(mxShowChatProtectionMenu)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                             target:self
                             action:@selector(mxClose)];

    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72.0;
    [self.view addSubview:self.tableView];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(mxReloadEntries)
                                                 name:@"MxDeletedLogUpdated"
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(mxAccountDidChange:)
                                                 name:@"MxAccountDidChange"
                                               object:nil];
    [self mxReloadEntries];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)mxAccountDidChange:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf mxAccountDidChange:note];
        });
        return;
    }
    NSNumber *verNum = note.userInfo[@"stateVersion"];
    if (verNum) {
        uint64_t ver = verNum.unsignedLongLongValue;
        if (ver > 0 && ver < self.lastStateVersion) {
            return;
        }
        self.lastStateVersion = ver;
    }
    self.entries = @[];
    [self.tableView reloadData];
    MX_LOG_INFO(MxLogCatUI, "Log cache invalidated");
    if ([note.userInfo[@"invalidated"] boolValue] ||
        (note.userInfo[@"accountId"] && [note.userInfo[@"accountId"] longLongValue] == 0)) {
        MX_LOG_INFO(MxLogCatUI, "Account UI refreshed");
        return;
    }
    [self mxReloadEntries];
    MX_LOG_INFO(MxLogCatUI, "Account UI refreshed");
}

- (void)mxShowChatProtectionMenu {
    if (self.accountId != [TLParser confirmedActiveAccountId]) return;
    [MxAccountChatProtectionViewController presentForPeer:self.peerId fromController:self];
}

- (void)mxReloadEntries {
    int64_t activeAcc = [TLParser confirmedActiveAccountId];
    if (activeAcc <= 0 || (self.accountId > 0 && activeAcc != self.accountId)) {
        self.entries = @[];
        [self.tableView reloadData];
        return;
    }
    self.entries = [TLParser deletedMessagesLogForPeer:self.peerId] ?: @[];
    [self.tableView reloadData];
    if (self.entries.count > 0) {
        MxDebugLogNSECorrelationEvent(MxLogLevelDebug, MxLogCatAntiDelete, "Local preview displayed", "sheet_opened",
                                      activeAcc > 0, activeAcc > 0, YES, self.peerId != 0, YES, YES,
                                      YES, NO, NO, NO, YES);
    }
}

- (void)mxClose {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.entries.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuse = @"MxDeletedCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuse];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuse];
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.font = [UIFont systemFontOfSize:15.0];
        cell.detailTextLabel.numberOfLines = 2;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12.0];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    }
    NSDictionary *item = self.entries[(NSUInteger)indexPath.row];
    NSString *text = [item[@"text"] isKindOfClass:[NSString class]] ? item[@"text"] : @"";
    NSString *src = [item[@"textSource"] isKindOfClass:[NSString class]] ? item[@"textSource"] : @"unavailable";
    double ts = [item[@"ts"] doubleValue];
    NSString *timeStr = @"";
    if (ts > 0) {
        static NSDateFormatter *df = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            df = [[NSDateFormatter alloc] init];
            df.dateFormat = @"HH:mm:ss dd.MM";
        });
        timeStr = [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:ts]];
    }
    cell.textLabel.text = text;
    NSString *author = [item[@"authorName"] isKindOfClass:NSString.class] ? item[@"authorName"] : nil;
    NSString *detail = [NSString stringWithFormat:@"%@ · %@", timeStr, mxDeletedSourceLabel(src)];
    NSString *mediaBadge = mxDeletedMediaBadge(item);
    if (mediaBadge.length) detail = [NSString stringWithFormat:@"%@ · %@", detail, mediaBadge];
    cell.detailTextLabel.text = author.length ? [NSString stringWithFormat:@"%@ · %@", author, detail] : detail;
    cell.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", text, detail];
    cell.imageView.image = nil;
    UIImage *thumb = mxJournalThumbnail(item[@"photoPreview"]);
    if (!thumb && [item[@"mediaFile"] isKindOfClass:NSString.class] &&
        ([item[@"mediaKind"] isEqualToString:@"photo"] || [item[@"mediaKind"] isEqualToString:@"image"])) {
        thumb = mxJournalSavedMediaThumbnail(item[@"mediaFile"]);
    }
    if (thumb) {
        cell.imageView.image = thumb;
        cell.imageView.contentMode = UIViewContentModeScaleAspectFill;
        cell.imageView.clipsToBounds = YES;
        cell.imageView.layer.cornerRadius = 6.0;
    } else if ([item[@"mediaFile"] isKindOfClass:NSString.class] && [item[@"mediaFile"] length]) {
        cell.imageView.image = [UIImage systemImageNamed:@"paperclip"];
        cell.imageView.tintColor = [UIColor secondaryLabelColor];
        cell.imageView.contentMode = UIViewContentModeScaleAspectFit;
    }
    return cell;
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point {
    NSDictionary *entry = self.entries[indexPath.row];
    int64_t account = self.accountId;
    int64_t peer = self.peerId;
    int32_t messageId = [entry[@"id"] intValue];
    if (!MxVisibleJournalMessage(account, peer, messageId, YES)) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
        actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggested) {
            UIAction *jump = [UIAction actionWithTitle:MxHookTxt(@"Перейти к сообщению", @"Go to message")
                image:[UIImage systemImageNamed:@"arrow.up.right.square"] identifier:nil handler:^(__unused UIAction *action) {
                    if (!MxVisibleJournalMessage(account, peer, messageId, YES)) return;
                    [weakSelf dismissViewControllerAnimated:YES completion:^{
                        MxHighlightJournalMessage(account, peer, messageId, YES);
                    }];
                }];
            return [UIMenu menuWithTitle:@"" children:@[jump]];
        }];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *item = self.entries[(NSUInteger)indexPath.row];
    NSString *mediaFile = [item[@"mediaFile"] isKindOfClass:NSString.class] ? item[@"mediaFile"] : @"";
    if (mediaFile.length && mxPresentSavedMedia(self, mediaFile, item[@"mediaKind"])) {
        MxHapticLight();
        return;
    }
    NSString *text = [item[@"text"] isKindOfClass:[NSString class]] ? item[@"text"] : @"";
    if (text.length > 0) {
        [UIPasteboard generalPasteboard].string = text;
        MxHapticLight();
    }
}
@end

// Mask whole message rows in the exported bitmap. Never change the message
// nodes themselves or rely on a trash icon being visible at capture time.
static NSArray<NSValue *> *mxSnapshotRedactions(UIView *root, int64_t peer) {
    NSMutableSet<NSNumber *> *journalIds = [NSMutableSet set];
    for (NSDictionary *entry in [TLParser deletedMessagesLogForPeer:peer]) {
        NSNumber *messageId = entry[@"id"];
        if ([messageId isKindOfClass:NSNumber.class]) [journalIds addObject:messageId];
    }
    NSArray *nodes;
    @synchronized (activeMessageNodes) {
        nodes = activeMessageNodes.allObjects;
    }
    NSMutableArray<NSValue *> *regions = [NSMutableArray array];
    for (ASDisplayNode *node in nodes) {
        UIView *view = node.view;
        if (!view.window || view.hidden || ![view isDescendantOfView:root]) continue;
        CGRect rect = [view convertRect:view.bounds toView:root];
        if (!CGRectIntersectsRect(root.bounds, rect)) continue;
        NSArray<NSNumber *> *ids = [TLParser messageIdsForSnapshot:node];
        NSNumber *nodePeer = [TLParser getMessagePeerKeyFromNode:node] ?: @(peer);
        BOOL redact = !ids.count;
        for (NSNumber *messageId in ids) {
            if (messageId.intValue <= 0 || [TLParser isDeleted:messageId peer:nodePeer] ||
                (nodePeer.longLongValue == peer && [journalIds containsObject:messageId])) {
                redact = YES;
                break;
            }
        }
        if (redact) {
            CGRect mask = CGRectIntersection(root.bounds, CGRectIntegral(CGRectInset(rect, -2, -2)));
            [regions addObject:[NSValue valueWithCGRect:mask]];
        }
    }
    return regions;
}

static UIImage *mxCleanChatSnapshot(UIView *root, int64_t peer) {
    if (!root.window || CGRectIsEmpty(root.bounds) || mxTakingChatSnapshot) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = YES;
    format.scale = root.window.screen.scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:root.bounds format:format];
    __block BOOL drawn = NO;
    UIImage *image = nil;
    mxTakingChatSnapshot = YES;
    @try {
        mxRefreshCaptureVisibility();
        NSArray<NSValue *> *regions = mxSnapshotRedactions(root, peer);
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [UIColor.systemBackgroundColor setFill];
            UIRectFill(root.bounds);
            drawn = [root drawViewHierarchyInRect:root.bounds afterScreenUpdates:YES];
            if (!drawn) return;
            CGContextSetBlendMode(context.CGContext, kCGBlendModeCopy);
            [UIColor.systemBackgroundColor setFill];
            for (NSValue *region in regions) UIRectFill(region.CGRectValue);
        }];
    } @catch (__unused NSException *exception) {
        drawn = NO;
    } @finally {
        mxTakingChatSnapshot = NO;
        mxRefreshCaptureVisibility();
    }
    return drawn ? image : nil;
}

@interface MxChatDeletedPillHelper : NSObject <UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate>
@property (nonatomic, assign) BOOL snapshotRequested;
@property (nonatomic, assign) int64_t snapshotAccount;
@property (nonatomic, assign) int64_t snapshotPeer;
@property (nonatomic, weak) UIViewController *hostVC;
@property (nonatomic, assign) int64_t peerId;
@property (nonatomic, copy) NSString *cardEntryKey;
- (void)didTapPill:(id)sender;
- (void)didTapShield:(id)sender;
- (void)didTapCard:(id)sender;
- (void)didTapCardOpenLog:(id)sender;
- (void)didTapCardClose:(id)sender;
@end

@implementation MxChatDeletedPillHelper
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                      configurationForMenuAtLocation:(CGPoint)location {
    self.snapshotRequested = NO;
    self.snapshotAccount = [TLParser confirmedActiveAccountId];
    self.snapshotPeer = self.peerId;
    if (self.snapshotAccount <= 0 || !self.snapshotPeer) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
        actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggested) {
            UIAction *shot = [UIAction actionWithTitle:MxHookTxt(@"Снимок без элементов Mx", @"Snapshot without Mx controls")
                image:[UIImage systemImageNamed:@"camera"] identifier:nil handler:^(__unused UIAction *action) {
                    weakSelf.snapshotRequested = YES;
                }];
            return [UIMenu menuWithTitle:@"" children:@[shot]];
        }];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
   willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                  animator:(id<UIContextMenuInteractionAnimating>)animator {
    // Wait until UIKit has removed the preview and the menu dimming layer.
    __weak typeof(self) weakSelf = self;
    void (^finish)(void) = ^{
        MxChatDeletedPillHelper *helper = weakSelf;
        if (!helper.snapshotRequested) return;
        helper.snapshotRequested = NO;
        UIViewController *vc = helper.hostVC;
        if (!vc.viewIfLoaded.window || vc.presentedViewController || helper.peerId != helper.snapshotPeer ||
            [TLParser confirmedActiveAccountId] != helper.snapshotAccount) return;
        UIImage *image = mxCleanChatSnapshot(vc.view, helper.snapshotPeer);
        if (!image) {
            MxShowToast(MxHookTxt(@"Не удалось сделать снимок чата", @"Could not capture this chat"));
            return;
        }
        if (!vc.viewIfLoaded.window || vc.presentedViewController || helper.peerId != helper.snapshotPeer ||
            [TLParser confirmedActiveAccountId] != helper.snapshotAccount) return;
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[image] applicationActivities:nil];
        share.popoverPresentationController.sourceView = vc.view;
        share.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
        mxProtectMenuController(share);
        [vc presentViewController:share animated:YES completion:nil];
    };
    if (animator) [animator addCompletion:finish];
    else dispatch_async(dispatch_get_main_queue(), finish);
}

- (void)didTapShield:(id)sender {
    [MxAccountChatProtectionViewController presentForPeer:self.peerId fromController:self.hostVC];
}
- (void)mxPresentDeletedSheet {
    UIViewController *vc = self.hostVC;
    if (!vc || self.peerId == 0) return;
    MxChatDeletedSheetController *sheet = [[MxChatDeletedSheetController alloc] init];
    sheet.peerId = self.peerId;
    sheet.accountId = [TLParser confirmedActiveAccountId];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:sheet];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    mxApplyClientThemeToViewController(nav, vc);
    mxProtectMenuController(nav);
    [vc presentViewController:nav animated:YES completion:nil];
}
- (void)didTapPill:(id)sender {
    [self mxPresentDeletedSheet];
}
- (void)didTapCard:(id)sender {
    [self mxPresentDeletedSheet];
}
- (void)didTapCardOpenLog:(id)sender {
    [self mxPresentDeletedSheet];
}
- (void)didTapCardClose:(id)sender {
    UIViewController *vc = self.hostVC;
    if (!vc || !vc.isViewLoaded) return;
    if (self.cardEntryKey.length) {
        objc_setAssociatedObject(vc, "mxChatCardDismissedKey", self.cardEntryKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    UIView *card = [vc.view viewWithTag:kMxChatDeletedCardTag];
    [card removeFromSuperview];
    mxLayoutChatControls(vc.view);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    UIView *view = touch.view;
    while (view) {
        if ([view isKindOfClass:[UIControl class]]) return NO;
        if (view == self.hostVC.view) break;
        view = view.superview;
    }
    return YES;
}
@end

static void mxLogChatUIReasonOnce(UIViewController *vc, const char *event, const char *reason) {
    if (!vc) {
        MX_LOG_DEBUG(MxLogCatChatUI, "Render failed");
        MxDebugLogSetChatUIStringStat("lastRenderFailureReason", reason ?: "controller_nil");
        return;
    }
    NSString *key = [NSString stringWithFormat:@"%s|%s", event ?: "", reason ?: ""];
    NSString *prev = objc_getAssociatedObject(vc, "mxLastChatUIReason");
    if ([prev isEqualToString:key]) return;
    objc_setAssociatedObject(vc, "mxLastChatUIReason", key, OBJC_ASSOCIATION_COPY_NONATOMIC);
    MX_LOG(MxLogLevelDebug, MxLogCatChatUI, event ?: "Chat UI event", reason, NULL, -1.0, INT64_MIN, NULL);
}

static BOOL mxBoolDefaultTrue(NSString *key) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    return ([d objectForKey:key] == nil) ? YES : [d boolForKey:key];
}

static int64_t mxExtractChatPeerId(UIViewController *vc) {
    if (!vc) return 0;
    NSNumber *cached = objc_getAssociatedObject(vc, "mxCachedChatPeerKey");
    if (cached && cached.longLongValue != 0) {
        return cached.longLongValue;
    }
    @try {
        // Primary: Swift Mirror walk over ChatControllerImpl.chatLocation /
        // presentationInterfaceState.renderedPeer / chatDisplayNode.historyNode.
        NSNumber *p = [TLParser getChatPeerKeyFromController:vc];
        if (p && p.longLongValue != 0) {
            objc_setAssociatedObject(vc, "mxCachedChatPeerKey", p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            MxDebugLogRecordChatUIStat(MxChatUIStatPeerResolutionSuccess, 1);
            MX_LOG_DEBUG(MxLogCatChatUI, "Peer resolved");
            return p.longLongValue;
        }
        // Fallback: check legacy node peer extractor.
        NSNumber *direct = [TLParser getPeerIdFromNode:vc];
        if (direct && direct.longLongValue != 0) {
            objc_setAssociatedObject(vc, "mxCachedChatPeerKey", direct, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            MxDebugLogRecordChatUIStat(MxChatUIStatPeerResolutionSuccess, 1);
            MX_LOG_DEBUG(MxLogCatChatUI, "Peer resolved");
            return direct.longLongValue;
        }
    } @catch (NSException *e) {}
    MxDebugLogRecordChatUIStat(MxChatUIStatPeerResolutionFailure, 1);
    mxLogChatUIReasonOnce(vc, "Peer resolution failed", "peer_unresolved");
    return 0;
}

static void mxUpdateChatShield(UIViewController *vc, int64_t account, int64_t peer, BOOL refresh) {
    UIButton *shield = (UIButton *)[vc.view viewWithTag:kMxChatProtectionTag];
    BOOL hideShield = mxHideAllOverlaysEnabled() || [[NSUserDefaults standardUserDefaults] boolForKey:kHideChatShieldButton];
    if (account <= 0 || !peer || hideShield) {
        [shield removeFromSuperview];
        return;
    }
    MxChatDeletedPillHelper *helper = objc_getAssociatedObject(shield, @selector(didTapShield:));
    if (!shield) {
        shield = [MxChatControlButton buttonWithType:UIButtonTypeSystem];
        shield.tag = kMxChatProtectionTag;
        shield.layer.cornerRadius = 16;
        shield.backgroundColor = UIColor.secondarySystemBackgroundColor;
        helper = [MxChatDeletedPillHelper new];
        helper.hostVC = vc;
        [shield addTarget:helper action:@selector(didTapShield:) forControlEvents:UIControlEventTouchUpInside];
        [shield addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:helper]];
        shield.accessibilityHint = MxHookTxt(@"Удерживайте для снимка без элементов Mx", @"Hold for a snapshot without Mx controls");
        objc_setAssociatedObject(shield, @selector(didTapShield:), helper, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        mxSetOverlayHidden(shield, NO);
        [vc.view addSubview:shield];
    } else {
        mxSetOverlayHidden(shield, NO);
    }
    if (refresh || helper.peerId != peer) {
        helper.peerId = peer;
        BOOL active = [MxAccountChatProtectionViewController hasProtectionForAccount:account peer:peer];
        NSString *symbol = active ? @"shield.fill" : @"shield";
        if (![shield.accessibilityIdentifier isEqualToString:symbol]) {
            shield.accessibilityIdentifier = symbol;
            [shield setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
            shield.tintColor = active ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
            shield.accessibilityLabel = MxHookTxt(@"Защита сообщений", @"Message protection");
            shield.accessibilityValue = active ? MxHookTxt(@"Включена", @"On") : MxHookTxt(@"Выключена", @"Off");
        }
    }
    mxLayoutChatControls(vc.view);
}

static void mxUpdateChatDeletedCard(UIViewController *vc, MxChatDeletedPillHelper *helper,
                                    int64_t activeAcc, int64_t peerId, NSArray<NSDictionary *> *items) {
    if (!vc || !vc.isViewLoaded || !helper) return;
    UIView *existing = [vc.view viewWithTag:kMxChatDeletedCardTag];
    NSDictionary *entry = items.firstObject;
    if (!entry || activeAcc <= 0 || peerId == 0) {
        [existing removeFromSuperview];
        return;
    }
    int32_t msgId = [entry[@"id"] intValue];
    double ts = [entry[@"ts"] doubleValue];
    NSString *entryKey = [NSString stringWithFormat:@"%d|%.3f", msgId, ts];
    NSString *dismissed = objc_getAssociatedObject(vc, "mxChatCardDismissedKey");
    if (dismissed.length && [dismissed isEqualToString:entryKey]) {
        [existing removeFromSuperview];
        return;
    }
    if (existing) {
        MxChatDeletedPillHelper *bound = objc_getAssociatedObject(existing, @selector(didTapCard:));
        if (bound != helper) {
            [existing removeFromSuperview];
            existing = nil;
        }
    }
    UIVisualEffectView *card = [existing isKindOfClass:[UIVisualEffectView class]]
        ? (UIVisualEffectView *)existing : nil;
    if (!card) {
        card = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial]];
        card.tag = kMxChatDeletedCardTag;
        card.layer.cornerRadius = 16.0;
        card.layer.masksToBounds = YES;
        card.layer.borderWidth = 0.5;
        card.layer.borderColor = [UIColor colorWithWhite:0.5 alpha:0.25].CGColor;
        // Keep the card below current-context media presentation surfaces.

        UIImageView *thumb = [[UIImageView alloc] initWithFrame:CGRectZero];
        thumb.tag = 10;
        thumb.contentMode = UIViewContentModeScaleAspectFill;
        thumb.clipsToBounds = YES;
        thumb.layer.cornerRadius = 10.0;
        thumb.backgroundColor = [UIColor tertiarySystemFillColor];
        thumb.hidden = YES;
        [card.contentView addSubview:thumb];

        UILabel *header = [[UILabel alloc] initWithFrame:CGRectZero];
        header.tag = 11;
        header.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
        header.textColor = [UIColor secondaryLabelColor];
        header.lineBreakMode = NSLineBreakByTruncatingTail;
        [card.contentView addSubview:header];

        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        close.tag = 12;
        close.tintColor = [UIColor secondaryLabelColor];
        [close setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
        close.accessibilityLabel = MxHookTxt(@"Скрыть карточку", @"Hide card");
        [card.contentView addSubview:close];

        UILabel *text = [[UILabel alloc] initWithFrame:CGRectZero];
        text.tag = 13;
        text.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightRegular];
        text.textColor = [UIColor labelColor];
        text.numberOfLines = 2;
        text.lineBreakMode = NSLineBreakByTruncatingTail;
        [card.contentView addSubview:text];

        UILabel *badge = [[UILabel alloc] initWithFrame:CGRectZero];
        badge.tag = 14;
        badge.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
        badge.textColor = [UIColor systemBlueColor];
        badge.lineBreakMode = NSLineBreakByTruncatingTail;
        [card.contentView addSubview:badge];

        UIButton *open = [UIButton buttonWithType:UIButtonTypeSystem];
        open.tag = 15;
        open.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
        open.layer.cornerRadius = 14.0;
        open.backgroundColor = [UIColor tertiarySystemFillColor];
        [open setTitle:MxHookTxt(@"Открыть журнал", @"Open log") forState:UIControlStateNormal];
        open.accessibilityLabel = MxHookTxt(@"Открыть журнал удалённых сообщений", @"Open deleted messages log");
        [card.contentView addSubview:open];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:helper action:@selector(didTapCard:)];
        tap.delegate = helper;
        [card addGestureRecognizer:tap];
        [close addTarget:helper action:@selector(didTapCardClose:) forControlEvents:UIControlEventTouchUpInside];
        [open addTarget:helper action:@selector(didTapCardOpenLog:) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(card, @selector(didTapCard:), helper, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        mxSetOverlayHidden(card, NO);
        [vc.view addSubview:card];
    }
    helper.hostVC = vc;
    helper.peerId = peerId;
    helper.cardEntryKey = entryKey;

    NSString *textValue = [entry[@"text"] isKindOfClass:NSString.class] ? entry[@"text"] : @"";
    NSString *author = [entry[@"authorName"] isKindOfClass:NSString.class] ? entry[@"authorName"] : @"";
    UILabel *header = (UILabel *)[card.contentView viewWithTag:11];
    header.text = author.length ? [NSString stringWithFormat:MxHookTxt(@"Удалённое сообщение · %@", @"Deleted message · %@"), author]
                                : MxHookTxt(@"Удалённое сообщение", @"Deleted message");
    UILabel *textLabel = (UILabel *)[card.contentView viewWithTag:13];
    textLabel.text = textValue.length ? textValue : MxHookTxt(@"Текст недоступен", @"Text unavailable");
    UILabel *badge = (UILabel *)[card.contentView viewWithTag:14];
    NSString *badgeText = mxDeletedMediaBadge(entry);
    badge.text = badgeText ?: @"";
    badge.hidden = (badgeText.length == 0);
    UIImageView *thumb = (UIImageView *)[card.contentView viewWithTag:10];
    UIImage *image = mxJournalThumbnail(entry[@"photoPreview"]);
    if (!image && [entry[@"mediaFile"] isKindOfClass:NSString.class] &&
        ([entry[@"mediaKind"] isEqualToString:@"photo"] || [entry[@"mediaKind"] isEqualToString:@"image"])) {
        image = mxJournalSavedMediaThumbnail(entry[@"mediaFile"]);
    }
    thumb.image = image;
    thumb.hidden = (image == nil);
    card.accessibilityLabel = [NSString stringWithFormat:MxHookTxt(@"Удалённое сообщение: %@", @"Deleted message: %@"), textValue];
    card.accessibilityHint = MxHookTxt(@"Нажмите, чтобы открыть журнал чата", @"Tap to open the chat log");
    mxLayoutChatControls(vc.view);
    mxRaiseChatControl(vc, card);
    UIView *shield = [vc.view viewWithTag:kMxChatProtectionTag];
    mxRaiseChatControl(vc, shield);
}

static void mxUpdateChatDeletedPill(UIViewController *vc, BOOL refresh) {
    if (!vc) {
        mxLogChatUIReasonOnce(nil, "Refresh failed", "controller_nil");
        return;
    }
    if (!vc.isViewLoaded) {
        mxLogChatUIReasonOnce(vc, "Refresh failed", "view_not_loaded");
        return;
    }
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ mxUpdateChatDeletedPill(vc, refresh); });
        return;
    }
    MxDebugLogRecordChatUIStat(MxChatUIStatRefreshRequests, 1);
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    BOOL enabled = [d boolForKey:kAntiRevoke] || [d boolForKey:kAntiAutoDelete];
    UIView *existing = [vc.view viewWithTag:kMxChatDeletedPillTag];
    UIView *existingCard = [vc.view viewWithTag:kMxChatDeletedCardTag];
    int64_t activeAcc = [TLParser confirmedActiveAccountId];
    int64_t peerId = activeAcc > 0 ? mxExtractChatPeerId(vc) : 0;
    mxUpdateChatShield(vc, activeAcc, peerId, refresh);
    // Layout-only refreshes (viewDidLayoutSubviews) must not re-read the
    // deleted journal when account/peer/feature state has not changed.
    BOOL showPill = mxBoolDefaultTrue(kShowDeletedPill);
    if (mxHideAllOverlaysEnabled()) showPill = NO;
    static char kMxPillCacheKey;
    if (!refresh) {
        NSArray *cached = objc_getAssociatedObject(vc, &kMxPillCacheKey);
        BOOL pillStillPresent = (cached.count == 5 && [cached[4] unsignedIntegerValue] == 0) || existing != nil;
        if (cached.count == 5 &&
            pillStillPresent &&
            [cached[0] longLongValue] == activeAcc &&
            [cached[1] longLongValue] == peerId &&
            [cached[2] boolValue] == enabled &&
            [cached[3] boolValue] == showPill) {
            if (MxTestRecorderIsActive() && activeAcc > 0 && peerId != 0) {
                mxTraceChatStateForChat(activeAcc, peerId, [TLParser deletedMessagesLogForPeer:peerId]);
            }
            mxLayoutChatControls(vc.view);
            return;
        }
    }
    if (!enabled || !showPill) {
        [existing removeFromSuperview];
        [existingCard removeFromSuperview];
        objc_setAssociatedObject(vc, &kMxPillCacheKey, @[@(activeAcc), @(peerId), @(enabled), @(showPill), @(0)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        mxLogChatUIReasonOnce(vc, "Local entry removed", "feature_disabled");
        return;
    }
    if (activeAcc <= 0) {
        [existing removeFromSuperview];
        [existingCard removeFromSuperview];
        objc_setAssociatedObject(vc, &kMxPillCacheKey, @[@(activeAcc), @(peerId), @(enabled), @(showPill), @(0)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        MxDebugLogRecordChatUIStat(MxChatUIStatAccountResFailure, 1);
        mxLogChatUIReasonOnce(vc, "Render failed", "account_unresolved");
        return;
    }
    if (peerId == 0) {
        [existing removeFromSuperview];
        [existingCard removeFromSuperview];
        objc_setAssociatedObject(vc, &kMxPillCacheKey, @[@(activeAcc), @(peerId), @(enabled), @(showPill), @(0)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    NSArray<NSDictionary *> *items = [TLParser deletedMessagesLogForPeer:peerId];
    mxTraceChatOpen(activeAcc, peerId, items.count);
    if (items.count == 0) {
        [existing removeFromSuperview];
        [existingCard removeFromSuperview];
        objc_setAssociatedObject(vc, &kMxPillCacheKey, @[@(activeAcc), @(peerId), @(enabled), @(showPill), @(0)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        mxLogChatUIReasonOnce(vc, "No matching entries", "empty_history");
        return;
    }
    MxDebugLogRecordChatUIStat(MxChatUIStatDeletedEntriesFound, (int64_t)items.count);
    MX_LOG_DEBUG(MxLogCatChatUI, "Deleted entries found");
    mxLogChatUIReasonOnce(vc, "Chat history available via pill", "scoped_log");
    mxTraceChatStateForChat(activeAcc, peerId, items);

    UIVisualEffectView *pill = [existing isKindOfClass:[UIVisualEffectView class]]
        ? (UIVisualEffectView *)existing
        : nil;
    MxChatDeletedPillHelper *helper = pill ? objc_getAssociatedObject(pill, @selector(didTapPill:)) : nil;
    if (!pill) {
        pill = [[MxChatControlPill alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial]];
        pill.tag = kMxChatDeletedPillTag;
        pill.layer.cornerRadius = 16.0;
        pill.layer.masksToBounds = YES;
        pill.layer.borderWidth = 0.5;
        pill.layer.borderColor = [UIColor colorWithWhite:0.5 alpha:0.25].CGColor;
        pill.isAccessibilityElement = YES;
        pill.accessibilityTraits = UIAccessibilityTraitButton;

        UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"trash.fill"]];
        iv.tag = 1;
        iv.tintColor = [UIColor systemRedColor];
        iv.frame = CGRectMake(10, 8, 16, 16);
        iv.contentMode = UIViewContentModeScaleAspectFit;
        [pill.contentView addSubview:iv];

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(30, 0, 32, 32)];
        lbl.tag = 2;
        lbl.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
        lbl.textColor = [UIColor labelColor];
        lbl.textAlignment = NSTextAlignmentCenter;
        [pill.contentView addSubview:lbl];

        helper = [[MxChatDeletedPillHelper alloc] init];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:helper action:@selector(didTapPill:)];
        [pill addGestureRecognizer:tap];
        objc_setAssociatedObject(pill, @selector(didTapPill:), helper, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        mxSetOverlayHidden(pill, NO);
        [vc.view addSubview:pill];
    } else {
        mxSetOverlayHidden(pill, NO);
    }

    helper.hostVC = vc;
    helper.peerId = peerId;
    UILabel *lbl = (UILabel *)[pill.contentView viewWithTag:2];
    lbl.text = [NSString stringWithFormat:@"%lu", (unsigned long)items.count];
    pill.accessibilityLabel = [NSString stringWithFormat:MxHookTxt(@"Удалённые сообщения: %lu", @"Deleted messages: %lu"), (unsigned long)items.count];
    objc_setAssociatedObject(vc, &kMxPillCacheKey, @[@(activeAcc), @(peerId), @(enabled), @(showPill), @(items.count)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    mxUpdateChatDeletedCard(vc, helper, activeAcc, peerId, items);
    UIView *card = [vc.view viewWithTag:kMxChatDeletedCardTag];
    if (card) mxSetOverlayHidden(card, NO);
    mxLayoutChatControls(vc.view);
    mxRaiseChatControl(vc, pill);
    UIView *shield = [vc.view viewWithTag:kMxChatProtectionTag];
    mxRaiseChatControl(vc, shield);
}

@interface UIViewController (MxChatObserversPrivate)
- (void)mxEnsureChatObservers;
- (void)mxRemoveChatObservers;
@end

%hook _TtC10TelegramUI18ChatControllerImpl
%new
- (void)mxEnsureChatObservers {
    if (objc_getAssociatedObject(self, "mxDeletedPillObs")) return;
    __weak UIViewController *weakSelf = (UIViewController *)self;
    id tok = [[NSNotificationCenter defaultCenter]
        addObserverForName:@"MxDeletedLogUpdated"
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *n) {
                    mxUpdateChatDeletedPill(weakSelf, YES);
                }];
    objc_setAssociatedObject(self, "mxDeletedPillObs", tok, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id policyToken = [NSNotificationCenter.defaultCenter addObserverForName:@"MxProtectionPolicyDidChange"
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            mxUpdateChatDeletedPill(weakSelf, YES);
        }];
    objc_setAssociatedObject(self, "mxProtectionObs", policyToken, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id layoutToken = [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification
        object:NSUserDefaults.standardUserDefaults queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            UIViewController *controller = weakSelf;
            if (controller.isViewLoaded) {
                mxUpdateChatDeletedPill(controller, YES);
                mxLayoutChatControls(controller.view);
            }
        }];
    objc_setAssociatedObject(self, "mxChatButtonsLayoutObs", layoutToken, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id accTok = [[NSNotificationCenter defaultCenter]
        addObserverForName:@"MxAccountDidChange"
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *n) {
                    UIViewController *s = weakSelf;
                    if (s && s.isViewLoaded) {
                        [[s.view viewWithTag:kMxChatDeletedPillTag] removeFromSuperview];
                        [[s.view viewWithTag:kMxChatProtectionTag] removeFromSuperview];
                        [[s.view viewWithTag:kMxChatDeletedCardTag] removeFromSuperview];
                        objc_setAssociatedObject(s, "mxCachedChatPeerKey", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        objc_setAssociatedObject(s, "mxChatCardDismissedKey", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    mxUpdateChatDeletedPill(s, YES);
                    MX_LOG_DEBUG(MxLogCatChatUI, "Account UI refreshed");
                }];
    objc_setAssociatedObject(self, "mxAccountChangeObs", accTok, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
%new
- (void)mxRemoveChatObservers {
    id layoutToken = objc_getAssociatedObject(self, "mxChatButtonsLayoutObs");
    if (layoutToken) {
        [NSNotificationCenter.defaultCenter removeObserver:layoutToken];
        objc_setAssociatedObject(self, "mxChatButtonsLayoutObs", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id policyToken = objc_getAssociatedObject(self, "mxProtectionObs");
    if (policyToken) {
        [NSNotificationCenter.defaultCenter removeObserver:policyToken];
        objc_setAssociatedObject(self, "mxProtectionObs", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id tok = objc_getAssociatedObject(self, "mxDeletedPillObs");
    if (tok) {
        [[NSNotificationCenter defaultCenter] removeObserver:tok];
        objc_setAssociatedObject(self, "mxDeletedPillObs", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id accTok = objc_getAssociatedObject(self, "mxAccountChangeObs");
    if (accTok) {
        [[NSNotificationCenter defaultCenter] removeObserver:accTok];
        objc_setAssociatedObject(self, "mxAccountChangeObs", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
- (void)viewDidLoad {
    %orig;
    @try {
        [TLParser inspectAndRegisterAccountContext:self];
        id context = nil;
        @try { context = [((id)self) valueForKey:@"context"]; } @catch (NSException *ignored) {}
        if (context) {
            [TLParser registerAccountContext:context];
        }
        Class tlParser = NSClassFromString(@"TLParser");
        if (context && [tlParser respondsToSelector:@selector(setSharedContext:)]) {
            [tlParser performSelector:@selector(setSharedContext:) withObject:context];
        }
        static dispatch_once_t chatOnce;
        dispatch_once(&chatOnce, ^{
            MxDebugLogSetModuleStatus("ChatScreen", YES, "attached");
            MX_LOG_DEBUG(MxLogCatUI, "Chat controller attached");
        });
        MxDebugLogRecordChatUIStat(MxChatUIStatControllersAttached, 1);
        MX_LOG_DEBUG(MxLogCatChatUI, "Controller attached");
        [self mxEnsureChatObservers];
    } @catch (NSException *e) {}
}
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    @try { [self mxEnsureChatObservers]; } @catch (NSException *e) {}
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    MxDebugLogRecordChatUIStat(MxChatUIStatControllersVisible, 1);
    MX_LOG_DEBUG(MxLogCatChatUI, "Controller appeared");
    @try { [TLParser inspectAndRegisterAccountContext:self]; } @catch (NSException *e) {}
    mxUpdateChatDeletedPill((UIViewController *)self, YES);
}
- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    @try { [self mxRemoveChatObservers]; } @catch (NSException *e) {}
    UIViewController *vc = (UIViewController *)self;
    UIView *v = vc.isViewLoaded ? vc.view : nil;
    if (v) {
        UIView *shield = [v viewWithTag:kMxChatProtectionTag];
        UIView *pill = [v viewWithTag:kMxChatDeletedPillTag];
        UIView *card = [v viewWithTag:kMxChatDeletedCardTag];
        if (shield) mxSetOverlayHidden(shield, YES);
        if (pill) mxSetOverlayHidden(pill, YES);
        if (card) mxSetOverlayHidden(card, YES);
    }
}
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    MX_LOG_DEBUG(MxLogCatChatUI, "Controller disappeared");
}
- (void)viewDidLayoutSubviews {
    %orig;
    mxUpdateChatDeletedPill((UIViewController *)self, NO);
}
- (void)dealloc {
    [self mxRemoveChatObservers];
    %orig;
}
%end

%hook _TtC10TelegramUI22TelegramRootController
- (void)loadView {
    %orig;
    @try {
        [TLParser inspectAndRegisterAccountContext:self];
        id context = nil;
        @try { context = [((id)self) valueForKey:@"context"]; } @catch (NSException *ignored) {}
        if (context) {
            [TLParser registerAccountContext:context];
        }
        Class tlParser = NSClassFromString(@"TLParser");
        if (context && [tlParser respondsToSelector:@selector(setSharedContext:)]) {
            [tlParser performSelector:@selector(setSharedContext:) withObject:context];
        }
    } @catch (NSException *e) {}
}
%end

%group CallConfirmHooks

%hook ASControlNode
- (void)sendActionsForControlEvents:(NSUInteger)controlEvents withEvent:(UIEvent *)event {
    if (controlEvents == (1 << 4) && atomic_load(&sMxConfirmCalls)) { // ASControlNodeEventTouchUpInside
        NSString *label = [(id)self accessibilityLabel];
        if (label && label.length > 0) {
            static NSSet *callLabels = nil;
            static NSSet *videoLabels = nil;
            static dispatch_once_t labelsOnce;
            dispatch_once(&labelsOnce, ^{
                callLabels = [NSSet setWithArray:@[@"call", @"позвонить", @"звонок"]];
                videoLabels = [NSSet setWithArray:@[@"video", @"видео", @"video call", @"видеозвонок"]];
            });
            NSString *lower = [label lowercaseString];
            BOOL isCall = [callLabels containsObject:lower];
            BOOL isVideo = [videoLabels containsObject:lower];
            
            if (isCall || isVideo) {
                UIViewController *rootVC = mxTopViewController();
                if (rootVC) {
                    NSString *confirmTitle = isVideo ? MxHookTxt(@"Видеозвонок", @"Video Call") : MxHookTxt(@"Позвонить", @"Call");
                    NSString *alertTitle = isVideo ? MxHookTxt(@"Начать видеозвонок?", @"Start Video Call?") : MxHookTxt(@"Начать звонок?", @"Start Call?");
                    
                    UIAlertController *alert = [UIAlertController alertControllerWithTitle:alertTitle
                                                                                   message:nil
                                                                            preferredStyle:UIAlertControllerStyleAlert];
                    
                    [alert addAction:[UIAlertAction actionWithTitle:MxHookTxt(@"Отмена", @"Cancel")
                                                             style:UIAlertActionStyleCancel
                                                           handler:nil]];
                    [alert addAction:[UIAlertAction actionWithTitle:confirmTitle
                                                             style:UIAlertActionStyleDefault
                                                           handler:^(UIAlertAction *action) {
                        %orig(controlEvents, event);
                    }]];

                    mxProtectMenuController(alert);

                    [rootVC presentViewController:alert animated:YES completion:nil];
                    return;
                }
            }
        }
    }
    %orig;
}
%end

%end // CallConfirmHooks

%group SiriBypassHooks
%hook INPreferences

+ (void)initialize {
}

+ (instancetype)sharedPreferences {
    return nil;
}

+ (instancetype)alloc {
    return nil;
}

+ (instancetype)new {
    return nil;
}

- (instancetype)init {
    return nil;
}

+ (NSInteger)siriAuthorizationStatus {
    return 0; // INSiriAuthorizationStatusNotDetermined
}

+ (void)requestSiriAuthorization:(void (^)(NSInteger status))routine {
    if (routine) {
        routine(0);
    }
}

%end
%end // SiriBypassHooks

// ============================================================
// Download Stories: auto-save story to camera roll when opened.
// Hooks StoryItemSetContainerComponent.View — calls requestSave
// automatically when the story becomes visible.
//
// The class name carried a length of 32 for a 30-character class, so
// objc_getClass returned nil and this never bound. Corrected against
// release-12.9.2.
//
// Binding it is necessary but not sufficient: -requestSave is
// `private func requestSave()` in StoryItemSetContainerComponent.swift with no
// @objc, so it has no selector and the call below still cannot land. Saving a
// story needs a different route — the Save entry in the story's own context
// menu, or saveToCameraRoll reached some other way. Left wired up so that route
// only has to be filled in here.
// ============================================================
%hook UIScrollView
- (void)setContentOffset:(CGPoint)contentOffset {
    %orig;
    if (self.contentSize.height <= self.bounds.size.height + 1.0) return;
    UIView *sv = self.superview;
    if (!sv) return;
    UIView *sv2 = sv.superview;
    // Fast skip for chat/list scroll views: only rescan subviews when parent
    // hierarchy or subview counts actually change.
    NSUInteger sig = ((uintptr_t)sv) ^ ((uintptr_t)sv2 << 1) ^ (sv.subviews.count << 4) ^ (sv2 ? (sv2.subviews.count << 12) : 0);
    NSNumber *cachedSig = objc_getAssociatedObject(self, kMxScrollScanSigKey);
    if (cachedSig && cachedSig.unsignedIntegerValue == sig) return;

    UIView *eyeBtn = nil;
    UIView *infoBtn = nil;
    UIView *host = nil;
    UIView *candidates[2] = { sv, sv2 };
    for (int i = 0; i < 2; i++) {
        UIView *c = candidates[i];
        if (!c) continue;
        for (UIView *sub in c.subviews) {
            if (sub.tag == kMxGhostExceptionButtonTag) { eyeBtn = sub; host = c; }
            else if (sub.tag == kMxPeerInfoButtonTag) { infoBtn = sub; host = c; }
        }
        if (host) break;
    }
    if (!host) {
        objc_setAssociatedObject(self, kMxScrollScanSigKey, @(sig), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    BOOL shouldHide = (contentOffset.y + self.contentInset.top > 25.0);
    NSNumber *prev = objc_getAssociatedObject(host, kMxScrolledHiddenKey);
    if (prev && prev.boolValue == shouldHide) return;
    objc_setAssociatedObject(host, kMxScrolledHiddenKey, @(shouldHide), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (eyeBtn) eyeBtn.userInteractionEnabled = !shouldHide;
    if (infoBtn) infoBtn.userInteractionEnabled = !shouldHide;
    [UIView animateWithDuration:0.16
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                     animations:^{
        CGFloat a = shouldHide ? 0.0 : 1.0;
        CGAffineTransform t = shouldHide ? CGAffineTransformMakeScale(0.88, 0.88) : CGAffineTransformIdentity;
        if (eyeBtn) { eyeBtn.alpha = a; eyeBtn.transform = t; }
        if (infoBtn) { infoBtn.alpha = a; infoBtn.transform = t; }
    } completion:nil];
}
%end

%hook _TtCC22StoryPeerListComponent22StoryPeerListComponent4View

- (void)layoutSubviews {
    %orig;
    if (atomic_load(&sMxHideStories)) {
        self.hidden = YES;
        self.alpha = 0.0;
        self.userInteractionEnabled = NO;
    }
}

- (void)didMoveToWindow {
    %orig;
    if (atomic_load(&sMxHideStories)) {
        self.hidden = YES;
        self.alpha = 0.0;
        self.userInteractionEnabled = NO;
    }
}

%end

%hook _TtCC20StoryContainerScreen30StoryItemSetContainerComponent4View

- (void)didMoveToWindow {
    %orig;
    if (!atomic_load(&sMxDownloadStories)) return;
    if (!self.window) return;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.window) return;
        @try {
            if (atomic_load(&sMxDownloadStories)) {
                [strongSelf requestSave];
            }
        } @catch (NSException *e) {}
    });
}

%end

__attribute__((constructor))
static void hook() {
    // Bail out immediately inside app extensions (NotificationServiceExtensionv1,
    // ShareExtension, WidgetExtension, etc.) so we never hook MTProto, load
    // Intents.framework, or touch mx_data/ inside the 24 MB extension sandbox.
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) {
        return;
    }
    if (mxIsSafeModeThisLaunch()) {
        return;
    }

    NSLog(@"[Mx] Tweak initializing...");

    // Intents.framework is loaded on the second runloop turn rather than here.
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            [[NSBundle bundleWithPath:@"/System/Library/Frameworks/Intents.framework"] load];
            Class inPreferencesClass = objc_getClass("INPreferences");
            if (inPreferencesClass) {
                %init(SiriBypassHooks, INPreferences = inPreferencesClass);
                NSLog(@"[Mx] SiriBypassHooks initialized");
            } else {
                NSLog(@"[Mx] SiriBypassHooks init failed: INPreferences class not found");
            }
        } @catch (NSException *e) {
            NSLog(@"[Mx] SiriBypassHooks init failed: %@", e);
        }
    });

    [MxAntiRevokeUpdater shared];

    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        kDisableAllAds: @NO,
        kAntiRevoke: @NO,
        kAntiEdit: @NO,
        kAntiSelfDestruct: @NO,
        kHideStories: @NO,
        kDownloadStories: @NO,
        kDisableMessageReadReceipt: @NO,
        kDisableStoriesReadReceipt: @NO,
        kDisableOnlineStatus: @NO,
        kDisableTypingStatus: @NO,
        kHideDisappearingLabel: @NO,
        kDeleteBanner: @NO,
        kShowDeletedPill: @YES,
        kHideMxDuringCapture: @NO,
        kProtectMxMenuCapture: @NO,
        kConfirmCalls: @YES,
        kHideMxBadge: @YES
    }];

    mxRefreshUIPrefs();
    for (NSNotificationName name in @[UIScreenCapturedDidChangeNotification, UIApplicationDidBecomeActiveNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            mxRefreshCaptureVisibility();
        }];
    }
    [[NSNotificationCenter defaultCenter]
        addObserverForName:NSUserDefaultsDidChangeNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *note) {
                    mxRefreshUIPrefs();
                    mxRelayoutProfileOverlays();
                }];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        %init(
            _TtC10TelegramUI30ChatPresentationInterfaceState = objc_getClass("_TtC10TelegramUI30ChatPresentationInterfaceState"),
            _TtC30ChatPresentationInterfaceState30ChatPresentationInterfaceState = objc_getClass("_TtC30ChatPresentationInterfaceState30ChatPresentationInterfaceState"),
            _TtC10TelegramUI18ChatControllerImpl = mxChatControllerClass()
        );

        if ([TLParser confirmedActiveAccountId] == 0) mxResolveLaunchAccount();
        @try {
            Class asControlNodeClass = objc_getClass("ASControlNode");
            if (asControlNodeClass) {
                %init(CallConfirmHooks, ASControlNode = asControlNodeClass);
                NSLog(@"[Mx] CallConfirmHooks initialized");
            }
        } @catch (NSException *e) {
            NSLog(@"[Mx] CallConfirmHooks init failed: %@", e);
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            showWelcomeAlertIfNeeded();
        });

        // Download Speed Boost — find FetchImpl.Impl via runtime class scan.
        // The class name contains "FetchImpl" and "Impl" and lives in TelegramCore.
        // We swizzle the init method to intercept defaultPartSize and maxPendingParts.
        //
        // Skipped entirely when the feature is off. The scan walks every class
        // registered in the process — tens of thousands in this app — and used
        // to run on every launch whether or not anything came of it.
        if ([[NSUserDefaults standardUserDefaults] integerForKey:kDownloadSpeedBoost] > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [MxDownloadBoost install];
            });
        }
    });
 }
