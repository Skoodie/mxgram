#import "Headers.h"
#import "../GhostExceptions.h"
#import "../Headers.h"
#import "../Logger/Logger.h"
#import "../MxSettingsHelpers.h"
#import "../MxProtectionPolicy.h"
#import "MxMessageProtectionViewController.h"
#import "MxOverlaySettingsViewController.h"
#import "MxContentSheet.h"
#import "MxUpdateChecker.h"
#import "MxBuildInfo.h"
#import "MxProfileTrackingViewController.h"
#import "MxDebugLogViewController.h"
#import "MxDesignSystem.h"
#import "Icons.h"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#define TGLoc(key) [MxLocalization localizedStringForKey:(key)]

static inline BOOL mxIsRussian(void) {
  NSString *lang = [[NSUserDefaults standardUserDefaults] stringForKey:@"MxLanguage"];
  if (!lang.length) lang = [NSLocale preferredLanguages].firstObject ?: @"en";
  return [[lang lowercaseString] hasPrefix:@"ru"];
}
#define MxTxt(ru, en) (mxIsRussian() ? (ru) : (en))

static void mxStyleButtonCaptureToggle(MXSettingsRowCell *cell, NSString *key) {
  BOOL enabled = ![key isEqualToString:kProtectMxButtonsCapture] ||
      ![NSUserDefaults.standardUserDefaults boolForKey:kHideAllOverlays];
  cell.toggleSwitch.enabled = enabled;
  cell.toggleSwitch.onTintColor = enabled ? UIColor.systemGreenColor : UIColor.systemGrayColor;
  cell.toggleSwitch.thumbTintColor = enabled ? nil : UIColor.systemGray3Color;
  cell.toggleSwitch.alpha = enabled ? 1.0 : 0.55;
  cell.titleLabel.alpha = cell.subtitleLabel.alpha = enabled ? 1.0 : 0.45;
}

// Declared up here rather than beside the data source because methods above it
// reload sections by index too — didChangeFakeLocation used a literal 3, which
// silently pointed at the wrong section the moment a section was inserted.
typedef NS_ENUM(NSInteger, TABLE_VIEW_SECTIONS) {
  GHOST_MODE = 0,
  GHOST_EXCEPTIONS = 1,
  MESSAGES = 2,
  CONTENT = 3,
  MEDIA = 4,
  TOOLS = 5,
  LANGUAGE = 6,
  CREDITS = 7,
};

static const void *kMxSwitchKeyAssoc = &kMxSwitchKeyAssoc;

@class MXMenuSource;
@class MxSearchableLogViewController;
@class MxCompatibilityViewController;
@interface Mx () <UISearchBarDelegate>
+ (NSDictionary<NSString *, NSNumber *> *)compatibilityCountersWithStats:(NSDictionary *)stats;
+ (void)populateCompatibility:(MxCompatibilityViewController *)vc;
@property(nonatomic, strong) MXMenuSource *menuSource;
@property(nonatomic, strong) UIBarButtonItem *menuSearch;
@property(nonatomic, weak) Mx *menuParent;
@property(nonatomic, strong) NSNumber *menuRoute;
@property(nonatomic) BOOL menuFocusSearch;
@property(nonatomic, strong) UITableView *tableView;
@property(nonatomic, strong) NSString *cacheSize;
@property(nonatomic, strong) UIView *announcementsContainer;
@property(nonatomic, strong) NSArray *announcementsData;
@property(nonatomic, assign) BOOL isGhostModeExpanded;
@property(nonatomic, assign) BOOL isMessagesExpanded;
@property(nonatomic, assign) BOOL isContentExpanded;
@property(nonatomic, assign) BOOL isMediaExpanded;
@property(nonatomic, assign) BOOL isToolsExpanded;
@property(nonatomic, assign) BOOL hasPendingChanges;
@property(nonatomic, assign) uint64_t lastAccountStateVersion;
@property(nonatomic, strong) UIBarButtonItem *applyBarItem;
@property(nonatomic, strong) MXSettingsApplyBar *applyBar;
@property(nonatomic, strong) UISearchBar *searchBar;
@property(nonatomic, strong) UILabel *statusBadgeLabel;
@property(nonatomic, copy) NSString *searchQuery;
@property(nonatomic, strong) NSArray<NSDictionary *> *filteredRows;
@property(nonatomic, copy) NSArray<NSDictionary *> *ghostExceptionsSnapshot;
@property(nonatomic, assign) int64_t ghostExceptionsAccountId;
@property(nonatomic, weak) UIAlertController *ghostRenameAlert;
@property(nonatomic, copy) NSString *bannerPreviewToken;
- (NSString *)switchKeyForIndexPath:(NSIndexPath *)indexPath;
- (NSString *)sizeOfUglyFileFixDirectory;
- (NSString *)downloadBoostSubtitle;
- (void)showDownloadBoostSelector;
- (NSString *)customStarsSubtitle;
- (void)showCustomStarsPrompt;
- (void)reloadGhostExceptions;
- (void)ghostExceptionsChanged:(NSNotification *)note;
- (BOOL)canUseGhostException:(NSDictionary *)entry;
- (void)showProfileTrackingScreen;
- (void)openProfileForException:(NSDictionary *)entry;
- (void)showRenamePromptForException:(NSDictionary *)entry;
- (void)showLocationSelectorEnablingAfterSelection:(BOOL)enableAfterSelection;
- (void)showDebugLogScreen;
+ (NSArray<NSString *> *)ghostSubFeatureKeys;
- (void)markPendingChanges;
- (BOOL)anyGhostSubFeatureEnabled;
- (void)presentApplyFrom:(UIViewController *)presenter;
- (MxSearchableLogViewController *)makeUnifiedMessageLogWithInitialTab:(NSInteger)initialTab;
@end

@interface MxSearchableLogViewController : UIViewController <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property(nonatomic, copy) NSString *emptyMessage;
@property(nonatomic, strong) NSArray<NSDictionary *> *allItems;
@property(nonatomic, strong) NSArray<NSDictionary *> *deletedItems;
@property(nonatomic, strong) NSArray<NSDictionary *> *editedItems;
@property(nonatomic, strong) NSArray<NSDictionary *> *profileItems;
@property(nonatomic, strong) NSArray<NSDictionary *> *filteredItems;
@property(nonatomic, assign) int64_t scopedAccountId;
@property(nonatomic, assign) uint64_t lastAccountStateVersion;
@property(nonatomic, copy) void (^clearHandler)(void);
@property(nonatomic, copy) void (^clearTabHandler)(NSInteger tabIndex, int64_t expectedAccountId);
@property(nonatomic, copy) void (^accountReloadHandler)(MxSearchableLogViewController *vc);
@property(nonatomic, assign) BOOL showTypeFilter;
@property(nonatomic, assign) BOOL unifiedMode;
@property(nonatomic, assign) NSInteger initialTab;
@property(nonatomic) int32_t journalFocusMessageId;
@property(nonatomic) uint64_t journalFocusVersion;
@property(nonatomic, strong) UITableView *tableView;
@property(nonatomic, strong) UISearchBar *searchBar;
@property(nonatomic, strong) UISegmentedControl *sourceControl;
@property(nonatomic, strong) UIButton *typeControl;
@property(nonatomic, strong) UILabel *journalAccountLabel;
@property(nonatomic, strong) UIView *journalAccountDot;
@property(nonatomic, strong) UIStackView *journalAccountCard;
@property(nonatomic) NSInteger journalType;
@property(nonatomic) int64_t journalPeer;
@property(nonatomic, copy) NSString *journalPeerTitle;
@property(nonatomic, strong) UIButton *journalPeerFilter;
@property(nonatomic, copy) NSArray<NSArray<NSDictionary *> *> *journalSections;
@property(nonatomic, copy) NSArray<NSString *> *journalSectionTitles;
@property(nonatomic, copy) NSDictionary *expandedEdit;
@property(nonatomic, strong) NSURL *journalExportDirectory;
@property(nonatomic, weak) UIViewController *journalExportPresentation;
- (void)layoutJournalHeader;
- (void)applyLogFilter;
- (void)mxApplyRequestedMessageFocus;
- (BOOL)canUseJournalMenuForAccount:(int64_t)account;
- (BOOL)canMutateJournalEntry:(NSDictionary *)entry account:(int64_t)account version:(uint64_t)version;
- (void)removeJournalEntry:(NSDictionary *)entry account:(int64_t)account version:(uint64_t)version;
- (void)chooseJournalExportForPeer:(int64_t)peer account:(int64_t)account;
- (void)exportJournalPeer:(int64_t)peer account:(int64_t)account version:(uint64_t)version format:(NSString *)format;
- (void)clearJournalExport;
- (void)closeJournalPresentation;
@end

static NSURL *MxLogChatURLForEntry(NSDictionary *entry) {
  NSString *username = entry[@"username"];
  int64_t peer = [entry[@"peer"] longLongValue];
  if ([username isKindOfClass:[NSString class]] && username.length > 0) {
    return [NSURL URLWithString:[NSString stringWithFormat:@"tg://resolve?domain=%@", username]];
  }
  if (peer > 0) {
    return [NSURL URLWithString:[NSString stringWithFormat:@"tg://openmessage?user_id=%lld", peer]];
  }
  if (peer < -1000000000000LL) {
    long long cid = -peer - 1000000000000LL;
    return [NSURL URLWithString:[NSString stringWithFormat:@"tg://openmessage?chat_id=%lld", cid]];
  }
  if (peer < 0) {
    return [NSURL URLWithString:[NSString stringWithFormat:@"tg://openmessage?chat_id=%lld", -peer]];
  }
  return nil;
}

#include "MxJournalCard.inc"
#include "MxJournalStorage.inc"

// Swiftgram 25c6e3b6 OpenUrl.swift handles user?id as local CloudUser peer info.
// Message authors and chat peers are distinct identities. Never use a group
// username as an author's profile when a message has no confirmed sender.
static NSURL *MxLogProfileURLForEntry(NSDictionary *entry) {
  int64_t author = [entry[@"authorId"] longLongValue];
  if (author <= 0) author = [entry[@"fromId"] longLongValue];
  if (author > 0) {
    return [NSURL URLWithString:[NSString stringWithFormat:@"tg://user?id=%lld", author]];
  }
  int64_t peer = [entry[@"peer"] longLongValue];
  if (peer <= 0) return nil;
  NSString *username = entry[@"username"];
  if ([username isKindOfClass:NSString.class]) {
    if ([username hasPrefix:@"@"]) username = [username substringFromIndex:1];
    NSCharacterSet *valid = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"];
    if (username.length && [username rangeOfCharacterFromSet:valid.invertedSet].location == NSNotFound) {
      return [NSURL URLWithString:[NSString stringWithFormat:@"tg://resolve?domain=%@&profile", username]];
    }
  }
  return [NSURL URLWithString:[NSString stringWithFormat:@"tg://user?id=%lld", peer]];
}

static NSString *MxLogChatActionTitle(NSDictionary *entry) {
  int64_t peer = [entry[@"peer"] longLongValue];
  NSString *type = entry[@"type"];
  if ([type isEqualToString:@"group"]) return TGLoc(@"MX82_OPEN_GROUP");
  if ([type isEqualToString:@"channel"] || peer < -1000000000000LL) return TGLoc(@"MX82_OPEN_CHANNEL");
  if (peer < 0) return TGLoc(@"MX82_OPEN_GROUP");
  return TGLoc(@"MX82_OPEN_CHAT");
}

@implementation MxSearchableLogViewController

- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];

  self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
  self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
  self.tableView.dataSource = self;
  self.tableView.delegate = self;
  self.tableView.rowHeight = UITableViewAutomaticDimension;
  self.tableView.estimatedRowHeight = 118.0;
  self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
  self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
  self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
  [self.tableView registerClass:MXJournalCard.class forCellReuseIdentifier:@"mx.journal"];
  self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

  UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 1)];
  if (self.unifiedMode) {
    UIView *dot = [UIView new];
    dot.backgroundColor = UIColor.systemGreenColor;
    dot.layer.cornerRadius = 4;
    [dot.widthAnchor constraintEqualToConstant:8].active = YES;
    [dot.heightAnchor constraintEqualToConstant:8].active = YES;
    self.journalAccountDot = dot;
    self.journalAccountLabel = [UILabel new];
    self.journalAccountLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    self.journalAccountLabel.adjustsFontForContentSizeCategory = YES;
    self.journalAccountLabel.numberOfLines = 0;
    self.journalAccountCard = [[UIStackView alloc] initWithArrangedSubviews:@[dot, self.journalAccountLabel]];
    self.journalAccountCard.alignment = UIStackViewAlignmentCenter;
    self.journalAccountCard.spacing = 10;
    self.journalAccountCard.layoutMargins = UIEdgeInsetsMake(9, 13, 9, 13);
    self.journalAccountCard.layoutMarginsRelativeArrangement = YES;
    self.journalAccountCard.backgroundColor = [MXSettingsStyle cardBackgroundColor];
    self.journalAccountCard.layer.cornerRadius = 16;
    self.journalAccountCard.layer.cornerCurve = kCACornerCurveContinuous;
    [header addSubview:self.journalAccountCard];

    self.sourceControl = [[UISegmentedControl alloc] initWithItems:@[
      MxTxt(@"Удалённые", @"Deleted"), MxTxt(@"Изменённые", @"Edited"), MxTxt(@"Профили", @"Profiles")
    ]];
    self.sourceControl.selectedSegmentTintColor = UIColor.systemIndigoColor;
    [self.sourceControl setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.whiteColor}
                                      forState:UIControlStateSelected];
    self.sourceControl.selectedSegmentIndex = MAX(0, MIN(2, self.initialTab));
    [self.sourceControl addTarget:self action:@selector(sourceTabChanged) forControlEvents:UIControlEventValueChanged];
    [header addSubview:self.sourceControl];
  }

  self.searchBar = [UISearchBar new];
  self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
  self.searchBar.placeholder = MxTxt(@"Поиск по записям…", @"Search entries…");
  self.searchBar.delegate = self;
  self.searchBar.hidden = YES;
  [header addSubview:self.searchBar];

  if (self.showTypeFilter || self.unifiedMode) {
    self.typeControl = [UIButton buttonWithType:UIButtonTypeSystem];
    self.typeControl.backgroundColor = [MXSettingsStyle cardBackgroundColor];
    self.typeControl.layer.cornerRadius = 11;
    self.typeControl.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    self.typeControl.showsMenuAsPrimaryAction = YES;
    [header addSubview:self.typeControl];
    [self updateJournalFilterMenu];
  }
  if (self.unifiedMode) {
    self.journalPeerFilter = [UIButton buttonWithType:UIButtonTypeSystem];
    self.journalPeerFilter.backgroundColor = [MXSettingsStyle cardBackgroundColor];
    self.journalPeerFilter.layer.cornerRadius = 11;
    self.journalPeerFilter.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    self.journalPeerFilter.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    self.journalPeerFilter.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.journalPeerFilter.hidden = YES;
    [self.journalPeerFilter addTarget:self action:@selector(clearJournalPeerFilter) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:self.journalPeerFilter];
  }
  self.tableView.tableHeaderView = header;

  [self.view addSubview:self.tableView];
  [NSLayoutConstraint activateConstraints:@[
    [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
    [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
  ]];

  [self syncActiveSourceItems];
  if (self.unifiedMode) [TLParser pruneMessageJournalForAccountId:self.scopedAccountId];
  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(mxRefreshScopedLog:)
                                               name:@"MxDeletedLogUpdated" object:nil];

  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(didChangeAccount:)
                                               name:@"MxAccountDidChange"
                                             object:nil];
}

- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  [self mxApplyRequestedMessageFocus];
  // This event describes a local deleted-message preview actually visible in
  // the unified, chat-scoped journal. Creating/reloading a hidden table is not
  // evidence that UIKit presented it, nor that native chat history rendered it.
  int64_t account = self.scopedAccountId;
  uint64_t version = [TLParser accountStateVersion];
  if (!self.unifiedMode || self.journalPeer == 0 || self.sourceControl.selectedSegmentIndex != 0 ||
      account <= 0 || account != [TLParser confirmedActiveAccountId] || !self.view.window) return;
  [self.tableView layoutIfNeeded];
  for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
    NSDictionary *entry = [self journalEntryAtIndexPath:path];
    NSDictionary *record = entry[@"journalRecord"];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
    if (![record isKindOfClass:NSDictionary.class] || ![entry[@"journalKind"] isEqualToString:@"deleted"] ||
        [entry[@"accountId"] longLongValue] != account || [record[@"accountId"] longLongValue] != account ||
        [entry[@"peer"] longLongValue] != self.journalPeer || [record[@"peer"] longLongValue] != self.journalPeer ||
        !cell.window || cell.hidden || !CGRectIntersectsRect(cell.frame, self.tableView.bounds)) continue;
    if (account != [TLParser confirmedActiveAccountId] || version != [TLParser accountStateVersion]) return;
    BOOL messageMatches = [entry[@"msgId"] intValue] > 0 && [entry[@"msgId"] intValue] == [record[@"id"] intValue];
    BOOL snapshotAvailable = [entry[@"subtitle"] length] > 0 || [entry[@"photoPreview"] length] > 0 || [entry[@"mediaFile"] length] > 0;
    BOOL notificationPreviewAvailable = [record[@"source"] isEqualToString:@"notification"];
    MxDebugLogNSECorrelationEvent(MxLogLevelDebug, MxLogCatAntiDelete, "Local preview displayed", "scoped_journal_visible",
                                  YES, YES, YES, YES, YES, messageMatches,
                                  snapshotAvailable, notificationPreviewAvailable, NO, NO, YES);
    break;
  }
}

- (void)dealloc {
  if (_journalExportDirectory) [NSFileManager.defaultManager removeItemAtURL:_journalExportDirectory error:nil];
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)mxRefreshScopedLog:(NSNotification *)note {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self mxRefreshScopedLog:note]; });
    return;
  }
  int64_t owner = [note.userInfo[@"accountId"] longLongValue];
  if (!self.unifiedMode || !self.accountReloadHandler || self.scopedAccountId <= 0 ||
      self.scopedAccountId != [TLParser confirmedActiveAccountId] || (owner && owner != self.scopedAccountId)) return;
  self.accountReloadHandler(self);
  [self syncActiveSourceItems];
}

- (void)didChangeAccount:(NSNotification *)note {
  if (!NSThread.isMainThread) {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakSelf didChangeAccount:note];
    });
    return;
  }
  NSNumber *verNum = note.userInfo[@"stateVersion"];
  if (verNum) {
    uint64_t ver = verNum.unsignedLongLongValue;
    if (ver > 0 && ver < self.lastAccountStateVersion) {
      return;
    }
    self.lastAccountStateVersion = ver;
  }
  [self.journalExportPresentation dismissViewControllerAnimated:NO completion:nil];
  self.journalExportPresentation = nil;
  [self clearJournalExport];
  self.allItems = @[];
  self.deletedItems = @[];
  self.editedItems = @[];
  self.profileItems = @[];
  self.filteredItems = @[];
  self.journalSections = @[];
  self.journalSectionTitles = @[];
  self.expandedEdit = nil;
  self.journalFocusMessageId = 0;
  self.journalType = 0;
  self.journalPeer = 0;
  self.journalPeerTitle = nil;
  [self updateJournalFilterMenu];
  if (self.searchBar) {
    self.searchBar.text = @"";
  }
  NSString *mediaPresentation = self.presentedViewController.viewIfLoaded.accessibilityIdentifier;
  if ([mediaPresentation isEqualToString:@"MxJournalPhotoPreview"] ||
      [mediaPresentation isEqualToString:@"MxJournalSavedMediaShare"]) {
    [self.presentedViewController dismissViewControllerAnimated:NO completion:nil];
  }
  self.navigationItem.rightBarButtonItem = nil;
  [self.tableView reloadData];
  MX_LOG_INFO(MxLogCatUI, "Log cache invalidated");

  BOOL invalidated = [note.userInfo[@"invalidated"] boolValue];
  self.scopedAccountId = invalidated ? 0 : [TLParser confirmedActiveAccountId];
  if (self.accountReloadHandler) {
    self.accountReloadHandler(self);
  }
  [self syncActiveSourceItems];
  MX_LOG_INFO(MxLogCatUI, "Account UI refreshed");
}

- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  [self layoutJournalHeader];
}

- (void)layoutJournalHeader {
  UIView *header = self.tableView.tableHeaderView;
  CGFloat width = CGRectGetWidth(self.tableView.bounds);
  if (!header || width <= 32) return;
  CGFloat y = 8;
  CGFloat innerWidth = width - 32;
  if (self.journalAccountCard) {
    CGRect textRect = [self.journalAccountLabel.text
        boundingRectWithSize:CGSizeMake(innerWidth - 44, CGFLOAT_MAX)
                     options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                  attributes:@{NSFontAttributeName: self.journalAccountLabel.font} context:nil];
    CGFloat height = MAX(44, ceil(textRect.size.height) + 18);
    self.journalAccountCard.frame = CGRectMake(16, y, innerWidth, height);
    y += height + 10;
  }
  if (self.sourceControl) {
    self.sourceControl.frame = CGRectMake(16, y, innerWidth, 32);
    y += 40;
  }
  if (!self.searchBar.hidden) {
    self.searchBar.frame = CGRectMake(8, y, width - 16, 44);
    y += 48;
  }
  if (self.typeControl && !self.typeControl.hidden) {
    CGFloat filterWidth = MIN(innerWidth, MAX(100, [self.typeControl sizeThatFits:CGSizeMake(innerWidth, 34)].width));
    self.typeControl.frame = CGRectMake(16, y, filterWidth, 34);
    y += 42;
  }
  if (self.journalPeerFilter && !self.journalPeerFilter.hidden) {
    self.journalPeerFilter.frame = CGRectMake(16, y, innerWidth, 34);
    y += 42;
  }
  CGRect frame = CGRectMake(0, 0, width, y);
  if (!CGRectEqualToRect(header.frame, frame)) {
    header.frame = frame;
    self.tableView.tableHeaderView = header;
  }
}

- (void)updateJournalFilterMenu {
  NSArray<NSString *> *titles = @[MxTxt(@"Все чаты", @"All chats"),
    MxTxt(@"Личные", @"Private"), MxTxt(@"Группы", @"Groups"), MxTxt(@"Каналы", @"Channels")];
  NSMutableArray<UIAction *> *actions = [NSMutableArray arrayWithCapacity:titles.count];
  __weak typeof(self) weakSelf = self;
  for (NSInteger index = 0; index < (NSInteger)titles.count; index++) {
    UIAction *action = [UIAction actionWithTitle:titles[index] image:nil identifier:nil handler:^(__unused UIAction *sender) {
      typeof(self) owner = weakSelf;
      if (!owner) return;
      owner.journalType = index;
      [owner updateJournalFilterMenu];
      [owner layoutJournalHeader];
      [owner applyLogFilter];
    }];
    action.state = self.journalType == index ? UIMenuElementStateOn : UIMenuElementStateOff;
    [actions addObject:action];
  }
  self.typeControl.menu = [UIMenu menuWithTitle:@"" children:actions];
  [self.typeControl setTitle:[titles[self.journalType] stringByAppendingString:@"  ▾"] forState:UIControlStateNormal];
}

- (BOOL)hasJournalPeerFilter {
  return self.unifiedMode && self.journalPeer != 0 && self.sourceControl.selectedSegmentIndex != 2;
}

- (void)updateJournalPeerFilter {
  self.journalPeerFilter.hidden = ![self hasJournalPeerFilter];
  NSString *name = self.journalPeerTitle ?: MxTxt(@"Чат", @"Chat");
  [self.journalPeerFilter setTitle:[name stringByAppendingString:@"   ×"] forState:UIControlStateNormal];
  self.journalPeerFilter.accessibilityLabel = [NSString stringWithFormat:
      MxTxt(@"Снять фильтр чата %@", @"Remove chat filter for %@"), name];
}

- (void)clearJournalPeerFilter {
  self.journalPeer = 0;
  self.journalPeerTitle = nil;
  [self syncActiveSourceItems];
}

- (void)resetJournalFilters {
  self.searchBar.text = @"";
  self.journalType = 0;
  [self updateJournalFilterMenu];
  [self clearJournalPeerFilter];
}

- (void)toggleJournalSearch {
  self.searchBar.hidden = !self.searchBar.hidden;
  if (self.searchBar.hidden) {
    self.searchBar.text = @"";
    [self.searchBar resignFirstResponder];
    [self applyLogFilter];
  } else {
    [self.searchBar becomeFirstResponder];
  }
  [self layoutJournalHeader];
}

- (void)updateJournalAccountIndicator {
  if (!self.unifiedMode) return;
  int64_t account = self.scopedAccountId;
  BOOL active = account > 0 && account == [TLParser confirmedActiveAccountId];
  self.journalAccountDot.backgroundColor = active ? UIColor.systemGreenColor : UIColor.systemGrayColor;
  NSDictionary *info = active ? [TLParser cachedPeerInfoForId:@(account)] : nil;
  NSString *name = info[@"name"];
  if (![name isKindOfClass:NSString.class]) name = nil;
  NSString *status = active ? MxTxt(@"Текущий аккаунт", @"Current account")
                            : MxTxt(@"Определяем аккаунт…", @"Identifying account…");
  if (active && !name.length) {
    name = [NSString stringWithFormat:@"••%04lld", (long long)(account % 10000)];
  }
  self.journalAccountLabel.text = name.length ? [NSString stringWithFormat:@"%@ · %@", status, name] : status;
}

- (NSArray<NSDictionary *> *)activeSourceItems {
  if (!self.unifiedMode) return self.allItems ?: @[];
  NSInteger tab = self.sourceControl ? self.sourceControl.selectedSegmentIndex : 0;
  if (tab == 1) return self.editedItems ?: @[];
  if (tab == 2) return self.profileItems ?: @[];
  return self.deletedItems ?: @[];
}

- (void)syncActiveSourceItems {
  NSArray<NSDictionary *> *src = [self activeSourceItems];
  BOOL isProfiles = self.unifiedMode && self.sourceControl.selectedSegmentIndex == 2;
  self.typeControl.hidden = isProfiles;
  [self updateJournalPeerFilter];
  [self updateJournalAccountIndicator];
  [self layoutJournalHeader];

  UIBarButtonItem *search = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSearch
      target:self action:@selector(toggleJournalSearch)];
  search.accessibilityLabel = MxTxt(@"Поиск по журналу", @"Search journal");
  NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray arrayWithObject:search];
  if (self.unifiedMode && self.scopedAccountId > 0 && self.scopedAccountId == [TLParser confirmedActiveAccountId]) {
    UIBarButtonItem *storage = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"clock"]
        style:UIBarButtonItemStylePlain target:self action:@selector(openJournalStorage)];
    storage.accessibilityLabel = MxTxt(@"Хранение журнала", @"Journal storage");
    [items addObject:storage];
    if ([self hasJournalPeerFilter] && !isProfiles) {
      UIBarButtonItem *export = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
          target:self action:@selector(exportFilteredJournal)];
      export.accessibilityLabel = TGLoc(@"JOURNAL_EXPORT_CHAT");
      [items addObject:export];
    }
  }
  BOOL hasPeerEntries = NO;
  if ([self hasJournalPeerFilter]) {
    for (NSDictionary *entry in src) {
      if ([entry[@"peer"] longLongValue] == self.journalPeer) { hasPeerEntries = YES; break; }
    }
  }
  BOOL canClear = [self hasJournalPeerFilter]
      ? hasPeerEntries && [self canUseJournalMenuForAccount:self.scopedAccountId]
      : src.count > 0 && (self.clearTabHandler || self.clearHandler);
  if (canClear) {
    UIBarButtonItem *clear = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemTrash
        target:self action:@selector(mxClearTapped)];
    clear.accessibilityLabel = [self hasJournalPeerFilter] ? TGLoc(@"MX82_JOURNAL_CLEAR_CHAT")
                                                        : MxTxt(@"Очистить журнал", @"Clear journal");
    clear.tintColor = UIColor.systemRedColor;
    [items addObject:clear];
  }
  self.navigationItem.rightBarButtonItems = items;
  [self applyLogFilter];
}

#include "MxJournalActions.inc"

- (void)openJournalStorage {
  if (!self.unifiedMode || self.scopedAccountId <= 0 ||
      self.scopedAccountId != [TLParser confirmedActiveAccountId]) return;
  MXJournalStorageController *storage = [[MXJournalStorageController alloc] initWithStyle:UITableViewStyleInsetGrouped];
  storage.accountId = self.scopedAccountId;
  [self.navigationController pushViewController:storage animated:YES];
}

- (void)sourceTabChanged {
  MxHapticLight();
  [self syncActiveSourceItems];
}

- (void)mxClearTapped {
  if ([self hasJournalPeerFilter]) {
    int64_t account = self.scopedAccountId;
    int64_t peer = self.journalPeer;
    uint64_t version = [TLParser accountStateVersion];
    if (![self canUseJournalMenuForAccount:account] || self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:TGLoc(@"MX82_JOURNAL_CLEAR_CHAT")
        message:TGLoc(@"MX82_JOURNAL_CLEAR_CHAT_HINT") preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"MX82_JOURNAL_CLEAR_CONFIRM")
        style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
      typeof(self) owner = weakSelf;
      if (![owner canUseJournalMenuForAccount:account] || owner.journalPeer != peer ||
          version != [TLParser accountStateVersion]) return;
      [TLParser clearMessageJournalForPeer:peer accountId:account];
    }]];
    mxProtectMenuController(alert);
    [self presentViewController:alert animated:YES completion:nil];
    return;
  }
  if (self.unifiedMode && self.clearTabHandler) {
    NSInteger tab = self.sourceControl ? self.sourceControl.selectedSegmentIndex : 0;
    int64_t expectedAcc = self.scopedAccountId;
    self.clearTabHandler(tab, expectedAcc);
    int64_t currentAcc = [TLParser confirmedActiveAccountId];
    if (expectedAcc > 0 && currentAcc == expectedAcc) {
      if (tab == 1) self.editedItems = @[];
      else if (tab == 2) self.profileItems = @[];
      else self.deletedItems = @[];
      [self syncActiveSourceItems];
    }
    return;
  }
  if (self.clearHandler) self.clearHandler();
  self.allItems = @[];
  [self syncActiveSourceItems];
}

- (void)applyLogFilter {
  NSString *q = [[(self.searchBar.text ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
  BOOL useType = (self.showTypeFilter || (self.unifiedMode && self.sourceControl.selectedSegmentIndex != 2)) && self.typeControl;
  NSInteger seg = useType ? self.journalType : 0;
  NSString *wantType = nil;
  if (seg == 1) wantType = @"private";
  else if (seg == 2) wantType = @"group";
  else if (seg == 3) wantType = @"channel";

  NSMutableArray *res = [NSMutableArray array];
  BOOL restrictPeer = [self hasJournalPeerFilter];
  for (NSDictionary *item in [self activeSourceItems]) {
    if (restrictPeer && [item[@"peer"] longLongValue] != self.journalPeer) continue;
    if (wantType && ![item[@"type"] isEqualToString:wantType]) continue;
    if (q.length > 0) {
      NSString *t = [item[@"title"] ?: @"" lowercaseString];
      NSString *s = [item[@"subtitle"] ?: @"" lowercaseString];
      if (![t containsString:q] && ![s containsString:q]) continue;
    }
    [res addObject:item];
  }
  self.filteredItems = res;
  if (self.expandedEdit && ![res containsObject:self.expandedEdit]) self.expandedEdit = nil;
  [self rebuildJournalSections];
  [self.tableView reloadData];
  [self mxApplyRequestedMessageFocus];
}

- (void)mxApplyRequestedMessageFocus {
  if (self.journalFocusMessageId <= 0 || !self.viewIfLoaded.window ||
      self.scopedAccountId <= 0 || self.scopedAccountId != [TLParser confirmedActiveAccountId] ||
      self.journalFocusVersion != [TLParser accountStateVersion]) return;
  for (NSUInteger section = 0; section < self.journalSections.count; section++) {
    NSArray<NSDictionary *> *rows = self.journalSections[section];
    for (NSUInteger row = 0; row < rows.count; row++) {
      NSDictionary *entry = rows[row];
      if ([entry[@"accountId"] longLongValue] != self.scopedAccountId ||
          [entry[@"peer"] longLongValue] != self.journalPeer ||
          [entry[@"msgId"] intValue] != self.journalFocusMessageId) continue;
      self.journalFocusMessageId = 0;
      if (self.sourceControl.selectedSegmentIndex == 1) self.expandedEdit = entry;
      [self.tableView reloadData];
      [self.tableView layoutIfNeeded];
      NSIndexPath *path = [NSIndexPath indexPathForRow:row inSection:section];
      [self.tableView scrollToRowAtIndexPath:path atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
      UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, [self.tableView cellForRowAtIndexPath:path]);
      return;
    }
  }
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
  [self applyLogFilter];
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar {
  [searchBar setShowsCancelButton:YES animated:YES];
}

- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar {
  [searchBar setShowsCancelButton:NO animated:YES];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
  searchBar.text = @"";
  [searchBar setShowsCancelButton:NO animated:YES];
  [searchBar resignFirstResponder];
  [self applyLogFilter];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
  [searchBar setShowsCancelButton:NO animated:YES];
  [searchBar resignFirstResponder];
}

- (void)rebuildJournalSections {
  if (!self.unifiedMode || !self.filteredItems.count) {
    self.journalSections = self.filteredItems.count ? @[self.filteredItems] : @[];
    self.journalSectionTitles = @[];
    return;
  }
  NSCalendar *calendar = NSCalendar.currentCalendar;
  NSDateFormatter *formatter = [NSDateFormatter new];
  formatter.locale = [NSLocale localeWithLocaleIdentifier:MxTxt(@"ru", @"en")];
  formatter.dateStyle = NSDateFormatterMediumStyle;
  NSMutableOrderedSet<NSDate *> *days = [NSMutableOrderedSet orderedSet];
  NSMutableDictionary<NSDate *, NSMutableArray *> *entriesByDay = [NSMutableDictionary dictionary];
  for (NSDictionary *entry in self.filteredItems) {
    NSDate *date = entry[@"journalDate"];
    NSDate *day = date ? [calendar startOfDayForDate:date] : NSDate.distantPast;
    [days addObject:day];
    if (!entriesByDay[day]) entriesByDay[day] = [NSMutableArray array];
    [entriesByDay[day] addObject:entry];
  }
  NSMutableArray *titles = [NSMutableArray array];
  NSMutableArray *sections = [NSMutableArray array];
  for (NSDate *day in days) {
    [sections addObject:entriesByDay[day]];
    NSString *title;
    if ([day isEqualToDate:NSDate.distantPast]) title = MxTxt(@"Без даты", @"No date");
    else if ([calendar isDateInToday:day]) title = MxTxt(@"Сегодня", @"Today");
    else if ([calendar isDateInYesterday:day]) title = MxTxt(@"Вчера", @"Yesterday");
    else title = [formatter stringFromDate:day];
    [titles addObject:title];
  }
  self.journalSections = sections;
  self.journalSectionTitles = titles;
}

- (NSDictionary *)journalEntryAtIndexPath:(NSIndexPath *)path {
  if (!path || path.section >= (NSInteger)self.journalSections.count) return nil;
  NSArray *rows = self.journalSections[path.section];
  return path.row < (NSInteger)rows.count ? rows[path.row] : nil;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
  return MAX((NSInteger)self.journalSections.count, 1);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
  return self.journalSections.count ? self.journalSections[section].count : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
  return section < (NSInteger)self.journalSectionTitles.count ? self.journalSectionTitles[section] : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
  MXJournalCard *cell = [tableView dequeueReusableCellWithIdentifier:@"mx.journal" forIndexPath:indexPath];
  [cell.resetFiltersButton removeTarget:nil action:NULL forControlEvents:UIControlEventTouchUpInside];
  cell.resetFiltersButton.hidden = YES;
  if (self.filteredItems.count == 0) {
    NSString *empty = self.emptyMessage ?: MxTxt(@"Записей нет", @"No entries");
    if (self.unifiedMode) {
      NSInteger tab = self.sourceControl ? self.sourceControl.selectedSegmentIndex : 0;
      if (self.scopedAccountId <= 0) {
        empty = MxTxt(@"Определяем аккаунт. Журнал появится после подтверждения.", @"Identifying this account. The log will appear once confirmed.");
      } else if (tab == 1) {
        empty = [self hasJournalPeerFilter] ? TGLoc(@"MX82_JOURNAL_EMPTY_CHAT_EDITED")
                                            : MxTxt(@"Изменённых сообщений пока нет.", @"No edited messages yet.");
      } else if (tab == 2) {
        empty = MxTxt(@"Изменений профилей пока нет.", @"No profile changes yet.");
      } else {
        empty = [self hasJournalPeerFilter] ? TGLoc(@"MX82_JOURNAL_EMPTY_CHAT_DELETED")
                                            : MxTxt(@"Удалённых сообщений пока нет.", @"No deleted messages yet.");
      }
    }
    BOOL visibleFilter = self.typeControl && !self.typeControl.hidden && self.journalType != 0;
    BOOL filtered = self.searchBar.text.length > 0 || visibleFilter;
    if (filtered && (!self.unifiedMode || self.scopedAccountId > 0)) {
      empty = MxTxt(@"Ничего не найдено. Измените запрос или фильтр.", @"No results. Try another search or filter.");
      cell.resetFiltersButton.hidden = NO;
      [cell.resetFiltersButton addTarget:self action:@selector(resetJournalFilters) forControlEvents:UIControlEventTouchUpInside];
    }
    [cell configure:nil tab:0 placeholder:empty expanded:NO];
  } else {
    NSDictionary *entry = [self journalEntryAtIndexPath:indexPath];
    [cell configure:entry tab:self.sourceControl.selectedSegmentIndex placeholder:nil
          expanded:[entry isEqual:self.expandedEdit]];
  }
  return cell;
}

- (void)openChatForEntry:(NSDictionary *)entry {
  NSURL *url = MxLogChatURLForEntry(entry);
  if (!url) {
    NSString *txt = [NSString stringWithFormat:@"%@\n%@", entry[@"title"] ?: @"", entry[@"subtitle"] ?: @""];
    UIPasteboard.generalPasteboard.string = txt;
    MxShowToast(MxTxt(@"Скопировано", @"Copied"));
    return;
  }
  [self openJournalURL:url];
}

- (void)highlightEntry:(NSDictionary *)entry account:(int64_t)account {
  int64_t peer = [entry[@"peer"] longLongValue];
  int32_t messageId = [entry[@"msgId"] intValue];
  BOOL deleted = entry[@"oldText"] == nil;
  if (!MxVisibleJournalMessage(account, peer, messageId, deleted)) {
    MxShowToast(MxTxt(@"Сообщение не найдено на экране чата", @"Message not visible in chat"));
    return;
  }
  void (^highlight)(void) = ^{
    MxHighlightJournalMessage(account, peer, messageId, deleted);
  };
  if (self.presentingViewController) {
    [self dismissViewControllerAnimated:YES completion:highlight];
  } else if (self.navigationController) {
    [self.navigationController popToRootViewControllerAnimated:YES];
    id<UIViewControllerTransitionCoordinator> transition = self.navigationController.transitionCoordinator;
    if (!transition || ![transition animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
      if (!context.isCancelled) highlight();
    }]) highlight();
  } else {
    highlight();
  }
}

- (void)openJournalURL:(NSURL *)url {
  int64_t account = self.scopedAccountId;
  uint64_t version = [TLParser accountStateVersion];
  if (![self canUseJournalMenuForAccount:account]) return;
  // Recheck after dismiss/pop: an account may change while UIKit animates.
  BOOL scoped = self.unifiedMode;
  void (^open)(void) = ^{
    if (scoped && (account <= 0 || account != [TLParser confirmedActiveAccountId] ||
                   version != [TLParser accountStateVersion])) return;
    MxOpenTelegramURL(url);
  };
  if (self.presentingViewController) {
    [self dismissViewControllerAnimated:YES completion:open];
  } else if (self.navigationController) {
    [self.navigationController popToRootViewControllerAnimated:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), open);
  } else {
    open();
  }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
  [tableView deselectRowAtIndexPath:indexPath animated:NO];
  NSDictionary *entry = [self journalEntryAtIndexPath:indexPath];
  if (!entry || (self.unifiedMode && self.scopedAccountId != [TLParser confirmedActiveAccountId])) return;
  MxHapticLight();
  if (entry[@"oldText"] && entry[@"newText"]) {
    NSDictionary *previous = self.expandedEdit;
    self.expandedEdit = [previous isEqual:entry] ? nil : entry;
    NSMutableArray<NSIndexPath *> *affected = [NSMutableArray arrayWithObject:indexPath];
    if (previous && ![previous isEqual:entry]) {
      for (NSIndexPath *visible in tableView.indexPathsForVisibleRows) {
        if ([[self journalEntryAtIndexPath:visible] isEqual:previous]) [affected addObject:visible];
      }
    }
    [UIView performWithoutAnimation:^{
      for (NSIndexPath *path in affected) {
        MXJournalCard *cell = (MXJournalCard *)[tableView cellForRowAtIndexPath:path];
        NSDictionary *item = [self journalEntryAtIndexPath:path];
        if ([cell isKindOfClass:MXJournalCard.class] && item) {
          [cell configure:item tab:self.sourceControl.selectedSegmentIndex placeholder:nil
                expanded:[item isEqual:self.expandedEdit]];
        }
      }
      // Keep the same card/backing views while recalculating the expanded height.
      [tableView performBatchUpdates:nil completion:nil];
      [tableView layoutIfNeeded];
    }];
    return;
  }
  UIImage *preview = mxJournalThumbnail(entry[@"photoPreview"]);
  if (preview && [NSUserDefaults.standardUserDefaults boolForKey:kSavePhotoPreviews]) {
    UIViewController *viewer = [UIViewController new];
    viewer.title = MxTxt(@"Превью фотографии", @"Photo preview");
    viewer.view.backgroundColor = UIColor.systemBackgroundColor;
    UIImageView *image = [[UIImageView alloc] initWithImage:preview];
    image.contentMode = UIViewContentModeScaleAspectFit;
    image.translatesAutoresizingMaskIntoConstraints = NO;
    [viewer.view addSubview:image];
    UILayoutGuide *safe = viewer.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
      [image.topAnchor constraintEqualToAnchor:safe.topAnchor],
      [image.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
      [image.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
      [image.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor]
    ]];
    viewer.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
      target:self action:@selector(closePhotoPreview)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:viewer];
    nav.view.accessibilityIdentifier = @"MxJournalPhotoPreview";
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    mxProtectMenuController(nav);
    [self presentViewController:nav animated:YES completion:nil];
    return;
  }
  if (entry[@"mediaFile"] && [NSUserDefaults.standardUserDefaults boolForKey:kSaveProtectedMedia]) {
    if (mxPresentSavedMediaForAccount(self, entry[@"mediaFile"], entry[@"mediaKind"], self.scopedAccountId)) return;
  }
  [self openChatForEntry:entry];
}

- (void)closePhotoPreview {
  [self.presentedViewController dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)canUseJournalMenuForAccount:(int64_t)account {
  return !self.unifiedMode || (account > 0 && self.scopedAccountId == account &&
                              [TLParser confirmedActiveAccountId] == account);
}

// Preview only the rounded card. UIKit's default full-cell preview supplies
// an opaque platter behind transparent margins on some iOS versions.
- (UITargetedPreview *)journalPreviewForTableView:(UITableView *)tableView
    configuration:(UIContextMenuConfiguration *)configuration {
  id rawIdentifier = (id)configuration.identifier;
  if (![rawIdentifier isKindOfClass:NSDictionary.class]) return nil;
  NSDictionary *identity = (NSDictionary *)rawIdentifier;
  int64_t account = [identity[@"account"] longLongValue];
  if (![self canUseJournalMenuForAccount:account] ||
      [identity[@"version"] unsignedLongLongValue] != [TLParser accountStateVersion]) return nil;
  NSIndexPath *path = identity[@"path"];
  if (![path isKindOfClass:NSIndexPath.class] ||
      ![[self journalEntryAtIndexPath:path] isEqual:identity[@"entry"]]) return nil;
  MXJournalCard *cell = (MXJournalCard *)[tableView cellForRowAtIndexPath:path];
  if (![cell isKindOfClass:MXJournalCard.class] || !cell.panel.window) return nil;
  UIPreviewParameters *parameters = [UIPreviewParameters new];
  parameters.backgroundColor = UIColor.clearColor;
  parameters.visiblePath = [UIBezierPath bezierPathWithRoundedRect:cell.panel.bounds cornerRadius:22.0];
  return [[UITargetedPreview alloc] initWithView:cell.panel parameters:parameters];
}

- (UITargetedPreview *)tableView:(UITableView *)tableView
    previewForHighlightingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration {
  return [self journalPreviewForTableView:tableView configuration:configuration];
}

- (UITargetedPreview *)tableView:(UITableView *)tableView
    previewForDismissingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration {
  return [self journalPreviewForTableView:tableView configuration:configuration];
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point {
  NSDictionary *entry = [self journalEntryAtIndexPath:indexPath];
  int64_t account = self.scopedAccountId;
  if (!entry || ![self canUseJournalMenuForAccount:account]) return nil;
  NSURL *chatURL = MxLogChatURLForEntry(entry);
  NSURL *profileURL = MxLogProfileURLForEntry(entry);
  int64_t peer = [entry[@"peer"] longLongValue];
  uint64_t contextVersion = [TLParser accountStateVersion];
  __weak typeof(self) weakSelf = self;

  return [UIContextMenuConfiguration configurationWithIdentifier:@{@"path": indexPath, @"account": @(account),
      @"version": @(contextVersion), @"entry": entry} previewProvider:nil
    actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggestedActions) {
      NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
      [actions addObject:[UIAction actionWithTitle:MxTxt(@"Копировать", @"Copy")
          image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(__unused UIAction *action) {
        if (![weakSelf canUseJournalMenuForAccount:account]) return;
        NSString *text = [NSString stringWithFormat:@"%@\n%@", entry[@"title"] ?: @"", entry[@"subtitle"] ?: @""];
        UIPasteboard.generalPasteboard.string = text;
        MxShowToast(MxTxt(@"Скопировано", @"Copied"));
      }]];
      int32_t messageId = [entry[@"msgId"] intValue];
      if (weakSelf.unifiedMode && messageId > 0 && peer != 0 && weakSelf.sourceControl.selectedSegmentIndex != 2) {
        BOOL deleted = entry[@"oldText"] == nil;
        BOOL visible = MxVisibleJournalMessage(account, peer, messageId, deleted) != nil;
        BOOL keptDeleted = deleted && account == [TLParser confirmedActiveAccountId] &&
                           [TLParser shouldKeepDeletedId:messageId peer:peer];
        BOOL canOpenPost = (!deleted || keptDeleted) && peer < -1000000000000LL;
        // Swiftgram 25c6e3b6 has no exact openmessage/message_id route.
        // Keep privatepost and highlighting of an already visible message.
        NSString *title = (visible || canOpenPost)
                              ? MxTxt(@"Перейти к сообщению", @"Go to message")
                              : (peer >= -1000000000000LL
                                  ? MxTxt(@"Точный переход недоступен для этого чата", @"Exact jump unavailable for this chat")
                                  : MxTxt(@"Сообщение не видно в чате", @"Message not visible in chat"));
        UIAction *jump = [UIAction actionWithTitle:title image:[UIImage systemImageNamed:@"arrow.up.right.square"]
            identifier:nil handler:^(__unused UIAction *action) {
          if (![weakSelf canUseJournalMenuForAccount:account]) return;
          if (visible) {
            [weakSelf highlightEntry:entry account:account];
          } else if (canOpenPost) {
            long long channel = -peer - 1000000000000LL;
            NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"tg://privatepost?channel=%lld&post=%d", channel, messageId]];
            [weakSelf openJournalURL:url];
            if (deleted) {
              dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.65 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                MxHighlightJournalMessage(account, peer, messageId, YES);
              });
            }
          }
        }];
        if (!visible && !canOpenPost) jump.attributes = UIMenuElementAttributesDisabled;
        [actions addObject:jump];
      }
      if (chatURL) {
        [actions addObject:[UIAction actionWithTitle:MxLogChatActionTitle(entry)
            image:[UIImage systemImageNamed:@"bubble.left"] identifier:nil handler:^(__unused UIAction *action) {
          if ([weakSelf canUseJournalMenuForAccount:account]) [weakSelf openJournalURL:chatURL];
        }]];
      }
      if (profileURL) {
        [actions addObject:[UIAction actionWithTitle:MxTxt(@"Открыть профиль", @"Open profile")
            image:[UIImage systemImageNamed:@"person.crop.circle"] identifier:nil handler:^(__unused UIAction *action) {
          if ([weakSelf canUseJournalMenuForAccount:account]) [weakSelf openJournalURL:profileURL];
        }]];
      }
      if (peer != 0 && weakSelf.unifiedMode && weakSelf.sourceControl.selectedSegmentIndex != 2) {
        [actions addObject:[UIAction actionWithTitle:MxTxt(@"Все записи этого чата", @"All entries for this chat")
            image:[UIImage systemImageNamed:@"line.3.horizontal.decrease.circle"] identifier:nil
            handler:^(__unused UIAction *action) {
          typeof(self) owner = weakSelf;
          if (![owner canUseJournalMenuForAccount:account]) return;
          owner.journalPeer = peer;
          owner.journalPeerTitle = entry[@"peerName"];
          owner.searchBar.text = @"";
          owner.journalType = 0;
          [owner updateJournalFilterMenu];
          [owner syncActiveSourceItems];
          [owner.tableView setContentOffset:CGPointMake(0, -owner.tableView.adjustedContentInset.top) animated:NO];
        }]];
      }
      if (peer != 0 && weakSelf.unifiedMode && ![entry[@"journalKind"] isEqualToString:@"profile"]) {
        [actions addObject:[UIAction actionWithTitle:TGLoc(@"JOURNAL_EXPORT_CHAT")
            image:[UIImage systemImageNamed:@"square.and.arrow.up"] identifier:nil handler:^(__unused UIAction *action) {
          if (contextVersion == [TLParser accountStateVersion]) [weakSelf chooseJournalExportForPeer:peer account:account];
        }]];
      }
      uint64_t version = contextVersion;
      if ([weakSelf canMutateJournalEntry:entry account:account version:version]) {
        UIAction *remove = [UIAction actionWithTitle:TGLoc(@"JOURNAL_DELETE_ENTRY")
            image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(__unused UIAction *action) {
          [weakSelf removeJournalEntry:entry account:account version:version];
        }];
        remove.attributes = UIMenuElementAttributesDestructive;
        [actions addObject:remove];
      }
      BOOL profilesTab = self.unifiedMode && self.sourceControl.selectedSegmentIndex == 2;
      if (peer != 0 && !profilesTab) {
        BOOL skipped = [TLParser isPeerSkippedForDeleted:peer];
        NSString *title = skipped
          ? MxTxt(@"Сохранять удалённые из этого чата", @"Keep deleted from this chat")
          : MxTxt(@"Не сохранять удалённые из этого чата", @"Don’t keep deleted from this chat");
        UIAction *exception = [UIAction actionWithTitle:title
            image:[UIImage systemImageNamed:skipped ? @"tray.and.arrow.down" : @"tray.and.arrow.up"]
            identifier:nil handler:^(__unused UIAction *action) {
          if (![weakSelf canUseJournalMenuForAccount:account]) return;
          [TLParser toggleSkipPeerForDeleted:peer];
          MxShowToast([TLParser isPeerSkippedForDeleted:peer]
            ? MxTxt(@"Чат добавлен в исключения", @"Excluded from deleted log")
            : MxTxt(@"Удалённые снова сохраняются", @"Keeping deleted messages again"));
        }];
        [actions addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[exception]]];
      }
      return [UIMenu menuWithTitle:@"" children:actions];
    }];
}

@end

@interface MxCompatibilityViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property(nonatomic, strong) NSArray<NSDictionary *> *sections;
@property(nonatomic, copy) NSString *fullReport;
@property(nonatomic, strong) UITableView *tableView;
@end

// Keep only aggregate counters in memory while navigating to a chat and back.
static NSDictionary<NSString *, NSNumber *> *mxCheckBaseline;
static uint64_t mxCheckAccountVersion;

@implementation MxCompatibilityViewController

- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = MxTxt(@"Совместимость", @"Compatibility");
  self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];

  UITableView *tv = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
  tv.translatesAutoresizingMaskIntoConstraints = NO;
  tv.dataSource = self;
  tv.delegate = self;
  [self.view addSubview:tv];
  [NSLayoutConstraint activateConstraints:@[
    [tv.topAnchor constraintEqualToAnchor:self.view.topAnchor],
    [tv.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [tv.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [tv.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
  ]];

  self.tableView = tv;
  tv.rowHeight = UITableViewAutomaticDimension;
  tv.estimatedRowHeight = 70;
  UIButton *check = [UIButton buttonWithType:UIButtonTypeSystem];
  check.frame = CGRectMake(0, 0, tv.bounds.size.width, 48);
  check.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
  [check addTarget:self action:@selector(toggleCheck) forControlEvents:UIControlEventTouchUpInside];
  tv.tableHeaderView = check;
  UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                           target:self action:@selector(refreshReport)];
  refresh.accessibilityLabel = MxTxt(@"Обновить", @"Refresh");
  UIBarButtonItem *copy = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"doc.on.doc"]
                                                         style:UIBarButtonItemStylePlain
                                                        target:self action:@selector(copyReportTapped)];
  copy.accessibilityLabel = MxTxt(@"Скопировать отчёт", @"Copy report");
  self.navigationItem.rightBarButtonItems = @[copy, refresh];
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  [self refreshReport];
}

- (void)toggleCheck {
  if (mxCheckBaseline) {
    mxCheckBaseline = nil;
  } else {
    mxCheckAccountVersion = [TLParser accountStateVersion];
    mxCheckBaseline = [Mx compatibilityCountersWithStats:MxDebugLogGetStats()];
  }
  [self refreshReport];
}

- (void)refreshReport {
  if (mxCheckBaseline && mxCheckAccountVersion != [TLParser accountStateVersion]) {
    mxCheckBaseline = nil;
    MxShowToast(MxTxt(@"Аккаунт изменился. Начните проверку заново.", @"Account changed. Start a new check."));
  }
  UIButton *check = (UIButton *)self.tableView.tableHeaderView;
  [check setTitle:mxCheckBaseline ? MxTxt(@"Закончить проверку", @"End check")
                                 : MxTxt(@"Начать проверку", @"Start check") forState:UIControlStateNormal];
  [Mx populateCompatibility:self];
  [self.tableView reloadData];
}

- (void)copyReportTapped {
  UIPasteboard.generalPasteboard.string = self.fullReport ?: @"";
  MxShowToast(MxTxt(@"Отчёт скопирован", @"Report copied"));
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
  return (NSInteger)self.sections.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
  return self.sections[section][@"title"];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
  return self.sections[section][@"footer"];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
  return (NSInteger)[self.sections[section][@"rows"] count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"compatCell"];
  if (!cell) {
    cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"compatCell"];
  }
  NSDictionary *row = self.sections[indexPath.section][@"rows"][indexPath.row];
  cell.imageView.image = row[@"icon"];
  cell.textLabel.text = row[@"label"];
  cell.textLabel.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
  cell.textLabel.numberOfLines = 1;
  cell.textLabel.lineBreakMode = NSLineBreakByTruncatingTail;
  cell.detailTextLabel.text = row[@"value"];
  cell.detailTextLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
  cell.detailTextLabel.textColor = row[@"color"] ?: [UIColor secondaryLabelColor];
  cell.detailTextLabel.numberOfLines = 0;
  cell.selectionStyle = UITableViewCellSelectionStyleNone;
  return cell;
}

@end

#include "MxMenu.inc"
#include "MxGhostPanel.inc"

@implementation Mx
- (void)closeMenu { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)searchMenu { [self openMenuRoute:MXSearch title:MxTxt(@"Поиск", @"Search")]; }

- (UIBarButtonItem *)menuButton:(NSString *)symbol label:(NSString *)name action:(SEL)action {
  UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:symbol]
      style:UIBarButtonItemStylePlain target:self action:action];
  item.tintColor = UIColor.labelColor;
  item.accessibilityLabel = name;
  return item;
}

- (void)setupHome {
  self.title = @"MxGram";
  self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
  self.navigationItem.leftBarButtonItem = [self menuButton:@"chevron.backward" label:MxTxt(@"Закрыть", @"Close") action:@selector(closeMenu)];
  self.menuSearch = [self menuButton:@"magnifyingglass" label:MxTxt(@"Поиск", @"Search") action:@selector(searchMenu)];
  self.navigationItem.rightBarButtonItem = self.menuSearch;
  UINavigationBarAppearance *style = [UINavigationBarAppearance new];
  [style configureWithDefaultBackground];
  style.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
    return traits.userInterfaceStyle == UIUserInterfaceStyleDark
        ? [UIColor colorWithRed:0.10 green:0.075 blue:0.21 alpha:0.92]
        : [UIColor colorWithRed:0.93 green:0.92 blue:1 alpha:0.92];
  }];
  style.shadowColor = [UIColor.systemIndigoColor colorWithAlphaComponent:0.35];
  self.navigationItem.standardAppearance = style;
  self.navigationItem.scrollEdgeAppearance = style;
  self.menuSource = [MXMenuSource new];
  self.menuSource.owner = self;
  [self.menuSource refresh];
  UITableView *table = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
  table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
  table.backgroundColor = [MXSettingsStyle pageBackgroundColor];
  table.rowHeight = UITableViewAutomaticDimension;
  table.estimatedRowHeight = 60;
  table.sectionFooterHeight = CGFLOAT_MIN;
  table.estimatedSectionFooterHeight = 0;
  if (@available(iOS 15.0, *)) table.sectionHeaderTopPadding = 0;
  table.separatorStyle = UITableViewCellSeparatorStyleNone;
  [table registerClass:MXMenuCell.class forCellReuseIdentifier:@"mx.menu"];
  table.dataSource = self.menuSource;
  table.delegate = self.menuSource;
  self.tableView = table;
  [self.view addSubview:table];
}

- (void)openMenuRoute:(NSInteger)route title:(NSString *)title {
  MxHapticLight();
  switch (route) {
    case GHOST_MODE: {
      MXGhostPanel *panel = [MXGhostPanel new];
      panel.host = self;
      panel.title = title;
      self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
      [self.navigationController pushViewController:panel animated:YES];
      return;
    }
    case MXProtection:
      [self.navigationController pushViewController:[MxMessageProtectionViewController new] animated:YES];
      return;
    case MXJournal: [self showDeletedMessagesLog]; return;
    case MXDebug: [self showDebugLogScreen]; return;
    case LANGUAGE: [self showLanguageSelector]; return;
    case MXOverlays: [self showOverlayButtonsMenu]; return;
    case MXSafeMode: [self showSafeModePrompt]; return;
    case MXUpdates:
      [self.view endEditing:YES];
      MxPresentUpdateChecker(self);
      return;
    default: break;
  }
  Mx *page = [Mx new];
  page.menuParent = self;
  page.menuRoute = @(route);
  page.hasPendingChanges = self.hasPendingChanges;
  page.title = title;
  [self.navigationController pushViewController:page animated:YES];
}

- (void)previewBannerStyle:(NSInteger)style {
  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  [defaults setInteger:style forKey:@"MxDeleteBannerStyle"];
  [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:MESSAGES] withRowAnimation:UITableViewRowAnimationNone];
  MxDismissDeleteBannerPreview(self.bannerPreviewToken);
  self.bannerPreviewToken = NSUUID.UUID.UUIDString;
  [NSNotificationCenter.defaultCenter postNotificationName:@"MxShowDeleteBanner" object:nil userInfo:@{
    @"preview": @YES, @"previewToken": self.bannerPreviewToken,
    @"peerName": MxTxt(@"Демо · Предпросмотр", @"Demo · Preview"),
    @"text": MxTxt(@"Пример удалённого сообщения", @"Sample deleted message")
  }];
}

- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  MxDismissDeleteBannerPreview(self.bannerPreviewToken);
  self.bannerPreviewToken = nil;
}

- (void)showOverlayButtonsMenu {
  MxOverlaySettingsViewController *page = [MxOverlaySettingsViewController new];
  [self.navigationController pushViewController:page animated:YES];
}

- (void)showSafeModePrompt {
  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:MxTxt(@"Безопасный режим на один запуск?", @"Safe Mode for One Launch?")
                       message:MxTxt(@"Приложение закроется. При следующем запуске основные хуки Mx и FilePickerFix будут отключены. Системный слой совместимости sideload (App Group) останется включённым. Режим не отключает отдельный процесс уведомлений (NSE). Настройки и журналы сохранятся; ещё один перезапуск вернёт Mx.", @"The app will close. The next launch skips the main Mx hooks and FilePickerFix. The system sideload compatibility layer (App Group) stays enabled. This mode does not disable the separate notification process (NSE). Settings and logs are kept; another restart restores Mx.")
                preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:MxTxt(@"Выключить и закрыть", @"Disable & Close")
                                            style:UIAlertActionStyleDestructive
                                          handler:^(UIAlertAction *a) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:YES forKey:kSafeModeOnce];
    [d synchronize];
    exit(0);
  }]];
  [alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
  mxProtectMenuController(alert);
  [self presentViewController:alert animated:YES completion:nil];
}

// Standalone Tools cards share the same rows, defaults keys and actions
// as All Settings. The legacy row numbers stay local to this mapping.
- (NSArray<NSArray<NSNumber *> *> *)toolsGroups {
  return @[@[@4, @5, @6], @[@2, @3], @[@0, @10], @[@8, @9], @[@7, @11]];
}

- (NSInteger)toolsGroupForSection:(NSInteger)section {
  if (!self.menuRoute || self.menuRoute.integerValue != TOOLS) return NSNotFound;
  if (section == TOOLS) return 0;
  if (section >= 8 && section < 8 + (NSInteger)self.toolsGroups.count - 1) return section - 7;
  return NSNotFound;
}

- (NSIndexPath *)settingsPathForVisiblePath:(NSIndexPath *)path {
  NSInteger group = [self toolsGroupForSection:path.section];
  if (group == NSNotFound || self.searchQuery.length) return path;
  return [NSIndexPath indexPathForRow:self.toolsGroups[group][path.row].integerValue inSection:TOOLS];
}

- (void)reloadToolsSections {
  if (!self.tableView) return;
  if (self.menuRoute && self.menuRoute.integerValue == TOOLS) {
    NSMutableIndexSet *sections = [NSMutableIndexSet indexSetWithIndex:TOOLS];
    [sections addIndexesInRange:NSMakeRange(8, self.toolsGroups.count - 1)];
    [self.tableView reloadSections:sections withRowAnimation:UITableViewRowAnimationNone];
  } else if (self.tableView.numberOfSections > TOOLS) {
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:TOOLS] withRowAnimation:UITableViewRowAnimationNone];
  }
}

- (BOOL)showsMenuSection:(NSInteger)section {
  if ([self toolsGroupForSection:section] != NSNotFound) return YES;
  NSInteger route = self.menuRoute.integerValue;
  return route == MXAll || route == MXSearch || section == route ||
         (route == GHOST_MODE && section == GHOST_EXCEPTIONS);
}



- (void)viewDidLoad {
  [super viewDidLoad];
  [TLParser reconcileProfileTrackingSettings];
  if (!self.menuRoute) {
    [self setupHome];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(didChangeLanguage) name:@"LanguageChangedNotification" object:nil];
    return;
  }
  mxSyncFakeLocationFlagWithSavedCoordinate([NSUserDefaults standardUserDefaults]);
  self.isGhostModeExpanded = [[NSUserDefaults standardUserDefaults] boolForKey:kGhostDetailsToggle];
  self.isMessagesExpanded = [[NSUserDefaults standardUserDefaults] boolForKey:@"MxMessagesExpanded"];
  self.isContentExpanded = [[NSUserDefaults standardUserDefaults] boolForKey:@"MxContentExpanded"];
  self.isMediaExpanded = [[NSUserDefaults standardUserDefaults] boolForKey:@"MxMediaExpanded"];
  self.isToolsExpanded = [[NSUserDefaults standardUserDefaults] boolForKey:@"MxToolsExpanded"];

  NSInteger route = self.menuRoute.integerValue;
  if (route == GHOST_MODE) self.isGhostModeExpanded = YES;
  if (route == MESSAGES) self.isMessagesExpanded = YES;
  if (route == CONTENT) self.isContentExpanded = YES;
  if (route == MEDIA) self.isMediaExpanded = YES;
  if (route == TOOLS) self.isToolsExpanded = YES;
  self.menuFocusSearch = route == MXSearch;
  self.ghostExceptionsAccountId = [TLParser confirmedActiveAccountId];
  self.ghostExceptionsSnapshot = [MxGhostExceptions allForAccountId:self.ghostExceptionsAccountId];
  [self setupTableView];
  if (route == MXAll || route == MXSearch) [self setupIconAsHeader];
  if (route == MXAll) [self setupFooterView];
  [self refreshHeaderStatusBadge];
  [self setupApplyButton];
  self.navigationItem.titleView = nil;
  if (@available(iOS 11.0, *)) {
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  }

  if (route == MXAll) [self fetchAnnouncement];

  [[NSNotificationCenter defaultCenter]
      addObserver:self
         selector:@selector(didChangeLanguage)
             name:@"LanguageChangedNotification"
           object:nil];

  [[NSNotificationCenter defaultCenter]
      addObserver:self
         selector:@selector(didChangeFakeLocation)
             name:@"MxLocationChanged"
           object:nil];

  [[NSNotificationCenter defaultCenter]
      addObserver:self
         selector:@selector(didChangeAccount:)
             name:@"MxAccountDidChange"
           object:nil];

  [[NSNotificationCenter defaultCenter]
      addObserver:self
         selector:@selector(didChangeProfileTracking:)
             name:@"MxProfileTrackingDidChange"
           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(ghostExceptionsChanged:)
      name:kMxGhostExceptionsChangedNotification object:nil];
  MX_LOG_DEBUG(MxLogCatUI, "Mx settings opened");
}

- (void)didChangeProfileTracking:(NSNotification *)note {
  if (!NSThread.isMainThread) {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakSelf didChangeProfileTracking:note];
    });
    return;
  }
  if (self.searchQuery.length > 0) {
    [self rebuildSearchResults];
    [self.tableView reloadData];
  } else {
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:CONTENT]
                  withRowAnimation:UITableViewRowAnimationNone];
  }
}

- (void)didChangeAccount:(NSNotification *)note {
  if (!NSThread.isMainThread) {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakSelf didChangeAccount:note];
    });
    return;
  }
  NSNumber *verNum = note.userInfo[@"stateVersion"];
  if (verNum) {
    uint64_t ver = verNum.unsignedLongLongValue;
    if (ver > 0 && ver < self.lastAccountStateVersion) {
      return;
    }
    self.lastAccountStateVersion = ver;
  }
  [self.ghostRenameAlert dismissViewControllerAnimated:NO completion:nil];
  self.ghostRenameAlert = nil;
  self.ghostExceptionsAccountId = [note.userInfo[@"invalidated"] boolValue] ? 0 : [TLParser confirmedActiveAccountId];
  self.ghostExceptionsSnapshot = [MxGhostExceptions allForAccountId:self.ghostExceptionsAccountId];
  [self rebuildSearchResults];
  [self.tableView reloadData];
  MX_LOG_INFO(MxLogCatUI, "Account UI refreshed");
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  if (self.menuParent && self.menuParent.hasPendingChanges && !self.hasPendingChanges) {
    self.hasPendingChanges = YES;
  }
  if (self.applyBar) {
    [self.applyBar setVisible:self.hasPendingChanges animated:NO];
    [self updateApplyBarInset];
  }
  if (self.menuSource) {
    [self.menuSource refresh];
    [self.tableView reloadData];
  }
  [self refreshHeaderStatusBadge];
}

- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  if (self.menuFocusSearch) {
    self.menuFocusSearch = NO;
    [self.searchBar becomeFirstResponder];
  }
}

- (void)refreshHeaderStatusBadge {
  if (!self.statusBadgeLabel) return;
  NSInteger netReq = mxNetworkRequestsCount();
  NSInteger outBlk = mxOutgoingFilteredCount();
  if (netReq > 0) {
    self.statusBadgeLabel.text = [NSString stringWithFormat:MxTxt(@"  ● Хуки активны · %ld запр. · %ld блок.  ", @"  ● Hooks active · %ld req · %ld blocked  "), (long)netReq, (long)outBlk];
    self.statusBadgeLabel.textColor = [UIColor systemGreenColor];
    self.statusBadgeLabel.backgroundColor = [[UIColor systemGreenColor] colorWithAlphaComponent:0.12];
  } else {
    self.statusBadgeLabel.text = MxTxt(@"  ● 0 запросов — проверьте Rust MTProto  ", @"  ● 0 requests — check Rust MTProto  ");
    self.statusBadgeLabel.textColor = [UIColor systemOrangeColor];
    self.statusBadgeLabel.backgroundColor = [[UIColor systemOrangeColor] colorWithAlphaComponent:0.14];
  }
}

- (void)setupFooterView {
  UIView *footerView = [[UIView alloc]
      initWithFrame:CGRectMake(0, 0, self.tableView.frame.size.width, 96)];

  self.statusBadgeLabel = [[UILabel alloc] init];
  self.statusBadgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
  self.statusBadgeLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
  self.statusBadgeLabel.textAlignment = NSTextAlignmentCenter;
  self.statusBadgeLabel.layer.cornerRadius = 10;
  self.statusBadgeLabel.clipsToBounds = YES;
  [footerView addSubview:self.statusBadgeLabel];

  UILabel *versionLabel = [[UILabel alloc] init];
  versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
  versionLabel.font = [UIFont systemFontOfSize:12];
  versionLabel.textColor = [UIColor secondaryLabelColor];
  versionLabel.textAlignment = NSTextAlignmentCenter;
  versionLabel.numberOfLines = 0;

  // The footer, startup banner and diagnostics share local build metadata.
  versionLabel.text =
      [NSString stringWithFormat:@"Mx Version %@\n© 2026 Mx Team",
                                 MxBuildDisplayVersion()];

  [footerView addSubview:versionLabel];

  [NSLayoutConstraint activateConstraints:@[
    [self.statusBadgeLabel.topAnchor constraintEqualToAnchor:footerView.topAnchor constant:8],
    [self.statusBadgeLabel.centerXAnchor constraintEqualToAnchor:footerView.centerXAnchor],
    [self.statusBadgeLabel.heightAnchor constraintEqualToConstant:22],
    [self.statusBadgeLabel.widthAnchor constraintGreaterThanOrEqualToConstant:210],

    [versionLabel.topAnchor constraintEqualToAnchor:self.statusBadgeLabel.bottomAnchor
                                           constant:12],
    [versionLabel.centerXAnchor
        constraintEqualToAnchor:footerView.centerXAnchor],
    [versionLabel.leadingAnchor constraintEqualToAnchor:footerView.leadingAnchor
                                               constant:20],
    [versionLabel.trailingAnchor
        constraintEqualToAnchor:footerView.trailingAnchor
                       constant:-20]
  ]];

  self.tableView.tableFooterView = footerView;
}

- (void)didChangeLanguage {
  [self.menuSource refresh];
  [self.tableView reloadData];
}

- (void)didChangeFakeLocation {
  if (self.searchQuery.length > 0) {
    [self.tableView reloadData];
    return;
  }
  [self reloadToolsSections];
}
- (void)setupTableView {
  self.tableView =
      [[UITableView alloc] initWithFrame:CGRectZero
                                   style:UITableViewStyleInsetGrouped];
  self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
  self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
  self.tableView.separatorInset = [MXSettingsStyle separatorInset];
  if (@available(iOS 15.0, *)) {
    self.tableView.sectionHeaderTopPadding = 6.0;
  }
  self.tableView.delegate = self;
  self.tableView.dataSource = self;
  self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
  self.tableView.sectionHeaderHeight = UITableViewAutomaticDimension;
  self.tableView.sectionFooterHeight = UITableViewAutomaticDimension;
  self.tableView.estimatedSectionHeaderHeight = 26.0;
  self.tableView.estimatedSectionFooterHeight = 20.0;
  self.tableView.rowHeight = UITableViewAutomaticDimension;
  self.tableView.estimatedRowHeight = 64.0;
  self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
  [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"mxRow"];

  [self.view addSubview:self.tableView];

  [NSLayoutConstraint activateConstraints:@[
    [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
    [self.tableView.leadingAnchor
        constraintEqualToAnchor:self.view.leadingAnchor],
    [self.tableView.trailingAnchor
        constraintEqualToAnchor:self.view.trailingAnchor],
    [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
  ]];
}

- (void)setupIconAsHeader {
  // Paperplane logo directly in the navigation bar center (replaces "Mx" text)
  UIImageView *navLogo = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];
  UIImageSymbolConfiguration *logoCfg = [UIImageSymbolConfiguration
      configurationWithPointSize:24.0
                          weight:UIImageSymbolWeightSemibold];
  navLogo.image = [[UIImage systemImageNamed:@"paperplane.fill" withConfiguration:logoCfg]
      imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
  navLogo.tintColor = [UIColor systemBlueColor];
  navLogo.contentMode = UIViewContentModeScaleAspectFit;
  self.navigationItem.titleView = navLogo;

  CGFloat w = self.tableView.frame.size.width > 0 ? self.tableView.frame.size.width : 375.0;
  UIView *headerContainer = [[UIView alloc]
      initWithFrame:CGRectMake(0, 0, w, 54)];

  self.searchBar = [[UISearchBar alloc] init];
  self.searchBar.translatesAutoresizingMaskIntoConstraints = NO;
  self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
  self.searchBar.placeholder = MxTxt(@"Поиск по настройкам…", @"Search settings…");
  self.searchBar.delegate = self;

  [headerContainer addSubview:self.searchBar];

  // Announcements container (vertical stack below search bar)
  self.announcementsContainer = [[UIView alloc] init];
  self.announcementsContainer.translatesAutoresizingMaskIntoConstraints = NO;
  self.announcementsContainer.hidden = YES;
  [headerContainer addSubview:self.announcementsContainer];

  [NSLayoutConstraint activateConstraints:@[
    [self.searchBar.topAnchor constraintEqualToAnchor:headerContainer.topAnchor constant:6],
    [self.searchBar.leadingAnchor constraintEqualToAnchor:headerContainer.leadingAnchor constant:8],
    [self.searchBar.trailingAnchor constraintEqualToAnchor:headerContainer.trailingAnchor constant:-8],
    [self.searchBar.heightAnchor constraintEqualToConstant:40],

    [self.announcementsContainer.topAnchor
        constraintEqualToAnchor:self.searchBar.bottomAnchor
                       constant:4],
    [self.announcementsContainer.leadingAnchor
        constraintEqualToAnchor:headerContainer.leadingAnchor
                       constant:20],
    [self.announcementsContainer.trailingAnchor
        constraintEqualToAnchor:headerContainer.trailingAnchor
                       constant:-20],
  ]];

  self.tableView.tableHeaderView = headerContainer;
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
  self.searchQuery = [searchText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  [self rebuildSearchResults];
  [self.tableView reloadData];
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar {
  [searchBar setShowsCancelButton:YES animated:YES];
}

- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar {
  [searchBar setShowsCancelButton:NO animated:YES];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
  searchBar.text = @"";
  self.searchQuery = @"";
  [searchBar setShowsCancelButton:NO animated:YES];
  [searchBar resignFirstResponder];
  [self rebuildSearchResults];
  [self.tableView reloadData];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
  [searchBar setShowsCancelButton:NO animated:YES];
  [searchBar resignFirstResponder];
}

- (NSArray<NSDictionary *> *)allSearchableEntries {
  return @[
    @{@"title": TGLoc(@"MX84_STARTUP_SETTING"), @"sub": TGLoc(@"MX84_STARTUP_HINT"), @"key": kStartupBanner, @"icon": @"sparkles", @"color": UIColor.systemIndigoColor},
    @{@"title": TGLoc(@"MX84_EDIT_SETTING"), @"sub": TGLoc(@"MX84_EDIT_HINT"), @"key": kEditBanner, @"icon": @"pencil.circle.fill", @"color": UIColor.systemOrangeColor},
    @{@"title": TGLoc(@"MX84_BANNER_POSITION"), @"sub": TGLoc(@"MX84_POSITION_HINT"), @"action": @"bannerPosition", @"icon": @"arrow.up.arrow.down", @"color": UIColor.systemIndigoColor},
    @{@"title": TGLoc(@"MX_UPDATES_TITLE"), @"sub": TGLoc(@"MX_UPDATES_HINT"), @"action": @"checkUpdates", @"icon": @"arrow.down.circle", @"color": UIColor.systemBlueColor},
    @{@"title": MxTxt(@"Режим невидимки", @"Ghost Mode"), @"sub": MxTxt(@"Главный тумблер режима невидимки", @"Master toggle for Ghost Mode"), @"key": kGhostModeEnabled, @"icon": @"theatermasks.fill", @"color": [UIColor systemIndigoColor]},
    @{@"title": MxTxt(@"Читать при ответе", @"Read on Reply"), @"sub": MxTxt(@"Чат остаётся непрочитанным, пока вы не отправите ответ.", @"Keep chat unread until you send a reply."), @"key": kReadOnReply, @"icon": @"arrowshape.turn.up.left.fill", @"color": [UIColor systemIndigoColor]},
    @{@"title": MxTxt(@"Голосовые без отметки", @"Keep Voice Unplayed"), @"sub": MxTxt(@"Слушать голосовые и кружочки без отметки о прослушивании.", @"Listen to voice & video notes without marking them played."), @"key": kKeepVoiceUnplayed, @"icon": @"waveform.badge.minus", @"color": [UIColor systemIndigoColor]},
    @{@"title": MxTxt(@"Сохранять превью фото", @"Save photo previews"), @"sub": MxTxt(@"Миниатюры удалённых фото в журнале", @"Thumbnails of deleted photos in the journal"), @"key": kSavePhotoPreviews, @"icon": @"photo.fill", @"color": UIColor.systemBlueColor},
    @{@"title": MxTxt(@"Сохранять защищённые медиа", @"Save protected media"), @"sub": MxTxt(@"Фото, видео, голосовые и файлы из удаляемых сообщений — локально, до удаления.", @"Photos, videos, voice notes & files from deleted messages saved locally before deletion."), @"key": kSaveProtectedMedia, @"icon": @"folder.fill.badge.plus", @"color": UIColor.systemIndigoColor},
    @{@"title": TGLoc(@"ANTI_REVOKE_TITLE"), @"sub": TGLoc(@"ANTI_REVOKE_SUBTITLE"), @"key": kAntiRevoke, @"icon": @"trash.slash.fill", @"color": [UIColor systemPinkColor]},
    @{@"title": MxTxt(@"Фоновое кеширование уведомлений", @"Background Notification Cache"), @"sub": MxTxt(@"Сохранять текст уведомлений, пока приложение закрыто (если превью не скрыто).", @"Cache notification text while the app is closed (when previews are not hidden)."), @"key": kBackgroundNotificationCache, @"icon": @"bell.and.waves.left.and.right.fill", @"color": [UIColor systemIndigoColor]},
    @{@"title": TGLoc(@"ANTI_EDIT_TITLE"), @"sub": TGLoc(@"ANTI_EDIT_SUBTITLE"), @"key": kAntiEdit, @"icon": @"pencil.slash", @"color": [UIColor systemOrangeColor]},
    @{@"title": TGLoc(@"ANTI_AUTO_DELETE_TITLE"), @"sub": TGLoc(@"ANTI_AUTO_DELETE_SUBTITLE"), @"key": kAntiAutoDelete, @"icon": @"clock.arrow.circlepath", @"color": [UIColor systemPurpleColor]},
    @{@"title": TGLoc(@"ANTI_SELF_DESTRUCT_TITLE"), @"sub": TGLoc(@"ANTI_SELF_DESTRUCT_SUBTITLE"), @"key": kAntiSelfDestruct, @"icon": @"flame.fill", @"color": [UIColor systemRedColor]},
    @{@"title": TGLoc(@"HIDE_DISAPPEARING_LABEL_TITLE"), @"sub": TGLoc(@"HIDE_DISAPPEARING_LABEL_SUBTITLE"), @"key": kHideDisappearingLabel, @"icon": @"text.badge.xmark", @"color": [UIColor systemGrayColor]},
    @{@"title": TGLoc(@"ENABLE_SAVING_PROTECTED_CONTENT_TITLE"), @"sub": TGLoc(@"ENABLE_SAVING_PROTECTED_CONTENT_SUBTITLE"), @"key": kDisableForwardRestriction, @"icon": @"lock.open.fill", @"color": [UIColor systemOrangeColor]},
    @{@"title": MxTxt(@"Пересылка без автора", @"Forward Without Author"), @"sub": MxTxt(@"Убирать имя автора при пересылке сообщений и постов.", @"Hide original author when forwarding messages or posts."), @"key": kForwardDropAuthor, @"icon": @"arrowshape.turn.up.right.fill", @"color": [UIColor systemTealColor]},
    @{@"title": MxTxt(@"Скрывать меню Mx на скриншотах", @"Hide Mx menu in screenshots"), @"sub": MxTxt(@"Экспериментальная защита меню при снимке и записи экрана.", @"Experimental menu protection for screenshots and screen recordings."), @"key": kProtectMxMenuCapture, @"icon": @"eye.slash.fill", @"color": UIColor.systemPurpleColor},
    @{@"title": TGLoc(@"MX_OVERLAYS_CAPTURE_BUTTONS"), @"sub": TGLoc(@"MX_OVERLAYS_CAPTURE_BUTTONS_HINT"), @"key": kProtectMxButtonsCapture, @"icon": @"camera.badge.ellipsis", @"color": UIColor.systemPurpleColor},
    @{@"title": MxTxt(@"Скрывать элементы Mx во время записи", @"Hide Mx controls during recording"), @"sub": MxTxt(@"Для снимка без элементов Mx удерживайте щит в чате.", @"Hold the chat shield to take a snapshot without Mx controls."), @"key": kHideMxDuringCapture, @"icon": @"record.circle", @"color": UIColor.systemIndigoColor},
    @{@"title": TGLoc(@"ANTI_SCREENSHOT_TITLE"), @"sub": TGLoc(@"ANTI_SCREENSHOT_SUBTITLE"), @"key": kDisableScreenshotNotification, @"icon": @"camera.fill", @"color": [UIColor systemTealColor]},
    @{@"title": MxTxt(@"Баннер при удалении", @"Delete Banner"), @"sub": MxTxt(@"Показывать имя и текст удалённого сообщения на 3 секунды.", @"Show the name and deleted text for 3 seconds."), @"key": kDeleteBanner, @"icon": @"bell.badge.fill", @"color": [UIColor systemRedColor]},
    @{@"title": MxTxt(@"Корзина в чате", @"Trash button in chat"), @"sub": MxTxt(@"Показывать число удалённых сообщений. Нажмите на корзину, чтобы открыть журнал этого чата.", @"Show the deleted message count. Tap the trash button to open this chat’s log."), @"key": kShowDeletedPill, @"icon": @"trash.fill", @"color": [UIColor systemRedColor]},
    @{@"title": TGLoc(@"DISABLE_ALL_ADS_TITLE"), @"sub": TGLoc(@"DISABLE_ALL_ADS_SUBTITLE"), @"key": kDisableAllAds, @"icon": @"nosign", @"color": [UIColor systemRedColor]},
    @{@"title": MxTxt(@"Показывать контент 18+", @"Show 18+ Content"), @"sub": MxTxt(@"Включает показ материалов деликатного характера на iOS.", @"Enables sensitive content on iOS."), @"key": kShowSensitiveContent, @"icon": @"eye.trianglebadge.exclamationmark", @"color": [UIColor systemPinkColor]},
    @{@"title": MxTxt(@"Скрытые App Store чаты", @"Show Blocked Chats"), @"sub": MxTxt(@"Открывает каналы и посты, скрытые на iOS правилами App Store.", @"Opens channels and posts hidden by App Store rules."), @"key": kShowBlockedChats, @"icon": @"lock.shield.fill", @"color": [UIColor systemOrangeColor]},
    @{@"title": MxTxt(@"Скрыть панель историй", @"Hide Stories Bar"), @"sub": MxTxt(@"Убирает полосу историй сверху списка чатов.", @"Hide the stories strip at the top of the chat list."), @"key": kHideStories, @"icon": @"eye.slash.circle.fill", @"color": [UIColor systemGrayColor]},
    @{@"title": MxTxt(@"ID и год регистрации", @"ID & Sign-up Year"), @"sub": MxTxt(@"Добавляет кнопку # в профиле: копирование ID и примерный год создания.", @"Adds # button in profiles: copy ID and estimated sign-up year."), @"key": kShowPeerInfo, @"icon": @"number", @"color": [UIColor systemBlueColor]},
    @{@"title": MxTxt(@"Отслеживать профили", @"Track Profile Changes"), @"sub": MxTxt(@"Запоминать смену имени, @username и фото пользователей.", @"Record changes to users' name, @username, and photo."), @"action": @"profileTracking", @"icon": @"person.text.rectangle.fill", @"color": [UIColor systemGreenColor]},
    @{@"title": MxTxt(@"Журнал изменений профиля", @"Profile Changes Log"), @"sub": MxTxt(@"История смены имени, @username и фото", @"Name, @username & photo change history"), @"action": @"profileLog", @"icon": @"person.crop.circle.badge.clock", @"color": [UIColor systemTealColor]},
    @{@"title": TGLoc(@"DOWNLOAD_BOOST_TITLE"), @"sub": [self downloadBoostSubtitle], @"action": @"downloadBoost", @"icon": @"arrow.down.circle.fill", @"color": [UIColor systemBlueColor]},
    @{@"title": TGLoc(@"VIDEO_TO_VOICE_TITLE"), @"sub": TGLoc(@"VIDEO_TO_VOICE_SUBTITLE"), @"key": kVideoToVoice, @"icon": @"waveform.circle.fill", @"color": [UIColor systemIndigoColor]},
    @{@"title": MxTxt(@"Аудио как голосовое", @"Send Audio as Voice"), @"sub": MxTxt(@"Отправлять аудиофайлы как голосовые сообщения.", @"Send picked audio files as voice messages."), @"key": kSendAsVoice, @"icon": @"mic.circle.fill", @"color": [UIColor systemPurpleColor]},
    @{@"title": TGLoc(@"CONFIRM_CALLS_TITLE"), @"sub": TGLoc(@"CONFIRM_CALLS_SUBTITLE"), @"key": kConfirmCalls, @"icon": @"phone.badge.checkmark", @"color": [UIColor systemGreenColor]},
    @{@"title": TGLoc(@"CUSTOM_STARS_TITLE"), @"sub": [self customStarsSubtitle], @"action": @"customStars", @"icon": @"star.fill", @"color": [UIColor systemYellowColor]},
    @{@"title": TGLoc(@"FIX_FILE_PICKER_TITLE"), @"sub": TGLoc(@"FIX_FILE_PICKER_SUBTITLE"), @"key": FILE_PICKER_FIX_KEY, @"icon": @"folder.fill.badge.gear", @"color": [UIColor systemBlueColor]},
    @{@"title": TGLoc(@"CLEAR_FILE_PICKER_CACHE_TITLE"), @"sub": TGLoc(@"CLEAR_FILE_PICKER_CACHE_SUBTITLE"), @"action": @"clearCache", @"icon": @"trash.fill", @"color": [UIColor systemRedColor]},
    @{@"title": TGLoc(@"ENABLE_FAKE_LOCATION_TITLE"), @"sub": TGLoc(@"ENABLE_FAKE_LOCATION_SUBTITLE"), @"key": FAKE_LOCATION_ENABLED_KEY, @"icon": @"location.fill", @"color": [UIColor systemOrangeColor]},
    @{@"title": TGLoc(@"SELECT_FAKE_LOCATION_TITLE"), @"sub": MxTxt(@"Выбрать точку на карте", @"Pick a point on the map"), @"action": @"fakeLocation", @"icon": @"map.fill", @"color": [UIColor systemGreenColor]},
    @{@"title": MxTxt(@"Журнал сообщений", @"Message Log"), @"sub": MxTxt(@"Удалённые, изменённые и профили", @"Deleted, edited & profiles"), @"action": @"deletedLog", @"icon": @"trash.circle.fill", @"color": [UIColor systemRedColor]},
    @{@"title": MxTxt(@"Где сохранять удалённые", @"Keep Deleted In"), @"sub": MxTxt(@"Личные чаты, группы и каналы", @"Private chats, groups & channels"), @"action": @"deletedScope", @"icon": @"line.3.horizontal.decrease.circle.fill", @"color": [UIColor systemPinkColor]},
    @{@"title": MxTxt(@"Своё устройство", @"Custom Device Name"), @"sub": MxTxt(@"Подмена названия устройства в сессиях", @"Spoof device name in active sessions"), @"action": @"fakeDevice", @"icon": @"iphone", @"color": [UIColor systemIndigoColor]},
    @{@"title": MxTxt(@"Экспорт / Импорт настроек", @"Export / Import Settings"), @"sub": MxTxt(@"Перенести настройки через буфер обмена", @"Transfer settings via clipboard"), @"action": @"backupSettings", @"icon": @"square.and.arrow.up.on.square.fill", @"color": [UIColor systemTealColor]},
    @{@"title": MxTxt(@"Журнал отладки", @"Debug Log"), @"sub": MxTxt(@"Обезличенные логи и диагностический отчёт", @"Anonymized logs & diagnostic report"), @"action": @"debugLog", @"icon": @"doc.text.magnifyingglass", @"color": [UIColor systemIndigoColor]},
    @{@"title": MxTxt(@"Сбросить все настройки", @"Reset All Settings"), @"sub": MxTxt(@"Вернуть все параметры Mx по умолчанию", @"Restore all Mx settings to defaults"), @"action": @"resetAll", @"icon": @"arrow.counterclockwise.circle.fill", @"color": [UIColor systemRedColor]},
    @{@"title": MxTxt(@"Проверка совместимости", @"Compatibility Check"), @"sub": MxTxt(@"Проверка работы хуков Mx в этой версии Telegram.", @"Check Mx hooks and live counters on this Telegram version."), @"action": @"compatCheck", @"icon": @"checkmark.shield.fill", @"color": [UIColor systemGreenColor]},
    @{@"title": MxTxt(@"Чёрно-серые иконки", @"Monochrome Icons"), @"sub": MxTxt(@"Переключить стиль иконок: цветные или чёрно-серые.", @"Switch between colored and monochrome menu icons."), @"key": kMonochromeIcons, @"icon": @"circle.lefthalf.filled", @"color": [UIColor systemGrayColor]},
    @{@"title": MxTxt(@"Скрыть бейдж «Mx User»", @"Hide «Mx User» Badge"), @"sub": MxTxt(@"Убирает подпись Mx User в настройках и профиле.", @"Hide the Mx User badge in settings and profile."), @"key": kHideMxBadge, @"icon": @"tag.slash.fill", @"color": [UIColor systemGrayColor]},
    @{@"title": MxTxt(@"Сменить язык", @"Change Language"), @"sub": MxTxt(@"Выбор языка интерфейса Mx", @"Mx interface language"), @"action": @"language", @"icon": @"globe", @"color": [UIColor systemBlueColor]}
  ];
}

- (void)rebuildSearchResults {
  if (self.searchQuery.length == 0) {
    self.filteredRows = @[];
    return;
  }
  NSString *q = [self.searchQuery lowercaseString];
  NSMutableArray *res = [NSMutableArray array];
  for (NSDictionary *item in [self allSearchableEntries]) {
    NSString *t = [item[@"title"] lowercaseString] ?: @"";
    NSString *s = [item[@"sub"] lowercaseString] ?: @"";
    if ([t containsString:q] || [s containsString:q]) {
      [res addObject:item];
    }
  }
  self.filteredRows = res;
}

// Returns gradient colors for each announcement type
- (NSArray *)gradientColorsForType:(NSString *)type {
  if ([type isEqualToString:@"update"]) {
    return @[
      (id)[[UIColor colorWithRed:0.05 green:0.35 blue:0.15 alpha:0.95] CGColor],
      (id)[[UIColor colorWithRed:0.1 green:0.5 blue:0.25 alpha:0.95] CGColor]
    ];
  } else if ([type isEqualToString:@"warning"]) {
    return @[
      (id)[[UIColor colorWithRed:0.45 green:0.25 blue:0.0 alpha:0.95] CGColor],
      (id)[[UIColor colorWithRed:0.55 green:0.35 blue:0.05 alpha:0.95] CGColor]
    ];
  } else if ([type isEqualToString:@"promo"]) {
    return @[
      (id)[[UIColor colorWithRed:0.3 green:0.1 blue:0.45 alpha:0.95] CGColor],
      (id)[[UIColor colorWithRed:0.45 green:0.15 blue:0.55 alpha:0.95] CGColor]
    ];
  }
  // info (default) — blue
  return @[
    (id)[[UIColor colorWithRed:0.0 green:0.2 blue:0.45 alpha:0.95] CGColor],
    (id)[[UIColor colorWithRed:0.05 green:0.3 blue:0.55 alpha:0.95] CGColor]
  ];
}

- (NSString *)iconForType:(NSString *)type {
  if ([type isEqualToString:@"update"])
    return @"arrow.up.circle.fill";
  if ([type isEqualToString:@"warning"])
    return @"exclamationmark.triangle.fill";
  if ([type isEqualToString:@"promo"])
    return @"star.fill";
  return @"info.circle.fill";
}

- (UIView *)createAnnouncementCardWithTitle:(NSString *)title
                                    message:(NSString *)message
                                       type:(NSString *)type
                                        url:(NSString *)url {
  UIView *card = [[UIView alloc] init];
  card.translatesAutoresizingMaskIntoConstraints = NO;
  card.layer.cornerRadius = 14;
  card.clipsToBounds = YES;
  card.userInteractionEnabled = YES;

  // Gradient background
  CAGradientLayer *gradient = [CAGradientLayer layer];
  gradient.colors = [self gradientColorsForType:type];
  gradient.startPoint = CGPointMake(0, 0);
  gradient.endPoint = CGPointMake(1, 1);
  gradient.frame = CGRectMake(0, 0, 600, 80);
  [card.layer insertSublayer:gradient atIndex:0];

  // Icon
  UIImageView *iconImg = [[UIImageView alloc]
      initWithImage:[UIImage systemImageNamed:[self iconForType:type]]];
  iconImg.translatesAutoresizingMaskIntoConstraints = NO;
  iconImg.tintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.7];
  iconImg.contentMode = UIViewContentModeScaleAspectFit;
  [card addSubview:iconImg];

  // Title
  UILabel *titleLabel = [[UILabel alloc] init];
  titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
  titleLabel.text = title;
  titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
  titleLabel.textColor = [UIColor whiteColor];
  titleLabel.numberOfLines = 1;
  [card addSubview:titleLabel];

  // Message
  UILabel *msgLabel = [[UILabel alloc] init];
  msgLabel.translatesAutoresizingMaskIntoConstraints = NO;
  msgLabel.text = message;
  msgLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
  msgLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.8];
  msgLabel.numberOfLines = 2;
  [card addSubview:msgLabel];

  // Chevron (if URL)
  UIImageView *chevron = nil;
  if (url.length > 0) {
    chevron = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
    chevron.translatesAutoresizingMaskIntoConstraints = NO;
    chevron.tintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.4];
    chevron.contentMode = UIViewContentModeScaleAspectFit;
    [card addSubview:chevron];
  }

  NSLayoutAnchor *trailingAnchor =
      chevron ? chevron.leadingAnchor : card.trailingAnchor;
  CGFloat trailingConst = chevron ? -6 : -14;

  [NSLayoutConstraint activateConstraints:@[
    [iconImg.leadingAnchor constraintEqualToAnchor:card.leadingAnchor
                                          constant:14],
    [iconImg.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
    [iconImg.widthAnchor constraintEqualToConstant:22],
    [iconImg.heightAnchor constraintEqualToConstant:22],

    [titleLabel.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
    [titleLabel.leadingAnchor constraintEqualToAnchor:iconImg.trailingAnchor
                                             constant:10],
    [titleLabel.trailingAnchor constraintEqualToAnchor:trailingAnchor
                                              constant:trailingConst],

    [msgLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor
                                       constant:2],
    [msgLabel.leadingAnchor constraintEqualToAnchor:iconImg.trailingAnchor
                                           constant:10],
    [msgLabel.trailingAnchor constraintEqualToAnchor:trailingAnchor
                                            constant:trailingConst],
    [msgLabel.bottomAnchor constraintEqualToAnchor:card.bottomAnchor
                                          constant:-12],
  ]];

  if (chevron) {
    [NSLayoutConstraint activateConstraints:@[
      [chevron.trailingAnchor constraintEqualToAnchor:card.trailingAnchor
                                             constant:-14],
      [chevron.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
      [chevron.widthAnchor constraintEqualToConstant:10],
    ]];

    // Store URL in accessibilityHint for tap handler
    card.accessibilityHint = url;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self
                action:@selector(announcementCardTapped:)];
    [card addGestureRecognizer:tap];
  }

  return card;
}

- (void)announcementCardTapped:(UITapGestureRecognizer *)gesture {
  NSString *urlStr = gesture.view.accessibilityHint;
  if (urlStr.length == 0)
    return;

  NSURL *finalURL = nil;

  if ([urlStr hasPrefix:@"@"]) {
    // @username → tg://resolve?domain=username
    NSString *username = [urlStr substringFromIndex:1];
    finalURL = [NSURL
        URLWithString:[NSString stringWithFormat:@"tg://resolve?domain=%@",
                                                 username]];
  } else if ([urlStr containsString:@"t.me/"]) {
    // Extract path after t.me/
    NSString *path = [[urlStr componentsSeparatedByString:@"t.me/"] lastObject];
    // Remove trailing slash
    if ([path hasSuffix:@"/"]) {
      path = [path substringToIndex:path.length - 1];
    }

    if ([path hasPrefix:@"+"]) {
      // Invite link: t.me/+HASH → tg://join?invite=HASH
      NSString *hash = [path substringFromIndex:1];
      finalURL = [NSURL
          URLWithString:[NSString
                            stringWithFormat:@"tg://join?invite=%@", hash]];
    } else if ([path containsString:@"/"]) {
      // Post link: t.me/channel/123 → tg://resolve?domain=channel&post=123
      NSArray *parts = [path componentsSeparatedByString:@"/"];
      NSString *domain = parts[0];
      NSString *post = parts[1];
      finalURL = [NSURL
          URLWithString:[NSString
                            stringWithFormat:@"tg://resolve?domain=%@&post=%@",
                                             domain, post]];
    } else {
      // Simple: t.me/channel → tg://resolve?domain=channel
      finalURL = [NSURL
          URLWithString:[NSString
                            stringWithFormat:@"tg://resolve?domain=%@", path]];
    }
  }

  // Fallback to regular URL for non-telegram links
  if (!finalURL) {
    finalURL = [NSURL URLWithString:urlStr];
  }

  if (finalURL) {
    [[UIApplication sharedApplication] openURL:finalURL
                                       options:@{}
                             completionHandler:nil];
  }
}

- (NSArray<NSDictionary *> *)validatedAnnouncements:(id)value {
  NSArray *records = [value isKindOfClass:NSArray.class] ? value :
      ([value isKindOfClass:NSDictionary.class] ? @[value] : @[]);
  NSMutableArray *valid = [NSMutableArray array];
  for (id raw in records) {
    if (![raw isKindOfClass:NSDictionary.class]) continue;
    NSMutableDictionary *item = [NSMutableDictionary dictionary];
    BOOL malformed = NO;
    for (NSString *key in @[@"title", @"message", @"type", @"url"]) {
      id field = raw[key];
      if (field && field != NSNull.null && ![field isKindOfClass:NSString.class]) {
        malformed = YES;
        break;
      }
      if ([field isKindOfClass:NSString.class]) item[key] = field;
    }
    if (malformed) continue;
    item[@"title"] = item[@"title"] ?: @"";
    item[@"message"] = item[@"message"] ?: @"";
    item[@"type"] = item[@"type"] ?: @"info";
    if (![item[@"title"] length] && ![item[@"message"] length]) continue;
    [valid addObject:item];
  }
  return [valid copy];
}

- (void)rebuildAnnouncementCards {
  // Clear old cards
  for (UIView *sub in self.announcementsContainer.subviews) {
    [sub removeFromSuperview];
  }

  NSArray *announcements = [self validatedAnnouncements:self.announcementsData];
  if (!announcements || announcements.count == 0) {
    self.announcementsContainer.hidden = YES;
    [self updateHeaderHeight];
    return;
  }

  self.announcementsContainer.hidden = NO;
  UIView *previousCard = nil;

  for (NSDictionary *ann in announcements) {
    NSString *title = ann[@"title"] ?: @"";
    NSString *msg = ann[@"message"] ?: @"";
    NSString *type = ann[@"type"] ?: @"info";
    NSString *url = ann[@"url"];
    if ([url isEqual:[NSNull null]])
      url = nil;

    UIView *card = [self createAnnouncementCardWithTitle:title
                                                 message:msg
                                                    type:type
                                                     url:url];
    [self.announcementsContainer addSubview:card];

    [NSLayoutConstraint activateConstraints:@[
      [card.leadingAnchor
          constraintEqualToAnchor:self.announcementsContainer.leadingAnchor],
      [card.trailingAnchor
          constraintEqualToAnchor:self.announcementsContainer.trailingAnchor],
    ]];

    if (previousCard) {
      [card.topAnchor constraintEqualToAnchor:previousCard.bottomAnchor
                                     constant:8]
          .active = YES;
    } else {
      [card.topAnchor
          constraintEqualToAnchor:self.announcementsContainer.topAnchor]
          .active = YES;
    }
    previousCard = card;
  }

  // Pin last card's bottom
  if (previousCard) {
    [previousCard.bottomAnchor
        constraintEqualToAnchor:self.announcementsContainer.bottomAnchor]
        .active = YES;
  }

  [self updateHeaderHeight];
}

- (void)updateHeaderHeight {
  UIView *header = self.tableView.tableHeaderView;
  if (!header)
    return;

  // Force layout to calculate intrinsic size
  [header setNeedsLayout];
  [header layoutIfNeeded];

  CGFloat bannerHeight = 0;
  if (!self.announcementsContainer.hidden) {
    bannerHeight =
        [self.announcementsContainer
            systemLayoutSizeFittingSize:UILayoutFittingCompressedSize]
            .height +
        14;
  }
  CGFloat totalHeight = 54 + bannerHeight;
  if (fabs(header.bounds.size.height - totalHeight) < 0.5) return;
  header.frame = CGRectMake(0, 0, self.tableView.frame.size.width, totalHeight);
  self.tableView.tableHeaderView = header;
}

- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  // Update gradient frames
  for (UIView *card in self.announcementsContainer.subviews) {
    for (CALayer *layer in card.layer.sublayers) {
      if ([layer isKindOfClass:[CAGradientLayer class]]) {
        layer.frame = card.bounds;
      }
    }
  }
}

#pragma mark - Mx Announcements

- (void)fetchAnnouncement {
  static NSArray *sCachedAnnouncements = nil;
  static NSDate *sCachedAt = nil;
  if (sCachedAnnouncements && sCachedAt && -[sCachedAt timeIntervalSinceNow] < 3600.0) {
    self.announcementsData = sCachedAnnouncements;
    [self rebuildAnnouncementCards];
    return;
  }
  NSURL *url = [NSURL URLWithString:kMxAnnouncementsURL];
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
  req.timeoutInterval = 10;
  // Cache policy to ensure we get fresh data
  req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;

  __weak typeof(self) weakSelf = self;
  [[[NSURLSession sharedSession]
      dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response,
                             NSError *error) {
          if (error || !data)
            return;

          id parsed = [NSJSONSerialization JSONObjectWithData:data
                                                       options:0
                                                         error:nil];

          dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.announcementsData = [strongSelf validatedAnnouncements:parsed];
            sCachedAnnouncements = strongSelf.announcementsData;
            sCachedAt = [NSDate date];
            [strongSelf rebuildAnnouncementCards];
          });
        }] resume];
}

- (void)setupApplyButton {
  if (!self.applyBar) {
    self.applyBar = [[MXSettingsApplyBar alloc]
        initWithTitle:MxTxt(@"Применить и перезапустить", @"Apply and restart")
               target:self
               action:@selector(applyChanges)];
    [self.view addSubview:self.applyBar];
    [NSLayoutConstraint activateConstraints:@[
      [self.applyBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
      [self.applyBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
      [self.applyBar.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
  }
  if (!self.menuSource) {
    self.navigationItem.rightBarButtonItems = nil;
  } else if (self.menuSearch) {
    self.navigationItem.rightBarButtonItems = @[self.menuSearch];
  }
  [self updateApplyBarInset];
  [self.applyBar setVisible:self.hasPendingChanges animated:NO];
}

- (void)updateApplyBarInset {
  if (!self.tableView) return;
  CGFloat barH = (self.applyBar && self.hasPendingChanges) ? (66.0 + self.view.safeAreaInsets.bottom + 8.0) : 0.0;
  UIEdgeInsets inset = self.tableView.contentInset;
  if (fabs(inset.bottom - barH) > 0.5) {
    inset.bottom = barH;
    self.tableView.contentInset = inset;
    self.tableView.scrollIndicatorInsets = inset;
  }
}

- (void)viewSafeAreaInsetsDidChange {
  [super viewSafeAreaInsetsDidChange];
  [self updateApplyBarInset];
}

- (void)markPendingChanges {
  if (self.hasPendingChanges) return;
  self.hasPendingChanges = YES;
  [self.menuParent markPendingChanges];
  if (!self.applyBar) [self setupApplyButton];
  [self.applyBar setVisible:YES animated:YES];
  [self updateApplyBarInset];
}

- (void)applyChanges { [self presentApplyFrom:self]; }

- (void)presentApplyFrom:(UIViewController *)presenter {
  UIAlertController *alert =
      [UIAlertController alertControllerWithTitle:TGLoc(@"APPLY")
                                          message:TGLoc(@"APPLY_CHANGES")
                                   preferredStyle:UIAlertControllerStyleAlert];

  UIAlertAction *okAction = [UIAlertAction
      actionWithTitle:TGLoc(@"OK")
                style:UIAlertActionStyleDefault
              handler:^(UIAlertAction *_Nonnull action) {
                [[UIApplication sharedApplication]
                    performSelector:@selector(suspend)];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                             (int64_t)(0.5 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                                 exit(0);
                               });
              }];

  [alert addAction:okAction];

  UIAlertAction *cancelAction =
      [UIAlertAction actionWithTitle:TGLoc(@"CANCEL")
                               style:UIAlertActionStyleCancel
                             handler:nil];
  [alert addAction:cancelAction];
  mxProtectMenuController(alert);
  [presenter presentViewController:alert animated:YES completion:nil];
}

- (UIColor *)dynamicColorBW {
  static dispatch_once_t token;
  static UIColor *cached;
  dispatch_once(&token, ^{
    cached = [UIColor colorWithDynamicProvider:^UIColor *_Nonnull(
                          UITraitCollection *_Nonnull trait) {
      if (trait.userInterfaceStyle == UIUserInterfaceStyleDark) {
        return [UIColor whiteColor];
      } else {
        return [UIColor blackColor];
      }
    }];
  });
  return cached;
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
  if (self.searchQuery.length > 0) return 1;
  return self.menuRoute && self.menuRoute.integerValue == TOOLS ? 8 + self.toolsGroups.count - 1 : 8;
}

- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
  if (!self.searchQuery.length && ![self showsMenuSection:section]) return 0;
  if (self.searchQuery.length > 0) {
    return (NSInteger)self.filteredRows.count;
  }
  NSInteger group = [self toolsGroupForSection:section];
  if (group != NSNotFound) return self.toolsGroups[group].count;
  switch (section) {
  case GHOST_MODE:
    return 4 + (self.isGhostModeExpanded ? 19 : 0);
  case GHOST_EXCEPTIONS:
    return MAX((NSInteger)self.ghostExceptionsSnapshot.count, 1);
  case MESSAGES:
    return 1 + (self.isMessagesExpanded ? 23 : 0);
  case CONTENT:
    return 1 + (self.isContentExpanded ? 8 : 0);
  case MEDIA:
    return 1 + (self.isMediaExpanded ? 5 : 0);
  case TOOLS:
    return 2 + (self.isToolsExpanded ? 10 : 0);
  case LANGUAGE:
    return 1;
  case CREDITS:
    return 2;
  default:
    return 0;
  }
}

- (BOOL)isHiddenDetailsRowAtIndexPath:(NSIndexPath *)indexPath {
  if (!self.menuRoute) return NO;
  NSInteger route = self.menuRoute.integerValue;
  if (route == MESSAGES && indexPath.section == MESSAGES && indexPath.row == 0) return YES;
  if (route == CONTENT && indexPath.section == CONTENT && indexPath.row == 0) return YES;
  if (route == MEDIA && indexPath.section == MEDIA && indexPath.row == 0) return YES;
  return NO;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
  if ([self isHiddenDetailsRowAtIndexPath:indexPath]) {
    return 0.0;
  }
  return UITableViewAutomaticDimension;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
  BOOL hide = [self isHiddenDetailsRowAtIndexPath:indexPath];
  cell.hidden = hide;
  cell.accessibilityElementsHidden = hide;
}

- (NSString *)tableView:(UITableView *)tableView
    titleForHeaderInSection:(NSInteger)section {
  if (!self.searchQuery.length && ![self showsMenuSection:section]) return nil;
  if (self.searchQuery.length > 0) {
    return self.filteredRows.count > 0
        ? MxTxt(@"Результаты поиска", @"Search Results")
        : MxTxt(@"Ничего не найдено", @"Nothing Found");
  }
  NSInteger group = [self toolsGroupForSection:section];
  if (group != NSNotFound) {
    return @[MxTxt(@"Устройство", @"Device"), MxTxt(@"Хранилище", @"Storage"),
      MxTxt(@"Диагностика", @"Diagnostics"), MxTxt(@"Оформление", @"Appearance"),
      MxTxt(@"Настройки", @"Settings")][group];
  }
  switch (section) {
  case GHOST_MODE:
    return TGLoc(@"GHOST_MODE_SECTION_HEADER");
  case GHOST_EXCEPTIONS: {
    int64_t account = self.ghostExceptionsAccountId;
    if (account <= 0) return MxTxt(@"Исключения · аккаунт не определён", @"Exceptions · account pending");
    NSDictionary *info = [TLParser cachedPeerInfoForId:@(account) accountId:account];
    NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? info[@"name"] : nil;
    if (!name.length) name = [NSString stringWithFormat:@"%lld", (long long)account];
    return [NSString stringWithFormat:MxTxt(@"Исключения · %@", @"Exceptions · %@"), name];
  }
  case MESSAGES:
    return MxTxt(@"Сообщения и приватность", @"Messages & Privacy");
  case CONTENT:
    return MxTxt(@"Контент, профили и истории", @"Content, Profiles & Stories");
  case MEDIA:
    return MxTxt(@"Медиа, звонки и прочее", @"Media, Calls & More");
  case TOOLS:
    return MxTxt(@"Инструменты и диагностика", @"Tools & Diagnostics");
  case LANGUAGE:
    return TGLoc(@"LANGUAGE_SECTION_HEADER");
  case CREDITS:
    return TGLoc(@"CREDITS_SECTION_HEADER");
  default:
    return nil;
  }
}

- (NSString *)tableView:(UITableView *)tableView
    titleForFooterInSection:(NSInteger)section {
  if (!self.searchQuery.length && ![self showsMenuSection:section]) return nil;
  if (self.searchQuery.length > 0) return nil;
  if (section == GHOST_EXCEPTIONS) {
    return MxTxt(@"Исключения хранятся отдельно для каждого аккаунта. Прежний общий список неактивен: добавьте нужных пользователей заново через кнопку глаза в профиле. Исключения разрешают набор текста и прочтение; статус «В сети» остаётся общим.",
                 @"Exceptions are separate for each account. The old shared list is inactive: add users again with the eye button in their profile. Exceptions allow typing and read receipts; online status still applies to everyone.");
  }
  return nil;
}

- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
  if (!self.searchQuery.length && ![self showsMenuSection:section]) return CGFLOAT_MIN;
  if (!self.searchQuery.length && section == GHOST_EXCEPTIONS) return UITableViewAutomaticDimension;
  return 30.0;
}

- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
  if (!self.searchQuery.length && ![self showsMenuSection:section]) return CGFLOAT_MIN;
  if (self.searchQuery.length == 0 && section == GHOST_EXCEPTIONS) {
    return UITableViewAutomaticDimension;
  }
  return 6.0;
}

- (MXSettingsRowCell *)mxSwitchRowFromTableView:(UITableView *)tableView {
  MXSettingsRowCell *row = [tableView dequeueReusableCellWithIdentifier:@"mxRow"];
  if (!row) row = [[MXSettingsRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"mxRow"];
  row.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
  row.subtitleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:12.5]];
  row.subtitleLabel.textColor = UIColor.secondaryLabelColor;
  row.subtitleLabel.hidden = NO;
  [row showToggleAccessory];
  return row;
}

- (MXSettingsRowCell *)mxNormalRowFromTableView:(UITableView *)tableView {
  MXSettingsRowCell *row = [tableView dequeueReusableCellWithIdentifier:@"mxRow"];
  if (!row) row = [[MXSettingsRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"mxRow"];
  row.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
  row.titleLabel.textColor = UIColor.labelColor;
  row.subtitleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:12.5]];
  row.subtitleLabel.textColor = UIColor.secondaryLabelColor;
  row.subtitleLabel.hidden = NO;
  [row hideAllAccessories];
  row.selectionStyle = UITableViewCellSelectionStyleDefault;
  return row;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
  indexPath = [self settingsPathForVisiblePath:indexPath];
  MXSettingsRowCell *cell = nil;

  if (self.searchQuery.length > 0) {
    NSDictionary *item = self.filteredRows[indexPath.row];
    NSString *key = item[@"key"];
    if (key) {
      cell = [self mxSwitchRowFromTableView:tableView];
      [cell configureIconSymbol:item[@"icon"] color:item[@"color"] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = item[@"title"];
      cell.subtitleLabel.text = item[@"sub"];
            UISwitch *toggle = cell.toggleSwitch;
      toggle.on = [key isEqualToString:FAKE_LOCATION_ENABLED_KEY]
          ? mxIsFakeLocationEffectivelyEnabled([NSUserDefaults standardUserDefaults])
          : [[NSUserDefaults standardUserDefaults] boolForKey:key];
      mxStyleButtonCaptureToggle(cell, key);
      objc_setAssociatedObject(toggle, kMxSwitchKeyAssoc, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
      [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    } else {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:item[@"icon"] color:item[@"color"] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = item[@"title"];
      cell.subtitleLabel.text = item[@"sub"];
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
          }
    cell.titleLabel.numberOfLines = 0;
    cell.subtitleLabel.numberOfLines = 0;
    return cell;
  }

  if (indexPath.section == GHOST_MODE) {
    NSInteger subCount = self.isGhostModeExpanded ? 19 : 0;
    if (indexPath.row == 1) {
      cell = [self mxNormalRowFromTableView:tableView];
      cell.titleLabel.text = TGLoc(@"GHOST_MODE_DETAILS_TITLE");
      cell.subtitleLabel.text = TGLoc(@"GHOST_MODE_DETAILS_SUBTITLE");
      [cell configureIconSymbol:@"slider.horizontal.3" color:[UIColor systemTealColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      [cell showLinkAccessoryWithText:nil expanded:self.isGhostModeExpanded showChevron:YES];
            cell.titleLabel.numberOfLines = 0;
      cell.subtitleLabel.numberOfLines = 0;
      return cell;
    }

    cell = [self mxSwitchRowFromTableView:tableView];
    [cell configureIconSymbol:nil color:nil size:26.0 cornerRadius:6.5 symbolSize:14.0];

    if (indexPath.row == 0) {
      [cell configureIconSymbol:@"theatermasks.fill" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"GHOST_MODE_TITLE");
      cell.subtitleLabel.text = TGLoc(@"GHOST_MODE_SUBTITLE");
    } else if (indexPath.row >= 2 + subCount) {
      NSInteger extraRow = indexPath.row - (2 + subCount);
      if (extraRow == 0) {
        [cell configureIconSymbol:@"arrowshape.turn.up.left.fill" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = MxTxt(@"Читать при ответе", @"Read on Reply");
        cell.subtitleLabel.text = MxTxt(@"Чат остаётся непрочитанным, пока вы не отправите ответ.", @"Keep chat unread until you send a reply.");
      } else {
        [cell configureIconSymbol:@"waveform.badge.minus" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = MxTxt(@"Голосовые без отметки", @"Keep Voice Unplayed");
        cell.subtitleLabel.text = MxTxt(@"Слушать голосовые и кружочки без отметки о прослушивании.", @"Listen to voice & video notes without marking them played.");
      }
    } else {
      NSInteger ghostRow = indexPath.row - 2;
      static NSArray<NSArray *> *ghostMeta = nil;
      static dispatch_once_t gmOnce;
      dispatch_once(&gmOnce, ^{
        ghostMeta = @[
          @[@"DISABLE_ONLINE_STATUS_TITLE", @"DISABLE_ONLINE_STATUS_SUBTITLE", @"wifi.slash", [UIColor systemGreenColor]],
          @[@"DISABLE_TYPING_STATUS_TITLE", @"DISABLE_TYPING_STATUS_SUBTITLE", @"ellipsis.bubble.fill", [UIColor systemBlueColor]],
          @[@"DISABLE_RECORDING_VIDEO_STATUS_TITLE", @"DISABLE_RECORDING_VIDEO_STATUS_SUBTITLE", @"video.slash.fill", [UIColor systemRedColor]],
          @[@"DISABLE_UPLOADING_VIDEO_STATUS_TITLE", @"DISABLE_UPLOADING_VIDEO_STATUS_SUBTITLE", @"arrow.up.circle.fill", [UIColor systemOrangeColor]],
          @[@"DISABLE_VC_MESSAGE_RECORDING_STATUS_TITLE", @"DISABLE_VC_MESSAGE_RECORDING_STATUS_SUBTITLE", @"mic.slash.fill", [UIColor systemIndigoColor]],
          @[@"DISABLE_VC_MESSAGE_UPLOADING_STATUS_TITLE", @"DISABLE_VC_MESSAGE_UPLOADING_STATUS_SUBTITLE", @"waveform", [UIColor systemPurpleColor]],
          @[@"DISABLE_UPLOADING_PHOTO_STATUS_TITLE", @"DISABLE_UPLOADING_PHOTO_STATUS_SUBTITLE", @"photo.fill", [UIColor systemTealColor]],
          @[@"DISABLE_UPLOADING_FILE_STATUS_TITLE", @"DISABLE_UPLOADING_FILE_STATUS_SUBTITLE", @"doc.fill", [UIColor systemBlueColor]],
          @[@"DISABLE_CHOOSING_LOCATION_STATUS_TITLE", @"DISABLE_CHOOSING_LOCATION_STATUS_SUBTITLE", @"location.slash.fill", [UIColor systemOrangeColor]],
          @[@"DISABLE_CHOOSING_CONTACT_TITLE", @"DISABLE_CHOOSING_CONTACT_SUBTITLE", @"person.crop.circle.badge.xmark", [UIColor systemTealColor]],
          @[@"DISABLE_PLAYING_GAME_STATUS_TITLE", @"DISABLE_PLAYING_GAME_STATUS_SUBTITLE", @"gamecontroller.fill", [UIColor systemPurpleColor]],
          @[@"DISABLE_RECORDING_ROUND_VIDEO_STATUS_TITLE", @"DISABLE_RECORDING_ROUND_VIDEO_STATUS_SUBTITLE", @"record.circle", [UIColor systemPinkColor]],
          @[@"DISABLE_UPLOADING_ROUND_VIDEO_STATUS_TITLE", @"DISABLE_UPLOADING_ROUND_VIDEO_STATUS_SUBTITLE", @"arrow.up.circle", [UIColor systemPinkColor]],
          @[@"DISABLE_SPEAKING_IN_GROUP_CALL_STATUS_TITLE", @"DISABLE_SPEAKING_IN_GROUP_CALL_STATUS_SUBTITLE", @"phone.down.fill", [UIColor systemRedColor]],
          @[@"DISABLE_CHOOSING_STICKER_STATUS_TITLE", @"DISABLE_CHOOSING_STICKER_STATUS_SUBTITLE", @"face.smiling", [UIColor systemYellowColor]],
          @[@"DISABLE_EMOJI_INTERACTION_STATUS_TITLE", @"DISABLE_EMOJI_INTERACTION_STATUS_SUBTITLE", @"sparkles", [UIColor systemOrangeColor]],
          @[@"DISABLE_EMOJI_ACKNOWLEDGEMENT_STATUS_TITLE", @"DISABLE_EMOJI_ACKNOWLEDGEMENT_STATUS_SUBTITLE", @"hand.thumbsup.fill", [UIColor systemBlueColor]],
          @[@"DISABLE_MESSAGE_READ_RECEIPT_TITLE", @"DISABLE_MESSAGE_READ_RECEIPT_SUBTITLE", @"checkmark.circle.badge.xmark", [UIColor systemIndigoColor]],
          @[@"DISABLE_STORY_READ_RECEIPT_TITLE", @"DISABLE_STORY_READ_RECEIPT_SUBTITLE", @"eye.slash.fill", [UIColor systemGrayColor]]
        ];
      });
      if (ghostRow >= 0 && ghostRow < (NSInteger)ghostMeta.count) {
        NSArray *m = ghostMeta[ghostRow];
        [cell configureIconSymbol:m[2] color:m[3] size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = TGLoc(m[0]);
        cell.subtitleLabel.text = TGLoc(m[1]);
      }
    }

    UISwitch *toggle = cell.toggleSwitch;

    NSString *switchKey = [self switchKeyForIndexPath:indexPath];
    toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
    objc_setAssociatedObject(toggle, kMxSwitchKeyAssoc, switchKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [toggle addTarget:self
                  action:@selector(switchChanged:)
        forControlEvents:UIControlEventValueChanged];
    toggle.tag = 1000 + (indexPath.section * 1000) + indexPath.row;

    cell.titleLabel.numberOfLines = 0;
    cell.subtitleLabel.numberOfLines = 0;
    return cell;

  } else if (indexPath.section == GHOST_EXCEPTIONS) {
    cell = [self mxNormalRowFromTableView:tableView];
        cell.titleLabel.numberOfLines = 0;
    cell.subtitleLabel.numberOfLines = 0;
    cell.subtitleLabel.textColor = [UIColor secondaryLabelColor];

    NSArray<NSDictionary *> *exceptions = self.ghostExceptionsSnapshot;
    if (exceptions.count == 0) {
      [cell configureIconSymbol:@"eye.slash.fill" color:[UIColor systemGrayColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"GHOST_EXCEPTIONS_EMPTY_TITLE");
      cell.subtitleLabel.text = TGLoc(@"GHOST_EXCEPTIONS_EMPTY_SUBTITLE");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
      return cell;
    }

    NSDictionary *entry = exceptions[indexPath.row];
    NSNumber *peerId = entry[kMxGhostExceptionId];
    NSString *name = entry[kMxGhostExceptionName];
    NSString *username = entry[kMxGhostExceptionUsername];
    if (!name.length && !username.length) {
      NSDictionary *cached = [TLParser cachedPeerInfoForId:peerId accountId:self.ghostExceptionsAccountId];
      if (cached) {
        NSMutableDictionary *displayEntry = [entry mutableCopy];
        if ([cached[@"name"] isKindOfClass:NSString.class]) displayEntry[kMxGhostExceptionName] = cached[@"name"];
        if ([cached[@"username"] isKindOfClass:NSString.class]) displayEntry[kMxGhostExceptionUsername] = cached[@"username"];
        entry = displayEntry;
      }
    }

    [cell configureIconSymbol:nil color:nil size:34.0 cornerRadius:17.0 symbolSize:14.0];
    cell.iconSlotWidth.constant = 34.0;
    cell.iconView.contentMode = UIViewContentModeScaleAspectFill;
    cell.iconView.clipsToBounds = YES;
    cell.iconView.layer.cornerRadius = 17.0;
    NSString *avatar = [self canUseGhostException:entry]
        ? [TLParser cachedSettingsAvatarForId:peerId.longLongValue accountId:self.ghostExceptionsAccountId] : nil;
    cell.iconView.image = mxJournalAvatar(avatar, [MxGhostExceptions displayNameForEntry:entry], peerId.longLongValue);
    cell.iconView.hidden = NO;
    cell.titleLabel.text = [MxGhostExceptions displayNameForEntry:entry];

    NSString *handle = entry[kMxGhostExceptionUsername];
    cell.subtitleLabel.text = handle.length
        ? [NSString stringWithFormat:@"@%@", handle]
        : [NSString stringWithFormat:@"ID %@", peerId];

    cell.accessoryType = UITableViewCellAccessoryDetailDisclosureButton;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;

  } else if (indexPath.section == MESSAGES) {
    if (indexPath.row == 0) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"slider.horizontal.3" color:[UIColor systemPinkColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Детали: сообщения и приватность", @"Details: Messages & Privacy");
      cell.subtitleLabel.text = self.isMessagesExpanded
          ? MxTxt(@"Скрыть параметры раздела", @"Hide section options")
          : MxTxt(@"Анти-удаление, фон. кеш, фильтры, баннер, корзина и журнал (13)", @"Anti-revoke, bg cache, filters, banner, trash button & log (13)");
      [cell showLinkAccessoryWithText:nil expanded:self.isMessagesExpanded showChevron:YES];
            return cell;
    }
    NSInteger mIdx = indexPath.row - 1;
    if (mIdx == 10) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"tray.full.fill" color:[UIColor systemRedColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Журнал сообщений", @"Message Log");
      int64_t activeAcc = [TLParser confirmedActiveAccountId];
      NSUInteger delCount = activeAcc > 0 ? [TLParser deletedMessagesLogForAccountId:activeAcc].count : 0;
      NSUInteger editCount = activeAcc > 0 ? [TLParser editedMessagesLogForAccountId:activeAcc].count : 0;
      NSUInteger count = delCount + editCount;
      cell.subtitleLabel.text = activeAcc <= 0 ? MxTxt(@"Определяем аккаунт…", @"Identifying account…") : count > 0
          ? [NSString stringWithFormat:MxTxt(@"Записей (текущий аккаунт): %lu", @"Entries (current account): %lu"), (unsigned long)count]
          : MxTxt(@"Удалённые, изменённые и профили", @"Deleted, edited & profiles");
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
            cell.titleLabel.numberOfLines = 0;
      cell.subtitleLabel.numberOfLines = 0;
      return cell;
    }
    if (mIdx == 11) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"line.3.horizontal.decrease.circle.fill" color:[UIColor systemPinkColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Где сохранять удалённые", @"Keep Deleted In");
      cell.subtitleLabel.text = [self deletedScopeSubtitle];
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
            cell.titleLabel.numberOfLines = 0;
      cell.subtitleLabel.numberOfLines = 0;
      return cell;
    }
    if (mIdx == 13) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"shield.fill" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Защита сообщений", @"Message Protection");
      MxAccountProtectionMode pm = MxProtectionGetMode();
      cell.subtitleLabel.text = (pm == MxAccountProtectionModeSelected)
          ? MxTxt(@"Только выбранные аккаунты", @"Selected accounts only")
          : ((pm == MxAccountProtectionModeOff)
              ? MxTxt(@"Выключено", @"Off")
              : MxTxt(@"Все аккаунты", @"All accounts"));
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
            cell.titleLabel.numberOfLines = 0;
      cell.subtitleLabel.numberOfLines = 0;
      return cell;
    }
    if (mIdx == 22) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"arrow.up.arrow.down" color:UIColor.systemIndigoColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"MX84_BANNER_POSITION");
      cell.subtitleLabel.text = TGLoc([NSUserDefaults.standardUserDefaults integerForKey:kBannerPosition] == 1 ? @"MX84_BOTTOM" : @"MX84_TOP");
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
      return cell;
    }
    if (mIdx == 14) {
      cell = [self mxNormalRowFromTableView:tableView];
      BOOL isIsland = ([[NSUserDefaults standardUserDefaults] integerForKey:@"MxDeleteBannerStyle"] == 1);
      [cell configureIconSymbol:(isIsland ? @"rectangle.topthird.inset.filled" : @"bell.badge.fill")
                          color:(isIsland ? [UIColor systemIndigoColor] : [UIColor systemBlueColor])
                           size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Стиль баннера", @"Banner Style");
      cell.subtitleLabel.text = isIsland
          ? MxTxt(@"Остров (внутри приложения)", @"Island (in-app)")
          : MxTxt(@"Карточка", @"Card");
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
      return cell;
    }
    if (mIdx == 15) {
      cell = [self mxNormalRowFromTableView:tableView];
      NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
      double dur = ([ud objectForKey:@"MxDeleteBannerDuration"] == nil) ? 3.0 : [ud doubleForKey:@"MxDeleteBannerDuration"];
      [cell configureIconSymbol:@"timer" color:[UIColor systemOrangeColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Длительность баннера", @"Banner Duration");
      cell.subtitleLabel.text = (dur <= 0.0)
          ? MxTxt(@"До смахивания", @"Until dismissed")
          : [NSString stringWithFormat:MxTxt(@"%.0f сек", @"%.0f sec"), dur];
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
      return cell;
    }

    cell = [self mxSwitchRowFromTableView:tableView];

    if (mIdx == 0) {
      [cell configureIconSymbol:@"trash.slash.fill" color:[UIColor systemPinkColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"ANTI_REVOKE_TITLE");
      cell.subtitleLabel.text = TGLoc(@"ANTI_REVOKE_SUBTITLE");
    } else if (mIdx == 1) {
      [cell configureIconSymbol:@"pencil.slash" color:[UIColor systemOrangeColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"ANTI_EDIT_TITLE");
      cell.subtitleLabel.text = TGLoc(@"ANTI_EDIT_SUBTITLE");
    } else if (mIdx == 2) {
      [cell configureIconSymbol:@"clock.arrow.circlepath" color:[UIColor systemPurpleColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"ANTI_AUTO_DELETE_TITLE");
      cell.subtitleLabel.text = TGLoc(@"ANTI_AUTO_DELETE_SUBTITLE");
    } else if (mIdx == 3) {
      [cell configureIconSymbol:@"flame.fill" color:[UIColor systemRedColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"ANTI_SELF_DESTRUCT_TITLE");
      cell.subtitleLabel.text = TGLoc(@"ANTI_SELF_DESTRUCT_SUBTITLE");
    } else if (mIdx == 4) {
      [cell configureIconSymbol:@"text.badge.xmark" color:[UIColor systemGrayColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"HIDE_DISAPPEARING_LABEL_TITLE");
      cell.subtitleLabel.text = TGLoc(@"HIDE_DISAPPEARING_LABEL_SUBTITLE");
    } else if (mIdx == 5) {
      [cell configureIconSymbol:@"lock.open.fill" color:[UIColor systemOrangeColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"ENABLE_SAVING_PROTECTED_CONTENT_TITLE");
      cell.subtitleLabel.text = TGLoc(@"ENABLE_SAVING_PROTECTED_CONTENT_SUBTITLE");
    } else if (mIdx == 6) {
      [cell configureIconSymbol:@"arrowshape.turn.up.right.fill" color:[UIColor systemTealColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Пересылка без автора", @"Forward Without Author");
      cell.subtitleLabel.text = MxTxt(@"Убирать имя автора при пересылке сообщений и постов.", @"Hide original author when forwarding messages or posts.");
    } else if (mIdx == 7) {
      [cell configureIconSymbol:@"camera.fill" color:[UIColor systemTealColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"ANTI_SCREENSHOT_TITLE");
      cell.subtitleLabel.text = TGLoc(@"ANTI_SCREENSHOT_SUBTITLE");
    } else if (mIdx == 8) {
      [cell configureIconSymbol:@"bell.badge.fill" color:[UIColor systemRedColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Баннер при удалении", @"Delete Banner");
      NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
      double dur = ([ud objectForKey:@"MxDeleteBannerDuration"] == nil) ? 3.0 : [ud doubleForKey:@"MxDeleteBannerDuration"];
      cell.subtitleLabel.text = (dur <= 0.0)
          ? MxTxt(@"Показывать имя и текст удалённого сообщения до смахивания.", @"Show deleted message banner until dismissed.")
          : [NSString stringWithFormat:MxTxt(@"Показывать имя и текст удалённого сообщения (%.0f сек).", @"Show the name and deleted text (%.0f sec)."), dur];
    } else if (mIdx == 9) {
      [cell configureIconSymbol:@"bell.and.waves.left.and.right.fill" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Фоновое кеширование уведомлений", @"Background Notification Cache");
      cell.subtitleLabel.text = MxTxt(@"Сохранять текст уведомлений, пока приложение закрыто (если превью не скрыто).", @"Cache notification text while the app is closed (when previews are not hidden).");
    } else if (mIdx == 16) {
      [cell configureIconSymbol:@"photo.fill" color:UIColor.systemBlueColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Сохранять превью фото", @"Save photo previews");
      cell.subtitleLabel.text = MxTxt(@"Миниатюры удалённых фото в журнале. При выключении все превью удаляются.",
                                       @"Thumbnails of deleted photos in the journal. Turning this off removes all previews.");
    } else if (mIdx == 17) {
      [cell configureIconSymbol:@"folder.fill.badge.plus" color:UIColor.systemIndigoColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Сохранять защищённые медиа", @"Save protected media");
      cell.subtitleLabel.text = MxTxt(@"Фото, видео, голосовые и файлы из удаляемых сообщений — локально, до удаления. При выключении сохранённые файлы удаляются.",
                                       @"Photos, videos, voice notes & files from deleted messages saved locally before deletion. Turning this off deletes saved files.");
    } else if (mIdx == 19) {
      [cell configureIconSymbol:@"eye.slash.fill" color:UIColor.systemPurpleColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Скрывать меню Mx на скриншотах", @"Hide Mx menu in screenshots");
      cell.subtitleLabel.text = MxTxt(@"Экспериментально. Меню остаётся видимым на экране. Проверьте результат на снимке и записи экрана.",
                                       @"Experimental. The menu stays visible on your screen. Check the result in a screenshot and a screen recording.");
    } else if (mIdx == 18) {
      [cell configureIconSymbol:@"record.circle" color:UIColor.systemIndigoColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Скрывать элементы Mx во время записи", @"Hide Mx controls during recording");
      cell.subtitleLabel.text = MxTxt(@"При записи или трансляции кнопки, метки и баннеры Mx исчезают с экрана. Текст сообщений остаётся видимым. Для снимка чата удерживайте щит.",
                                       @"Mx controls, badges and banners disappear during recording or mirroring. Message text stays visible. Hold the chat shield for a snapshot.");
    } else if (mIdx == 20 || mIdx == 21) {
      BOOL startup = mIdx == 20;
      [cell configureIconSymbol:startup ? @"sparkles" : @"pencil.circle.fill" color:startup ? UIColor.systemIndigoColor : UIColor.systemOrangeColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(startup ? @"MX84_STARTUP_SETTING" : @"MX84_EDIT_SETTING");
      cell.subtitleLabel.text = TGLoc(startup ? @"MX84_STARTUP_HINT" : @"MX84_EDIT_HINT");
    } else if (mIdx == 12) {
      [cell configureIconSymbol:@"trash.fill" color:[UIColor systemRedColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Корзина в чате", @"Trash button in chat");
      cell.subtitleLabel.text = MxTxt(@"Показывать число удалённых сообщений. Нажмите на корзину, чтобы открыть журнал этого чата.", @"Show the deleted message count. Tap the trash button to open this chat’s log.");
    }

    UISwitch *toggle = cell.toggleSwitch;NSString *switchKey = [self switchKeyForIndexPath:indexPath];
    toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
    mxStyleButtonCaptureToggle(cell, switchKey);
    objc_setAssociatedObject(toggle, kMxSwitchKeyAssoc, switchKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    toggle.tag = 1000 + (indexPath.section * 1000) + indexPath.row;
    cell.titleLabel.numberOfLines = 0;
    cell.subtitleLabel.numberOfLines = 0;
    return cell;

  } else if (indexPath.section == CONTENT) {
    if (indexPath.row == 0) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"slider.horizontal.3" color:[UIColor systemPinkColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Детали: контент и профили", @"Details: Content & Profiles");
      cell.subtitleLabel.text = self.isContentExpanded
          ? MxTxt(@"Скрыть параметры раздела", @"Hide section options")
          : MxTxt(@"Реклама, 18+, скрытые чаты, ID и профили (8)", @"Ads, 18+, restricted chats, ID & profiles (8)");
      [cell showLinkAccessoryWithText:nil expanded:self.isContentExpanded showChevron:YES];
            return cell;
    }
    NSInteger cRow = indexPath.row - 1;
    if (cRow == 6) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"person.crop.circle.badge.clock" color:[UIColor systemTealColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Журнал изменений профиля", @"Profile Changes Log");
      int64_t activeAcc = [TLParser confirmedActiveAccountId];
      NSUInteger count = activeAcc > 0 ? [TLParser profileChangesForAccountId:activeAcc].count : 0;
      cell.subtitleLabel.text = count > 0
          ? [NSString stringWithFormat:MxTxt(@"Записей: %lu", @"Entries: %lu"), (unsigned long)count]
          : MxTxt(@"История смены имени, @username и фото", @"History of name, @username & photo changes");
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
            cell.titleLabel.numberOfLines = 0;
      cell.subtitleLabel.numberOfLines = 0;
      return cell;
    }
    if (cRow == 5 || cRow == 7) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"person.2.circle.fill" color:[UIColor systemTealColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Отслеживание профилей", @"Profile Tracking");
      int64_t activeAcc = [TLParser confirmedActiveAccountId];
      NSInteger mode = activeAcc > 0 ? [TLParser profileTrackingModeForAccountId:activeAcc] : 3;
      NSString *modeDesc = nil;
      if (activeAcc <= 0) {
        modeDesc = MxTxt(@"Аккаунт не подтверждён", @"Account not confirmed");
      } else if (mode == 0) {
        modeDesc = MxTxt(@"Все пользователи", @"All users");
      } else if (mode == 1) {
        modeDesc = MxTxt(@"Только контакты", @"Contacts only");
      } else if (mode == 2) {
        NSUInteger selCount = [TLParser profileSelectedUsersForAccountId:activeAcc].count;
        modeDesc = [NSString stringWithFormat:MxTxt(@"Выбранные: %lu", @"Selected: %lu"), (unsigned long)selCount];
      } else {
        modeDesc = MxTxt(@"Выключено", @"Off");
      }
      cell.subtitleLabel.text = modeDesc;
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
            cell.titleLabel.numberOfLines = 0;
      cell.subtitleLabel.numberOfLines = 0;
      return cell;
    }

    cell = [self mxSwitchRowFromTableView:tableView];

    if (cRow == 0) {
      [cell configureIconSymbol:@"nosign" color:[UIColor systemRedColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"DISABLE_ALL_ADS_TITLE");
      cell.subtitleLabel.text = TGLoc(@"DISABLE_ALL_ADS_SUBTITLE");
    } else if (cRow == 1) {
      [cell configureIconSymbol:@"eye.trianglebadge.exclamationmark" color:[UIColor systemPinkColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Показывать контент 18+", @"Show 18+ Content");
      cell.subtitleLabel.text = MxTxt(@"Включает показ материалов деликатного характера на iOS.", @"Enable sensitive content display on iOS.");
    } else if (cRow == 2) {
      [cell configureIconSymbol:@"lock.shield.fill" color:[UIColor systemOrangeColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Скрытые App Store чаты", @"Show App Store-Blocked Chats");
      cell.subtitleLabel.text = MxTxt(@"Открывает каналы и посты, скрытые на iOS правилами App Store.", @"Unlock channels and posts hidden on iOS by App Store rules.");
    } else if (cRow == 3) {
      [cell configureIconSymbol:@"eye.slash.circle.fill" color:[UIColor systemGrayColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Скрыть панель историй", @"Hide Stories Panel");
      cell.subtitleLabel.text = MxTxt(@"Убирает полосу историй сверху списка чатов.", @"Hide the stories strip at the top of the chat list.");
    } else if (cRow == 4) {
      [cell configureIconSymbol:@"number" color:[UIColor systemBlueColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"ID и год регистрации", @"ID & Sign-up Year");
      cell.subtitleLabel.text = MxTxt(@"Добавляет кнопку # в профиле: копирование ID и примерный год создания.", @"Adds # button in profiles: copy ID and estimated sign-up year.");
    } else if (cRow == 5) {
      [cell configureIconSymbol:@"person.text.rectangle.fill" color:[UIColor systemGreenColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Отслеживать профили", @"Track Profile Changes");
      cell.subtitleLabel.text = MxTxt(@"Запоминать смену имени, @username и фото пользователей.", @"Record changes to users' name, @username, and photo.");
    }

    UISwitch *toggle = cell.toggleSwitch;NSString *switchKey = [self switchKeyForIndexPath:indexPath];
    toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
    mxStyleButtonCaptureToggle(cell, switchKey);
    objc_setAssociatedObject(toggle, kMxSwitchKeyAssoc, switchKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    toggle.tag = 1000 + (indexPath.section * 1000) + indexPath.row;
    cell.titleLabel.numberOfLines = 0;
    cell.subtitleLabel.numberOfLines = 0;
    return cell;

  } else if (indexPath.section == MEDIA) {
    if (indexPath.row == 0) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"slider.horizontal.3" color:[UIColor systemBlueColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Детали: медиа и звонки", @"Details: Media & Calls");
      cell.subtitleLabel.text = self.isMediaExpanded
          ? MxTxt(@"Скрыть параметры раздела", @"Hide section options")
          : MxTxt(@"Ускорение скачивания, голосовые, звонки и звёзды (5)", @"Download boost, voice notes, calls & stars (5)");
      [cell showLinkAccessoryWithText:nil expanded:self.isMediaExpanded showChevron:YES];
            return cell;
    }
    NSInteger mRow = indexPath.row - 1;
    if (mRow == 0) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"arrow.down.circle.fill" color:[UIColor systemBlueColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"DOWNLOAD_BOOST_TITLE");
      cell.subtitleLabel.text = [self downloadBoostSubtitle];
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
            cell.titleLabel.numberOfLines = 0;
      cell.subtitleLabel.numberOfLines = 0;
      return cell;
    }
    if (mRow == 4) {
      cell = [self mxNormalRowFromTableView:tableView];
      [cell configureIconSymbol:@"star.fill" color:[UIColor systemYellowColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"CUSTOM_STARS_TITLE");
      cell.subtitleLabel.text = [self customStarsSubtitle];
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
            cell.titleLabel.numberOfLines = 0;
      cell.subtitleLabel.numberOfLines = 0;
      return cell;
    }

    cell = [self mxSwitchRowFromTableView:tableView];

    if (mRow == 1) {
      [cell configureIconSymbol:@"waveform.circle.fill" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"VIDEO_TO_VOICE_TITLE");
      cell.subtitleLabel.text = TGLoc(@"VIDEO_TO_VOICE_SUBTITLE");
    } else if (mRow == 2) {
      [cell configureIconSymbol:@"mic.circle.fill" color:[UIColor systemPurpleColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Аудио как голосовое", @"Send Audio as Voice");
      cell.subtitleLabel.text = MxTxt(@"Отправлять аудиофайлы как голосовые сообщения.", @"Send picked audio files as voice messages.");
    } else if (mRow == 3) {
      [cell configureIconSymbol:@"phone.badge.checkmark" color:[UIColor systemGreenColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"CONFIRM_CALLS_TITLE");
      cell.subtitleLabel.text = TGLoc(@"CONFIRM_CALLS_SUBTITLE");
    }

    UISwitch *toggle = cell.toggleSwitch;NSString *switchKey = [self switchKeyForIndexPath:indexPath];
    toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
    mxStyleButtonCaptureToggle(cell, switchKey);
    objc_setAssociatedObject(toggle, kMxSwitchKeyAssoc, switchKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    toggle.tag = 1000 + (indexPath.section * 1000) + indexPath.row;
    cell.titleLabel.numberOfLines = 0;
    cell.subtitleLabel.numberOfLines = 0;
    return cell;

  } else if (indexPath.section == TOOLS) {
    if (indexPath.row == 0) {
      cell = [self mxNormalRowFromTableView:tableView];
            [cell configureIconSymbol:@"checkmark.shield.fill" color:[UIColor systemGreenColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Проверка совместимости", @"Compatibility Check");
      cell.subtitleLabel.text = MxTxt(@"Проверка работы хуков Mx в этой версии Telegram.", @"Check Mx hooks and live counters on this Telegram version.");
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
      return cell;
    }
    if (indexPath.row == 1) {
      cell = [self mxNormalRowFromTableView:tableView];
            [cell configureIconSymbol:@"slider.horizontal.3" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Детали: инструменты", @"Details: Tools");
      cell.subtitleLabel.text = self.isToolsExpanded
          ? MxTxt(@"Скрыть параметры раздела", @"Hide section options")
          : MxTxt(@"Файлы, локация, устройство, бэкап, иконки, логи и сброс (10)", @"Files, location, device, backup, icons, logs & reset (10)");
      [cell showLinkAccessoryWithText:nil expanded:self.isToolsExpanded showChevron:YES];
      return cell;
    }

    NSInteger tRow = indexPath.row - 2;
    if (tRow == 0 || tRow == 2 || tRow == 6 || tRow == 7) {
      cell = [self mxSwitchRowFromTableView:tableView];
            if (tRow == 0) {
        [cell configureIconSymbol:@"folder.fill.badge.gear" color:[UIColor systemBlueColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = TGLoc(@"FIX_FILE_PICKER_TITLE");
        cell.subtitleLabel.text = TGLoc(@"FIX_FILE_PICKER_SUBTITLE");
      } else if (tRow == 2) {
        [cell configureIconSymbol:@"location.fill" color:[UIColor systemOrangeColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = TGLoc(@"ENABLE_FAKE_LOCATION_TITLE");
        cell.subtitleLabel.text = TGLoc(@"ENABLE_FAKE_LOCATION_SUBTITLE");
      } else if (tRow == 6) {
        [cell configureIconSymbol:@"circle.lefthalf.filled" color:[UIColor systemGrayColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = MxTxt(@"Чёрно-серые иконки", @"Monochrome Icons");
        cell.subtitleLabel.text = MxTxt(@"Цветные или чёрно-серые иконки меню", @"Switch between colored and monochrome menu icons");
      } else {
        [cell configureIconSymbol:@"tag.slash.fill" color:[UIColor systemGrayColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = MxTxt(@"Скрыть бейдж «Mx User»", @"Hide «Mx User» Badge");
        cell.subtitleLabel.text = MxTxt(@"Убирает подпись Mx User в настройках и профиле", @"Hide the Mx User badge in settings and profile");
      }
      UISwitch *toggle = cell.toggleSwitch;
      NSString *switchKey = [self switchKeyForIndexPath:indexPath];
      toggle.on = [switchKey isEqualToString:FAKE_LOCATION_ENABLED_KEY]
          ? mxIsFakeLocationEffectivelyEnabled([NSUserDefaults standardUserDefaults])
          : [[NSUserDefaults standardUserDefaults] boolForKey:switchKey];
      toggle.enabled = YES;
      objc_setAssociatedObject(toggle, kMxSwitchKeyAssoc, switchKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
      [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
      toggle.tag = 1000 + (indexPath.section * 1000) + indexPath.row;
      cell.titleLabel.numberOfLines = 0;
      cell.subtitleLabel.numberOfLines = 0;
      return cell;
    }

    cell = [self mxNormalRowFromTableView:tableView];
        if (tRow == 1) {
      [cell configureIconSymbol:@"trash.fill" color:[UIColor systemRedColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"CLEAR_FILE_PICKER_CACHE_TITLE");
      cell.subtitleLabel.text = TGLoc(@"CLEAR_FILE_PICKER_CACHE_SUBTITLE");
            // Keep identical accessory geometry during the asynchronous measurement.
      [cell showValueAccessoryWithText:(self.cacheSize ?: @"…") minWidth:74.0];
      UILabel *sizeLabel = cell.counterLabel;
      if (!self.cacheSize) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
          NSString *measured = [weakSelf sizeOfUglyFileFixDirectory];
          dispatch_async(dispatch_get_main_queue(), ^{
            Mx *owner = weakSelf;
            if (!owner) return;
            if (!owner.cacheSize) owner.cacheSize = measured;
            sizeLabel.text = owner.cacheSize;
          });
        });
      }
    } else if (tRow == 3) {
      [cell configureIconSymbol:@"map.fill" color:[UIColor systemGreenColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = TGLoc(@"SELECT_FAKE_LOCATION_TITLE");
      NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
      double savedLatitude = 0.0;
      double savedLongitude = 0.0;
      if (mxReadSavedFakeCoordinate(defaults, &savedLatitude, &savedLongitude)) {
        cell.subtitleLabel.text = [NSString stringWithFormat:@"lon: %.4f · lat: %.4f", savedLongitude, savedLatitude];
      } else {
        cell.subtitleLabel.text = MxTxt(@"Точка не выбрана", @"No location selected");
      }
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
    } else if (tRow == 4) {
      [cell configureIconSymbol:@"iphone" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Своё устройство", @"Custom Device Name");
      BOOL devOn = [[NSUserDefaults standardUserDefaults] boolForKey:kFakeDeviceEnabled];
      NSString *devName = [[NSUserDefaults standardUserDefaults] stringForKey:kFakeDeviceName];
      cell.subtitleLabel.text = (devOn && devName.length) ? devName : MxTxt(@"Выкл (оригинальное устройство)", @"Off (original device)");
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
    } else if (tRow == 5) {
      [cell configureIconSymbol:@"square.and.arrow.up.on.square.fill" color:[UIColor systemTealColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Экспорт / Импорт настроек", @"Export / Import Settings");
      cell.subtitleLabel.text = MxTxt(@"Сохранить или загрузить JSON через буфер обмена", @"Save or restore JSON via clipboard");
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
    } else if (tRow == 8) {
      [cell configureIconSymbol:@"doc.text.magnifyingglass" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Журнал отладки", @"Debug Log");
      cell.subtitleLabel.text = MxDebugLogIsEnabled()
          ? MxTxt(@"Запись активна · открыть просмотр и отчёт", @"Recording active · view logs & report")
          : MxTxt(@"Выключено · диагностика и экспорт TXT", @"Off · diagnostics & TXT export");
      cell.titleLabel.textColor = [UIColor labelColor];
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
    } else if (tRow == 9) {
      [cell configureIconSymbol:@"arrow.counterclockwise.circle.fill" color:[UIColor systemRedColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      cell.titleLabel.text = MxTxt(@"Сбросить все настройки", @"Reset All Settings");
      cell.subtitleLabel.text = MxTxt(@"Вернуть все параметры Mx по умолчанию", @"Restore all Mx settings to defaults");
      cell.titleLabel.textColor = [UIColor systemRedColor];
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
    }
    cell.titleLabel.numberOfLines = 0;
    cell.subtitleLabel.numberOfLines = 0;
    return cell;

  } else if (indexPath.section == LANGUAGE) {
    cell = [self mxNormalRowFromTableView:tableView];
    cell.titleLabel.text = MxTxt(@"Сменить язык", @"Change Language");
    cell.subtitleLabel.text = MxTxt(@"Язык интерфейса Mx", @"Mx interface language");
    [cell configureIconSymbol:@"globe" color:[UIColor systemBlueColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
    [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
        cell.titleLabel.numberOfLines = 0;
    cell.subtitleLabel.numberOfLines = 0;
    return cell;
  } else if (indexPath.section == CREDITS) {
    cell = [self mxNormalRowFromTableView:tableView];
    if (indexPath.row == 0) {
      cell.titleLabel.text = @"Mx Open Source";
      cell.subtitleLabel.text = @"m1ronx / tisobaka";
      cell.subtitleLabel.textColor = [UIColor secondaryLabelColor];
      [cell configureIconSymbol:@"chevron.left.forwardslash.chevron.right" color:[UIColor systemIndigoColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
          } else if (indexPath.row == 1) {
      cell.titleLabel.text = TGLoc(@"DISCLAIMER");
      cell.subtitleLabel.text = MxTxt(@"Примечание разработчика", @"Developer note");
      [cell configureIconSymbol:@"note.text" color:[UIColor systemGrayColor] size:26.0 cornerRadius:6.5 symbolSize:14.0];
      [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
            cell.subtitleLabel.textColor = [UIColor secondaryLabelColor];
    }
    cell.titleLabel.numberOfLines = 0;
    cell.subtitleLabel.numberOfLines = 0;
    return cell;
  }

  return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
  [tableView deselectRowAtIndexPath:indexPath animated:YES];
  indexPath = [self settingsPathForVisiblePath:indexPath];
  MxHapticLight();

  if (self.searchQuery.length > 0) {
    NSDictionary *item = self.filteredRows[indexPath.row];
    NSString *act = item[@"action"];
    if ([act isEqualToString:@"profileLog"]) [self showProfileChangesLog];
    else if ([act isEqualToString:@"profileTracking"]) [self showProfileTrackingScreen];
    else if ([act isEqualToString:@"deletedLog"]) [self showDeletedMessagesLog];
    else if ([act isEqualToString:@"deletedScope"]) [self showDeletedScopeSelector];
    else if ([act isEqualToString:@"fakeDevice"]) [self showFakeDevicePrompt];
    else if ([act isEqualToString:@"backupSettings"]) [self showSettingsBackupMenu];
    else if ([act isEqualToString:@"debugLog"]) [self showDebugLogScreen];
    else if ([act isEqualToString:@"resetAll"]) [self showResetAllSettingsPrompt];
    else if ([act isEqualToString:@"downloadBoost"]) [self showDownloadBoostSelector];
    else if ([act isEqualToString:@"customStars"]) [self showCustomStarsPrompt];
    else if ([act isEqualToString:@"clearCache"]) [self clearFilePickerFixCache];
    else if ([act isEqualToString:@"fakeLocation"]) [self showLocationSelector];
    else if ([act isEqualToString:@"compatCheck"]) [self showCompatibilityCheck];
    else if ([act isEqualToString:@"checkUpdates"]) [self openMenuRoute:MXUpdates title:TGLoc(@"MX_UPDATES_TITLE")];
    else if ([act isEqualToString:@"bannerPosition"]) [self showBannerPosition];
    else if ([act isEqualToString:@"language"]) [self showLanguageSelector];
    return;
  }

  if (indexPath.section == GHOST_MODE && indexPath.row == 1) {
    self.isGhostModeExpanded = !self.isGhostModeExpanded;
    [[NSUserDefaults standardUserDefaults] setBool:self.isGhostModeExpanded
                                            forKey:kGhostDetailsToggle];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:GHOST_MODE]
                  withRowAnimation:UITableViewRowAnimationAutomatic];
    return;
  }

  if (indexPath.section == GHOST_EXCEPTIONS) {
    NSArray<NSDictionary *> *exceptions = self.ghostExceptionsSnapshot;
    if (indexPath.row < (NSInteger)exceptions.count) {
      NSDictionary *entry = exceptions[indexPath.row];
      if ([self canUseGhostException:entry]) [self openProfileForException:entry];
    }
    return;
  }

  if (indexPath.section == MESSAGES) {
    if (indexPath.row == 0) {
      if ([self isHiddenDetailsRowAtIndexPath:indexPath]) return;
      self.isMessagesExpanded = !self.isMessagesExpanded;
      [[NSUserDefaults standardUserDefaults] setBool:self.isMessagesExpanded forKey:@"MxMessagesExpanded"];
      [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:MESSAGES]
                    withRowAnimation:UITableViewRowAnimationAutomatic];
      return;
    }
    if (indexPath.row == 11) {
      [self showDeletedMessagesLog];
    } else if (indexPath.row == 12) {
      [self showDeletedScopeSelector];
    } else if (indexPath.row == 14) {
      MxMessageProtectionViewController *vc = [[MxMessageProtectionViewController alloc] init];
      if (self.navigationController) {
        [self.navigationController pushViewController:vc animated:YES];
      } else {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        mxProtectMenuController(nav);
        [self presentViewController:nav animated:YES completion:nil];
      }
    } else if (indexPath.row == 23) {
      [self showBannerPosition];
    } else if (indexPath.row == 15) {
      __weak typeof(self) weakSelf = self;
      MxPresentChoiceSheet(self, MxTxt(@"Стиль баннера", @"Banner Style"),
          @[MxTxt(@"Карточка", @"Card"), MxTxt(@"Остров (внутри приложения)", @"Island (in-app)")],
          [NSUserDefaults.standardUserDefaults integerForKey:@"MxDeleteBannerStyle"],
          ^(NSInteger selected) { [weakSelf previewBannerStyle:selected]; }, self.tableView,
          [self.tableView rectForRowAtIndexPath:indexPath]);
    } else if (indexPath.row == 16) {
      __weak typeof(self) weakSelf = self;
      NSArray<NSNumber *> *opts = @[@2, @3, @5, @7, @10, @0];
      NSMutableArray<NSString *> *titles = [NSMutableArray array];
      NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
      double duration = [defaults objectForKey:@"MxDeleteBannerDuration"] ? [defaults doubleForKey:@"MxDeleteBannerDuration"] : 3.0;
      NSInteger selectedIndex = NSNotFound;
      for (NSNumber *opt in opts) {
        [titles addObject:opt.doubleValue <= 0.0 ? MxTxt(@"До смахивания", @"Until dismissed")
            : [NSString stringWithFormat:MxTxt(@"%d сек", @"%d sec"), opt.intValue]];
        if (duration == opt.doubleValue) selectedIndex = titles.count - 1;
      }
      MxPresentChoiceSheet(self, MxTxt(@"Длительность баннера", @"Banner Duration"), titles, selectedIndex,
          ^(NSInteger selected) {
            [defaults setDouble:opts[selected].doubleValue forKey:@"MxDeleteBannerDuration"];
            [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:MESSAGES] withRowAnimation:UITableViewRowAnimationNone];
          }, self.tableView, [self.tableView rectForRowAtIndexPath:indexPath]);
    }
    return;
  }

  if (indexPath.section == CONTENT) {
    if (indexPath.row == 0) {
      if ([self isHiddenDetailsRowAtIndexPath:indexPath]) return;
      self.isContentExpanded = !self.isContentExpanded;
      [[NSUserDefaults standardUserDefaults] setBool:self.isContentExpanded forKey:@"MxContentExpanded"];
      [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:CONTENT]
                    withRowAnimation:UITableViewRowAnimationAutomatic];
      return;
    }
    if (indexPath.row == 7) {
      [self showProfileChangesLog];
    } else if (indexPath.row == 6 || indexPath.row == 8) {
      [self showProfileTrackingScreen];
    }
    return;
  }

  if (indexPath.section == MEDIA) {
    if (indexPath.row == 0) {
      if ([self isHiddenDetailsRowAtIndexPath:indexPath]) return;
      self.isMediaExpanded = !self.isMediaExpanded;
      [[NSUserDefaults standardUserDefaults] setBool:self.isMediaExpanded forKey:@"MxMediaExpanded"];
      [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:MEDIA]
                    withRowAnimation:UITableViewRowAnimationAutomatic];
      return;
    }
    if (indexPath.row == 1) {
      [self showDownloadBoostSelector];
    } else if (indexPath.row == 5) {
      [self showCustomStarsPrompt];
    }
    return;
  }

  if (indexPath.section == TOOLS) {
    if (indexPath.row == 0) {
      [self showCompatibilityCheck];
      return;
    }
    if (indexPath.row == 1) {
      if ([self isHiddenDetailsRowAtIndexPath:indexPath]) return;
      self.isToolsExpanded = !self.isToolsExpanded;
      [[NSUserDefaults standardUserDefaults] setBool:self.isToolsExpanded forKey:@"MxToolsExpanded"];
      [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:TOOLS]
                    withRowAnimation:UITableViewRowAnimationAutomatic];
      return;
    }
    NSInteger tRow = indexPath.row - 2;
    if (tRow == 1) {
      [self clearFilePickerFixCache];
    } else if (tRow == 3) {
      [self showLocationSelector];
    } else if (tRow == 4) {
      [self showFakeDevicePrompt];
    } else if (tRow == 5) {
      [self showSettingsBackupMenu];
    } else if (tRow == 8) {
      [self showDebugLogScreen];
    } else if (tRow == 9) {
      [self showResetAllSettingsPrompt];
    }
    return;
  }

  if (indexPath.section == LANGUAGE) {
    [self showLanguageSelector];
    return;
  }

  if (indexPath.section == CREDITS) {
    if (indexPath.row == 0) {
      NSURL *url = [NSURL URLWithString:kMxChannelURL];
      if ([[UIApplication sharedApplication] canOpenURL:url]) {
        [[UIApplication sharedApplication] openURL:url
                                           options:@{}
                                 completionHandler:nil];
      }
    } else if (indexPath.row == 1) {
      [self showDisclaimer];
    }
  }
}

#pragma mark - Ghost Exceptions

// Swipe-to-delete is only offered on real entries, never on the empty-state row.
- (BOOL)tableView:(UITableView *)tableView
    canEditRowAtIndexPath:(NSIndexPath *)indexPath {
  return indexPath.section == GHOST_EXCEPTIONS &&
         self.ghostExceptionsAccountId == [TLParser confirmedActiveAccountId] &&
         self.ghostExceptionsSnapshot.count > 0;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView
           editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
  return indexPath.section == GHOST_EXCEPTIONS
             ? UITableViewCellEditingStyleDelete
             : UITableViewCellEditingStyleNone;
}

- (void)tableView:(UITableView *)tableView
    commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
     forRowAtIndexPath:(NSIndexPath *)indexPath {
  if (editingStyle != UITableViewCellEditingStyleDelete) return;
  if (indexPath.section != GHOST_EXCEPTIONS) return;

  NSArray<NSDictionary *> *exceptions = self.ghostExceptionsSnapshot;
  if (indexPath.row >= (NSInteger)exceptions.count) return;

  NSDictionary *entry = exceptions[indexPath.row];
  if (![self canUseGhostException:entry]) return;
  NSNumber *peerId = entry[kMxGhostExceptionId];
  [MxGhostExceptions removePeerId:peerId.longLongValue accountId:self.ghostExceptionsAccountId];
  [self markPendingChanges];
  // Removing the last entry swaps the row for the empty-state row rather than
  // deleting it, so the section is reloaded instead of the row animated out.
  [self reloadGhostExceptions];
}

- (void)tableView:(UITableView *)tableView
    accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)indexPath {
  if (indexPath.section != GHOST_EXCEPTIONS) return;

  NSArray<NSDictionary *> *exceptions = self.ghostExceptionsSnapshot;
  if (indexPath.row >= (NSInteger)exceptions.count) return;

  [self showRenamePromptForException:exceptions[indexPath.row]];
}

- (BOOL)canUseGhostException:(NSDictionary *)entry {
  return self.ghostExceptionsAccountId > 0 &&
      self.ghostExceptionsAccountId == [TLParser confirmedActiveAccountId] &&
      [entry[@"accountId"] longLongValue] == self.ghostExceptionsAccountId;
}

- (void)ghostExceptionsChanged:(NSNotification *)note {
  if (!NSThread.isMainThread) {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf ghostExceptionsChanged:note]; });
    return;
  }
  [self reloadGhostExceptions];
}

- (void)reloadGhostExceptions {
  self.ghostExceptionsAccountId = [TLParser confirmedActiveAccountId];
  self.ghostExceptionsSnapshot = [MxGhostExceptions allForAccountId:self.ghostExceptionsAccountId];
  if (self.searchQuery.length) [self.tableView reloadData];
  else [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:GHOST_EXCEPTIONS]
                    withRowAnimation:UITableViewRowAnimationNone];
}

- (void)showRenamePromptForException:(NSDictionary *)entry {
  if (![self canUseGhostException:entry]) return;
  int64_t ownerAccount = self.ghostExceptionsAccountId;
  NSNumber *peerId = entry[kMxGhostExceptionId];

  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:TGLoc(@"GHOST_EXCEPTIONS_RENAME_TITLE")
                       message:TGLoc(@"GHOST_EXCEPTIONS_RENAME_MESSAGE")
                preferredStyle:UIAlertControllerStyleAlert];

  [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
    field.text = entry[kMxGhostExceptionCustom];
    field.placeholder = [MxGhostExceptions displayNameForEntry:entry];
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
  }];

  [alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL")
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];

  __weak typeof(self) weakSelf = self;
  [alert addAction:[UIAlertAction
                       actionWithTitle:TGLoc(@"SAVE")
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction *action) {
                                 NSString *newName = weakSelf.ghostRenameAlert.textFields.firstObject.text;
                                 // An empty field clears the rename and falls
                                 // back to the profile name.
                                 if (weakSelf.ghostExceptionsAccountId != ownerAccount ||
                                      ![weakSelf canUseGhostException:entry]) return;
                                  [MxGhostExceptions setCustomName:newName forPeerId:peerId.longLongValue accountId:ownerAccount];
                                 [weakSelf reloadGhostExceptions];
                               }]];

  self.ghostRenameAlert = alert;
  mxProtectMenuController(alert);
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)openProfileForException:(NSDictionary *)entry {
  if (![self canUseGhostException:entry]) return;
  int64_t ownerAccount = self.ghostExceptionsAccountId;
  NSString *username = entry[kMxGhostExceptionUsername];
  NSNumber *peerId = entry[kMxGhostExceptionId];

  if (!username.length && peerId && peerId.longLongValue != 0) {
    NSDictionary *cached = [TLParser cachedPeerInfoForId:peerId accountId:ownerAccount];
    username = cached[@"username"];
  }
  if ([username hasPrefix:@"@"]) {
    username = [username substringFromIndex:1];
  }

  // tg://resolve?domain= works reliably for public usernames; tg://user?id=
  // opens the profile directly when only a numeric ID is available.
  NSString *urlString =
      username.length
          ? [NSString stringWithFormat:@"tg://resolve?domain=%@", username]
          : [NSString stringWithFormat:@"tg://user?id=%@", peerId];

  NSURL *url = [NSURL URLWithString:urlString];
  if (!url) return;

  if (self.presentingViewController) {
    [self dismissViewControllerAnimated:YES
                             completion:^{
                               dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                 if (ownerAccount == [TLParser confirmedActiveAccountId]) MxOpenTelegramURL(url);
                               });
                             }];
  } else if (self.navigationController) {
    [self.navigationController popToRootViewControllerAnimated:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if (ownerAccount == [TLParser confirmedActiveAccountId]) MxOpenTelegramURL(url);
    });
  } else {
    if (ownerAccount == [TLParser confirmedActiveAccountId]) MxOpenTelegramURL(url);
  }
}

#pragma mark - Download Speed Boost

- (NSString *)downloadBoostSubtitle {
  switch ([[NSUserDefaults standardUserDefaults] integerForKey:kDownloadSpeedBoost]) {
  case 1:
    return TGLoc(@"DOWNLOAD_BOOST_MEDIUM");
  case 2:
    return TGLoc(@"DOWNLOAD_BOOST_MAX");
  default:
    return TGLoc(@"DOWNLOAD_BOOST_OFF");
  }
}

- (void)showDownloadBoostSelector {
  UIAlertController *sheet = [UIAlertController
      alertControllerWithTitle:TGLoc(@"DOWNLOAD_BOOST_TITLE")
                       message:TGLoc(@"DOWNLOAD_BOOST_SUBTITLE")
                preferredStyle:UIAlertControllerStyleActionSheet];

  NSArray<NSString *> *titles = @[
    TGLoc(@"DOWNLOAD_BOOST_OFF"), TGLoc(@"DOWNLOAD_BOOST_MEDIUM"),
    TGLoc(@"DOWNLOAD_BOOST_MAX")
  ];

  __weak typeof(self) weakSelf = self;
  for (NSInteger level = 0; level < (NSInteger)titles.count; level++) {
    [sheet addAction:[UIAlertAction
                         actionWithTitle:titles[level]
                                   style:UIAlertActionStyleDefault
                                 handler:^(UIAlertAction *action) {
                                   [[NSUserDefaults standardUserDefaults]
                                       setInteger:level
                                           forKey:kDownloadSpeedBoost];
                                   [weakSelf markPendingChanges];
                                   if (weakSelf.searchQuery.length > 0) {
                                     [weakSelf rebuildSearchResults];
                                     [weakSelf.tableView reloadData];
                                   } else {
                                     [weakSelf.tableView
                                           reloadSections:[NSIndexSet indexSetWithIndex:MEDIA]
                                         withRowAnimation:UITableViewRowAnimationNone];
                                   }
                                 }]];
  }

  [sheet addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL")
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];

  // Required on iPad, where an action sheet without an anchor throws.
  sheet.popoverPresentationController.sourceView = self.tableView;
  sheet.popoverPresentationController.sourceRect =
      CGRectMake(CGRectGetMidX(self.tableView.bounds),
                 CGRectGetMidY(self.tableView.bounds), 1, 1);

  mxProtectMenuController(sheet);

  [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - Custom Stars

- (NSString *)customStarsSubtitle {
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  if (![defaults boolForKey:kCustomStarsEnabled]) {
    return TGLoc(@"CUSTOM_STARS_SUBTITLE");
  }
  long long value = [[defaults objectForKey:kCustomStarsValue] longLongValue];
  return [NSString stringWithFormat:TGLoc(@"CUSTOM_STARS_ACTIVE"), value];
}

- (void)mxDismissPresentedModal {
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)showCompatibilityCheck {
  MxCompatibilityViewController *vc = [[MxCompatibilityViewController alloc] init];
  if (self.navigationController) {
    [self.navigationController pushViewController:vc animated:YES];
  } else {
    vc.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:MxTxt(@"Закрыть", @"Close")
                style:UIBarButtonItemStyleDone
               target:self
               action:@selector(mxDismissPresentedModal)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    mxApplyClientThemeToViewController(nav, self);
    mxProtectMenuController(nav);
    [self presentViewController:nav animated:YES completion:nil];
  }
}

+ (NSDictionary<NSString *, NSNumber *> *)compatibilityCountersWithStats:(NSDictionary *)stats {
  NSMutableDictionary *counts = [NSMutableDictionary dictionary];
  for (NSUInteger i = 0; i < MxRequestFeatureCount; i++) {
    MxRequestActivity activity = mxRequestActivity((MxRequestFeature)i);
    counts[[NSString stringWithFormat:@"blocked%lu", (unsigned long)i]] = @(activity.blocked);
    counts[[NSString stringWithFormat:@"forwarded%lu", (unsigned long)i]] = @(activity.forwarded);
    counts[[NSString stringWithFormat:@"unexpected%lu", (unsigned long)i]] = @(activity.unexpected);
  }
  [counts addEntriesFromDictionary:[TLParser parserActivity]];
  [counts addEntriesFromDictionary:mxGhostActionCounts()];
  int64_t account = [TLParser confirmedActiveAccountId];
  if (account > 0) [counts addEntriesFromDictionary:[TLParser journalActivityForAccountId:account]];
  counts[@"exceptions"] = @(mxReadExceptionsAllowed());
  counts[@"replies"] = @(mxReadOnReplyReplays());
  counts[@"screenshots"] = @(mxScreenshotNotificationsSuppressed());
  counts[@"banners"] = @(mxBannersShown());
  counts[@"dismissed"] = @(mxBannersDismissedManually());
  counts[@"authors"] = @(mxForwardAuthorChanges());
  counts[@"buttons"] = @(mxProfileButtonsAttached());
  counts[@"requests"] = @(mxNetworkRequestsCount());
  counts[@"filtered"] = @(mxOutgoingFilteredCount());
  counts[@"voice"] = @(mxVoiceBlockedCount());
  counts[@"responses"] = @(mxParserResponsesCount());
  NSDictionary *nse = stats[@"nseStats"];
  for (NSString *key in @[@"cacheWritesCompleted", @"cacheEntriesImported", @"mappingLookupSuccess", @"mappingLookupFailure"]) {
    counts[key] = nse[key] ?: @0;
  }
  return counts;
}

+ (void)populateCompatibility:(MxCompatibilityViewController *)vc {
  NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
  NSString *appName = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"Telegram";
  NSString *appVer = info[@"CFBundleShortVersionString"] ?: @"?";
  NSString *buildVer = info[@"CFBundleVersion"] ?: @"?";
  NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"?";
  NSString *iosVer = [[UIDevice currentDevice] systemVersion] ?: @"?";

  BOOL (^hasMethod)(NSString *, NSString *) = ^BOOL(NSString *clsName, NSString *selName) {
    Class cls = NSClassFromString(clsName);
    if (!cls) return NO;
    if (!selName.length) return YES;
    return class_getInstanceMethod(cls, NSSelectorFromString(selName)) != NULL;
  };

  BOOL okMTReq = hasMethod(@"MTRequest", @"setPayload:metadata:shortMetadata:responseParser:");
  BOOL okMTSvc = hasMethod(@"MTRequestMessageService", @"addRequest:");
  BOOL okASNode = hasMethod(@"ASDisplayNode", @"layout");
  BOOL okPeerHdr = hasMethod(@"_TtC14PeerInfoScreen18PeerInfoHeaderNode", nil);
  BOOL okChatCtrl = hasMethod(@"_TtC10TelegramUI18ChatControllerImpl", nil);
  BOOL okStory = hasMethod(@"_TtCC20StoryContainerScreen30StoryItemSetContainerComponent4View", nil);

  NSDictionary *stats = MxDebugLogGetStats();
  NSDictionary *counts = [self compatibilityCountersWithStats:stats];
  NSUInteger (^delta)(NSString *) = ^NSUInteger(NSString *key) {
    NSUInteger current = [counts[key] unsignedIntegerValue];
    NSUInteger previous = [mxCheckBaseline[key] unsignedIntegerValue];
    return current >= previous ? current - previous : 0;
  };
  int64_t confirmedAcc = [TLParser confirmedActiveAccountId];
  NSUInteger deletedCount = confirmedAcc > 0 ? [TLParser deletedMessagesLogForAccountId:confirmedAcc].count : 0;
  NSUInteger editedCount = confirmedAcc > 0 ? [TLParser editedMessagesLogForAccountId:confirmedAcc].count : 0;
  NSUInteger profileChangesCount = confirmedAcc > 0 ? [TLParser profileChangesForAccountId:confirmedAcc].count : 0;
  NSUInteger ghostExCount = [MxGhostExceptions all].count;
  NSInteger netReq = delta(@"requests");
  NSInteger outBlk = delta(@"filtered");
  NSInteger voiceBlk = delta(@"voice");
  NSInteger parsedResp = delta(@"responses");

  NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
  BOOL ghostOn = [d boolForKey:kGhostModeEnabled];
  BOOL antiRevokeOn = [d boolForKey:kAntiRevoke];
  BOOL antiAutoDelOn = [d boolForKey:kAntiAutoDelete];
  BOOL antiEditOn = [d boolForKey:kAntiEdit];
  BOOL blockedOn = [d boolForKey:kShowBlockedChats];
  BOOL sensitiveOn = [d boolForKey:kShowSensitiveContent];
  BOOL antiShotOn = [d boolForKey:kDisableScreenshotNotification];
  BOOL readReceiptOff = ghostOn && [d boolForKey:kDisableMessageReadReceipt];
  BOOL voiceUnplayedOn = [d boolForKey:kKeepVoiceUnplayed];
  BOOL onlineHidden = ghostOn && [d boolForKey:kDisableOnlineStatus];
  BOOL fwdUnlockOn = [d boolForKey:kDisableForwardRestriction];
  BOOL fwdDropAuthorOn = [d boolForKey:kForwardDropAuthor];
  BOOL peerInfoOn = [d boolForKey:kShowPeerInfo];
  BOOL profLogOn = [d boolForKey:kProfileChangesLog];

  BOOL networkPointsFound = okMTReq && okMTSvc;
  BOOL screensOk = okPeerHdr && okChatCtrl && okASNode && okStory;
  BOOL allGood = okMTReq && okMTSvc && screensOk;

  UIImage *(^statusBox)(NSString *, UIColor *, UIColor *) = ^UIImage *(NSString *symName, UIColor *bg, UIColor *fg) {
    CGFloat sz = 28.0;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(sz, sz)];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
      UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, sz, sz) cornerRadius:7.0];
      [bg setFill];
      [p fill];
      UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightBold];
      UIImage *sym = [UIImage systemImageNamed:symName withConfiguration:cfg];
      if (sym) {
        UIImage *t = [sym imageWithTintColor:fg renderingMode:UIImageRenderingModeAlwaysOriginal];
        CGSize s = t.size;
        [t drawInRect:CGRectMake((sz - s.width) / 2.0, (sz - s.height) / 2.0, s.width, s.height)];
      }
    }];
  };

  UIColor *okBg = [UIColor labelColor];
  UIColor *okFg = [UIColor systemBackgroundColor];
  UIColor *mutedBg = [UIColor systemGray4Color];
  UIColor *mutedFg = [UIColor secondaryLabelColor];

  NSArray *summaryRows = @[
    @{
      @"icon": statusBox(allGood ? @"checkmark.shield" : @"exclamationmark.shield",
                         allGood ? okBg : [UIColor systemOrangeColor],
                         okFg),
      @"label": [NSString stringWithFormat:@"%@ %@ (%@)", appName, appVer, buildVer],
      @"value": allGood ? MxTxt(@"Точки подключения найдены", @"Integration points found")
                          : MxTxt(@"Часть точек подключения не найдена", @"Some integration points missing"),
      @"color": allGood ? [UIColor secondaryLabelColor] : [UIColor systemOrangeColor]
    }
  ];

  NSArray *checkRows = @[
    @{
      @"icon": statusBox(@"checkmark", okBg, okFg),
      @"label": MxTxt(@"Версия API", @"API Version"),
      @"value": [NSString stringWithFormat:@"API %@ · Mx %@ · %@", stats[@"tlStats"][@"bundledApiLayer"] ?: @"?", MxBuildDisplayVersion(), stats[@"buildCommit"] ?: @"?"],
      @"color": [UIColor secondaryLabelColor]
    },
    @{
      @"icon": statusBox(networkPointsFound ? @"checkmark" : @"questionmark",
                         networkPointsFound ? okBg : mutedBg,
                         networkPointsFound ? okFg : mutedFg),
      @"label": MxTxt(@"Сетевые хуки", @"Network Hooks"),
      @"value": networkPointsFound
          ? [NSString stringWithFormat:MxTxt(@"Запросов: %ld · Отфильтровано: %ld · Блокировок отметок о просмотре: %ld", @"Requests: %ld · Filtered: %ld · Content receipts blocked: %ld"), (long)netReq, (long)outBlk, (long)voiceBlk]
          : MxTxt(@"Сетевые методы не найдены.", @"Network methods missing."),
      @"color": networkPointsFound ? [UIColor secondaryLabelColor] : [UIColor systemOrangeColor]
    },
    @{
      @"icon": statusBox(parsedResp > 0 ? @"checkmark" : @"questionmark",
                         parsedResp > 0 ? okBg : mutedBg,
                         parsedResp > 0 ? okFg : mutedFg),
      @"label": MxTxt(@"Разбор ответов", @"Response Parsing"),
      @"value": [NSString stringWithFormat:MxTxt(@"Передано обработчику: %ld", @"Responses passed to parser: %ld"), (long)parsedResp],
      @"color": [UIColor secondaryLabelColor]
    },
    @{
      @"icon": statusBox(screensOk ? @"checkmark" : @"xmark",
                         screensOk ? okBg : [UIColor systemRedColor],
                         okFg),
      @"label": MxTxt(@"Экраны Telegram", @"Telegram Screens"),
      @"value": screensOk
          ? MxTxt(@"Классы экранов найдены.", @"Screen classes found.")
          : MxTxt(@"Некоторые классы экранов не найдены.", @"Some screen classes were not found."),
      @"color": screensOk ? [UIColor secondaryLabelColor] : [UIColor systemRedColor]
    },
    @{
      @"icon": statusBox(confirmedAcc > 0 ? @"checkmark" : @"questionmark",
                         confirmedAcc > 0 ? okBg : mutedBg,
                         confirmedAcc > 0 ? okFg : mutedFg),
      @"label": MxTxt(@"Профиль и метки", @"Profile & Labels"),
      @"value": [NSString stringWithFormat:MxTxt(@"%@ · Исключений: %lu · Записей профилей: %lu", @"%@ · Exceptions: %lu · Profile entries: %lu"),
                 confirmedAcc > 0 ? MxTxt(@"Аккаунт определён", @"Account confirmed") : MxTxt(@"Аккаунт не определён", @"Account unconfirmed"),
                 (unsigned long)ghostExCount,
                 (unsigned long)profileChangesCount],
      @"color": [UIColor secondaryLabelColor]
    }
  ];

  NSDictionary *(^featureRow)(NSString *, BOOL, BOOL, NSUInteger, NSUInteger, NSString *) =
      ^NSDictionary *(NSString *label, BOOL enabled, BOOL available, NSUInteger events, NSUInteger unexpected, NSString *details) {
    NSString *status = MxTxt(@"Выключено", @"Off");
    UIImage *icon = statusBox(@"minus", mutedBg, mutedFg);
    if (enabled && (!available || unexpected)) {
      icon = statusBox(@"exclamationmark", UIColor.systemOrangeColor, UIColor.whiteColor);
      status = !available ? MxTxt(@"Требуется проверка · нет подключения", @"Check required · integration unavailable")
                          : [NSString stringWithFormat:MxTxt(@"Требуется проверка · пропущено при защите: %lu",
                                                            @"Check required · forwarded with protection on: %lu"), (unsigned long)unexpected];
    } else if (enabled && events) {
      status = MxTxt(@"Сработало", @"Triggered");
      icon = statusBox(@"checkmark", UIColor.systemGreenColor, UIColor.whiteColor);
    } else if (enabled) {
      status = MxTxt(@"Нет событий", @"No events");
      icon = statusBox(@"clock", mutedBg, mutedFg);
    }
    return @{@"icon": icon, @"label": label, @"value": [NSString stringWithFormat:@"%@\n%@", status, details]};
  };

  NSDictionary *(^requestRow)(NSString *, BOOL, BOOL, MxRequestFeature, NSString *) =
      ^NSDictionary *(NSString *label, BOOL enabled, BOOL available, MxRequestFeature feature, NSString *extra) {
    NSUInteger blocked = delta([NSString stringWithFormat:@"blocked%lu", (unsigned long)feature]);
    NSUInteger forwarded = delta([NSString stringWithFormat:@"forwarded%lu", (unsigned long)feature]);
    NSUInteger unexpected = delta([NSString stringWithFormat:@"unexpected%lu", (unsigned long)feature]);
    NSString *details = [NSString stringWithFormat:MxTxt(@"Заблокировано: %lu · Передано дальше: %lu",
                                                        @"Blocked: %lu · Forwarded: %lu"),
                        (unsigned long)blocked, (unsigned long)forwarded];
    if (extra.length) details = [details stringByAppendingFormat:@"\n%@", extra];
    NSUInteger events = blocked;
    if (feature == MxRequestScreenshot) events += delta(@"screenshots");
    return featureRow(label, enabled, available, events, unexpected, details);
  };
  NSDictionary *(^eventRow)(NSString *, BOOL, BOOL, NSUInteger, NSString *) =
      ^NSDictionary *(NSString *label, BOOL enabled, BOOL available, NSUInteger count, NSString *detail) {
    return featureRow(label, enabled, available, count, 0,
                      [NSString stringWithFormat:@"%@ · %lu", detail, (unsigned long)count]);
  };
  BOOL storiesHidden = ghostOn && [d boolForKey:kDisableStoriesReadReceipt];
  BOOL bannerOn = [d boolForKey:@"MxDeleteBanner"];
  NSString *scope = MxTxt(@"За сеанс с запуска. Запросы, обработка данных и баннеры — по всем аккаунтам. Журнал — только для текущего. Счётчики показывают действия на устройстве. Повторная обработка учитывается повторно.",
                          @"Since launch. Requests, processing and banners cover all accounts. Journal counts cover the current account. Counts reflect local actions, including repeated processing.");
  if (mxCheckBaseline) {
    scope = MxTxt(@"Проверка идёт. Показаны события после нажатия «Начать проверку». Запросы и обработка данных учитываются по всем аккаунтам. Журнал — по текущему.",
                  @"Check active. Events since Start check. Requests and processing cover all accounts. Journal covers the current account.");
  }
  BOOL mediaOn = [d boolForKey:kAntiSelfDestruct];
  BOOL readOnReply = [d boolForKey:kReadOnReply];
  BOOL adsOn = [d boolForKey:kDisableAllAds];
  NSString *mediaDetails = [NSString stringWithFormat:MxTxt(@"Обработано с таймером · Фото %lu, документы %lu",
                                                            @"Timed media processed · Photos %lu, documents %lu"),
                            (unsigned long)delta(@"photo"), (unsigned long)delta(@"document")];
  NSString *bannerDetails = [NSString stringWithFormat:MxTxt(@"Показано: %lu · Закрыто вручную: %lu",
                                                             @"Shown: %lu · Dismissed manually: %lu"),
                             (unsigned long)delta(@"banners"), (unsigned long)delta(@"dismissed")];
  NSString *shotDetails = [NSString stringWithFormat:MxTxt(@"Подавлено уведомлений iOS: %lu", @"Suppressed iOS notifications: %lu"),
                           (unsigned long)delta(@"screenshots")];
  NSString *readDetails = [NSString stringWithFormat:MxTxt(@"Разрешено по исключениям: %lu · После ответа: %lu",
                                                           @"Allowed by exceptions: %lu · After reply: %lu"),
                           (unsigned long)delta(@"exceptions"), (unsigned long)delta(@"replies")];
  NSString *(^journalDetails)(NSUInteger, NSString *) = ^NSString *(NSUInteger count, NSString *key) {
    if (confirmedAcc <= 0) return MxTxt(@"Аккаунт не определён", @"Account unknown");
    return [NSString stringWithFormat:MxTxt(@"В журнале аккаунта: %lu · Новых: %lu", @"Account journal: %lu · New: %lu"),
            (unsigned long)count, (unsigned long)delta(key)];
  };
  NSArray *funcRows = @[
    requestRow(MxTxt(@"Не читать сообщения", @"Disable Read Receipts"), readReceiptOff, networkPointsFound, MxRequestRead, readDetails),
    requestRow(MxTxt(@"Скрыть просмотр историй", @"Hide story views"), storiesHidden, okMTReq, MxRequestStory, nil),
    requestRow(MxTxt(@"Скрыть онлайн", @"Hide Online"), onlineHidden, networkPointsFound, MxRequestOnline, nil),
    requestRow(MxTxt(@"Анти-скриншот", @"Anti-Screenshot"), antiShotOn, okMTReq, MxRequestScreenshot, shotDetails),
    eventRow(MxTxt(@"Читать при ответе", @"Read on reply"), readOnReply, networkPointsFound,
             delta(@"replies"), MxTxt(@"Повторных запросов прочтения", @"Read requests replayed")),
    featureRow(MxTxt(@"Одноразовые фото и медиа", @"View-once photos and media"), mediaOn, networkPointsFound,
               delta(@"photo") + delta(@"document"), 0, mediaDetails),
    requestRow(MxTxt(@"Голосовые и кружочки", @"Keep Voice Unplayed"), voiceUnplayedOn, networkPointsFound,
               MxRequestContents, MxTxt(@"Общий счётчик с исчезающими медиа", @"Shared with disappearing media")),
    featureRow(MxTxt(@"Баннер при удалении", @"Delete banner"), bannerOn, YES, delta(@"banners"), 0, bannerDetails),
    featureRow(MxTxt(@"Анти-удаление", @"Save Deleted"), antiRevokeOn, networkPointsFound && confirmedAcc > 0,
               delta(@"deleted"), 0, journalDetails(deletedCount, @"deleted")),
    featureRow(MxTxt(@"История редактирования", @"Edit History"), antiEditOn, networkPointsFound && confirmedAcc > 0,
               delta(@"edited"), 0, journalDetails(editedCount, @"edited")),
    requestRow(MxTxt(@"Рекламные сообщения", @"Sponsored messages"), adsOn, okMTReq, MxRequestAds, nil),
    eventRow(MxTxt(@"Автоудаляемые сообщения", @"Save Auto-Delete"), antiAutoDelOn, networkPointsFound, delta(@"ttlPeriod"), MxTxt(@"Обработано таймеров чата", @"Chat timers processed")),
    eventRow(MxTxt(@"Контент 18+", @"18+ Content"), sensitiveOn, networkPointsFound, delta(@"sensitive"), MxTxt(@"Изменены настройки показа", @"Display settings changed")),
    eventRow(MxTxt(@"Скрытые App Store чаты", @"Blocked Chats"), blockedOn, networkPointsFound, delta(@"restricted"), MxTxt(@"Сняты ограничения в данных", @"Restrictions removed from data")),
    eventRow(MxTxt(@"Защищённый контент", @"Protected Content"), fwdUnlockOn, okMTReq, delta(@"forward"), MxTxt(@"Изменено ограничений пересылки", @"Forward restrictions changed")),
    eventRow(MxTxt(@"Пересылка без автора", @"Forward Without Author"), fwdDropAuthorOn, okMTReq, delta(@"authors"), MxTxt(@"Изменено запросов", @"Requests changed")),
    eventRow(MxTxt(@"ID / год / DC (#)", @"ID / Year / DC (#)"), peerInfoOn, okPeerHdr, delta(@"buttons"), MxTxt(@"Добавлено кнопок", @"Buttons attached")),
    eventRow(MxTxt(@"Лог профилей", @"Profile Log"), profLogOn, networkPointsFound, delta(@"profiles"), MxTxt(@"Новых записей", @"New entries")),
  ];

  NSMutableArray *ghostRows = [NSMutableArray array];
  NSMutableArray *options = [NSMutableArray arrayWithObject:@[kDisableTypingStatus, MxTxt(@"Набор текста", @"Typing")]];
  for (NSArray *group in [MXGhostPanel actionGroups]) {
    [options addObjectsFromArray:group[4]];
  }
  for (NSArray *option in options) {
    NSString *key = option[0];
    BOOL enabled = ghostOn && [d boolForKey:key];
    NSUInteger count = delta(key);
    [ghostRows addObject:eventRow(option[1], enabled, okMTReq, count, MxTxt(@"Скрыто действий", @"Actions hidden"))];
  }

  NSString *debugStatus = MxDebugLogIsEnabled() ? MxTxt(@"Отладка включена", @"Debugging on") : MxTxt(@"Отладка выключена", @"Debugging off");
  NSString *cacheSummary = [NSString stringWithFormat:
      MxTxt(@"%@ · Все аккаунты\nЗаписей в кеш: %@ · Импортировано: %@\nСовпадений: %@ · Без совпадения: %@",
            @"%@ · All accounts\nCache writes: %@ · Imported: %@\nMatches: %@ · Misses: %@"),
      debugStatus, @(delta(@"cacheWritesCompleted")), @(delta(@"cacheEntriesImported")), @(delta(@"mappingLookupSuccess")), @(delta(@"mappingLookupFailure"))];
  checkRows = [checkRows arrayByAddingObject:@{
    @"icon": statusBox(@"bell", mutedBg, mutedFg),
    @"label": MxTxt(@"Кеш уведомлений", @"Notification cache"),
    @"value": cacheSummary
  }];

  NSMutableString *full = [NSMutableString string];
  [full appendFormat:@"Client: %@ %@ (%@)\nBundle: %@\niOS: %@ · Mx %@\n\n", appName, appVer, buildVer, bundleId, iosVer, MxBuildDisplayVersion()];
  for (NSDictionary *r in checkRows) [full appendFormat:@"%@: %@\n", r[@"label"], r[@"value"]];
  [full appendFormat:@"\n— Features —\n%@\n", scope];
  for (NSDictionary *r in funcRows) [full appendFormat:@"%@: %@\n", r[@"label"], r[@"value"]];
  [full appendString:@"\n— Ghost mode —\n"];
  for (NSDictionary *r in ghostRows) [full appendFormat:@"%@: %@\n", r[@"label"], r[@"value"]];
  // Export only aggregate App Group availability.
  @try {
    Class bpCls = NSClassFromString(@"LSBundleProxy");
    if (bpCls && [bpCls respondsToSelector:@selector(bundleProxyForCurrentProcess)]) {
      id proxy = [bpCls performSelector:@selector(bundleProxyForCurrentProcess)];
      NSDictionary *ent = [proxy respondsToSelector:@selector(entitlements)] ? [proxy performSelector:@selector(entitlements)] : nil;
      NSArray *groups = [ent isKindOfClass:[NSDictionary class]] ? ent[@"com.apple.security.application-groups"] : nil;
      NSArray *kc = [ent isKindOfClass:[NSDictionary class]] ? ent[@"keychain-access-groups"] : nil;
      NSUInteger groupCount = [groups isKindOfClass:[NSArray class]] ? groups.count : 0;
      BOOL hasKeychain = ([kc isKindOfClass:[NSArray class]] && kc.count > 0);
      BOOL chosenOk = NO;
      if (groupCount > 0) {
        NSMutableArray *sorted = [groups mutableCopy];
        [sorted sortUsingSelector:@selector(compare:)];
        NSURL *firstURL = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:sorted.firstObject];
        chosenOk = (firstURL != nil);
      }
      [full appendFormat:@"\n— AppGroup/NSE —\ngroupCount=%lu hasKeychain=%d chosenGroupOk=%d\n",
       (unsigned long)groupCount, hasKeychain ? 1 : 0, chosenOk ? 1 : 0];
    }
  } @catch (NSException *e) {}

  vc.sections = @[
    @{@"rows": summaryRows},
    @{
      @"rows": checkRows,
      @"footer": MxTxt(@"Нажмите «Обновить», чтобы пересчитать показатели. Кнопка копирования сохраняет текущий отчёт.",
                       @"Tap Refresh to recalculate. Copy saves the current report.")
    },
    @{@"title": MxTxt(@"Общие настройки функций", @"General feature settings"), @"rows": funcRows, @"footer": scope},
    @{@"title": MxTxt(@"Невидимка · действия", @"Ghost mode · actions"), @"rows": ghostRows}
  ];
  vc.fullReport = full;
}

- (void)presentLogScreenWithTitle:(NSString *)title
                       emptyMessage:(NSString *)emptyMessage
                              items:(NSArray<NSDictionary *> *)items
                     showTypeFilter:(BOOL)showTypeFilter
                       clearHandler:(void (^)(void))clearHandler {
  MxSearchableLogViewController *vc = [[MxSearchableLogViewController alloc] init];
  vc.title = title;
  vc.emptyMessage = emptyMessage;
  vc.allItems = items;
  vc.showTypeFilter = showTypeFilter;
  vc.clearHandler = clearHandler;
  if (self.navigationController) {
    [self.navigationController pushViewController:vc animated:YES];
  } else {
    vc.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:MxTxt(@"Закрыть", @"Close")
                style:UIBarButtonItemStyleDone
               target:self
               action:@selector(mxDismissPresentedModal)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    mxApplyClientThemeToViewController(nav, self);
    mxProtectMenuController(nav);
    [self presentViewController:nav animated:YES completion:nil];
  }
}

- (MxSearchableLogViewController *)makeUnifiedMessageLogWithInitialTab:(NSInteger)initialTab {
  static NSDateFormatter *df = nil;
  static NSDateFormatter *clock = nil;
  static dispatch_once_t dfOnce;
  dispatch_once(&dfOnce, ^{
    df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"dd.MM.yy HH:mm:ss";
    clock = [NSDateFormatter new];
    clock.timeStyle = NSDateFormatterShortStyle;
  });

  void (^populateForAccount)(MxSearchableLogViewController *, int64_t) = ^(MxSearchableLogViewController *targetVC, int64_t accId) {
    if (accId <= 0) {
      targetVC.deletedItems = @[];
      targetVC.editedItems = @[];
      targetVC.profileItems = @[];
      return;
    }
    NSArray<NSDictionary *> *rawDeleted = [TLParser deletedMessagesLogForAccountId:accId];
    NSMutableArray<NSDictionary *> *deletedMapped = [NSMutableArray arrayWithCapacity:rawDeleted.count];
    for (NSDictionary *entry in rawDeleted) {
      NSDate *dt = [NSDate dateWithTimeIntervalSince1970:[entry[@"ts"] doubleValue]];
      NSString *ptype = entry[@"peerType"];
      if (!ptype.length) {
        long long p = [entry[@"peer"] longLongValue];
        if (p < -1000000000000LL) ptype = @"channel";
        else if (p < 0) ptype = @"group";
        else ptype = @"private";
      }
      NSString *badge = [ptype isEqualToString:@"channel"]
          ? MxTxt(@"[Канал]", @"[Channel]")
          : ([ptype isEqualToString:@"group"] ? MxTxt(@"[Группа]", @"[Group]") : MxTxt(@"[Личный]", @"[Private]"));
      NSString *timeStr = [df stringFromDate:dt];
      NSString *pName = entry[@"peerName"] ?: MxTxt(@"Чат", @"Chat");
      NSString *author = entry[@"authorName"];
      NSString *displayName = author.length ? [NSString stringWithFormat:@"%@ · %@", author, pName] : pName;
      int64_t avatarPeer = [entry[@"authorId"] longLongValue];
      if (!avatarPeer) avatarPeer = [entry[@"peer"] longLongValue];
      NSString *title = [NSString stringWithFormat:@"%@ %@ · %@", badge, displayName, timeStr];
      NSString *savedMediaFile = [NSUserDefaults.standardUserDefaults boolForKey:kSaveProtectedMedia] ? (entry[@"mediaFile"] ?: @"") : @"";
      [deletedMapped addObject:@{
        @"journalRecord": entry,
        @"journalKind": @"deleted",
        @"accountId": @(accId),
        @"title": title,
        @"peerName": pName,
        @"displayName": displayName,
        @"authorId": entry[@"authorId"] ?: @0,
        @"fromId": entry[@"fromId"] ?: @0,
        @"avatarPeer": @(avatarPeer),
        @"avatarName": author.length ? author : pName,
        @"avatar": [TLParser cachedAvatarForId:avatarPeer accountId:accId] ?: @"",
        @"timeStr": [clock stringFromDate:dt],
        @"journalDate": dt,
        @"subtitle": entry[@"text"] ?: @"",
        @"photoPreview": [NSUserDefaults.standardUserDefaults boolForKey:kSavePhotoPreviews] ? (entry[@"photoPreview"] ?: @"") : @"",
        @"mediaFile": savedMediaFile,
        @"mediaKind": savedMediaFile.length ? (entry[@"mediaKind"] ?: @"") : @"",
        @"type": ptype,
        @"peer": entry[@"peer"] ?: @0,
        @"msgId": entry[@"id"] ?: @0,
        @"username": entry[@"username"] ?: @""
      }];
    }

    NSArray<NSDictionary *> *rawEdited = [TLParser editedMessagesLogForAccountId:accId];
    NSMutableArray<NSDictionary *> *editedMapped = [NSMutableArray arrayWithCapacity:rawEdited.count];
    for (NSDictionary *entry in rawEdited) {
      NSDate *dt = [NSDate dateWithTimeIntervalSince1970:[entry[@"ts"] doubleValue]];
      NSString *ptype = entry[@"peerType"] ?: @"private";
      NSString *badge = [ptype isEqualToString:@"channel"]
          ? MxTxt(@"[Канал]", @"[Channel]")
          : ([ptype isEqualToString:@"group"] ? MxTxt(@"[Группа]", @"[Group]") : MxTxt(@"[Личный]", @"[Private]"));
      NSString *timeStr = [df stringFromDate:dt];
      NSString *pName = entry[@"peerName"] ?: MxTxt(@"Чат", @"Chat");
      NSString *author = entry[@"authorName"];
      NSString *displayName = author.length ? [NSString stringWithFormat:@"%@ · %@", author, pName] : pName;
      int64_t avatarPeer = [entry[@"authorId"] longLongValue];
      if (!avatarPeer) avatarPeer = [entry[@"peer"] longLongValue];
      NSString *title = [NSString stringWithFormat:@"%@ %@ · %@", badge, displayName, timeStr];
      NSString *oldT = entry[@"oldText"] ?: @"";
      NSString *newT = entry[@"newText"] ?: @"";
      NSString *sub = [NSString stringWithFormat:@"%@ → %@", oldT, newT];
      [editedMapped addObject:@{
        @"journalRecord": entry,
        @"journalKind": @"edited",
        @"accountId": @(accId),
        @"title": title,
        @"peerName": pName,
        @"displayName": displayName,
        @"authorId": entry[@"authorId"] ?: @0,
        @"fromId": entry[@"fromId"] ?: @0,
        @"avatarPeer": @(avatarPeer),
        @"avatarName": author.length ? author : pName,
        @"avatar": [TLParser cachedAvatarForId:avatarPeer accountId:accId] ?: @"",
        @"timeStr": [clock stringFromDate:dt],
        @"journalDate": dt,
        @"oldText": oldT,
        @"newText": newT,
        @"subtitle": sub,
        @"type": ptype,
        @"peer": entry[@"peer"] ?: @0,
        @"msgId": entry[@"id"] ?: @0,
        @"username": entry[@"username"] ?: @""
      }];
    }

    NSArray<NSDictionary *> *rawProfiles = [TLParser profileChangesForAccountId:accId];
    NSMutableArray<NSDictionary *> *profileMapped = [NSMutableArray arrayWithCapacity:rawProfiles.count];
    for (NSDictionary *entry in rawProfiles) {
      NSDate *dt = [NSDate dateWithTimeIntervalSince1970:[entry[@"ts"] doubleValue]];
      NSString *timeStr = [df stringFromDate:dt];
      NSString *pName = entry[@"name"] ?: @"?";
      NSString *title = [NSString stringWithFormat:@"%@ · %@", pName, timeStr];
      [profileMapped addObject:@{
        @"journalRecord": entry,
        @"journalKind": @"profile",
        @"accountId": @(accId),
        @"title": title,
        @"peerName": pName,
        @"timeStr": [clock stringFromDate:dt],
        @"journalDate": dt,
        @"avatarPeer": entry[@"id"] ?: @0,
        @"avatarName": pName,
        @"avatar": [TLParser cachedAvatarForId:[entry[@"id"] longLongValue] accountId:accId] ?: @"",
        @"subtitle": entry[@"detail"] ?: @"",
        @"peer": entry[@"id"] ?: @0,
        @"username": entry[@"username"] ?: @""
      }];
    }

    targetVC.deletedItems = deletedMapped;
    targetVC.editedItems = editedMapped;
    targetVC.profileItems = profileMapped;
  };

  int64_t scopedAccountId = [TLParser confirmedActiveAccountId];
  __weak typeof(self) weakSelf = self;
  MxSearchableLogViewController *vc = [[MxSearchableLogViewController alloc] init];
  vc.title = MxTxt(@"Журнал сообщений", @"Message Log");
  vc.unifiedMode = YES;
  vc.initialTab = initialTab;
  vc.scopedAccountId = scopedAccountId;
  populateForAccount(vc, scopedAccountId);
  vc.accountReloadHandler = ^(MxSearchableLogViewController *targetVC) {
    populateForAccount(targetVC, targetVC.scopedAccountId);
  };
  vc.clearTabHandler = ^(NSInteger tabIndex, int64_t expectedAccountId) {
    int64_t currentAcc = [TLParser confirmedActiveAccountId];
    if (expectedAccountId <= 0 || currentAcc <= 0 || currentAcc != expectedAccountId) {
      MxShowToast(MxTxt(@"Аккаунт изменился — очистка отменена", @"Account changed — clear cancelled"));
      return;
    }
    if (tabIndex == 2) {
      [TLParser clearProfileChangesForAccountId:expectedAccountId];
    } else if (tabIndex == 1) {
      [TLParser clearEditedMessagesLogForAccountId:expectedAccountId];
    } else {
      [TLParser clearDeletedMessagesLogForAccountId:expectedAccountId];
    }
    // Home has no counters or legacy detail sections to refresh.
    if (weakSelf.menuSource) return;
    if (weakSelf.searchQuery.length > 0) {
      [weakSelf rebuildSearchResults];
      [weakSelf.tableView reloadData];
    } else {
      [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:MESSAGES]
                        withRowAnimation:UITableViewRowAnimationNone];
      [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:CONTENT]
                        withRowAnimation:UITableViewRowAnimationNone];
    }
  };

  return vc;
}

- (void)showUnifiedMessageLogWithInitialTab:(NSInteger)initialTab {
  MxSearchableLogViewController *vc = [self makeUnifiedMessageLogWithInitialTab:initialTab];
  if (self.navigationController) {
    [self.navigationController pushViewController:vc animated:YES];
  } else {
    vc.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:MxTxt(@"Закрыть", @"Close")
                style:UIBarButtonItemStyleDone
               target:vc
               action:@selector(closeJournalPresentation)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    mxProtectMenuController(nav);
    [self presentViewController:nav animated:YES completion:nil];
  }
}

- (NSString *)deletedScopeSubtitle {
  NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
  BOOL p = [d objectForKey:kAntiRevokePrivate] ? [d boolForKey:kAntiRevokePrivate] : YES;
  BOOL g = [d objectForKey:kAntiRevokeGroups] ? [d boolForKey:kAntiRevokeGroups] : YES;
  BOOL c = [d objectForKey:kAntiRevokeChannels] ? [d boolForKey:kAntiRevokeChannels] : YES;
  NSMutableArray *parts = [NSMutableArray array];
  if (p) [parts addObject:MxTxt(@"Личные", @"Private")];
  if (g) [parts addObject:MxTxt(@"Группы", @"Groups")];
  if (c) [parts addObject:MxTxt(@"Каналы", @"Channels")];
  if (parts.count == 0) return MxTxt(@"Выключено везде", @"Disabled everywhere");
  return [parts componentsJoinedByString:@", "];
}

- (void)showDeletedScopeSelector {
  NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
  BOOL p = [d objectForKey:kAntiRevokePrivate] ? [d boolForKey:kAntiRevokePrivate] : YES;
  BOOL g = [d objectForKey:kAntiRevokeGroups] ? [d boolForKey:kAntiRevokeGroups] : YES;
  BOOL c = [d objectForKey:kAntiRevokeChannels] ? [d boolForKey:kAntiRevokeChannels] : YES;

  UIAlertController *sheet = [UIAlertController
      alertControllerWithTitle:MxTxt(@"Где сохранять удалённые", @"Keep Deleted In")
                       message:MxTxt(@"Выберите типы чатов, в которых сохраняются удалённые сообщения", @"Choose chat types where deleted messages are saved")
                preferredStyle:UIAlertControllerStyleActionSheet];

  __weak typeof(self) weakSelf = self;
  void (^toggleKey)(NSString *, BOOL) = ^(NSString *key, BOOL cur) {
    [d setBool:!cur forKey:key];
    [weakSelf markPendingChanges];
    MxHapticLight();
    if (weakSelf.searchQuery.length > 0) {
      [weakSelf rebuildSearchResults];
      [weakSelf.tableView reloadData];
    } else {
      [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:MESSAGES]
                        withRowAnimation:UITableViewRowAnimationNone];
    }
    [weakSelf showDeletedScopeSelector];
  };

  [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@  %@", p ? @"✓" : @"○", MxTxt(@"Личные чаты", @"Private Chats")]
                                            style:UIAlertActionStyleDefault
                                          handler:^(UIAlertAction *a) { toggleKey(kAntiRevokePrivate, p); }]];
  [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@  %@", g ? @"✓" : @"○", MxTxt(@"Группы", @"Groups")]
                                            style:UIAlertActionStyleDefault
                                          handler:^(UIAlertAction *a) { toggleKey(kAntiRevokeGroups, g); }]];
  [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@  %@", c ? @"✓" : @"○", MxTxt(@"Каналы", @"Channels")]
                                            style:UIAlertActionStyleDefault
                                          handler:^(UIAlertAction *a) { toggleKey(kAntiRevokeChannels, c); }]];
  [sheet addAction:[UIAlertAction actionWithTitle:MxTxt(@"Готово", @"Done")
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];
  if (sheet.popoverPresentationController) {
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2, 1, 1);
  }
  mxProtectMenuController(sheet);
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showDeletedMessagesLog {
  [self showUnifiedMessageLogWithInitialTab:0];
}

- (void)showFakeDevicePrompt {
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:MxTxt(@"Своё устройство", @"Custom Device Name")
                       message:MxTxt(@"Введите модель устройства для списка «Активные сессии» (оставьте пустым для отключения). Нужен перезапуск.", @"Enter a device model for Active Sessions (leave empty to disable). Restart required.")
                preferredStyle:UIAlertControllerStyleAlert];
  [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
    field.placeholder = @"iPhone 17 Pro";
    if ([defaults boolForKey:kFakeDeviceEnabled]) {
      field.text = [defaults stringForKey:kFakeDeviceName];
    }
  }];
  __weak typeof(self) weakSelf = self;
  [alert addAction:[UIAlertAction
                       actionWithTitle:TGLoc(@"SAVE")
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction *action) {
                                 NSString *txt = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                                 if (txt.length > 128) {
                                   MxShowToast(MxTxt(@"Имя устройства должно быть не длиннее 128 символов", @"Device name must be at most 128 characters"));
                                   return;
                                 }
                                 if (txt.length == 0) {
                                   [defaults setBool:NO forKey:kFakeDeviceEnabled];
                                 } else {
                                   [defaults setObject:txt forKey:kFakeDeviceName];
                                   [defaults setBool:YES forKey:kFakeDeviceEnabled];
                                 }
                                 [weakSelf markPendingChanges];
                                 if (weakSelf.searchQuery.length > 0) {
                                   [weakSelf rebuildSearchResults];
                                   [weakSelf.tableView reloadData];
                                 } else {
                                   [weakSelf reloadToolsSections];
                                 }
                               }]];
  [alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
  mxProtectMenuController(alert);
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)showResetAllSettingsPrompt {
  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:MxTxt(@"Сбросить все настройки?", @"Reset All Settings?")
                       message:MxTxt(@"Общие настройки и исключения Ghost будут сброшены. Правила защиты аккаунтов и чатов, сроки хранения журнала и выбранный язык сохранятся. Текстовые записи журналов останутся, но локальные сохранённые медиа и превью фотографий будут удалены.", @"General settings and Ghost exceptions will be reset. Account/chat protection rules, journal retention periods and your language will be kept. Journal text entries remain, but locally saved media and photo previews will be deleted.")
                preferredStyle:UIAlertControllerStyleAlert];
  __weak typeof(self) weakSelf = self;
  [alert addAction:[UIAlertAction
                       actionWithTitle:MxTxt(@"Сбросить", @"Reset")
                                 style:UIAlertActionStyleDestructive
                               handler:^(UIAlertAction *action) {
                                 NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
                                 mxResetUserSettings(defaults);
                                 [TLParser reconcileProfileTrackingSettings];
                                 [TLParser clearSavedMedia];
                                 [TLParser clearPhotoPreviews];
                                 MxProtectionReloadCache();
                                 mxSyncSettingsToSharedGroup();
                                 [MxGhostExceptions resetAll];
                                 [[NSNotificationCenter defaultCenter]
                                     postNotificationName:@"MxLocationChanged"
                                                   object:nil];
                                 MX_LOG_INFO(MxLogCatSettings, "Settings reset to defaults");
                                 __strong typeof(weakSelf) strongSelf = weakSelf;
                                 if (!strongSelf) {
                                   MxHapticMedium();
                                   MxShowToast(MxTxt(@"Настройки сброшены", @"Settings reset"));
                                   return;
                                 }
                                 strongSelf.isGhostModeExpanded = NO;
                                 strongSelf.isMessagesExpanded = NO;
                                 strongSelf.isContentExpanded = NO;
                                 strongSelf.isMediaExpanded = NO;
                                 strongSelf.isToolsExpanded = NO;
                                 MxHapticMedium();
                                 [strongSelf markPendingChanges];
                                 [strongSelf rebuildSearchResults];
                                 [strongSelf.tableView reloadData];
                                 MxShowToast(MxTxt(@"Настройки сброшены", @"Settings reset"));
                               }]];
  [alert addAction:[UIAlertAction actionWithTitle:MxTxt(@"Отмена", @"Cancel")
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];
  mxProtectMenuController(alert);
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)showSettingsBackupMenu {
  UIAlertController *sheet = [UIAlertController
      alertControllerWithTitle:MxTxt(@"Экспорт / Импорт настроек", @"Export / Import Settings")
                       message:MxTxt(@"Настройки сохраняются в JSON через буфер обмена", @"Settings are saved as JSON via clipboard")
                preferredStyle:UIAlertControllerStyleActionSheet];
  __weak typeof(self) weakSelf = self;

  [sheet addAction:[UIAlertAction
                       actionWithTitle:MxTxt(@"Скопировать настройки (Экспорт)", @"Copy Settings (Export)")
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction *action) {
                                 NSDictionary<NSString *, id> *exp =
                                     mxExportSettingsDictionary([NSUserDefaults standardUserDefaults]);
                                 MX_LOG(MxLogLevelInfo, MxLogCatSettings, "Settings exported", NULL, NULL, -1.0, (int64_t)exp.count, NULL);
                                 NSData *json = [NSJSONSerialization dataWithJSONObject:exp options:NSJSONWritingPrettyPrinted error:nil];
                                 if (json) {
                                   UIPasteboard.generalPasteboard.string = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
                                   MxShowToast(MxTxt(@"Настройки скопированы", @"Settings copied"));
                                 }
                               }]];

  [sheet addAction:[UIAlertAction
                       actionWithTitle:MxTxt(@"Вставить из буфера (Импорт)", @"Paste from Clipboard (Import)")
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction *action) {
                                 NSString *raw = UIPasteboard.generalPasteboard.string;
                                 NSData *data = [raw dataUsingEncoding:NSUTF8StringEncoding];
                                 NSDictionary *dict = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                                 if (![dict isKindOfClass:[NSDictionary class]]) {
                                   UIAlertController *err = [UIAlertController alertControllerWithTitle:MxTxt(@"Ошибка", @"Error") message:MxTxt(@"В буфере обмена нет корректного JSON с настройками Mx.", @"Clipboard does not contain valid Mx settings JSON.") preferredStyle:UIAlertControllerStyleAlert];
                                   [err addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                                   mxProtectMenuController(err);
                                   [weakSelf presentViewController:err animated:YES completion:nil];
                                   return;
                                 }
                                 NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
                                 NSUInteger rejected = 0;
                                 BOOL fakeLocBlocked = NO;
                                  NSUInteger imported = mxImportSettingsDictionary(dict, defaults, &rejected, &fakeLocBlocked);
                                  [TLParser reconcileProfileTrackingSettings];
                                  if (![defaults boolForKey:kSavePhotoPreviews]) [TLParser clearPhotoPreviews];
                                  id mediaChoice = dict[kSaveProtectedMedia];
                                  if ([mediaChoice isKindOfClass:NSNumber.class] &&
                                      CFGetTypeID((__bridge CFTypeRef)mediaChoice) == CFBooleanGetTypeID() &&
                                      ![defaults boolForKey:kSaveProtectedMedia]) [TLParser clearSavedMedia];
                                 MxProtectionReloadCache();
                                 mxSyncSettingsToSharedGroup();
                                 MX_LOG(MxLogLevelInfo, MxLogCatSettings, "Settings imported",
                                        fakeLocBlocked ? "fake_loc_blocked" : NULL,
                                        NULL, -1.0, (int64_t)imported, NULL);
                                 if (rejected > 0) {
                                   MX_LOG(MxLogLevelWarning, MxLogCatSettings, "Import fields rejected", NULL, NULL, -1.0, (int64_t)rejected, NULL);
                                 }
                                 [[NSNotificationCenter defaultCenter]
                                     postNotificationName:@"MxLocationChanged"
                                                   object:nil];
                                 __strong typeof(weakSelf) strongSelf = weakSelf;
                                 if (strongSelf) {
                                   strongSelf.isGhostModeExpanded = [defaults boolForKey:kGhostDetailsToggle];
                                   strongSelf.isMessagesExpanded = [defaults boolForKey:@"MxMessagesExpanded"];
                                   strongSelf.isContentExpanded = [defaults boolForKey:@"MxContentExpanded"];
                                   strongSelf.isMediaExpanded = [defaults boolForKey:@"MxMediaExpanded"];
                                   strongSelf.isToolsExpanded = [defaults boolForKey:@"MxToolsExpanded"];
                                   if (imported > 0) {
                                     [strongSelf markPendingChanges];
                                   }
                                   [strongSelf rebuildSearchResults];
                                   [strongSelf.tableView reloadData];
                                 }
                                 if (fakeLocBlocked) {
                                   UIAlertController *locAlert = [UIAlertController
                                       alertControllerWithTitle:MxTxt(@"Геолокация не включена", @"Location Spoofing Kept Off")
                                                        message:MxTxt(@"В импорте не было корректной пары координат, поэтому подмена геолокации осталась выключенной.", @"The imported config did not include a valid coordinate pair, so location spoofing was kept off.")
                                                 preferredStyle:UIAlertControllerStyleAlert];
                                   [locAlert addAction:[UIAlertAction actionWithTitle:TGLoc(@"OK") style:UIAlertActionStyleCancel handler:nil]];
                                   mxProtectMenuController(locAlert);
                                   [strongSelf presentViewController:locAlert animated:YES completion:nil];
                                 } else if (rejected > 0) {
                                   MxShowToast([NSString stringWithFormat:MxTxt(@"Импортировано: %lu · пропущено: %lu", @"Imported: %lu · skipped: %lu"), (unsigned long)imported, (unsigned long)rejected]);
                                 } else {
                                   MxShowToast(MxTxt(@"Настройки импортированы", @"Settings imported"));
                                 }
                               }]];

  [sheet addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
  sheet.popoverPresentationController.sourceView = self.tableView;
  sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.tableView.bounds), CGRectGetMidY(self.tableView.bounds), 1, 1);
  mxProtectMenuController(sheet);
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showProfileTrackingScreen {
  MxProfileTrackingViewController *vc = [MxProfileTrackingViewController new];
  __weak typeof(self) weakSelf = self;
  vc.onOpenProfileLog = ^{ [weakSelf showProfileChangesLog]; };
  if (self.navigationController) [self.navigationController pushViewController:vc animated:YES];
  else {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    mxProtectMenuController(nav);
    [self presentViewController:nav animated:YES completion:nil];
  }
}

- (void)showProfileChangesLog {
  [self showUnifiedMessageLogWithInitialTab:2];
}

- (void)showCustomStarsPrompt {
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:TGLoc(@"CUSTOM_STARS_TITLE")
                       message:TGLoc(@"CUSTOM_STARS_PROMPT")
                preferredStyle:UIAlertControllerStyleAlert];

  [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
    field.keyboardType = UIKeyboardTypeNumberPad;
    field.placeholder = @"0";
    if ([defaults boolForKey:kCustomStarsEnabled]) {
      field.text = [NSString
          stringWithFormat:@"%lld",
                           [[defaults objectForKey:kCustomStarsValue] longLongValue]];
    }
  }];

  __weak typeof(self) weakSelf = self;
  void (^reload)(void) = ^{
    if (weakSelf.searchQuery.length > 0) {
      [weakSelf rebuildSearchResults];
      [weakSelf.tableView reloadData];
    } else {
      [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:MEDIA]
                        withRowAnimation:UITableViewRowAnimationNone];
    }
  };

  [alert addAction:[UIAlertAction
                       actionWithTitle:TGLoc(@"SAVE")
                                 style:UIAlertActionStyleDefault
                               handler:^(UIAlertAction *action) {
                                 NSString *text = alert.textFields.firstObject.text;
                                 long long value = text.longLongValue;
                                 // An empty or nonsense entry is treated as
                                 // switching the feature off rather than as a
                                 // balance of zero, which would look identical
                                 // to a bug.
                                 if (text.length == 0 || value < 0) {
                                   [defaults setBool:NO forKey:kCustomStarsEnabled];
                                 } else {
                                   [defaults setObject:@(value) forKey:kCustomStarsValue];
                                   [defaults setBool:YES forKey:kCustomStarsEnabled];
                                 }
                                 [weakSelf markPendingChanges];
                                 reload();
                               }]];

  if ([defaults boolForKey:kCustomStarsEnabled]) {
    [alert addAction:[UIAlertAction
                         actionWithTitle:TGLoc(@"CUSTOM_STARS_RESET")
                                   style:UIAlertActionStyleDestructive
                                 handler:^(UIAlertAction *action) {
                                   [defaults setBool:NO forKey:kCustomStarsEnabled];
                                   [weakSelf markPendingChanges];
                                   reload();
                                 }]];
  }

  [alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL")
                                            style:UIAlertActionStyleCancel
                                          handler:nil]];

  mxProtectMenuController(alert);

  [self presentViewController:alert animated:YES completion:nil];
}

- (void)switchChanged:(UISwitch *)sender {
  MxHapticLight();
  NSString *switchKey = objc_getAssociatedObject(sender, kMxSwitchKeyAssoc);
  if (!switchKey) {
    NSInteger adjustedTag = sender.tag - 1000;
    NSInteger section = adjustedTag / 1000;
    NSInteger row = adjustedTag % 1000;
    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:row inSection:section];
    switchKey = [self switchKeyForIndexPath:indexPath];
  }

  if (switchKey) {
    if ([switchKey isEqualToString:kProtectMxButtonsCapture] &&
        [NSUserDefaults.standardUserDefaults boolForKey:kHideAllOverlays]) {
      [sender setOn:[NSUserDefaults.standardUserDefaults boolForKey:switchKey] animated:NO];
      return;
    }
    if ([switchKey isEqualToString:FAKE_LOCATION_ENABLED_KEY] && sender.isOn) {
      NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
      if (!mxReadSavedFakeCoordinate(defaults, NULL, NULL)) {
        [sender setOn:NO animated:YES];
        [defaults setBool:NO forKey:FAKE_LOCATION_ENABLED_KEY];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:@"MxLocationChanged"
                          object:nil];

        __weak typeof(self) weakSelf = self;
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:MxTxt(@"Сначала выберите точку", @"Select a Location First")
                             message:MxTxt(@"Чтобы включить подмену геолокации, выберите точку на карте.", @"Choose a point on the map before enabling location spoofing.")
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction
                             actionWithTitle:MxTxt(@"Выбрать на карте", @"Choose on Map")
                                       style:UIAlertActionStyleDefault
                                     handler:^(UIAlertAction *action) {
                                       __strong typeof(weakSelf) strongSelf = weakSelf;
                                       if (!strongSelf) return;
                                       [strongSelf showLocationSelectorEnablingAfterSelection:YES];
                                     }]];
        [alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL")
                                                  style:UIAlertActionStyleCancel
                                                handler:nil]];
        mxProtectMenuController(alert);
        [self presentViewController:alert animated:YES completion:nil];
        return;
      }
    }

    if ([switchKey isEqualToString:kGhostModeEnabled] && sender.isOn) {
      if (![self anyGhostSubFeatureEnabled]) {
        [sender setOn:NO animated:YES];
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:kGhostModeEnabled];

        UIAlertController *alert = [UIAlertController alertControllerWithTitle:TGLoc(@"GHOST_MODE_SECTION_HEADER")
                                                                       message:TGLoc(@"GHOST_MODE_NEEDS_SUBFEATURE")
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"OK") style:UIAlertActionStyleDefault handler:nil]];
        mxProtectMenuController(alert);
        [self presentViewController:alert animated:YES completion:nil];
        return;
      }
    }

    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn
                                            forKey:switchKey];
    if ([switchKey isEqualToString:kProtectMxButtonsCapture]) {
      [NSNotificationCenter.defaultCenter postNotificationName:NSUserDefaultsDidChangeNotification
          object:NSUserDefaults.standardUserDefaults];
    }
    if ([switchKey isEqualToString:kProtectMxMenuCapture] || [switchKey isEqualToString:kProtectMxButtonsCapture]) {
      // Capture protection can reject unsupported secure canvases.
      __weak UISwitch *weakToggle = sender;
      dispatch_async(dispatch_get_main_queue(), ^{
        UISwitch *toggle = weakToggle;
        if ([objc_getAssociatedObject(toggle, kMxSwitchKeyAssoc) isEqualToString:switchKey]) {
          [toggle setOn:[NSUserDefaults.standardUserDefaults boolForKey:switchKey] animated:YES];
        }
      });
    }
    if ([switchKey isEqualToString:kSavePhotoPreviews] && !sender.isOn) [TLParser clearPhotoPreviews];
    if ([switchKey isEqualToString:kSaveProtectedMedia] && !sender.isOn) [TLParser clearSavedMedia];
    if ([switchKey isEqualToString:kAntiRevoke] ||
        [switchKey isEqualToString:kAntiAutoDelete] ||
        [switchKey isEqualToString:kAntiEdit]) {
      MxProtectionReloadCache();
    }
    mxSyncSettingsToSharedGroup();
    if (![switchKey isEqualToString:kHideMxDuringCapture] &&
        ![switchKey isEqualToString:kProtectMxMenuCapture] &&
        ![switchKey isEqualToString:kProtectMxButtonsCapture]) {
      [self markPendingChanges];
    }
    MX_LOG(MxLogLevelInfo, MxLogCatSettings, "Toggle changed", NULL, NULL, -1.0, sender.isOn ? 1 : 0, NULL);

    if (sender.isOn && [[Mx ghostSubFeatureKeys] containsObject:switchKey]) {
      if (![[NSUserDefaults standardUserDefaults] boolForKey:kGhostModeEnabled]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kGhostModeEnabled];
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
      }
    }

    if ([switchKey isEqualToString:kMonochromeIcons]) {
      __weak typeof(self) weakSelf = self;
      dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
    }
  }
}

// Single source of truth for the Ghost Mode sub-feature toggles: their order
// here is their row order in the expanded section, and -anyGhostSubFeatureEnabled
// reads the same array rather than repeating the list.
+ (NSArray<NSString *> *)ghostSubFeatureKeys {
  static NSArray<NSString *> *keys = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    keys = @[
      kDisableOnlineStatus, kDisableTypingStatus, kDisableRecordingVideoStatus,
      kDisableUploadingVideoStatus, kDisableRecordingVoiceStatus,
      kDisableUploadingVoiceStatus, kDisableUploadingPhotoStatus,
      kDisableUploadingFileStatus, kDisableChoosingLocationStatus,
      kDisableChoosingContactStatus, kDisablePlayingGameStatus,
      kDisableRecordingRoundVideoStatus, kDisableUploadingRoundVideoStatus,
      kDisableSpeakingInGroupCallStatus, kDisableChoosingStickerStatus,
      kDisableEmojiInteractionStatus, kDisableEmojiAcknowledgementStatus,
      kDisableMessageReadReceipt, kDisableStoriesReadReceipt
    ];
  });
  return keys;
}

- (NSString *)switchKeyForIndexPath:(NSIndexPath *)indexPath {
  switch (indexPath.section) {
  case GHOST_MODE: {
    if (indexPath.row == 0) return kGhostModeEnabled;
    if (indexPath.row == 1) return nil;
    NSInteger subCount = self.isGhostModeExpanded ? 19 : 0;
    if (indexPath.row >= 2 + subCount) {
      NSInteger extraRow = indexPath.row - (2 + subCount);
      if (extraRow == 0) return kReadOnReply;
      if (extraRow == 1) return kKeepVoiceUnplayed;
      return nil;
    }
    NSInteger ghostRow = indexPath.row - 2;
    NSArray<NSString *> *keys = [Mx ghostSubFeatureKeys];
    if (ghostRow < 0 || ghostRow >= (NSInteger)keys.count) return nil;
    return keys[ghostRow];
  }
  case MESSAGES:
    if (indexPath.row == 0) return nil;
    switch (indexPath.row - 1) {
    case 0: return kAntiRevoke;
    case 1: return kAntiEdit;
    case 2: return kAntiAutoDelete;
    case 3: return kAntiSelfDestruct;
    case 4: return kHideDisappearingLabel;
    case 5: return kDisableForwardRestriction;
    case 6: return kForwardDropAuthor;
    case 7: return kDisableScreenshotNotification;
    case 8: return kDeleteBanner;
    case 9: return kBackgroundNotificationCache;
    case 12: return kShowDeletedPill;
    case 16: return kSavePhotoPreviews;
    case 17: return kSaveProtectedMedia;
    case 18: return kHideMxDuringCapture;
    case 19: return kProtectMxMenuCapture;
    case 20: return kStartupBanner;
    case 21: return kEditBanner;
    default: return nil;
    }
  case CONTENT:
    if (indexPath.row == 0) return nil;
    switch (indexPath.row - 1) {
    case 0: return kDisableAllAds;
    case 1: return kShowSensitiveContent;
    case 2: return kShowBlockedChats;
    case 3: return kHideStories;
    case 4: return kShowPeerInfo;
    default: return nil;
    }
  case MEDIA:
    if (indexPath.row == 0) return nil;
    switch (indexPath.row - 1) {
    case 1: return kVideoToVoice;
    case 2: return kSendAsVoice;
    case 3: return kConfirmCalls;
    default: return nil;
    }
  case TOOLS:
    if (indexPath.row < 2) return nil;
    switch (indexPath.row - 2) {
    case 0: return FILE_PICKER_FIX_KEY;
    case 2: return FAKE_LOCATION_ENABLED_KEY;
    case 6: return kMonochromeIcons;
    case 7: return kHideMxBadge;
    default: return nil;
    }
  default:
    return nil;
  }
}

- (NSString *)sizeOfUglyFileFixDirectory {
  NSString *uglyFixDirectory =
      [NSTemporaryDirectory() stringByAppendingPathComponent:FILE_PICKER_PATH];

  // Calculate size of it recursively
  unsigned long long totalSize = 0;
  NSFileManager *fileManager = [NSFileManager defaultManager];
  NSArray *contents = [fileManager subpathsAtPath:uglyFixDirectory];

  for (NSString *path in contents) {
    NSString *fullPath = [uglyFixDirectory stringByAppendingPathComponent:path];
    BOOL isDirectory;
    if ([fileManager fileExistsAtPath:fullPath isDirectory:&isDirectory]) {
      if (!isDirectory) {
        NSDictionary *attributes = [fileManager attributesOfItemAtPath:fullPath
                                                                 error:nil];
        totalSize += [attributes fileSize];
      }
    }
  }

  // Format the size into MB or GB
  NSString *formattedSize;
  if (totalSize >= 1024 * 1024 * 1024) { // if the size is >= 1GB
    formattedSize = [NSString
        stringWithFormat:@"%.2f GB", totalSize / (1024.0 * 1024.0 * 1024.0)];
  } else {
    formattedSize =
        [NSString stringWithFormat:@"%.2f MB", totalSize / (1024.0 * 1024.0)];
  }
  return formattedSize;
}

- (BOOL)anyGhostSubFeatureEnabled {
  for (NSString *key in [Mx ghostSubFeatureKeys]) {
    if ([[NSUserDefaults standardUserDefaults] boolForKey:key])
      return YES;
  }
  return NO;
}

- (void)showDebugLog {
  [self showDebugLogScreen];
}

- (void)showDisclaimer {
  UIAlertController *alert =
      [UIAlertController alertControllerWithTitle:TGLoc(@"DISCLAIMER")
                                          message:TGLoc(@"AUTHOR_MESSAGE")
                                   preferredStyle:UIAlertControllerStyleAlert];

  UIAlertAction *okAction =
      [UIAlertAction actionWithTitle:TGLoc(@"OK")
                               style:UIAlertActionStyleDefault
                             handler:nil];

  [alert addAction:okAction];

  mxProtectMenuController(alert);

  [self presentViewController:alert animated:YES completion:nil];
}


- (void)showDebugLogScreen {
  MxDebugLogViewController *vc = [[MxDebugLogViewController alloc] init];
  if (self.navigationController) {
    [self.navigationController pushViewController:vc animated:YES];
  } else {
    vc.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:MxTxt(@"Закрыть", @"Close")
                style:UIBarButtonItemStyleDone
               target:self
               action:@selector(mxDismissPresentedModal)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    mxApplyClientThemeToViewController(nav, self);
    mxProtectMenuController(nav);
    [self presentViewController:nav animated:YES completion:nil];
  }
}

- (void)showBannerPosition {
  [self.view endEditing:YES];
  __weak typeof(self) weakSelf = self;
  MxPresentChoiceSheet(self, TGLoc(@"MX84_BANNER_POSITION"), @[TGLoc(@"MX84_TOP"), TGLoc(@"MX84_BOTTOM")],
      [NSUserDefaults.standardUserDefaults integerForKey:kBannerPosition], ^(NSInteger index) {
        [NSUserDefaults.standardUserDefaults setInteger:index forKey:kBannerPosition];
        [NSNotificationCenter.defaultCenter postNotificationName:NSUserDefaultsDidChangeNotification object:NSUserDefaults.standardUserDefaults];
        [weakSelf.tableView reloadData];
      }, self.tableView, CGRectMake(CGRectGetMidX(self.tableView.bounds), CGRectGetMidY(self.tableView.bounds), 1, 1));
}

- (void)showLanguageSelector {
  LanguageSelector *ui = [LanguageSelector new];
  MxContentSheetNavigationController *navVC =
      [[MxContentSheetNavigationController alloc] initWithRootViewController:ui];
  mxApplyClientThemeToViewController(navVC, self);
  mxProtectMenuController(navVC);
  [self presentViewController:navVC animated:YES completion:nil];
}

- (void)showLocationSelector {
  [self showLocationSelectorEnablingAfterSelection:NO];
}

- (void)showLocationSelectorEnablingAfterSelection:(BOOL)enableAfterSelection {
  LocationSelector *ui = [LocationSelector new];
  if (enableAfterSelection) {
    __weak typeof(self) weakSelf = self;
    ui.onLocationSelected = ^(CLLocationCoordinate2D coordinate) {
      if (!mxIsValidCoordinate(coordinate.latitude, coordinate.longitude)) return;
      NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
      if (!mxReadSavedFakeCoordinate(defaults, NULL, NULL)) return;
      [defaults setBool:YES forKey:FAKE_LOCATION_ENABLED_KEY];
      [[NSNotificationCenter defaultCenter]
          postNotificationName:@"MxLocationChanged"
                        object:nil];
      __strong typeof(weakSelf) strongSelf = weakSelf;
      if (!strongSelf) return;
      [strongSelf markPendingChanges];
      if (strongSelf.searchQuery.length > 0) {
        [strongSelf.tableView reloadData];
      } else {
        [strongSelf reloadToolsSections];
      }
    };
  }
  UINavigationController *navVC =
      [[UINavigationController alloc] initWithRootViewController:ui];
  mxApplyClientThemeToViewController(navVC, self);
  mxProtectMenuController(navVC);
  [self presentViewController:navVC animated:YES completion:nil];
}

- (void)clearFilePickerFixCache {
  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:TGLoc(@"CACHE_CLEAR_WARNING_TITLE")
                       message:TGLoc(@"CACHE_CLEAR_WARNING_MESSAGE")
                preferredStyle:UIAlertControllerStyleAlert];

  __weak typeof(self) weakSelf = self;
  UIAlertAction *okAction = [UIAlertAction
      actionWithTitle:TGLoc(@"OK")
                style:UIAlertActionStyleDestructive
              handler:^(UIAlertAction *action) {
                NSString *uglyFixDirectory = [NSTemporaryDirectory()
                    stringByAppendingPathComponent:
                        @"MxFileFixUsingSomeUglyHacks"];

                NSError *error = nil;
                [[NSFileManager defaultManager]
                    removeItemAtPath:uglyFixDirectory
                               error:&error];

                if (error) {
                  NSLog(@"Failed to remove cache directory: %@",
                        error.localizedDescription);
                } else {
                  NSLog(@"Successfully cleared cache: %@", uglyFixDirectory);
                }

                NSString *remaining = error ? nil : @"0.00 MB";
                dispatch_async(dispatch_get_main_queue(), ^{
                  __strong typeof(weakSelf) innerSelf = weakSelf;
                  if (!innerSelf) return;
                  innerSelf.cacheSize = remaining;
                  if (innerSelf.searchQuery.length > 0) {
                    [innerSelf rebuildSearchResults];
                    [innerSelf.tableView reloadData];
                  } else {
                    [innerSelf reloadToolsSections];
                  }
                });
              }];

  UIAlertAction *cancelAction =
      [UIAlertAction actionWithTitle:TGLoc(@"CANCEL")
                               style:UIAlertActionStyleCancel
                             handler:nil];

  [alert addAction:cancelAction];
  [alert addAction:okAction];

  mxProtectMenuController(alert);

  [self presentViewController:alert animated:YES completion:nil];
}

- (void)dealloc {
  MxDismissDeleteBannerPreview(_bannerPreviewToken);
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end

// Banner navigation is owned by the confirmed foreground account. No tg:// account fallback.
static void MxPresentScopedJournal(int64_t accountId, int64_t peerId, NSString *peerTitle, int32_t messageId, BOOL edited);

void MxPresentJournalForChat(int64_t accountId, int64_t peerId, NSString *peerTitle) {
  MxPresentScopedJournal(accountId, peerId, peerTitle, 0, NO);
}

void MxPresentJournalForMessage(int64_t accountId, int64_t peerId, NSString *peerTitle, int32_t messageId, BOOL edited) {
  if (messageId <= 0) return;
  MxPresentScopedJournal(accountId, peerId, peerTitle, messageId, edited);
}

static void MxPresentScopedJournal(int64_t accountId, int64_t peerId, NSString *peerTitle, int32_t messageId, BOOL edited) {
  if (!NSThread.isMainThread) {
    uint64_t version = [TLParser accountStateVersion];
    dispatch_async(dispatch_get_main_queue(), ^{
      if (version == [TLParser accountStateVersion]) MxPresentScopedJournal(accountId, peerId, peerTitle, messageId, edited);
    });
    return;
  }
  if (accountId <= 0 || peerId == 0 || accountId != [TLParser confirmedActiveAccountId]) return;
  uint64_t version = [TLParser accountStateVersion];
  UIWindow *window = nil;
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (scene.activationState != UISceneActivationStateForegroundActive || ![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *candidate in ((UIWindowScene *)scene).windows) if (candidate.isKeyWindow) { window = candidate; break; }
    if (window) break;
  }
  UIViewController *presenter = window.rootViewController;
  while (presenter) {
    UIViewController *next = presenter.presentedViewController;
    if (!next && [presenter isKindOfClass:UINavigationController.class]) next = ((UINavigationController *)presenter).visibleViewController;
    if (!next && [presenter isKindOfClass:UITabBarController.class]) next = ((UITabBarController *)presenter).selectedViewController;
    if (!next || next == presenter) break;
    presenter = next;
  }
  if (!presenter.view.window || presenter.isBeingDismissed || [presenter isKindOfClass:UIAlertController.class]) return;
  Mx *builder = [Mx new];
  MxSearchableLogViewController *journal = [builder makeUnifiedMessageLogWithInitialTab:edited ? 1 : 0];
  journal.journalFocusMessageId = messageId;
  journal.journalFocusVersion = version;
  journal.journalPeer = peerId;
  journal.journalPeerTitle = peerTitle;
  journal.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
      target:journal action:@selector(closeJournalPresentation)];
  UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:journal];
  mxApplyClientThemeToViewController(nav, presenter);
  if (accountId != [TLParser confirmedActiveAccountId] || version != [TLParser accountStateVersion]) return;
  mxProtectMenuController(nav);
  [presenter presentViewController:nav animated:YES completion:nil];
}
