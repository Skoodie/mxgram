#import "MxMessageProtectionViewController.h"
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

static NSString *mxProtDisplayNameForAccount(int64_t accountId, NSUInteger fallbackIndex) {
    NSDictionary *info = [TLParser cachedPeerInfoForId:@(accountId)];
    NSString *name = info[@"name"];
    if ([name isKindOfClass:[NSString class]] && name.length > 0) {
        return name;
    }
    return [NSString stringWithFormat:MxPTxt(@"Аккаунт %lu", @"Account %lu"), (unsigned long)(fallbackIndex + 1)];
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

static const void *kMxProtAccIdKey = &kMxProtAccIdKey;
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
    return (self.chatMode == MxChatProtectionModeSelected || self.chatMode == MxChatProtectionModeAllExcept) ? 2 : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return MxPTxt(@"Режим защиты чатов", @"Chat Protection Mode");
    return (self.chatMode == MxChatProtectionModeSelected)
        ? MxPTxt(@"Выбранные чаты", @"Selected Chats")
        : MxPTxt(@"Исключения чатов", @"Excluded Chats");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return MxPTxt(@"Выбранные чаты хранятся отдельно для каждого аккаунта по ключу (accountId, namespace, peerId).",
                      @"Chat rules are isolated per account by (accountId, namespace, peerId).");
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 4;
    return 1 + (NSInteger)self.peerEntries.count * 2;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"chatMode"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"chatMode"];
        MxChatProtectionMode m = (MxChatProtectionMode)indexPath.row;
        cell.textLabel.text = mxProtChatModeLabel(m);
        cell.accessoryType = (self.chatMode == m) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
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
    if (!isEditRow) {
        NSString *ns = entry[@"ns"] ?: @"user";
        NSString *ptype = [ns isEqualToString:@"channel"] ? @"channel" : ([ns isEqualToString:@"group"] ? @"group" : @"private");
        cell.textLabel.text = entry[@"name"];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", mxProtPeerTypeLabel(ptype), MxPTxt(@"Антиудаление", @"Anti-Delete")];
    } else {
        cell.textLabel.text = [NSString stringWithFormat:@"    %@", MxPTxt(@"Антиредактирование", @"Anti-Edit")];
        cell.detailTextLabel.text = nil;
    }
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];

    UISwitch *sw = [[UISwitch alloc] init];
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
    return (indexPath.section == 1 && indexPath.row > 0 && ((indexPath.row - 1) % 2 == 0));
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete && indexPath.section == 1 && indexPath.row > 0) {
        NSInteger pIdx = (indexPath.row - 1) / 2;
        if (pIdx >= 0 && pIdx < (NSInteger)self.peerEntries.count) {
            int64_t pid = [self.peerEntries[pIdx][@"peerId"] longLongValue];
            MxProtectionRemovePeerRule(self.accountId, pid);
        }
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        MxProtectionSetAccountChatMode(self.accountId, (MxChatProtectionMode)indexPath.row);
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 0) {
        MxChatPickerViewController *picker = [[MxChatPickerViewController alloc] init];
        picker.accountId = self.accountId;
        __weak typeof(self) weakSelf = self;
        picker.onPickPeer = ^(int64_t peerId, NSString *name, NSString *ptype) {
            BOOL defaultOn = (weakSelf.chatMode == MxChatProtectionModeSelected);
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
    self.accountIds = MxProtectionKnownAccountIds() ?: @[];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (self.mode == MxAccountProtectionModeOff) ? 1 : (1 + (NSInteger)self.accountIds.count);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return MxPTxt(@"Режим защиты", @"Protection Mode");
    int64_t aid = self.accountIds[section - 1].longLongValue;
    return mxProtDisplayNameForAccount(aid, (NSUInteger)(section - 1));
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        if (self.mode == MxAccountProtectionModeSelected) {
            return MxPTxt(@"В режиме выбранных аккаунтов новые аккаунты по умолчанию выключены.",
                          @"In selected mode, newly added accounts default to off.");
        }
        if (self.mode == MxAccountProtectionModeOff) {
            return MxPTxt(@"Антиудаление и антиредактирование отключены. Ранее сохранённая история не удаляется.",
                          @"Anti-Delete and Anti-Edit are paused. Previously saved history is kept.");
        }
        return MxPTxt(@"Защита работает для всех аккаунтов согласно глобальным переключателям. Отключённая функция не сохраняет новые записи и не удаляет старую историю.",
                      @"Protection applies to all accounts. Disabled features stop saving new entries without deleting existing history.");
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 3;
    return (self.mode == MxAccountProtectionModeSelected) ? 3 : 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"protMode"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"protMode"];
        MxAccountProtectionMode m = (MxAccountProtectionMode)indexPath.row;
        if (m == MxAccountProtectionModeAll) cell.textLabel.text = MxPTxt(@"Все аккаунты", @"All accounts");
        else if (m == MxAccountProtectionModeSelected) cell.textLabel.text = MxPTxt(@"Только выбранные аккаунты", @"Selected accounts only");
        else cell.textLabel.text = MxPTxt(@"Выключено", @"Off");
        cell.accessoryType = (self.mode == m) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        return cell;
    }

    int64_t aid = self.accountIds[indexPath.section - 1].longLongValue;
    NSDictionary *rule = MxProtectionGetAccountRule(aid);
    BOOL isSelectedMode = (self.mode == MxAccountProtectionModeSelected);

    if (isSelectedMode && indexPath.row < 2) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"accSwitch"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"accSwitch"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        BOOL isEdit = (indexPath.row == 1);
        cell.textLabel.text = isEdit ? MxPTxt(@"Антиредактирование", @"Anti-Edit") : MxPTxt(@"Антиудаление", @"Anti-Delete");
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = isEdit ? [rule[@"antiEdit"] boolValue] : [rule[@"antiDelete"] boolValue];
        objc_setAssociatedObject(sw, kMxProtAccIdKey, @(aid), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(sw, kMxProtKindKey, isEdit ? @"edit" : @"delete", OBJC_ASSOCIATION_COPY_NONATOMIC);
        [sw addTarget:self action:@selector(accountSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        return cell;
    }

    UITableViewCell *chatCell = [tableView dequeueReusableCellWithIdentifier:@"accChats"];
    if (!chatCell) chatCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"accChats"];
    chatCell.textLabel.text = MxPTxt(@"Выбор чатов", @"Chat Selection");
    MxChatProtectionMode cm = (MxChatProtectionMode)[rule[@"chatMode"] integerValue];
    NSUInteger peerCount = [rule[@"peers"] isKindOfClass:[NSDictionary class]] ? [rule[@"peers"] count] : 0;
    chatCell.detailTextLabel.text = peerCount > 0
        ? [NSString stringWithFormat:@"%@ (%lu)", mxProtChatModeLabel(cm), (unsigned long)peerCount]
        : mxProtChatModeLabel(cm);
    chatCell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    chatCell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return chatCell;
}

- (void)accountSwitchChanged:(UISwitch *)sw {
    int64_t aid = [objc_getAssociatedObject(sw, kMxProtAccIdKey) longLongValue];
    NSString *kind = objc_getAssociatedObject(sw, kMxProtKindKey);
    NSDictionary *cur = MxProtectionGetAccountRule(aid);
    BOOL del = [cur[@"antiDelete"] boolValue];
    BOOL edit = [cur[@"antiEdit"] boolValue];
    if ([kind isEqualToString:@"edit"]) edit = sw.isOn;
    else del = sw.isOn;
    MxProtectionSetAccountFlags(aid, del, edit);
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        MxProtectionSetMode((MxAccountProtectionMode)indexPath.row);
        return;
    }
    int64_t aid = self.accountIds[indexPath.section - 1].longLongValue;
    MxAccountChatProtectionViewController *vc = [[MxAccountChatProtectionViewController alloc] init];
    vc.accountId = aid;
    vc.accountDisplayName = mxProtDisplayNameForAccount(aid, (NSUInteger)(indexPath.section - 1));
    [self.navigationController pushViewController:vc animated:YES];
}

@end
