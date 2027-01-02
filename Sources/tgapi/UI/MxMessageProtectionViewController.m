#import "MxMessageProtectionViewController.h"
#import "MxDesignSystem.h"
#import "MxContentSheet.h"
#import "Headers.h"
#import "../Headers.h"
#import "../MxProtectionPolicy.h"
#import "../Constants.h"
#import "../Logger/Logger.h"
#import <objc/runtime.h>

static inline BOOL mxProtIsRu(void) {
    NSString *lang = [[NSUserDefaults standardUserDefaults] stringForKey:@"MxLanguage"];
    if (!lang.length) lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    return [[lang lowercaseString] hasPrefix:@"ru"];
}
#define MxPTxt(ru, en) (mxProtIsRu() ? (ru) : (en))

static NSString *mxProtDisplayNameForAccount(int64_t accountId) {
    NSDictionary *info = [TLParser cachedPeerInfoForId:@(accountId) accountId:accountId];
    NSString *name = info[@"name"];
    NSString *handle = info[@"username"];
    if (![name isKindOfClass:NSString.class]) name = nil;
    if ([handle isKindOfClass:NSString.class] && handle.length) {
        if (![handle hasPrefix:@"@"]) handle = [@"@" stringByAppendingString:handle];
        return name.length ? [NSString stringWithFormat:@"%@ · %@", name, handle] : handle;
    }
    if (!name.length) name = MxPTxt(@"Аккаунт", @"Account");
    return [NSString stringWithFormat:@"%@ · ••%04lld", name, (long long)(accountId % 10000)];
}

// Settings rows display a real Postbox avatar or initials, never an enlarged
// stripped preview. mxJournalAvatar bounds the decode to 128 pixels.
static UIImage *mxProtSettingsAvatar(NSString *encoded, NSString *name, int64_t peer) {
    return mxJournalAvatar([encoded hasPrefix:@"postbox:"] ? encoded : nil, name, peer);
}

static NSString *mxProtPeerTypeLabel(NSString *ptype) {
    if ([ptype isEqualToString:@"channel"]) return MxPTxt(@"Канал", @"Channel");
    if ([ptype isEqualToString:@"group"]) return MxPTxt(@"Группа", @"Group");
    return MxPTxt(@"Личный", @"Private");
}

static NSString *mxProtChatModeLabel(MxChatProtectionMode mode) {
    switch (mode) {
        case MxChatProtectionModeSelected:  return MxPTxt(@"Только выбранные чаты", @"Selected chats only");
        case MxChatProtectionModeAllExcept: return MxPTxt(@"Все, кроме выбранных", @"All except selected");
        case MxChatProtectionModeOff:       return MxPTxt(@"Выключено", @"Off");
        default:                            return MxPTxt(@"Все чаты", @"All chats");
    }
}

// Show the same defaults as the policy without incrementing its event counters.
static BOOL mxProtAccountFlag(NSDictionary *rule, BOOL edit) {
    if (MxProtectionGetMode() == MxAccountProtectionModeAll && ![rule[@"hasExplicitFlags"] boolValue]) return YES;
    return [rule[edit ? @"antiEdit" : @"antiDelete"] boolValue];
}

static BOOL mxProtGlobalFlag(BOOL edit) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    return edit ? [d boolForKey:kAntiEdit] : ([d boolForKey:kAntiRevoke] || [d boolForKey:kAntiAutoDelete]);
}

static NSString *mxProtSummary(NSDictionary *rule) {
    MxChatProtectionMode mode = (MxChatProtectionMode)[rule[@"chatMode"] integerValue];
    if (mode == MxChatProtectionModeOff) return MxPTxt(@"Все чаты выключены", @"All chats off");
    BOOL del = mxProtAccountFlag(rule, NO), edit = mxProtAccountFlag(rule, YES);
    if (!del && !edit) return MxPTxt(@"Защита выключена", @"Protection off");
    del = del && mxProtGlobalFlag(NO);
    edit = edit && mxProtGlobalFlag(YES);
    if (!del && !edit) return MxPTxt(@"Выключено в общих настройках", @"Off in general settings");
    NSDictionary *peers = rule[@"peers"];
    NSString *scope = mxProtChatModeLabel(mode);
    if (mode == MxChatProtectionModeSelected) {
        NSUInteger count = 0;
        BOOL anyDel = NO, anyEdit = NO;
        for (NSDictionary *item in peers.allValues) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            BOOL d = del && [item[@"antiDelete"] boolValue];
            BOOL e = edit && [item[@"antiEdit"] boolValue];
            if (d || e) count++;
            anyDel |= d;
            anyEdit |= e;
        }
        if (!count) return MxPTxt(@"Нет чатов с включённой защитой", @"No protected chats");
        del = anyDel;
        edit = anyEdit;
        scope = [NSString stringWithFormat:MxPTxt(@"Чатов с защитой — %lu", @"Protected chats — %lu"), (unsigned long)count];
    } else if (peers.count) {
        scope = MxPTxt(@"Есть правила для отдельных чатов", @"Custom chat rules apply");
    } else {
        scope = mxProtChatModeLabel(MxChatProtectionModeAll);
    }
    NSString *features = del && edit ? MxPTxt(@"Удаления и правки", @"Deletions and edits")
        : (del ? MxPTxt(@"Только удаления", @"Deletions only") : MxPTxt(@"Только правки", @"Edits only"));
    return [NSString stringWithFormat:@"%@ · %@", features, scope];
}


// MARK: - Chat Picker (local cached peers only, zero network calls)

@interface MxChatPickerViewController ()
@property (nonatomic, strong) NSArray<NSDictionary *> *allPeers;
@property (nonatomic, strong) UISegmentedControl *categories;
@property (nonatomic, strong) NSArray<NSDictionary *> *filteredPeers;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, assign) uint64_t accountStateVersion;
@property (nonatomic, assign) BOOL accountInvalidated;
@end

@implementation MxChatPickerViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxPTxt(@"Добавить чат", @"Add Chat");
    self.accountStateVersion = [TLParser accountStateVersion];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(mxAccountDidChange:)
                                                 name:@"MxAccountDidChange" object:nil];
    NSDictionary *rules = MxProtectionGetAccountRule(self.accountId)[@"peers"];
    NSMutableArray *available = [NSMutableArray array];
    for (NSDictionary *peer in [TLParser cachedPeersListForAccountId:self.accountId]) {
        int64_t pid = [peer[@"peerId"] longLongValue];
        if (!pid || rules[MxProtectionPeerNamespaceKey(pid)]) continue;
        [available addObject:peer];
    }
    self.allPeers = available;
    self.categories = [[UISegmentedControl alloc] initWithItems:@[
        MxPTxt(@"Личные", @"People"), MxPTxt(@"Группы", @"Groups"), MxPTxt(@"Каналы", @"Channels")
    ]];
    self.categories.selectedSegmentIndex = 0;
    [self.categories addTarget:self action:@selector(filterPeers) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.categories;
    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60.0;
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"mxPeerPick"];

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = MxPTxt(@"Поиск по имени или @username…", @"Search name or @username…");
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    [self filterPeers];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                             target:self
                             action:@selector(mxCancel)];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (!self.accountInvalidated) [self.tableView reloadData];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)mxAccountDidChange:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf mxAccountDidChange:note]; });
        return;
    }
    self.accountInvalidated = YES;
    self.onPickPeer = nil;
    self.allPeers = @[];
    self.filteredPeers = @[];
    self.searchController.searchBar.text = @"";
    [self.tableView reloadData];
    [self.navigationController dismissViewControllerAnimated:NO completion:nil];
}

- (void)mxCancel {
    self.accountInvalidated = YES;
    self.onPickPeer = nil;
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self filterPeers];
}

- (void)filterPeers {
    NSString *type = @[@"private", @"group", @"channel"][self.categories.selectedSegmentIndex];
    NSString *query = [self.searchController.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([query hasPrefix:@"@"]) query = [query substringFromIndex:1];
    NSMutableArray *matches = [NSMutableArray array];
    for (NSDictionary *peer in self.allPeers) {
        if (![peer[@"type"] isEqualToString:type]) continue;
        if (query.length && ![peer[@"name"] localizedCaseInsensitiveContainsString:query] &&
            ![peer[@"username"] localizedCaseInsensitiveContainsString:query]) continue;
        [matches addObject:peer];
    }
    self.filteredPeers = matches;
    [self.tableView reloadData];
    [self.tableView setContentOffset:CGPointMake(0, -self.tableView.adjustedContentInset.top) animated:NO];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return [NSString stringWithFormat:[MxLocalization localizedStringForKey:@"MX82_PROTECTION_CHAT_SOURCE"],
            mxProtDisplayNameForAccount(self.accountId)];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return MxPTxt(@"Здесь показаны знакомые Swiftgram профили и чаты без отдельного правила. Если чат не найден, откройте его и вернитесь сюда.",
                   @"Known profiles and chats without a custom rule. If a chat is missing, open it in Swiftgram and return here.");
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)MAX(1, self.filteredPeers.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.filteredPeers.count == 0) {
        UITableViewCell *empty = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        empty.textLabel.text = self.searchController.searchBar.text.length
            ? MxPTxt(@"В этой категории ничего не найдено", @"No matches in this category")
            : MxPTxt(@"Нет чатов для добавления", @"No chats to add");
        empty.backgroundColor = [MXSettingsStyle cardBackgroundColor];
        empty.textLabel.numberOfLines = 0;
        empty.textLabel.textColor = [UIColor secondaryLabelColor];
        empty.selectionStyle = UITableViewCellSelectionStyleNone;
        return empty;
    }
    MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mxPeerPick" forIndexPath:indexPath];
    NSDictionary *p = self.filteredPeers[indexPath.row];
    int64_t peer = [p[@"peerId"] longLongValue];
    [cell configureIconSymbol:nil color:nil size:30.0 cornerRadius:15.0 symbolSize:14.0];
    cell.iconView.hidden = NO;
    cell.iconView.clipsToBounds = YES;
    cell.iconView.layer.cornerRadius = 15;
    cell.iconView.contentMode = UIViewContentModeScaleAspectFill;
    cell.iconView.image = mxProtSettingsAvatar([TLParser cachedAvatarForId:peer accountId:self.accountId], p[@"name"], peer);
    cell.titleLabel.text = p[@"name"] ?: MxPTxt(@"Чат", @"Chat");
    NSString *uname = p[@"username"];
    NSString *type = mxProtPeerTypeLabel(p[@"type"]);
    cell.subtitleLabel.text = uname.length ? [NSString stringWithFormat:@"%@ · %@", [uname hasPrefix:@"@"] ? uname : [@"@" stringByAppendingString:uname], type] : type;
    cell.subtitleLabel.hidden = NO;
    [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.accountInvalidated || self.accountId <= 0 ||
        self.accountStateVersion != [TLParser accountStateVersion] ||
        indexPath.row >= (NSInteger)self.filteredPeers.count) return;
    NSDictionary *p = self.filteredPeers[indexPath.row];
    int64_t pid = [p[@"peerId"] longLongValue];
    if (pid == 0) return;
    if (self.onPickPeer) self.onPickPeer(pid, p[@"name"] ?: @"", p[@"type"] ?: @"private");
}

@end

// MARK: - Per-Account Chat Protection

@interface MxAccountChatProtectionViewController ()
@property (nonatomic, strong) NSArray<NSDictionary *> *peerEntries;
@property (nonatomic, assign) MxChatProtectionMode chatMode;
@property (nonatomic) int64_t editingPeer;
@property (nonatomic) BOOL openedFromChat;
@property (nonatomic, strong) NSMutableDictionary *draftRule;
@property (nonatomic, assign) uint64_t draftAccountStateVersion;
@property (nonatomic, assign) BOOL hasLoadedOnce;
@property (nonatomic, assign) MxChatProtectionMode lastRenderedChatMode;
@property (nonatomic, copy) NSString *activeTestOpId;
@end

@implementation MxAccountChatProtectionViewController

+ (void)presentForPeer:(int64_t)peer fromController:(UIViewController *)controller {
    int64_t account = [TLParser confirmedActiveAccountId];
    if (!controller || controller.presentedViewController || account <= 0 || !peer) return;
    MxAccountChatProtectionViewController *detail = [self new];
    detail.accountId = account;
    detail.openedFromChat = YES;
    detail.editingPeer = peer;
    detail.accountDisplayName = [TLParser cachedPeerInfoForId:@(peer) accountId:account][@"name"] ?: MxPTxt(@"Защита сообщений", @"Message protection");
    detail.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        target:detail action:@selector(closeChatProtection)];
    MxContentSheetNavigationController *nav = [[MxContentSheetNavigationController alloc] initWithRootViewController:detail];
    mxApplyClientThemeToViewController(nav, controller);
    mxProtectMenuController(nav);
    [controller presentViewController:nav animated:YES completion:nil];
}

- (void)closeChatProtection {
    [self dismissViewControllerAnimated:YES completion:nil];
}

static NSString *mxProtScopeKey(int64_t peer) {
    if (peer < -1000000000000LL) return kAntiRevokeChannels;
    return peer < 0 ? kAntiRevokeGroups : kAntiRevokePrivate;
}

static BOOL mxProtScopeEnabled(int64_t peer) {
    NSNumber *flag = [NSUserDefaults.standardUserDefaults objectForKey:mxProtScopeKey(peer)];
    return !flag || flag.boolValue;
}

static NSString *mxProtBlockReason(NSDictionary *account, int64_t peer, BOOL edit) {
    if (MxProtectionGetMode() == MxAccountProtectionModeOff)
        return MxPTxt(@"Защита выключена для всех аккаунтов", @"Protection off for all accounts");
    if (!mxProtGlobalFlag(edit))
        return MxPTxt(@"Выключено в общих настройках сообщений", @"Off in general message settings");
    if (!mxProtAccountFlag(account, edit))
        return MxPTxt(@"Выключено для этого аккаунта", @"Off for this account");
    if ([account[@"chatMode"] integerValue] == MxChatProtectionModeOff)
        return MxPTxt(@"Выключено для всех чатов аккаунта", @"Off for all chats in this account");
    if (!edit && [TLParser isPeerSkippedForDeleted:peer])
        return MxPTxt(@"Чат в исключениях для удалённых сообщений", @"Chat excluded from deleted messages");
    if (!edit && !mxProtScopeEnabled(peer))
        return MxPTxt(@"Тип чата выключен в «Где сохранять удалённые»", @"Chat type disabled in Keep Deleted In");
    return nil;
}

static BOOL mxProtChatFlag(NSDictionary *rule, MxChatProtectionMode mode, BOOL edit) {
    return rule ? [rule[edit ? @"antiEdit" : @"antiDelete"] boolValue] : mode != MxChatProtectionModeSelected;
}

+ (BOOL)hasProtectionForAccount:(int64_t)account peer:(int64_t)peer {
    if (account <= 0 || !peer) return NO;
    NSDictionary *flags = MxProtectionGetAccountRule(account);
    NSDictionary *chat = MxProtectionGetPeerRule(account, peer);
    MxChatProtectionMode mode = [flags[@"chatMode"] integerValue];
    return (mxProtChatFlag(chat, mode, NO) && !mxProtBlockReason(flags, peer, NO)) ||
           (mxProtChatFlag(chat, mode, YES) && !mxProtBlockReason(flags, peer, YES));
}

- (void)updateChatCell:(MXSettingsRowCell *)cell edit:(BOOL)edit {
    NSDictionary *rule = self.draftRule ?: MxProtectionGetPeerRule(self.accountId, self.editingPeer);
    NSString *reason = mxProtBlockReason(MxProtectionGetAccountRule(self.accountId), self.editingPeer, edit);
    BOOL enabled = !reason && mxProtChatFlag(rule, self.chatMode, edit);
    cell.subtitleLabel.text = reason ?: (enabled ? MxPTxt(@"Включено для этого чата", @"On for this chat")
                                                 : MxPTxt(@"Выключено для этого чата", @"Off for this chat"));
    cell.subtitleLabel.hidden = NO;
    cell.toggleSwitch.enabled = !reason;
    cell.toggleSwitch.accessibilityHint = cell.subtitleLabel.text;
    [cell.toggleSwitch setOn:enabled animated:NO];
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.accountDisplayName.length ? self.accountDisplayName : MxPTxt(@"Чаты аккаунта", @"Account Chats");
    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60.0;
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 6.0;
    }
    [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"protRow"];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadPolicy)
                                                 name:@"MxProtectionPolicyDidChange"
                                               object:nil];
    [self reloadPolicy];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)refreshVisibleRowsInPlace {
    MxInvalidateContentSheet(self);
    for (NSIndexPath *path in [self.tableView indexPathsForVisibleRows]) {
        MXSettingsRowCell *cell = [self.tableView cellForRowAtIndexPath:path];
        if (![cell isKindOfClass:[MXSettingsRowCell class]]) continue;
        if (self.editingPeer) {
            if (path.row < 2) [self updateChatCell:cell edit:path.row == 1];
            if (path.row == 2) [cell.toggleSwitch setOn:self.draftRule
                ? [self.draftRule[@"silentBanner"] boolValue]
                : MxProtectionIsChatSilent(self.accountId, self.editingPeer) animated:NO];
            continue;
        }
        if (path.section == 0) {
            BOOL edit = path.row == 1;
            NSString *detail = edit ? MxPTxt(@"Сохраняет предыдущие версии текста в журнале.", @"Keeps earlier versions of the text in the log.")
                                    : MxPTxt(@"Сохраняет в журнале текст, который Mx успел получить до удаления.", @"Keeps text that Mx received before deletion.");
            if (!mxProtGlobalFlag(edit)) detail = [detail stringByAppendingString:MxPTxt(@" Сейчас выключено в общих настройках.", @" Currently off in general settings.")];
            cell.subtitleLabel.text = detail;
            cell.subtitleLabel.hidden = NO;
            BOOL targetOn = mxProtAccountFlag(MxProtectionGetAccountRule(self.accountId), edit);
            if (cell.toggleSwitch.on != targetOn) {
                [cell.toggleSwitch setOn:targetOn animated:NO];
            }
        } else if (path.section == 2 && path.row > 0 && path.row <= (NSInteger)self.peerEntries.count) {
            NSDictionary *entry = self.peerEntries[path.row - 1];
            NSString *ns = entry[@"ns"];
            NSString *type = [ns isEqualToString:@"user"] ? @"private" : ns;
            BOOL deleted = [entry[@"antiDelete"] boolValue] && !mxProtBlockReason(MxProtectionGetAccountRule(self.accountId), [entry[@"peerId"] longLongValue], NO);
            BOOL edited = [self canUseChatSwitchForEdits:YES] && [entry[@"antiEdit"] boolValue];
            NSString *status = deleted && edited ? MxPTxt(@"Удаления и правки", @"Deletions and edits")
                : deleted ? MxPTxt(@"Удалённые сообщения", @"Deleted messages")
                : edited ? MxPTxt(@"История правок", @"Edit history") : MxPTxt(@"Выключено", @"Off");
            cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ · %@", mxProtPeerTypeLabel(type), status];
            cell.subtitleLabel.hidden = NO;
        }
    }
    UITableViewHeaderFooterView *sec0Footer = [self.tableView footerViewForSection:0];
    if (sec0Footer.textLabel) {
        sec0Footer.textLabel.text = [self tableView:self.tableView titleForFooterInSection:0];
        [sec0Footer setNeedsLayout];
    }
}

- (void)reloadPolicy {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self reloadPolicy]; });
        return;
    }
    NSDictionary *rule = MxProtectionGetAccountRule(self.accountId);
    self.chatMode = (MxChatProtectionMode)[rule[@"chatMode"] integerValue];
    if (self.editingPeer) {
        if (self.hasLoadedOnce && [self.tableView numberOfRowsInSection:0] == (mxProtScopeEnabled(self.editingPeer) ? 3 : 4)) {
            [self refreshVisibleRowsInPlace];
        } else {
            self.hasLoadedOnce = YES;
            [self.tableView reloadData];
        }
        return;
    }
    NSDictionary *peersDict = [rule[@"peers"] isKindOfClass:[NSDictionary class]] ? rule[@"peers"] : @{};
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *k in peersDict) {
        NSDictionary *pr = peersDict[k];
        if (![pr isKindOfClass:[NSDictionary class]]) continue;
        int64_t pid = [pr[@"peerId"] longLongValue];
        if (pid == 0) continue;
        NSDictionary *info = [TLParser cachedPeerInfoForId:@(pid) accountId:self.accountId];
        NSString *name = info[@"name"];
        name = [[name stringByReplacingOccurrencesOfString:@"&nbsp;" withString:@" "]
                      stringByReplacingOccurrencesOfString:@"&ndsp;" withString:@" "];
        name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!name.length) {
            NSString *username = info[@"username"];
            name = username.length ? [NSString stringWithFormat:@"@%@", username] : MxPTxt(@"Чат", @"Chat");
        }
        [list addObject:@{
            @"key": k,
            @"peerId": @(pid),
            @"ns": info[@"chatType"] ?: pr[@"ns"] ?: @"user",
            @"name": name,
            @"username": info[@"username"] ?: @"",
            @"antiDelete": @([pr[@"antiDelete"] boolValue]),
            @"antiEdit": @([pr[@"antiEdit"] boolValue]),
        }];
    }
    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] compare:b[@"name"]];
    }];

    BOOL sameStructure = self.hasLoadedOnce &&
                         (self.lastRenderedChatMode == self.chatMode) &&
                         (self.peerEntries.count == list.count);
    if (sameStructure) {
        for (NSUInteger idx = 0; idx < list.count; idx++) {
            if (![self.peerEntries[idx][@"peerId"] isEqual:list[idx][@"peerId"]]) {
                sameStructure = NO;
                break;
            }
        }
    }

    self.peerEntries = list;
    self.lastRenderedChatMode = self.chatMode;
    self.hasLoadedOnce = YES;

    if (sameStructure) {
        // Avoid reloadData during UISwitch toggle animation: updating visible cells in-place
        // prevents mid-animation switch reuse/bleed artifacts.
        if (MxTestRecorderIsActive()) {
            MxTestRecorderRecordEvent("table_update", "confirmed", self.activeTestOpId.UTF8String, @{@"mode": @"in_place"});
        }
        [self refreshVisibleRowsInPlace];
    } else {
        if (MxTestRecorderIsActive()) {
            MxTestRecorderRecordEvent("table_update", "confirmed", self.activeTestOpId.UTF8String, @{@"mode": self.hasLoadedOnce ? @"reload_data" : @"initial_load"});
        }
        [self.tableView reloadData];
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.editingPeer ? 1 : (self.chatMode == MxChatProtectionModeOff ? 2 : 3);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return MxPTxt(@"Что сохранять", @"What to save");
    if (section == 1) return MxPTxt(@"Где сохранять удаления и правки", @"Where to save deletions and edits");
    return self.chatMode == MxChatProtectionModeSelected ? MxPTxt(@"Выбранные чаты", @"Selected chats")
        : MxPTxt(@"Правила для отдельных чатов", @"Custom chat rules");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.editingPeer) {
        return MxPTxt(@"Правила для этого чата. При отключении защиты старые записи остаются в журнале.",
                       @"Rules for this chat. Turning protection off keeps existing journal entries.");
    }
    if (section == 0) {
        NSDictionary *rule = MxProtectionGetAccountRule(self.accountId);
        if (!mxProtAccountFlag(rule, NO) && !mxProtAccountFlag(rule, YES))
            return MxPTxt(@"Защита этого аккаунта выключена. Включите хотя бы одну функцию. Старая история сохранится.", @"Protection is off for this account. Turn on at least one feature. Existing history is kept.");
        if (!mxProtGlobalFlag(NO) || !mxProtGlobalFlag(YES))
            return MxPTxt(@"Если функция выключена в общих настройках Mx, включите её там. Настройки чата не могут включить её за вас.", @"Enable the feature in the main Mx settings first. A chat rule cannot turn it on.");
        return MxPTxt(@"Выбор действует только для этого аккаунта. Чтобы остановить сохранение, выключите обе функции.", @"These settings apply only to this account. Turn both off to stop saving.");
    }
    if (section == 2)
        return MxPTxt(@"Нажмите на чат, чтобы настроить удаления и правки. Смахните влево, чтобы убрать правило.", @"Tap a chat to set deletion and edit rules. Swipe left to remove its rule.");
    switch (self.chatMode) {
        case MxChatProtectionModeSelected:
            return self.peerEntries.count
              ? MxPTxt(@"Защита работает только в чатах из списка ниже.", @"Only the chats listed below are protected.")
              : MxPTxt(@"Пока ничего не сохраняется. Нажмите «Добавить чат» и выберите собеседника, группу или канал.", @"Nothing is saved yet. Tap Add Chat and choose a person, group or channel.");
        case MxChatProtectionModeAllExcept:
            return MxPTxt(@"В новых исключениях обе функции выключены. Для уже добавленных чатов действуют переключатели ниже.", @"New exceptions start with both features off. Existing chats keep the switches shown below.");
        case MxChatProtectionModeOff:
            return MxPTxt(@"Сохранение приостановлено во всех чатах этого аккаунта. Список чатов и история останутся.", @"Saving is paused in every chat on this account. Your chat list and history are kept.");
        default:
            return MxPTxt(@"Защита действует во всех чатах с учётом правил ниже. Чтобы защитить только один диалог, выберите «Только выбранные чаты».", @"All chats are covered unless overridden below. For just one conversation, choose Selected chats only.");
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.editingPeer) return mxProtScopeEnabled(self.editingPeer) ? 3 : 4;
    if (section == 0) return 2;
    if (section == 1) return 4;
    return 1 + (NSInteger)self.peerEntries.count;
}

- (BOOL)canUseChatSwitchForEdits:(BOOL)edit {
    if (MxProtectionGetMode() == MxAccountProtectionModeOff || self.chatMode == MxChatProtectionModeOff) return NO;
    return mxProtGlobalFlag(edit) && mxProtAccountFlag(MxProtectionGetAccountRule(self.accountId), edit);
}

static NSUInteger mxCountSwitchesInView(UIView *view) {
    if (!view) return 0;
    NSUInteger count = [view isKindOfClass:[UISwitch class]] ? 1 : 0;
    for (UIView *sub in view.subviews) count += mxCountSwitchesInView(sub);
    return count;
}

- (void)recordSwitchGeometryForCell:(MXSettingsRowCell *)cell stage:(const char *)stage opId:(NSString *)opId {
    if (!MxTestRecorderIsActive() || !cell) return;
    CGRect cellBounds = cell.contentView.bounds;
    CGRect accFrame = cell.trailingContainer.frame;
    CGRect swInCell = [cell.toggleSwitch convertRect:cell.toggleSwitch.bounds toView:cell.contentView];
    BOOL overflow = (CGRectGetMaxX(swInCell) > CGRectGetMaxX(cellBounds) + 1.0) ||
                    (CGRectGetMinX(swInCell) < -1.0) ||
                    (CGRectGetMaxY(swInCell) > CGRectGetMaxY(cellBounds) + 1.0);
    MxTestRecorderRecordEvent(stage,
                              overflow ? "error" : "confirmed",
                              opId.UTF8String,
                              @{
                                  @"switches": @(mxCountSwitchesInView(cell.contentView)),
                                  @"cellW": @((NSInteger)round(CGRectGetWidth(cellBounds))),
                                  @"cellH": @((NSInteger)round(CGRectGetHeight(cellBounds))),
                                  @"accW": @((NSInteger)round(CGRectGetWidth(accFrame))),
                                  @"accH": @((NSInteger)round(CGRectGetHeight(accFrame))),
                                  @"swW": @((NSInteger)round(CGRectGetWidth(swInCell))),
                                  @"swH": @((NSInteger)round(CGRectGetHeight(swInCell))),
                                  @"overflow": @(overflow),
                              });
}

- (void)accountSwitchChanged:(UISwitch *)sw {
    NSDictionary *rule = MxProtectionGetAccountRule(self.accountId);
    BOOL edit = sw.tag == 1;
    BOOL before = mxProtAccountFlag(rule, edit);
    BOOL after = sw.isOn;
    NSString *opId = nil;
    if (MxTestRecorderIsActive()) {
        opId = MxTestRecorderNewOpId();
        self.activeTestOpId = opId;
        MxTestRecorderRecordEvent("switch_tap",
                                  "confirmed",
                                  opId.UTF8String,
                                  @{
                                      @"setting": edit ? @"account_edit" : @"account_delete",
                                      @"before": @(before),
                                      @"after": @(after),
                                  });
        NSIndexPath *ip = [NSIndexPath indexPathForRow:edit ? 1 : 0 inSection:0];
        MXSettingsRowCell *cell = [self.tableView cellForRowAtIndexPath:ip];
        if ([cell isKindOfClass:[MXSettingsRowCell class]]) {
            [self recordSwitchGeometryForCell:cell stage:"switch_geom_before" opId:opId];
        }
    }
    MxProtectionSetAccountFlags(self.accountId, edit ? mxProtAccountFlag(rule, NO) : sw.isOn,
                                edit ? sw.isOn : mxProtAccountFlag(rule, YES));
    if (MxTestRecorderIsActive() && opId.length) {
        NSIndexPath *ip = [NSIndexPath indexPathForRow:edit ? 1 : 0 inSection:0];
        MXSettingsRowCell *cell = [self.tableView cellForRowAtIndexPath:ip];
        if ([cell isKindOfClass:[MXSettingsRowCell class]]) {
            [self recordSwitchGeometryForCell:cell stage:"switch_geom_after" opId:opId];
        }
        self.activeTestOpId = nil;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.editingPeer) {
        if (indexPath.row == 2) {
            MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"protRow" forIndexPath:indexPath];
            [cell configureIconSymbol:@"bell.slash.fill" color:UIColor.systemIndigoColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = [MxLocalization localizedStringForKey:@"CHAT_SILENT_BANNER_TITLE"];
            cell.subtitleLabel.text = [MxLocalization localizedStringForKey:@"CHAT_SILENT_BANNER_SUBTITLE"];
            cell.subtitleLabel.hidden = NO;
            [cell showToggleAccessory];
            cell.toggleSwitch.on = self.draftRule ? [self.draftRule[@"silentBanner"] boolValue]
                : MxProtectionIsChatSilent(self.accountId, self.editingPeer);
            cell.toggleSwitch.accessibilityLabel = cell.titleLabel.text;
            cell.toggleSwitch.accessibilityHint = cell.subtitleLabel.text;
            [cell.toggleSwitch addTarget:self action:@selector(silentBannerChanged:) forControlEvents:UIControlEventValueChanged];
            return cell;
        }
        if (indexPath.row == 3) {
            MXSettingsRowCell *action = [tableView dequeueReusableCellWithIdentifier:@"protRow" forIndexPath:indexPath];
            [action configureIconSymbol:@"shield.fill" color:UIColor.systemBlueColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            action.titleLabel.text = self.editingPeer < -1000000000000LL ? MxPTxt(@"Включить каналы", @"Enable channels")
                : self.editingPeer < 0 ? MxPTxt(@"Включить группы", @"Enable groups") : MxPTxt(@"Включить личные чаты", @"Enable private chats");
            action.subtitleLabel.text = MxPTxt(@"Общая настройка для всех аккаунтов", @"Global setting for all accounts");
            action.subtitleLabel.hidden = NO;
            [action hideAllAccessories];
            action.selectionStyle = UITableViewCellSelectionStyleDefault;
            return action;
        }
        BOOL edit = indexPath.row == 1;
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"protRow" forIndexPath:indexPath];
        [cell configureIconSymbol:(edit ? @"pencil" : @"trash.fill")
                            color:(edit ? UIColor.systemTealColor : UIColor.systemPinkColor)
                             size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = edit ? MxPTxt(@"История правок", @"Edit history") : MxPTxt(@"Удалённые сообщения", @"Deleted messages");
        [cell showToggleAccessory];
        [self updateChatCell:cell edit:edit];
        cell.toggleSwitch.accessibilityLabel = cell.titleLabel.text;
        cell.toggleSwitch.accessibilityHint = cell.subtitleLabel.text;
        cell.toggleSwitch.tag = edit;
        [cell.toggleSwitch addTarget:self action:@selector(peerSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        return cell;
    }
    if (indexPath.section == 0) {
        BOOL edit = indexPath.row == 1;
        NSString *label = edit ? MxPTxt(@"История правок", @"Edit history") : MxPTxt(@"Удалённые сообщения", @"Deleted messages");
        NSString *detail = edit ? MxPTxt(@"Сохраняет предыдущие версии текста в журнале.", @"Keeps earlier versions of the text in the log.")
                                : MxPTxt(@"Сохраняет в журнале текст, который Mx успел получить до удаления.", @"Keeps text that Mx received before deletion.");
        if (!mxProtGlobalFlag(edit)) detail = [detail stringByAppendingString:MxPTxt(@" Сейчас выключено в общих настройках.", @" Currently off in general settings.")];
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"protRow" forIndexPath:indexPath];
        [cell configureIconSymbol:(edit ? @"pencil" : @"trash.fill")
                            color:(edit ? UIColor.systemTealColor : UIColor.systemPinkColor)
                             size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = label;
        cell.subtitleLabel.text = detail;
        cell.subtitleLabel.hidden = NO;
        [cell showToggleAccessory];
        cell.toggleSwitch.tag = indexPath.row;
        cell.toggleSwitch.on = mxProtAccountFlag(MxProtectionGetAccountRule(self.accountId), edit);
        cell.toggleSwitch.accessibilityLabel = label;
        cell.toggleSwitch.accessibilityHint = detail;
        [cell.toggleSwitch addTarget:self action:@selector(accountSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        return cell;
    }
    if (indexPath.section == 1) {
        MxChatProtectionMode m = (MxChatProtectionMode)indexPath.row;
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"protRow" forIndexPath:indexPath];
        NSString *sym = (m == MxChatProtectionModeSelected) ? @"star.fill"
                      : (m == MxChatProtectionModeAllExcept) ? @"exclamationmark.shield.fill"
                      : (m == MxChatProtectionModeOff) ? @"nosign" : @"checkmark.shield.fill";
        UIColor *col = (m == MxChatProtectionModeSelected) ? UIColor.systemOrangeColor
                     : (m == MxChatProtectionModeAllExcept) ? UIColor.systemIndigoColor
                     : (m == MxChatProtectionModeOff) ? UIColor.systemGrayColor : UIColor.systemGreenColor;
        [cell configureIconSymbol:sym color:col size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = mxProtChatModeLabel(m);
        switch (m) {
            case MxChatProtectionModeSelected:
                cell.subtitleLabel.text = MxPTxt(@"Только в списке ниже", @"Only chats listed below"); break;
            case MxChatProtectionModeAllExcept:
                cell.subtitleLabel.text = MxPTxt(@"В добавленных чатах обе функции сначала выключены", @"New exceptions start with both features off"); break;
            case MxChatProtectionModeOff:
                cell.subtitleLabel.text = MxPTxt(@"Приостановить сохранение для аккаунта", @"Pause saving for this account"); break;
            default:
                cell.subtitleLabel.text = MxPTxt(@"Можно изменить правило для отдельного чата", @"Custom rules can override this setting"); break;
        }
        cell.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
        cell.subtitleLabel.hidden = NO;
        [cell showCheckmarkAccessory:(self.chatMode == m)];
        return cell;
    }

    if (indexPath.row == 0) {
        MXSettingsRowCell *addCell = [tableView dequeueReusableCellWithIdentifier:@"protRow" forIndexPath:indexPath];
        [addCell configureIconSymbol:@"plus" color:UIColor.systemBlueColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
        addCell.titleLabel.text = MxPTxt(@"Добавить чат", @"Add Chat");
        addCell.titleLabel.textColor = UIColor.systemBlueColor;
        addCell.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
        addCell.subtitleLabel.text = MxPTxt(@"Личные чаты, группы и каналы", @"People, groups and channels");
        addCell.subtitleLabel.hidden = NO;
        [addCell hideAllAccessories];
        addCell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return addCell;
    }

    NSDictionary *entry = self.peerEntries[indexPath.row - 1];
    NSString *ns = entry[@"ns"];
    NSString *type = [ns isEqualToString:@"user"] ? @"private" : ns;
    BOOL deleted = [entry[@"antiDelete"] boolValue] && !mxProtBlockReason(MxProtectionGetAccountRule(self.accountId), [entry[@"peerId"] longLongValue], NO);
    BOOL edited = [self canUseChatSwitchForEdits:YES] && [entry[@"antiEdit"] boolValue];
    NSString *status = deleted && edited ? MxPTxt(@"Удаления и правки", @"Deletions and edits")
        : deleted ? MxPTxt(@"Удалённые сообщения", @"Deleted messages")
        : edited ? MxPTxt(@"История правок", @"Edit history") : MxPTxt(@"Выключено", @"Off");
    MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"protRow" forIndexPath:indexPath];
    [cell configureIconSymbol:nil color:nil size:26.0 cornerRadius:13.0 symbolSize:14.0];
    cell.iconView.hidden = NO;
    int64_t peer = [entry[@"peerId"] longLongValue];
    cell.iconView.clipsToBounds = YES;
    cell.iconView.layer.cornerRadius = 13;
    cell.iconView.contentMode = UIViewContentModeScaleAspectFill;
    cell.iconView.image = mxProtSettingsAvatar([TLParser cachedSettingsAvatarForId:peer accountId:self.accountId], entry[@"name"], peer);
    cell.titleLabel.text = entry[@"name"];
    cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ · %@", mxProtPeerTypeLabel(type), status];
    cell.subtitleLabel.hidden = NO;
    [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
    return cell;
}

- (void)saveDraftRule {
    if (!self.draftRule || !self.editingPeer || self.accountId <= 0 ||
        self.draftAccountStateVersion != [TLParser accountStateVersion]) return;
    if (!MxProtectionGetPeerRule(self.accountId, self.editingPeer)) {
        MxProtectionSetPeerRule(self.accountId, self.editingPeer, [self.draftRule[@"antiDelete"] boolValue],
                                [self.draftRule[@"antiEdit"] boolValue]);
    }
    MxProtectionSetChatSilent(self.accountId, self.editingPeer, [self.draftRule[@"silentBanner"] boolValue]);
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)silentBannerChanged:(UISwitch *)sw {
    if (self.accountId <= 0 || !self.editingPeer ||
        (self.openedFromChat && self.accountId != [TLParser confirmedActiveAccountId]) ||
        (self.draftRule && self.draftAccountStateVersion != [TLParser accountStateVersion])) {
        [self reloadPolicy];
        return;
    }
    if (self.draftRule) {
        self.draftRule[@"silentBanner"] = @(sw.isOn);
    } else {
        MxProtectionSetChatSilent(self.accountId, self.editingPeer, sw.isOn);
    }
}

- (void)peerSwitchChanged:(UISwitch *)sw {
    BOOL edit = sw.tag == 1;
    NSDictionary *rule = self.draftRule ?: MxProtectionGetPeerRule(self.accountId, self.editingPeer);
    if ((self.openedFromChat && self.accountId != [TLParser confirmedActiveAccountId]) ||
        mxProtBlockReason(MxProtectionGetAccountRule(self.accountId), self.editingPeer, edit)) {
        [self reloadPolicy];
        return;
    }
    if (self.draftRule) {
        self.draftRule[edit ? @"antiEdit" : @"antiDelete"] = @(sw.isOn);
        [self refreshVisibleRowsInPlace];
        return;
    }
    MxProtectionSetPeerRule(self.accountId, self.editingPeer,
        edit ? mxProtChatFlag(rule, self.chatMode, NO) : sw.isOn,
        edit ? sw.isOn : mxProtChatFlag(rule, self.chatMode, YES));
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return !self.editingPeer && indexPath.section == 2 && indexPath.row > 0;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete && indexPath.section == 2 && indexPath.row > 0) {
        NSInteger pIdx = indexPath.row - 1;
        if (pIdx >= 0 && pIdx < (NSInteger)self.peerEntries.count) {
            int64_t pid = [self.peerEntries[pIdx][@"peerId"] longLongValue];
            MxProtectionRemovePeerRule(self.accountId, pid);
        }
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.editingPeer) {
        if (indexPath.row != 3) return;
        NSString *title = ((MXSettingsRowCell *)[tableView cellForRowAtIndexPath:indexPath]).titleLabel.text;
        UIAlertController *confirm = [UIAlertController alertControllerWithTitle:title
            message:MxPTxt(@"Сохранение удалённых включится для этого типа чатов во всех аккаунтах с учётом их правил.",
                           @"Deleted messages will be saved for this chat type across accounts according to their rules.")
            preferredStyle:UIAlertControllerStyleAlert];
        [confirm addAction:[UIAlertAction actionWithTitle:MxPTxt(@"Отмена", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [confirm addAction:[UIAlertAction actionWithTitle:MxPTxt(@"Включить", @"Enable") style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                if (self.openedFromChat && self.accountId != [TLParser confirmedActiveAccountId]) return;
                [NSUserDefaults.standardUserDefaults setBool:YES forKey:mxProtScopeKey(self.editingPeer)];
                [NSNotificationCenter.defaultCenter postNotificationName:@"MxProtectionPolicyDidChange" object:nil];
            }]];
        mxProtectMenuController(confirm);
        [self presentViewController:confirm animated:YES completion:nil];
        return;
    }
    if (indexPath.section == 1) {
        MxProtectionSetAccountChatMode(self.accountId, (MxChatProtectionMode)indexPath.row);
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 0) {
        MxChatPickerViewController *picker = [[MxChatPickerViewController alloc] init];
        picker.accountId = self.accountId;
        __weak typeof(self) weakSelf = self;
        __weak MxChatPickerViewController *weakPicker = picker;
        picker.onPickPeer = ^(int64_t peerId, NSString *name, NSString *ptype) {
            MxAccountChatProtectionViewController *owner = weakSelf;
            MxChatPickerViewController *source = weakPicker;
            if (!owner || !source || source.accountInvalidated || owner.accountId != source.accountId ||
                source.accountStateVersion != [TLParser accountStateVersion] ||
                MxProtectionGetPeerRule(owner.accountId, peerId)) return;
            MxAccountChatProtectionViewController *detail = [MxAccountChatProtectionViewController new];
            detail.accountId = owner.accountId;
            detail.draftAccountStateVersion = source.accountStateVersion;
            detail.accountDisplayName = name;
            detail.editingPeer = peerId;
            BOOL defaultOn = owner.chatMode != MxChatProtectionModeAllExcept;
            detail.draftRule = [@{@"antiDelete": @(defaultOn), @"antiEdit": @(defaultOn),
                @"silentBanner": @(MxProtectionIsChatSilent(owner.accountId, peerId))} mutableCopy];
            detail.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:MxPTxt(@"Добавить", @"Add")
                style:UIBarButtonItemStyleDone target:detail action:@selector(saveDraftRule)];
            [weakPicker.navigationController pushViewController:detail animated:YES];
        };
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
        mxProtectMenuController(nav);
        [self presentViewController:nav animated:YES completion:nil];
    } else if (indexPath.section == 2 && indexPath.row <= (NSInteger)self.peerEntries.count) {
        NSDictionary *entry = self.peerEntries[indexPath.row - 1];
        MxAccountChatProtectionViewController *detail = [MxAccountChatProtectionViewController new];
        detail.accountId = self.accountId;
        detail.accountDisplayName = entry[@"name"];
        detail.editingPeer = [entry[@"peerId"] longLongValue];
        [self.navigationController pushViewController:detail animated:YES];
    }
}

@end

// MARK: - Main Message Protection Settings Screen

@interface MxMessageProtectionViewController ()
@property (nonatomic, assign) MxAccountProtectionMode mode;
@property (nonatomic, strong) NSArray<NSNumber *> *accountIds;
@end

@implementation MxMessageProtectionViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxPTxt(@"Защита сообщений", @"Message Protection");
    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60.0;
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 6.0;
    }
    [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"protMainRow"];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadDataFromPolicy)
                                                 name:@"MxProtectionPolicyDidChange"
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadDataFromPolicy)
                                                 name:@"MxAccountDidChange"
                                               object:nil];
    [self reloadDataFromPolicy];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)reloadDataFromPolicy {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf reloadDataFromPolicy]; });
        return;
    }
    self.mode = MxProtectionGetMode();
    NSMutableArray<NSNumber *> *accounts = [MxProtectionKnownAccountIds() mutableCopy] ?: [NSMutableArray array];
    NSNumber *current = @([TLParser confirmedActiveAccountId]);
    if (current.longLongValue > 0) {
        [accounts removeObject:current];
        [accounts insertObject:current atIndex:0];
    }
    self.accountIds = [accounts copy];
    [self.tableView reloadData];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadDataFromPolicy];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.mode == MxAccountProtectionModeOff ? 1 : 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? MxPTxt(@"Какие аккаунты защищать", @"Accounts to protect")
                        : MxPTxt(@"Выберите аккаунт для настройки", @"Choose an account to configure");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) {
        if (!self.accountIds.count)
            return MxPTxt(@"Откройте любой чат в нужном аккаунте и вернитесь сюда.", @"Open a chat in the account you want to configure, then come back.");
        NSString *source = [MxLocalization localizedStringForKey:@"MX82_PROTECTION_ACCOUNTS_SOURCE"];
        return [source stringByAppendingFormat:@"\n%@", MxPTxt(@"Нажмите на имя, чтобы выбрать функции и чаты. Это не переключит аккаунт в Swiftgram. Если аккаунт не появился, откройте в нём чат и вернитесь сюда.",
                      @"Tap a name to choose features and chats without switching accounts in Swiftgram. If an account is missing, open a chat in it and return here.")];
    }
    if (self.mode == MxAccountProtectionModeOff)
        return MxPTxt(@"Новые удаления и правки не сохраняются. История и настройки останутся.", @"New deletions and edits are not saved. Your history and settings are kept.");
    if (self.mode == MxAccountProtectionModeSelected)
        return MxPTxt(@"Чтобы защитить один аккаунт, откройте его ниже и включите нужные функции. На остальных выключите обе. Новые аккаунты по умолчанию выключены.",
                      @"To protect one account, open it below and enable the features you need. Turn both off for other accounts. New accounts start off.");
    return MxPTxt(@"Новые аккаунты получают общие настройки. Исключения для аккаунтов и чатов продолжают действовать.",
                  @"New accounts use the general settings. Existing account and chat exceptions still apply.");
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 3 : MAX((NSInteger)self.accountIds.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        NSArray *labels = @[MxPTxt(@"Все аккаунты", @"All accounts"), MxPTxt(@"Только выбранные аккаунты", @"Selected accounts only"), MxPTxt(@"Выключено", @"Off")];
        NSArray *syms = @[@"person.2.fill", @"star.fill", @"nosign"];
        NSArray *cols = @[UIColor.systemBlueColor, UIColor.systemOrangeColor, UIColor.systemGrayColor];
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"protMainRow" forIndexPath:indexPath];
        [cell configureIconSymbol:syms[indexPath.row] color:cols[indexPath.row] size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = labels[indexPath.row];
        cell.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
        cell.subtitleLabel.hidden = YES;
        [cell showCheckmarkAccessory:(self.mode == indexPath.row)];
        return cell;
    }
    if (!self.accountIds.count) {
        MXSettingsRowCell *empty = [tableView dequeueReusableCellWithIdentifier:@"protMainRow" forIndexPath:indexPath];
        [empty configureIconSymbol:@"person.crop.circle" color:UIColor.systemGrayColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
        empty.titleLabel.text = MxPTxt(@"Аккаунты пока не найдены", @"No accounts found yet");
        empty.subtitleLabel.hidden = YES;
        [empty hideAllAccessories];
        empty.selectionStyle = UITableViewCellSelectionStyleNone;
        return empty;
    }
    int64_t aid = self.accountIds[indexPath.row].longLongValue;
    BOOL current = aid > 0 && aid == [TLParser confirmedActiveAccountId];
    NSString *name = mxProtDisplayNameForAccount(aid);
    MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"protMainRow" forIndexPath:indexPath];
    [cell configureIconSymbol:nil color:nil size:34.0 cornerRadius:17.0 symbolSize:15.0];
    cell.iconSlotWidth.constant = 34.0;
    cell.iconView.layer.cornerRadius = 17.0;
    cell.iconView.hidden = NO;
    cell.iconView.clipsToBounds = YES;
    cell.iconView.contentMode = UIViewContentModeScaleAspectFill;
    cell.iconView.image = mxProtSettingsAvatar([TLParser cachedSettingsAvatarForId:aid accountId:aid], name, aid);
    [cell setCurrentAccountIndicatorVisible:current];
    cell.accessibilityValue = current ? MxPTxt(@"Текущий аккаунт", @"Current account") : nil;
    cell.titleLabel.text = name;
    cell.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
    NSDictionary *rule = MxProtectionGetAccountRule(aid);
    if (self.mode == MxAccountProtectionModeOff) {
        cell.subtitleLabel.text = MxPTxt(@"Защита выключена", @"Protection off");
    } else if (self.mode == MxAccountProtectionModeSelected && rule[@"hasExplicitFlags"] == nil) {
        cell.subtitleLabel.text = MxPTxt(@"Аккаунт не выбран для защиты", @"Account not selected for protection");
    } else {
        cell.subtitleLabel.text = mxProtSummary(rule);
    }
    cell.subtitleLabel.hidden = NO;
    [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        MxProtectionSetMode((MxAccountProtectionMode)indexPath.row);
        return;
    }
    if (indexPath.row >= (NSInteger)self.accountIds.count) return;
    int64_t aid = self.accountIds[indexPath.row].longLongValue;
    MxAccountChatProtectionViewController *vc = [[MxAccountChatProtectionViewController alloc] init];
    vc.accountId = aid;
    vc.accountDisplayName = mxProtDisplayNameForAccount(aid);
    [self.navigationController pushViewController:vc animated:YES];
}

@end
