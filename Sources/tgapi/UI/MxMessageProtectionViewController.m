#import "MxMessageProtectionViewController.h"
#import "MxDesignSystem.h"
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
    NSDictionary *info = [TLParser cachedPeerInfoForId:@(accountId)];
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

static UITableViewCell *mxProtCell(UITableView *table, NSString *key, NSString *title, NSString *detail) {
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:key];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:key];
    cell.textLabel.text = title;
    cell.detailTextLabel.text = detail;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.numberOfLines = 0;
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    return cell;
}
static const void *kMxProtKindKey = &kMxProtKindKey;
static const void *kMxProtPeerIdKey = &kMxProtPeerIdKey;

// MARK: - Chat Picker (local cached peers only, zero network calls)

@interface MxChatPickerViewController ()
@property (nonatomic, strong) NSArray<NSDictionary *> *allPeers;
@property (nonatomic, strong) NSArray<NSDictionary *> *filteredPeers;
@property (nonatomic, strong) UISearchController *searchController;
@end

@implementation MxChatPickerViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxPTxt(@"Добавить чат", @"Add Chat");
    self.allPeers = [TLParser cachedPeersList] ?: @[];
    self.filteredPeers = self.allPeers;

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = MxPTxt(@"Поиск по имени или @username…", @"Search name or @username…");
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                             target:self
                             action:@selector(mxCancel)];
}

- (void)mxCancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *q = [[(searchController.searchBar.text ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (!q.length) {
        self.filteredPeers = self.allPeers;
    } else {
        NSMutableArray *res = [NSMutableArray array];
        for (NSDictionary *p in self.allPeers) {
            NSString *n = [p[@"name"] ?: @"" lowercaseString];
            NSString *u = [p[@"username"] ?: @"" lowercaseString];
            if ([n containsString:q] || [u containsString:q]) {
                [res addObject:p];
            }
        }
        self.filteredPeers = res;
    }
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)MAX(1, self.filteredPeers.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.filteredPeers.count == 0) {
        UITableViewCell *empty = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        empty.textLabel.text = MxPTxt(@"Нет доступных локальных чатов. Откройте диалог в Swiftgram, чтобы он появился.", @"No cached chats yet. Open a chat in Swiftgram first.");
        empty.textLabel.numberOfLines = 0;
        empty.textLabel.textColor = [UIColor secondaryLabelColor];
        empty.selectionStyle = UITableViewCellSelectionStyleNone;
        return empty;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mxPeerPick"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"mxPeerPick"];
    }
    NSDictionary *p = self.filteredPeers[indexPath.row];
    NSString *ptype = p[@"type"] ?: @"private";
    NSString *sym = [ptype isEqualToString:@"channel"] ? @"megaphone.fill"
                   : ([ptype isEqualToString:@"group"] ? @"person.3.fill" : @"person.fill");
    cell.imageView.image = [UIImage systemImageNamed:sym];
    cell.textLabel.text = p[@"name"] ?: @"?";
    NSString *uname = p[@"username"];
    if ([uname isKindOfClass:[NSString class]] && uname.length > 0) {
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · @%@", mxProtPeerTypeLabel(ptype), uname];
    } else {
        cell.detailTextLabel.text = mxProtPeerTypeLabel(ptype);
    }
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)self.filteredPeers.count) return;
    NSDictionary *p = self.filteredPeers[indexPath.row];
    int64_t pid = [p[@"peerId"] longLongValue];
    if (pid == 0) return;
    if (self.onPickPeer) {
        self.onPickPeer(pid, p[@"name"] ?: @"", p[@"type"] ?: @"private");
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

// MARK: - Per-Account Chat Protection

@interface MxAccountChatProtectionViewController ()
@property (nonatomic, strong) NSArray<NSDictionary *> *peerEntries;
@property (nonatomic, assign) MxChatProtectionMode chatMode;
@end

@implementation MxAccountChatProtectionViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.accountDisplayName.length ? self.accountDisplayName : MxPTxt(@"Чаты аккаунта", @"Account Chats");
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 6.0;
    }
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadPolicy)
                                                 name:@"MxProtectionPolicyDidChange"
                                               object:nil];
    [self reloadPolicy];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)reloadPolicy {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self reloadPolicy]; });
        return;
    }
    NSDictionary *rule = MxProtectionGetAccountRule(self.accountId);
    self.chatMode = (MxChatProtectionMode)[rule[@"chatMode"] integerValue];
    NSDictionary *peersDict = [rule[@"peers"] isKindOfClass:[NSDictionary class]] ? rule[@"peers"] : @{};
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *k in peersDict) {
        NSDictionary *pr = peersDict[k];
        if (![pr isKindOfClass:[NSDictionary class]]) continue;
        int64_t pid = [pr[@"peerId"] longLongValue];
        if (pid == 0) continue;
        NSDictionary *info = [TLParser cachedPeerInfoForId:@(pid)];
        NSString *name = info[@"name"];
        if (!name.length) name = [NSString stringWithFormat:@"%@", k];
        [list addObject:@{
            @"key": k,
            @"peerId": @(pid),
            @"ns": pr[@"ns"] ?: @"user",
            @"name": name,
            @"username": info[@"username"] ?: @"",
            @"antiDelete": @([pr[@"antiDelete"] boolValue]),
            @"antiEdit": @([pr[@"antiEdit"] boolValue]),
        }];
    }
    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] compare:b[@"name"]];
    }];
    self.peerEntries = list;
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.chatMode == MxChatProtectionModeOff ? 2 : 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return MxPTxt(@"Что сохранять", @"What to save");
    if (section == 1) return MxPTxt(@"В каких чатах", @"Which chats");
    return self.chatMode == MxChatProtectionModeSelected ? MxPTxt(@"Выбранные чаты", @"Selected chats")
        : MxPTxt(@"Правила для отдельных чатов", @"Custom chat rules");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        NSDictionary *rule = MxProtectionGetAccountRule(self.accountId);
        if (!mxProtAccountFlag(rule, NO) && !mxProtAccountFlag(rule, YES))
            return MxPTxt(@"Защита этого аккаунта выключена. Включите хотя бы одну функцию. Старая история сохранится.", @"Protection is off for this account. Turn on at least one feature. Existing history is kept.");
        if (!mxProtGlobalFlag(NO) || !mxProtGlobalFlag(YES))
            return MxPTxt(@"Если функция выключена в общих настройках Mx, включите её там. Настройки чата не могут включить её за вас.", @"Enable the feature in the main Mx settings first. A chat rule cannot turn it on.");
        return MxPTxt(@"Выбор действует только для этого аккаунта. Чтобы остановить сохранение, выключите обе функции.", @"These settings apply only to this account. Turn both off to stop saving.");
    }
    if (section == 2)
        return MxPTxt(@"Переключатели действуют только для функций, включённых выше. Смахните название чата влево, чтобы убрать правило.", @"Only features enabled above can be saved. Swipe left on a chat name to remove its rule.");
    switch (self.chatMode) {
        case MxChatProtectionModeSelected:
            return self.peerEntries.count
              ? MxPTxt(@"Защита работает только в чатах из списка ниже.", @"Only the chats listed below are protected.")
              : MxPTxt(@"Пока ничего не сохраняется. Нажмите «Добавить чат» и выберите собеседника или группу.", @"Nothing is saved yet. Tap Add Chat and choose a person or group.");
        case MxChatProtectionModeAllExcept:
            return MxPTxt(@"В новых исключениях обе функции выключены. Для уже добавленных чатов действуют переключатели ниже.", @"New exceptions start with both features off. Existing chats keep the switches shown below.");
        case MxChatProtectionModeOff:
            return MxPTxt(@"Сохранение приостановлено во всех чатах этого аккаунта. Список чатов и история останутся.", @"Saving is paused in every chat on this account. Your chat list and history are kept.");
        default:
            return MxPTxt(@"Защита действует во всех чатах с учётом правил ниже. Чтобы защитить только один диалог, выберите «Только выбранные чаты».", @"All chats are covered unless overridden below. For just one conversation, choose Selected chats only.");
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 2;
    if (section == 1) return 4;
    return 1 + (NSInteger)self.peerEntries.count * 2;
}

- (void)accountSwitchChanged:(UISwitch *)sw {
    NSDictionary *rule = MxProtectionGetAccountRule(self.accountId);
    BOOL edit = sw.tag == 1;
    MxProtectionSetAccountFlags(self.accountId, edit ? mxProtAccountFlag(rule, NO) : sw.isOn,
                                edit ? sw.isOn : mxProtAccountFlag(rule, YES));
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        BOOL edit = indexPath.row == 1;
        NSString *label = edit ? MxPTxt(@"История правок", @"Edit history") : MxPTxt(@"Удалённые сообщения", @"Deleted messages");
        NSString *detail = edit ? MxPTxt(@"Сохраняет предыдущие версии текста в журнале.", @"Keeps earlier versions of the text in the log.")
                                : MxPTxt(@"Сохраняет в журнале текст, который Mx успел получить до удаления.", @"Keeps text that Mx received before deletion.");
        if (!mxProtGlobalFlag(edit)) detail = [detail stringByAppendingString:MxPTxt(@" Сейчас выключено в общих настройках.", @" Currently off in general settings.")];
        UITableViewCell *cell = mxProtCell(tableView, @"accountFeature", label, detail);
        UISwitch *sw = [[UISwitch alloc] init];
        sw.tag = indexPath.row;
        sw.on = mxProtAccountFlag(MxProtectionGetAccountRule(self.accountId), edit);
        sw.accessibilityLabel = label;
        sw.accessibilityHint = detail;
        [sw addTarget:self action:@selector(accountSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 1) {
        MxChatProtectionMode m = (MxChatProtectionMode)indexPath.row;
        UITableViewCell *cell = mxProtCell(tableView, @"chatMode", mxProtChatModeLabel(m), nil);
        cell.accessoryType = self.chatMode == m ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        return cell;
    }

    if (indexPath.row == 0) {
        UITableViewCell *addCell = [tableView dequeueReusableCellWithIdentifier:@"addChat"];
        if (!addCell) addCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"addChat"];
        addCell.imageView.image = [UIImage systemImageNamed:@"plus.circle.fill"];
        addCell.imageView.tintColor = [UIColor systemBlueColor];
        addCell.textLabel.text = MxPTxt(@"Добавить чат", @"Add Chat");
        addCell.textLabel.textColor = [UIColor systemBlueColor];
        return addCell;
    }

    NSInteger offset = indexPath.row - 1;
    NSInteger pIdx = offset / 2;
    BOOL isEditRow = (offset % 2 == 1);
    NSDictionary *entry = self.peerEntries[pIdx];
    int64_t pid = [entry[@"peerId"] longLongValue];

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"peerToggle"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"peerToggle"];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.numberOfLines = 0;
    if (!isEditRow) {
        NSString *ns = entry[@"ns"] ?: @"user";
        NSString *ptype = [ns isEqualToString:@"channel"] ? @"channel" : ([ns isEqualToString:@"group"] ? @"group" : @"private");
        cell.textLabel.text = entry[@"name"];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", mxProtPeerTypeLabel(ptype), MxPTxt(@"Удалённые сообщения", @"Deleted messages")];
    } else {
        cell.textLabel.text = MxPTxt(@"История правок", @"Edit history");
        cell.detailTextLabel.text = nil;
    }
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];

    UISwitch *sw = [[UISwitch alloc] init];
    sw.accessibilityLabel = [NSString stringWithFormat:@"%@ · %@", entry[@"name"], isEditRow ? MxPTxt(@"Правки", @"Edits") : MxPTxt(@"Удаления", @"Deletions")];
    sw.on = isEditRow ? [entry[@"antiEdit"] boolValue] : [entry[@"antiDelete"] boolValue];
    objc_setAssociatedObject(sw, kMxProtPeerIdKey, @(pid), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(sw, kMxProtKindKey, isEditRow ? @"edit" : @"delete", OBJC_ASSOCIATION_COPY_NONATOMIC);
    [sw addTarget:self action:@selector(peerSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw;
    return cell;
}

- (void)peerSwitchChanged:(UISwitch *)sw {
    int64_t pid = [objc_getAssociatedObject(sw, kMxProtPeerIdKey) longLongValue];
    NSString *kind = objc_getAssociatedObject(sw, kMxProtKindKey);
    NSDictionary *cur = MxProtectionGetPeerRule(self.accountId, pid) ?: @{@"antiDelete": @YES, @"antiEdit": @YES};
    BOOL del = [cur[@"antiDelete"] boolValue];
    BOOL edit = [cur[@"antiEdit"] boolValue];
    if ([kind isEqualToString:@"edit"]) edit = sw.isOn;
    else del = sw.isOn;
    MxProtectionSetPeerRule(self.accountId, pid, del, edit);
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return (indexPath.section == 2 && indexPath.row > 0 && ((indexPath.row - 1) % 2 == 0));
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete && indexPath.section == 2 && indexPath.row > 0) {
        NSInteger pIdx = (indexPath.row - 1) / 2;
        if (pIdx >= 0 && pIdx < (NSInteger)self.peerEntries.count) {
            int64_t pid = [self.peerEntries[pIdx][@"peerId"] longLongValue];
            MxProtectionRemovePeerRule(self.accountId, pid);
        }
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        MxProtectionSetAccountChatMode(self.accountId, (MxChatProtectionMode)indexPath.row);
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 0) {
        MxChatPickerViewController *picker = [[MxChatPickerViewController alloc] init];
        picker.accountId = self.accountId;
        __weak typeof(self) weakSelf = self;
        picker.onPickPeer = ^(int64_t peerId, NSString *name, NSString *ptype) {
            BOOL defaultOn = weakSelf.chatMode != MxChatProtectionModeAllExcept;
            if (!MxProtectionGetPeerRule(weakSelf.accountId, peerId))
                MxProtectionSetPeerRule(weakSelf.accountId, peerId, defaultOn, defaultOn);
        };
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
        [self presentViewController:nav animated:YES completion:nil];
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
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 6.0;
    }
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
        return MxPTxt(@"Нажмите на имя, чтобы выбрать функции и чаты. Это не переключит аккаунт в Swiftgram. Если аккаунт не появился, откройте в нём чат и вернитесь сюда.",
                      @"Tap a name to choose features and chats without switching accounts in Swiftgram. If an account is missing, open a chat in it and return here.");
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
        UITableViewCell *cell = mxProtCell(tableView, @"protMode", labels[indexPath.row], nil);
        cell.accessoryType = self.mode == indexPath.row ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        return cell;
    }
    if (!self.accountIds.count) {
        UITableViewCell *empty = mxProtCell(tableView, @"empty", MxPTxt(@"Аккаунты пока не найдены", @"No accounts found yet"), nil);
        empty.selectionStyle = UITableViewCellSelectionStyleNone;
        return empty;
    }
    int64_t aid = self.accountIds[indexPath.row].longLongValue;
    BOOL current = aid == [TLParser confirmedActiveAccountId];
    NSString *name = mxProtDisplayNameForAccount(aid);
    if (current) name = [name stringByAppendingString:MxPTxt(@" · Текущий", @" · Current")];
    UITableViewCell *cell = mxProtCell(tableView, @"account", name, mxProtSummary(MxProtectionGetAccountRule(aid)));
    cell.imageView.image = [UIImage systemImageNamed:current ? @"person.crop.circle.fill" : @"person.crop.circle"];
    cell.imageView.tintColor = current ? self.view.tintColor : UIColor.secondaryLabelColor;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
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
