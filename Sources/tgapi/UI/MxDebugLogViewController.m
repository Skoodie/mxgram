#import "MxDebugLogViewController.h"
#import "MxDesignSystem.h"
#import "Headers.h"
#import "../Logger/Logger.h"

static inline BOOL mxLogIsRu(void) {
    return [MxEffectiveLanguageCode() isEqualToString:@"ru"];
}
#define MxLTxt(ru, en) (mxLogIsRu() ? (ru) : (en))

static NSArray<NSNumber *> *mxAllCategoryBits(void) {
    return @[
        @(MxLogCatCore), @(MxLogCatHooks), @(MxLogCatAntiEdit), @(MxLogCatAntiDelete),
        @(MxLogCatGhost), @(MxLogCatReadOnReply), @(MxLogCatMedia), @(MxLogCatDownload),
        @(MxLogCatLocation), @(MxLogCatSettings), @(MxLogCatUI), @(MxLogCatStorage),
        @(MxLogCatNotifications), @(MxLogCatPerformance), @(MxLogCatFilePicker),
        @(MxLogCatTLParser), @(MxLogCatNSE), @(MxLogCatChatUI),
    ];
}

static uint32_t mxAllCategoryMask(void) {
    uint32_t mask = 0;
    for (NSNumber *bit in mxAllCategoryBits()) mask |= bit.unsignedIntValue;
    return mask;
}

// MARK: - Module Filter Picker

@interface MxLogModulesViewController : UITableViewController
@end

@implementation MxLogModulesViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxLTxt(@"Модули", @"Modules");
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:MxLTxt(@"Все", @"All")
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(toggleAllTapped)];
}

- (void)toggleAllTapped {
    uint32_t cur = MxDebugLogGetCategoryMask();
    uint32_t all = mxAllCategoryMask();
    MxDebugLogSetCategoryMask((cur & all) == all ? 0u : all);
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)mxAllCategoryBits().count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"modCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"modCell"];
    }
    uint32_t bit = [mxAllCategoryBits()[indexPath.row] unsignedIntValue];
    cell.textLabel.text = MxDebugLogCategoryName(bit);
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:14.0 weight:UIFontWeightMedium];
    cell.accessoryType = (MxDebugLogGetCategoryMask() & bit) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    uint32_t bit = [mxAllCategoryBits()[indexPath.row] unsignedIntValue];
    uint32_t cur = MxDebugLogGetCategoryMask();
    MxDebugLogSetCategoryMask(cur ^ bit);
    [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
}

@end

// MARK: - Preview & Share Screen

@interface MxReportPreviewViewController : UIViewController
@property (nonatomic, copy) NSString *reportText;
@property (nonatomic, copy) NSString *suggestedFileName;
@property (nonatomic, strong) UITextView *textView;
@end

@implementation MxReportPreviewViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    UIBarButtonItem *shareItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                             target:self
                             action:@selector(shareTapped)];
    UIBarButtonItem *copyItem = [[UIBarButtonItem alloc]
        initWithTitle:MxLTxt(@"Копировать", @"Copy")
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(copyTapped)];
    self.navigationItem.rightBarButtonItems = @[shareItem, copyItem];

    self.textView = [[UITextView alloc] initWithFrame:self.view.bounds];
    self.textView.translatesAutoresizingMaskIntoConstraints = NO;
    self.textView.editable = NO;
    self.textView.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    self.textView.text = self.reportText ?: @"";
    self.textView.alwaysBounceVertical = YES;
    [self.view addSubview:self.textView];

    [NSLayoutConstraint activateConstraints:@[
        [self.textView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.textView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
        [self.textView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],
        [self.textView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (void)copyTapped {
    UIPasteboard.generalPasteboard.string = self.reportText ?: @"";
    MxShowToast(MxLTxt(@"Скопировано", @"Copied"));
}

- (void)shareTapped {
    NSString *name = self.suggestedFileName.length ? self.suggestedFileName : @"mxgram-diagnostic.txt";
    NSURL *tmpURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
    NSData *data = [(self.reportText ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    if (![data writeToURL:tmpURL atomically:YES]) {
        MxShowToast(MxLTxt(@"Не удалось подготовить файл", @"Failed to prepare file"));
        return;
    }
    UIActivityViewController *vc = [[UIActivityViewController alloc] initWithActivityItems:@[tmpURL] applicationActivities:nil];
    vc.completionWithItemsHandler = ^(UIActivityType activityType, BOOL completed, NSArray *returnedItems, NSError *activityError) {
        [[NSFileManager defaultManager] removeItemAtURL:tmpURL error:nil];
    };
    if (vc.popoverPresentationController) {
        vc.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItems.firstObject;
    }
    mxProtectMenuController(vc);
    [self presentViewController:vc animated:YES completion:nil];
}

@end

// MARK: - Main Debug Log Screen

typedef NS_ENUM(NSInteger, MxDebugSection) {
    MxDbgSecTestRec = 0,
    MxDbgSecControl = 1,
    MxDbgSecStats   = 2,
    MxDbgSecActions = 3,
    MxDbgSecLogs    = 4,
};

@interface MxDebugLogViewController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UISegmentedControl *filterSegment;
@property (nonatomic, assign) BOOL isPaused;
@property (nonatomic, assign) NSInteger filterMode; // 0 = all, 1 = errors, 2 = warnings+errors
@property (nonatomic, copy) NSString *searchText;
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, id> *> *displayedEntries;
@property (nonatomic, strong) NSDictionary<NSString *, id> *cachedStats;
@end

@implementation MxDebugLogViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxLTxt(@"Журнал отладки", @"Debug Log");
    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.displayedEntries = @[];
    self.searchText = @"";

    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 6.0;
    }
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 44.0;
    [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"dbgRow"];
    [self.view addSubview:self.tableView];

    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width ?: 375.0, 92.0)];
    self.searchBar = [[UISearchBar alloc] init];
    self.searchBar.translatesAutoresizingMaskIntoConstraints = NO;
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.placeholder = MxLTxt(@"Поиск по журналу…", @"Search log…");
    self.searchBar.delegate = self;
    [header addSubview:self.searchBar];

    self.filterSegment = [[UISegmentedControl alloc] initWithItems:@[
        MxLTxt(@"Все", @"All"),
        MxLTxt(@"Ошибки", @"Errors"),
        MxLTxt(@"Предупр.", @"Warnings"),
    ]];
    self.filterSegment.translatesAutoresizingMaskIntoConstraints = NO;
    self.filterSegment.selectedSegmentIndex = 0;
    [self.filterSegment addTarget:self action:@selector(filterChanged:) forControlEvents:UIControlEventValueChanged];
    [header addSubview:self.filterSegment];

    [NSLayoutConstraint activateConstraints:@[
        [self.searchBar.topAnchor constraintEqualToAnchor:header.topAnchor constant:4],
        [self.searchBar.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:8],
        [self.searchBar.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-8],
        [self.searchBar.heightAnchor constraintEqualToConstant:40],
        [self.filterSegment.topAnchor constraintEqualToAnchor:self.searchBar.bottomAnchor constant:4],
        [self.filterSegment.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [self.filterSegment.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [self.filterSegment.heightAnchor constraintEqualToConstant:32],
    ]];
    self.tableView.tableHeaderView = header;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleLogDidUpdate)
                                                 name:@"MxDebugLogDidUpdate"
                                               object:nil];
    [self reloadDataFromLogger];
    MX_LOG_DEBUG(MxLogCatUI, "Debug Log screen opened");
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    MxDebugLogSetViewerActive(YES);
    [self reloadDataFromLogger];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    MxDebugLogSetViewerActive(NO);
}

- (void)dealloc {
    MxDebugLogSetViewerActive(NO);
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)handleLogDidUpdate {
    if (self.isPaused) return;
    [self reloadDataFromLogger];
}

- (void)reloadDataFromLogger {
    self.cachedStats = MxDebugLogGetStats();
    NSArray<NSDictionary<NSString *, id> *> *raw = MxDebugLogRecentEntries();
    NSMutableArray<NSDictionary<NSString *, id> *> *filtered = [NSMutableArray array];
    NSString *q = [self.searchText lowercaseString] ?: @"";
    for (NSInteger i = (NSInteger)raw.count - 1; i >= 0; i--) {
        NSDictionary *entry = raw[i];
        int32_t lvl = [entry[@"level"] intValue];
        if (self.filterMode == 1 && lvl != MxLogLevelError) continue;
        if (self.filterMode == 2 && lvl > MxLogLevelWarning) continue;
        if (q.length > 0) {
            NSString *line = [entry[@"line"] lowercaseString] ?: @"";
            if (![line containsString:q]) continue;
        }
        [filtered addObject:entry];
    }
    self.displayedEntries = filtered;
    [self.tableView reloadData];
}

- (void)filterChanged:(UISegmentedControl *)sender {
    self.filterMode = sender.selectedSegmentIndex;
    [self reloadDataFromLogger];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)text {
    self.searchText = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self reloadDataFromLogger];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar {
    [searchBar setShowsCancelButton:YES animated:YES];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    searchBar.text = @"";
    self.searchText = @"";
    [searchBar setShowsCancelButton:NO animated:YES];
    [searchBar resignFirstResponder];
    [self reloadDataFromLogger];
}

- (void)enabledSwitchChanged:(UISwitch *)sender {
    NSInteger dur = MxDebugLogGetDurationMinutes();
    MxDebugLogSetEnabled(sender.isOn, dur);
    // Do not reload synchronously while the switch animation is in flight.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf reloadDataFromLogger];
    });
}

- (void)pauseSwitchChanged:(UISwitch *)sender {
    self.isPaused = sender.isOn;
    if (!self.isPaused) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf reloadDataFromLogger];
        });
    }
}

- (NSString *)formatBytes:(unsigned long long)bytes {
    if (bytes >= 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
    }
    return [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
}

- (NSString *)lastErrorString {
    int64_t ms = [self.cachedStats[@"lastErrorMs"] longLongValue];
    if (ms <= 0) return MxLTxt(@"Нет", @"None");
    static NSDateFormatter *df = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        df = [[NSDateFormatter alloc] init];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.dateFormat = @"HH:mm:ss.SSS";
    });
    return [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:(double)ms / 1000.0]];
}

- (NSString *)remainingSessionString {
    if (![self.cachedStats[@"enabled"] boolValue]) return MxLTxt(@"Выключено", @"Off");
    NSTimeInterval exp = [self.cachedStats[@"expiresAt"] doubleValue];
    if (exp <= 0) return MxLTxt(@"Активно", @"Active");
    NSTimeInterval rem = MAX(0.0, exp - [[NSDate date] timeIntervalSince1970]);
    NSInteger mins = (NSInteger)ceil(rem / 60.0);
    return [NSString stringWithFormat:MxLTxt(@"~%ld мин осталось", @"~%ld min left"), (long)mins];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
    case MxDbgSecTestRec: return MxLTxt(@"Записать тест", @"Record Test");
    case MxDbgSecControl: return MxLTxt(@"Сессия отладки", @"Debug Session");
    case MxDbgSecStats:   return MxLTxt(@"Статистика", @"Statistics");
    case MxDbgSecActions: return MxLTxt(@"Действия", @"Actions");
    case MxDbgSecLogs:    return MxLTxt(@"События", @"Events");
    default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
    case MxDbgSecTestRec: {
        NSDictionary *st = MxTestRecorderStatus();
        BOOL hasReport = ([st[@"completed"] boolValue] || [st[@"active"] boolValue]) && [st[@"sessionId"] length] > 0;
        return hasReport ? 4 : 3;
    }
    case MxDbgSecControl: return 4;
    case MxDbgSecStats:   return 3;
    case MxDbgSecActions: return 5;
    case MxDbgSecLogs:    return MAX((NSInteger)self.displayedEntries.count, 1);
    default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == MxDbgSecTestRec) {
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"dbgRow" forIndexPath:indexPath];
        NSDictionary *st = MxTestRecorderStatus();
        BOOL active = [st[@"active"] boolValue];
        BOOL completed = [st[@"completed"] boolValue];
        NSInteger evCount = [st[@"eventCount"] integerValue];
        double remSec = [st[@"remainingSeconds"] doubleValue];

        if (indexPath.row == 0) {
            [cell configureIconSymbol:@"list.bullet.rectangle" color:UIColor.systemIndigoColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Сценарий", @"Scenario");
            cell.subtitleLabel.hidden = YES;
            [cell showLinkAccessoryWithText:(st[@"scenarioName"] ?: @"") expanded:NO showChevron:YES];
        } else if (indexPath.row == 1) {
            UIColor *stCol = active ? UIColor.systemGreenColor : (completed ? UIColor.systemBlueColor : UIColor.systemGrayColor);
            [cell configureIconSymbol:(active ? @"record.circle.fill" : @"clock.fill") color:stCol size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = active ? MxLTxt(@"Идёт запись теста", @"Recording active")
                                 : (completed ? MxLTxt(@"Тест завершён", @"Test finished") : MxLTxt(@"Запись выключена", @"Not recording"));
            if (active) {
                NSInteger mins = MAX(1, (NSInteger)ceil(remSec / 60.0));
                cell.subtitleLabel.text = [NSString stringWithFormat:MxLTxt(@"~%ld мин осталось · событий: %ld", @"~%ld min left · events: %ld"), (long)mins, (long)evCount];
            } else if (completed) {
                cell.subtitleLabel.text = [NSString stringWithFormat:MxLTxt(@"Готово к экспорту · событий: %ld", @"Ready to export · events: %ld"), (long)evCount];
            } else {
                cell.subtitleLabel.text = MxLTxt(@"Выберите сценарий и нажмите «Начать тест»", @"Choose a scenario and tap Start Test");
            }
            cell.subtitleLabel.hidden = NO;
            [cell hideAllAccessories];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else if (indexPath.row == 2) {
            [cell configureIconSymbol:(active ? @"stop.circle.fill" : @"play.circle.fill")
                                color:(active ? UIColor.systemRedColor : UIColor.systemGreenColor)
                                 size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = active ? MxLTxt(@"Закончить и экспортировать", @"Finish and Export")
                                          : MxLTxt(@"Начать тест", @"Start Test");
            cell.titleLabel.textColor = active ? UIColor.systemRedColor : UIColor.systemBlueColor;
            cell.subtitleLabel.hidden = YES;
            [cell hideAllAccessories];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            [cell configureIconSymbol:@"square.and.arrow.up.fill" color:UIColor.systemBlueColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Экспорт отчёта теста", @"Export Test Report");
            cell.subtitleLabel.hidden = YES;
            [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
        }
        return cell;
    }

    if (indexPath.section == MxDbgSecControl) {
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"dbgRow" forIndexPath:indexPath];
        if (indexPath.row == 0) {
            BOOL en = [self.cachedStats[@"enabled"] boolValue];
            [cell configureIconSymbol:@"waveform.path.ecg" color:(en ? UIColor.systemGreenColor : UIColor.systemGrayColor) size:28.0 cornerRadius:7.0 symbolSize:15.0];
            cell.titleLabel.text = MxLTxt(@"Включить отладку", @"Enable Debug Logging");
            cell.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold]];
            cell.subtitleLabel.text = [self remainingSessionString];
            cell.subtitleLabel.hidden = NO;
            [cell showToggleAccessory];
            cell.toggleSwitch.on = en;
            [cell.toggleSwitch addTarget:self action:@selector(enabledSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            return cell;
        }
        if (indexPath.row == 1) {
            [cell configureIconSymbol:@"clock.fill" color:UIColor.systemBlueColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Длительность сессии", @"Session Duration");
            [cell showLinkAccessoryWithText:[NSString stringWithFormat:MxLTxt(@"%ld мин", @"%ld min"), (long)MxDebugLogGetDurationMinutes()] expanded:NO showChevron:YES];
        } else if (indexPath.row == 2) {
            int32_t lvl = [self.cachedStats[@"level"] intValue];
            UIColor *col = lvl == MxLogLevelError ? UIColor.systemRedColor : (lvl == MxLogLevelWarning ? UIColor.systemOrangeColor : (lvl == MxLogLevelInfo ? UIColor.systemBlueColor : UIColor.systemPurpleColor));
            [cell configureIconSymbol:@"slider.horizontal.3" color:col size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Уровень детализации", @"Log Level");
            [cell showLinkAccessoryWithText:MxDebugLogLevelName(lvl) expanded:NO showChevron:YES];
        } else {
            uint32_t mask = [self.cachedStats[@"categoryMask"] unsignedIntValue];
            NSInteger enabledCount = 0;
            for (NSNumber *b in mxAllCategoryBits()) {
                if (mask & b.unsignedIntValue) enabledCount++;
            }
            [cell configureIconSymbol:@"square.grid.2x2.fill" color:UIColor.systemIndigoColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Модули", @"Modules");
            [cell showLinkAccessoryWithText:[NSString stringWithFormat:@"%ld / %lu", (long)enabledCount, (unsigned long)mxAllCategoryBits().count] expanded:NO showChevron:YES];
        }
        return cell;
    }

    if (indexPath.section == MxDbgSecStats) {
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"dbgRow" forIndexPath:indexPath];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (indexPath.row == 0) {
            [cell configureIconSymbol:@"internaldrive.fill" color:UIColor.systemTealColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Размер журнала", @"Log Size");
            [cell showValueAccessoryWithText:[NSString stringWithFormat:@"%@ / %@",
                [self formatBytes:[self.cachedStats[@"diskBytes"] unsignedLongLongValue]],
                [self formatBytes:[self.cachedStats[@"maxBytes"] unsignedLongLongValue]]] minWidth:0.0];
        } else if (indexPath.row == 1) {
            [cell configureIconSymbol:@"list.bullet" color:UIColor.systemBlueColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Событий (проп. / спам)", @"Events (drop / spam)");
            [cell showValueAccessoryWithText:[NSString stringWithFormat:@"%lld (%lld / %lld)",
                [self.cachedStats[@"totalEvents"] longLongValue],
                [self.cachedStats[@"droppedOverflow"] longLongValue],
                [self.cachedStats[@"suppressedSpam"] longLongValue]] minWidth:0.0];
        } else {
            NSString *err = [self lastErrorString];
            BOOL hasErr = [self.cachedStats[@"lastErrorMs"] longLongValue] > 0;
            [cell configureIconSymbol:@"exclamationmark.triangle.fill" color:(hasErr ? UIColor.systemRedColor : UIColor.systemGrayColor) size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Последняя ошибка", @"Last Error");
            [cell showValueAccessoryWithText:err minWidth:0.0];
        }
        return cell;
    }

    if (indexPath.section == MxDbgSecActions) {
        MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"dbgRow" forIndexPath:indexPath];
        if (indexPath.row == 3) {
            [cell configureIconSymbol:@"pause.circle.fill" color:UIColor.systemOrangeColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Приостановить обновление", @"Pause Live Updates");
            [cell showToggleAccessory];
            cell.toggleSwitch.on = self.isPaused;
            [cell.toggleSwitch addTarget:self action:@selector(pauseSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            return cell;
        }
        if (indexPath.row == 0) {
            [cell configureIconSymbol:@"doc.text.fill" color:UIColor.systemIndigoColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Создать диагностический отчёт", @"Generate Diagnostic Report");
            [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
        } else if (indexPath.row == 1) {
            [cell configureIconSymbol:@"square.and.arrow.up.fill" color:UIColor.systemBlueColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Экспорт текущей сессии (TXT)", @"Export Current Session (TXT)");
            [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
        } else if (indexPath.row == 2) {
            [cell configureIconSymbol:@"archivebox.fill" color:UIColor.systemTealColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Экспорт всех журналов (TXT)", @"Export All Logs (TXT)");
            [cell showLinkAccessoryWithText:nil expanded:NO showChevron:YES];
        } else {
            [cell configureIconSymbol:@"trash.fill" color:UIColor.systemRedColor size:26.0 cornerRadius:6.5 symbolSize:14.0];
            cell.titleLabel.text = MxLTxt(@"Очистить журнал", @"Clear Log");
            cell.titleLabel.textColor = UIColor.systemRedColor;
            [cell hideAllAccessories];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        }
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"logLineCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"logLineCell"];
    }
    if (self.displayedEntries.count == 0) {
        cell.textLabel.text = MxLTxt(@"Записей пока нет", @"No log entries yet");
        cell.textLabel.font = [UIFont systemFontOfSize:13.0];
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.textLabel.numberOfLines = 1;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *entry = self.displayedEntries[indexPath.row];
    int32_t lvl = [entry[@"level"] intValue];
    cell.textLabel.text = entry[@"line"] ?: @"";
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightRegular];
    cell.textLabel.numberOfLines = 0;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (lvl == MxLogLevelError) cell.textLabel.textColor = [UIColor systemRedColor];
    else if (lvl == MxLogLevelWarning) cell.textLabel.textColor = [UIColor systemOrangeColor];
    else if (lvl == MxLogLevelInfo) cell.textLabel.textColor = [UIColor labelColor];
    else cell.textLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == MxDbgSecTestRec) {
        NSDictionary *st = MxTestRecorderStatus();
        BOOL active = [st[@"active"] boolValue];
        __weak typeof(self) weakSelf = self;
        if (indexPath.row == 0) {
            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:MxLTxt(@"Сценарий теста", @"Test Scenario") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
            for (NSInteger sc = 0; sc <= 3; sc++) {
                [sheet addAction:[UIAlertAction actionWithTitle:MxTestRecorderScenarioName((MxTestScenario)sc)
                                                          style:UIAlertActionStyleDefault
                                                        handler:^(UIAlertAction *a) {
                    MxTestRecorderSetScenario((MxTestScenario)sc);
                    [weakSelf reloadDataFromLogger];
                }]];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:MxLTxt(@"Отмена", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
            if (sheet.popoverPresentationController) {
                sheet.popoverPresentationController.sourceView = tableView;
                sheet.popoverPresentationController.sourceRect = [tableView rectForRowAtIndexPath:indexPath];
            }
            mxProtectMenuController(sheet);
            [self presentViewController:sheet animated:YES completion:nil];
        } else if (indexPath.row == 2) {
            if (active) {
                MxTestRecorderFinish();
                [self reloadDataFromLogger];
                MxReportPreviewViewController *preview = [[MxReportPreviewViewController alloc] init];
                preview.title = MxLTxt(@"Отчёт теста", @"Test Report");
                preview.reportText = MxTestRecorderBuildReport();
                preview.suggestedFileName = [NSString stringWithFormat:@"mxgram-test-%@.txt", st[@"sessionId"] ?: @"report"];
                [self.navigationController pushViewController:preview animated:YES];
            } else {
                UIAlertController *sheet = [UIAlertController alertControllerWithTitle:MxLTxt(@"Длительность теста", @"Test Duration") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
                NSArray<NSNumber *> *durations = @[@5, @15, @30, @60];
                MxTestScenario sc = MxTestRecorderGetScenario();
                for (NSNumber *mins in durations) {
                    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:MxLTxt(@"%ld минут", @"%ld minutes"), (long)mins.integerValue]
                                                              style:UIAlertActionStyleDefault
                                                            handler:^(UIAlertAction *a) {
                        MxTestRecorderStart(sc, mins.integerValue);
                        [weakSelf reloadDataFromLogger];
                    }]];
                }
                [sheet addAction:[UIAlertAction actionWithTitle:MxLTxt(@"Отмена", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
                if (sheet.popoverPresentationController) {
                    sheet.popoverPresentationController.sourceView = tableView;
                    sheet.popoverPresentationController.sourceRect = [tableView rectForRowAtIndexPath:indexPath];
                }
                mxProtectMenuController(sheet);
                [self presentViewController:sheet animated:YES completion:nil];
            }
        } else if (indexPath.row == 3) {
            MxReportPreviewViewController *preview = [[MxReportPreviewViewController alloc] init];
            preview.title = MxLTxt(@"Отчёт теста", @"Test Report");
            preview.reportText = MxTestRecorderBuildReport();
            preview.suggestedFileName = [NSString stringWithFormat:@"mxgram-test-%@.txt", st[@"sessionId"] ?: @"report"];
            [self.navigationController pushViewController:preview animated:YES];
        }
        return;
    }
    if (indexPath.section == MxDbgSecControl) {
        if (indexPath.row == 1) {
            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:MxLTxt(@"Длительность сессии", @"Session Duration") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
            NSArray<NSNumber *> *durations = @[@5, @15, @30, @60];
            __weak typeof(self) weakSelf = self;
            for (NSNumber *mins in durations) {
                [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:MxLTxt(@"%ld минут", @"%ld minutes"), (long)mins.integerValue]
                                                          style:UIAlertActionStyleDefault
                                                        handler:^(UIAlertAction *a) {
                    BOOL wasOn = MxDebugLogIsEnabled();
                    MxDebugLogSetEnabled(wasOn, mins.integerValue);
                    [weakSelf reloadDataFromLogger];
                }]];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:MxLTxt(@"Отмена", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
            if (sheet.popoverPresentationController) {
                sheet.popoverPresentationController.sourceView = tableView;
                sheet.popoverPresentationController.sourceRect = [tableView rectForRowAtIndexPath:indexPath];
            }
            mxProtectMenuController(sheet);
            [self presentViewController:sheet animated:YES completion:nil];
        } else if (indexPath.row == 2) {
            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:MxLTxt(@"Уровень детализации", @"Log Level") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
            __weak typeof(self) weakSelf = self;
            for (int32_t lvl = MxLogLevelError; lvl <= MxLogLevelVerbose; lvl++) {
                [sheet addAction:[UIAlertAction actionWithTitle:MxDebugLogLevelName(lvl)
                                                          style:UIAlertActionStyleDefault
                                                        handler:^(UIAlertAction *a) {
                    MxDebugLogSetLevel(lvl);
                    [weakSelf reloadDataFromLogger];
                }]];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:MxLTxt(@"Отмена", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
            if (sheet.popoverPresentationController) {
                sheet.popoverPresentationController.sourceView = tableView;
                sheet.popoverPresentationController.sourceRect = [tableView rectForRowAtIndexPath:indexPath];
            }
            mxProtectMenuController(sheet);
            [self presentViewController:sheet animated:YES completion:nil];
        } else if (indexPath.row == 3) {
            MxLogModulesViewController *vc = [[MxLogModulesViewController alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        }
        return;
    }

    if (indexPath.section == MxDbgSecActions) {
        if (indexPath.row == 0) {
            MxReportPreviewViewController *vc = [[MxReportPreviewViewController alloc] init];
            vc.title = MxLTxt(@"Диагностический отчёт", @"Diagnostic Report");
            vc.suggestedFileName = @"mxgram-diagnostic-report.txt";
            vc.reportText = MxDebugLogBuildDiagnosticReportForScope(NO);
            [self.navigationController pushViewController:vc animated:YES];
        } else if (indexPath.row == 1) {
            MxReportPreviewViewController *vc = [[MxReportPreviewViewController alloc] init];
            vc.title = MxLTxt(@"Экспорт текущей сессии", @"Export Current Session");
            vc.suggestedFileName = @"mxgram-debug-session.txt";
            NSString *txt = MxDebugLogExportCurrentSessionText();
            vc.reportText = txt.length ? txt : MxLTxt(@"(записей текущей сессии нет)", @"(no entries for current session)");
            [self.navigationController pushViewController:vc animated:YES];
        } else if (indexPath.row == 2) {
            MxReportPreviewViewController *vc = [[MxReportPreviewViewController alloc] init];
            vc.title = MxLTxt(@"Экспорт всех журналов", @"Export All Logs");
            vc.suggestedFileName = @"mxgram-debug-all-logs.txt";
            NSString *txt = MxDebugLogExportAllLogsText();
            vc.reportText = txt.length ? txt : MxLTxt(@"(журнал пуст)", @"(log is empty)");
            [self.navigationController pushViewController:vc animated:YES];
        } else if (indexPath.row == 4) {
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:MxLTxt(@"Очистить журнал отладки?", @"Clear Debug Log?")
                                 message:MxLTxt(@"Все локальные диагностические записи будут удалены.", @"All local diagnostic log entries will be deleted.")
                          preferredStyle:UIAlertControllerStyleAlert];
            __weak typeof(self) weakSelf = self;
            [alert addAction:[UIAlertAction actionWithTitle:MxLTxt(@"Очистить", @"Clear")
                                                      style:UIAlertActionStyleDestructive
                                                    handler:^(UIAlertAction *a) {
                MxDebugLogClear();
                [weakSelf reloadDataFromLogger];
                MxShowToast(MxLTxt(@"Журнал очищен", @"Log cleared"));
            }]];
            [alert addAction:[UIAlertAction actionWithTitle:MxLTxt(@"Отмена", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
            mxProtectMenuController(alert);
            [self presentViewController:alert animated:YES completion:nil];
        }
        return;
    }

    if (indexPath.section == MxDbgSecLogs && self.displayedEntries.count > 0) {
        NSString *line = self.displayedEntries[indexPath.row][@"line"];
        if (line.length) {
            UIPasteboard.generalPasteboard.string = line;
            MxShowToast(MxLTxt(@"Запись скопирована", @"Entry copied"));
        }
    }
}

@end
