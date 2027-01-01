#import "MxProfileTrackingViewController.h"
#import "MxDesignSystem.h"
#import "Headers.h"
#import "../Headers.h"
#import "../Constants.h"

static inline BOOL mxProfIsRu(void) {
    NSString *lang = [[NSUserDefaults standardUserDefaults] stringForKey:@"MxLanguage"];
    if (!lang.length) lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    return [[lang lowercaseString] hasPrefix:@"ru"];
}
#define MxPrTxt(ru, en) (mxProfIsRu() ? (ru) : (en))

static NSString *mxProfModeTitle(NSInteger mode) {
    switch (mode) {
        case 1: return MxPrTxt(@"Только контакты", @"Contacts only");
        case 2: return MxPrTxt(@"Выбранные пользователи", @"Selected users");
        case 3: return MxPrTxt(@"Выключено", @"Off");
        default: return MxPrTxt(@"Все пользователи", @"All users");
    }
}

static NSString *mxProfModeSubtitle(NSInteger mode) {
    switch (mode) {
        case 1: return MxPrTxt(@"Сохранять изменения только тех, кто есть в списке контактов.", @"Track changes only for users in your contacts.");
        case 2: return MxPrTxt(@"Сохранять изменения только для добавленных пользователей.", @"Track changes only for users added below.");
        case 3: return MxPrTxt(@"Новые изменения профилей не сохраняются. Старая история остаётся.", @"Pause tracking. Previously saved history is kept.");
        default: return MxPrTxt(@"Сохранять изменения имени, @username и фото всех полных профилей.", @"Track name, @username, and photo changes for full profiles.");
    }
}

// MARK: - User Picker (local cached peers only, zero network calls)

@interface MxProfileUserPickerViewController ()
@property (nonatomic, strong) NSArray<NSDictionary *> *allUsers;
@property (nonatomic, strong) NSArray<NSDictionary *> *filteredUsers;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, assign) uint64_t accountStateVersion;
@property (nonatomic, assign) BOOL accountInvalidated;
@end

@implementation MxProfileUserPickerViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxPrTxt(@"Добавить пользователя", @"Add User");
    self.accountStateVersion = [TLParser accountStateVersion];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(mxAccountDidChange:)
                                                 name:@"MxAccountDidChange" object:nil];
    NSArray<NSDictionary *> *peers = [TLParser cachedPeersListForAccountId:self.accountId] ?: @[];
    NSMutableArray<NSDictionary *> *users = [NSMutableArray array];
    for (NSDictionary *p in peers) {
        if ([p[@"peerId"] longLongValue] > 0) {
            [users addObject:p];
        }
    }
    self.allUsers = users;
    self.filteredUsers = users;

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = MxPrTxt(@"Поиск по имени, @username или ID…", @"Search name, @username, or ID…");
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;

    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60.0;
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"profPickRow"];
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
    self.onPickUser = nil;
    self.allUsers = @[];
    self.filteredUsers = @[];
    self.searchController.searchBar.text = @"";
    [self.tableView reloadData];
    [self.navigationController dismissViewControllerAnimated:NO completion:nil];
}

- (void)mxCancel {
    self.accountInvalidated = YES;
    self.onPickUser = nil;
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *q = [[(searchController.searchBar.text ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (!q.length) {
        self.filteredUsers = self.allUsers;
    } else {
        NSMutableArray *res = [NSMutableArray array];
        for (NSDictionary *u in self.allUsers) {
            NSString *n = [u[@"name"] ?: @"" lowercaseString];
            NSString *un = [u[@"username"] ?: @"" lowercaseString];
            NSString *idStr = [NSString stringWithFormat:@"%lld", [u[@"peerId"] longLongValue]];
            if ([n containsString:q] || [un containsString:q] || [idStr containsString:q]) {
                [res addObject:u];
            }
        }
        self.filteredUsers = res;
    }
    [self.tableView reloadData];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return [MxLocalization localizedStringForKey:@"MX82_PROFILE_USER_SOURCE"];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return [MxLocalization localizedStringForKey:@"MX82_PROFILE_USER_SOURCE_DETAIL"];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)MAX(1, self.filteredUsers.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.filteredUsers.count == 0) {
        UITableViewCell *empty = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        empty.textLabel.text = MxPrTxt(@"Нет доступных локальных пользователей. Откройте чат или список контактов в Swiftgram.",
                                       @"No cached users yet. Open a chat or contacts list in Swiftgram first.");
        empty.backgroundColor = [MXSettingsStyle cardBackgroundColor];
        empty.textLabel.numberOfLines = 0;
        empty.textLabel.textColor = [UIColor secondaryLabelColor];
        empty.selectionStyle = UITableViewCellSelectionStyleNone;
        return empty;
    }
    MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"profPickRow" forIndexPath:indexPath];
    NSDictionary *u = self.filteredUsers[indexPath.row];
    int64_t uid = [u[@"peerId"] longLongValue];
    [cell configureIconSymbol:nil color:nil size:34.0 cornerRadius:17.0 symbolSize:14.0];
    cell.iconSlotWidth.constant = 34.0;
    cell.iconView.layer.cornerRadius = 17.0;
    cell.iconView.hidden = NO;
    cell.iconView.clipsToBounds = YES;
    cell.iconView.contentMode = UIViewContentModeScaleAspectFill;
    cell.iconView.image = mxJournalAvatar([TLParser cachedSettingsAvatarForId:uid accountId:self.accountId], u[@"name"], uid);
    cell.titleLabel.text = u[@"name"] ?: @"?";
    cell.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
    NSString *uname = u[@"username"];
    cell.subtitleLabel.text = ([uname isKindOfClass:[NSString class]] && uname.length > 0)
        ? [NSString stringWithFormat:@"@%@ · ID %lld", uname, uid]
        : [NSString stringWithFormat:@"ID %lld", uid];
    cell.subtitleLabel.hidden = NO;
    [cell hideAllAccessories];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.accountInvalidated || self.accountId <= 0 ||
        self.accountId != [TLParser confirmedActiveAccountId] ||
        self.accountStateVersion != [TLParser accountStateVersion] ||
        indexPath.row >= (NSInteger)self.filteredUsers.count) return;
    int64_t uid = [self.filteredUsers[indexPath.row][@"peerId"] longLongValue];
    if (uid <= 0) return;
    if (self.onPickUser) self.onPickUser(uid);
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

// MARK: - Profile Tracking Settings

@interface MxProfileTrackingViewController ()
@property (nonatomic, assign) int64_t activeAccountId;
@property (nonatomic, assign) NSInteger trackingMode;
@property (nonatomic, strong) NSArray<NSNumber *> *selectedUsers;
@property (nonatomic, assign) NSUInteger logCount;
@end

@implementation MxProfileTrackingViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxPrTxt(@"Отслеживание профилей", @"Profile Tracking");
    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60.0;
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"profRow"];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadState)
                                                 name:@"MxAccountDidChange"
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadState)
                                                 name:@"MxProfileTrackingDidChange"
                                               object:nil];
    [self reloadState];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)reloadState {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf reloadState]; });
        return;
    }
    self.activeAccountId = [TLParser confirmedActiveAccountId];
    if (self.activeAccountId > 0) {
        self.trackingMode = [TLParser profileTrackingModeForAccountId:self.activeAccountId];
        self.selectedUsers = [TLParser profileSelectedUsersForAccountId:self.activeAccountId] ?: @[];
        self.logCount = [TLParser profileChangesForAccountId:self.activeAccountId].count;
    } else {
        self.trackingMode = 3;
        self.selectedUsers = @[];
        self.logCount = 0;
    }
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (self.activeAccountId <= 0) return 1;
    return (self.trackingMode == 2) ? 3 : 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (self.activeAccountId <= 0) return MxPrTxt(@"Аккаунт не подтверждён", @"Account pending");
    if (section == 0) return MxPrTxt(@"Режим отслеживания", @"Tracking Mode");
    if (self.trackingMode == 2 && section == 1) {
        return [NSString stringWithFormat:MxPrTxt(@"Выбранные пользователи (%lu)", @"Selected users (%lu)"),
                (unsigned long)self.selectedUsers.count];
    }
    return MxPrTxt(@"Журнал", @"Journal");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.activeAccountId <= 0) {
        return MxPrTxt(@"Дождитесь определения активного аккаунта в Swiftgram.",
                       @"Wait until the active Swiftgram account is confirmed.");
    }
    if (section == 0) {
        return MxPrTxt(@"Настройки и списки пользователей хранятся отдельно для каждого аккаунта.",
                       @"Settings and user lists are isolated per account.");
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.activeAccountId <= 0) return 0;
    if (section == 0) return 4;
    if (self.trackingMode == 2 && section == 1) {
        return 1 + (NSInteger)MAX(1, self.selectedUsers.count);
    }
    return 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"profRow" forIndexPath:indexPath];
        NSInteger m = indexPath.row;
        NSString *sym = m == 0 ? @"person.2.fill" : m == 1 ? @"person.crop.circle.fill" : m == 2 ? @"star.fill" : @"pause.circle.fill";
        UIColor *col = m == 0 ? UIColor.systemTealColor : m == 1 ? UIColor.systemGreenColor : m == 2 ? UIColor.systemOrangeColor : UIColor.systemGrayColor;
        [cell configureIconSymbol:sym color:col size:26.0 cornerRadius:6.5 symbolSize:14.0];
        cell.titleLabel.text = mxProfModeTitle(m);
        cell.titleLabel.textColor = UIColor.labelColor;
        cell.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
        cell.subtitleLabel.text = mxProfModeSubtitle(m);
        cell.subtitleLabel.hidden = NO;
        [cell showCheckmarkAccessory:(self.trackingMode == m)];
        return cell;
    }

    if (self.trackingMode == 2 && indexPath.section == 1) {
        if (indexPath.row == 0) {
            MXSettingsRowCell *add = [tableView dequeueReusableCellWithIdentifier:@"profRow" forIndexPath:indexPath];
            [add configureIconSymbol:@"plus" color:UIColor.systemBlueColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            add.titleLabel.text = MxPrTxt(@"Добавить пользователя", @"Add user");
            add.titleLabel.textColor = UIColor.systemBlueColor;
            add.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
            add.subtitleLabel.hidden = YES;
            [add hideAllAccessories];
            add.selectionStyle = UITableViewCellSelectionStyleDefault;
            return add;
        }
        if (self.selectedUsers.count == 0) {
            UITableViewCell *empty = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            empty.backgroundColor = [MXSettingsStyle cardBackgroundColor];
            empty.textLabel.text = MxPrTxt(@"Список пуст — отслеживание не ведётся.", @"List is empty — nothing is tracked.");
            empty.textLabel.numberOfLines = 0;
            empty.textLabel.textColor = [UIColor secondaryLabelColor];
            empty.selectionStyle = UITableViewCellSelectionStyleNone;
            return empty;
        }
        NSNumber *uidNum = self.selectedUsers[indexPath.row - 1];
        NSDictionary *info = [TLParser cachedPeerInfoForId:uidNum accountId:self.activeAccountId];
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"profRow" forIndexPath:indexPath];
        [cell configureIconSymbol:nil color:nil size:34.0 cornerRadius:17.0 symbolSize:14.0];
        cell.iconSlotWidth.constant = 34.0;
        cell.iconView.layer.cornerRadius = 17.0;
        NSString *name = info[@"name"];
        cell.iconView.hidden = NO;
        cell.iconView.clipsToBounds = YES;
        cell.iconView.contentMode = UIViewContentModeScaleAspectFill;
        cell.iconView.image = mxJournalAvatar([TLParser cachedSettingsAvatarForId:uidNum.longLongValue accountId:self.activeAccountId], name, uidNum.longLongValue);
        cell.titleLabel.text = name.length ? name : [NSString stringWithFormat:@"ID %@", uidNum];
        NSString *uname = info[@"username"];
        cell.subtitleLabel.text = (uname.length > 0)
            ? [NSString stringWithFormat:@"@%@ · ID %@", uname, uidNum]
            : [NSString stringWithFormat:@"ID %@", uidNum];
        cell.subtitleLabel.hidden = NO;
        [cell hideAllAccessories];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    MXSettingsRowCell *logCell = [tableView dequeueReusableCellWithIdentifier:@"profRow" forIndexPath:indexPath];
    [logCell configureIconSymbol:@"person.crop.circle.badge.clock" color:UIColor.systemTealColor size:28.0 cornerRadius:7.0 symbolSize:15.0];
    logCell.titleLabel.text = MxPrTxt(@"Журнал изменений профиля", @"Profile Changes Log");
    logCell.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
    logCell.subtitleLabel.text = self.logCount > 0
        ? [NSString stringWithFormat:MxPrTxt(@"Записей (текущий аккаунт): %lu", @"Entries (current account): %lu"), (unsigned long)self.logCount]
        : MxPrTxt(@"Записей пока нет", @"No entries yet");
    logCell.subtitleLabel.hidden = NO;
    [logCell showLinkAccessoryWithText:(self.logCount > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)self.logCount] : nil)
                              expanded:NO
                           showChevron:YES];
    return logCell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return (self.trackingMode == 2 && indexPath.section == 1 && indexPath.row > 0 && self.selectedUsers.count > 0);
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete &&
        self.activeAccountId > 0 && self.activeAccountId == [TLParser confirmedActiveAccountId] &&
        self.trackingMode == 2 &&
        indexPath.section == 1 &&
        indexPath.row > 0 &&
        indexPath.row - 1 < (NSInteger)self.selectedUsers.count) {
        int64_t uid = self.selectedUsers[indexPath.row - 1].longLongValue;
        [TLParser removeProfileSelectedUser:uid forAccountId:self.activeAccountId];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.activeAccountId <= 0 || self.activeAccountId != [TLParser confirmedActiveAccountId]) return;

    if (indexPath.section == 0) {
        [TLParser setProfileTrackingMode:indexPath.row forAccountId:self.activeAccountId];
        return;
    }

    if (self.trackingMode == 2 && indexPath.section == 1) {
        if (indexPath.row == 0) {
            MxProfileUserPickerViewController *picker = [[MxProfileUserPickerViewController alloc] init];
            picker.accountId = self.activeAccountId;
            int64_t acc = self.activeAccountId;
            uint64_t version = [TLParser accountStateVersion];
            __weak typeof(self) weakSelf = self;
            picker.onPickUser = ^(int64_t userId) {
                MxProfileTrackingViewController *owner = weakSelf;
                if (!owner || owner.activeAccountId != acc || acc != [TLParser confirmedActiveAccountId] ||
                    version != [TLParser accountStateVersion]) return;
                [TLParser addProfileSelectedUser:userId forAccountId:acc];
            };
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
            mxProtectMenuController(nav);
            [self presentViewController:nav animated:YES completion:nil];
        }
        return;
    }

    if (self.onOpenProfileLog) {
        self.onOpenProfileLog();
    }
}

@end
