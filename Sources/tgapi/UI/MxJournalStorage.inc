@interface MXJournalStorageController : UITableViewController
@property(nonatomic) int64_t accountId;
@property(nonatomic,copy) NSArray<NSDictionary *> *chats;
@property(nonatomic) NSUInteger journalCount;
@end

@implementation MXJournalStorageController
- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = MxTxt(@"Хранение журнала", @"Journal storage");
  self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
  [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"mx.storage"];
  self.tableView.estimatedRowHeight = 54;
  self.tableView.rowHeight = UITableViewAutomaticDimension;
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(storageChanged:)
      name:@"MxDeletedLogUpdated" object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(storageChanged:)
      name:@"MxAccountDidChange" object:nil];
  [self reloadStorage];
}
- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (BOOL)isActiveAccount {
  return self.accountId > 0 && self.accountId == [TLParser confirmedActiveAccountId];
}
- (void)storageChanged:(NSNotification *)note {
  if (NSThread.isMainThread) [self reloadStorage];
  else dispatch_async(dispatch_get_main_queue(), ^{ [self reloadStorage]; });
}
- (void)reloadStorage {
  self.chats = @[];
  self.journalCount = 0;
  if ([self isActiveAccount]) {
    NSArray *deleted = [TLParser deletedMessagesLogForAccountId:self.accountId];
    NSArray *edited = [TLParser editedMessagesLogForAccountId:self.accountId];
    NSArray *records = [deleted arrayByAddingObjectsFromArray:edited];
    self.journalCount = records.count;
    NSMutableDictionary<NSNumber *, NSMutableDictionary *> *chats = [NSMutableDictionary dictionary];
    for (NSDictionary *row in records) {
      NSNumber *peer = row[@"peer"];
      if (!peer.longLongValue) continue;
      NSMutableDictionary *chat = chats[peer];
      if (!chat) {
        chat = [@{@"peer": peer, @"name": row[@"peerName"] ?: MxTxt(@"Чат", @"Chat"), @"count": @0} mutableCopy];
        chats[peer] = chat;
      }
      chat[@"count"] = @([chat[@"count"] unsignedIntegerValue] + 1);
    }
    self.chats = [chats.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
      NSComparisonResult order = [a[@"name"] localizedStandardCompare:b[@"name"]];
      return order == NSOrderedSame ? [a[@"peer"] compare:b[@"peer"]] : order;
    }];
  }
  [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
  if (![self isActiveAccount]) return 1;
  return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
  if (section == 0) return 1;
  if (section == 1) return 3;
  return MAX((NSInteger)self.chats.count, 1);
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
  if (section == 1) return MxTxt(@"Срок хранения", @"Retention");
  if (section == 2) return MxTxt(@"История по чатам", @"History by chat");
  return nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
  if (section == 1) return MxTxt(@"Срок применяется к журналу удалений и правок этого аккаунта.",
                                @"Retention applies to deleted and edited message logs for this account.");
  return nil;
}
- (NSInteger)daysForRow:(NSInteger)row {
  return row == 0 ? 7 : row == 1 ? 30 : 0;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
  MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mx.storage" forIndexPath:path];
  if (path.section == 0) {
    BOOL active = [self isActiveAccount];
    NSString *name = active ? [TLParser cachedPeerInfoForId:@(self.accountId)][@"name"] : nil;
    cell.titleLabel.text = active ? (name.length ? name : MxTxt(@"Текущий аккаунт", @"Current account"))
                                 : MxTxt(@"Аккаунт изменился", @"Account changed");
    cell.subtitleLabel.text = active
        ? [NSString stringWithFormat:MxTxt(@"Записей в журнале · %lu", @"Journal entries · %lu"), (unsigned long)self.journalCount]
        : MxTxt(@"Откройте настройки снова из журнала.", @"Reopen these settings from the journal.");
    cell.subtitleLabel.hidden = NO;
    [cell configureIconSymbol:@"person.crop.circle.fill" color:UIColor.systemBlueColor size:28 cornerRadius:7 symbolSize:15];
    [cell setCurrentAccountIndicatorVisible:active];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
  } else if (path.section == 1) {
    NSInteger days = [self daysForRow:path.row];
    cell.titleLabel.text = days == 7 ? MxTxt(@"7 дней", @"7 days") :
        days == 30 ? MxTxt(@"30 дней", @"30 days") : MxTxt(@"Без ограничения по времени", @"No time limit");
    [cell configureIconSymbol:@"clock" color:UIColor.systemIndigoColor size:26 cornerRadius:7 symbolSize:15];
    [cell showCheckmarkAccessory:days == [TLParser messageJournalRetentionDaysForAccountId:self.accountId]];
  } else if (self.chats.count) {
    NSDictionary *chat = self.chats[path.row];
    cell.titleLabel.text = chat[@"name"];
    cell.subtitleLabel.text = [NSString stringWithFormat:MxTxt(@"Записей · %@", @"Entries · %@"), chat[@"count"]];
    cell.subtitleLabel.hidden = NO;
    [cell configureIconSymbol:@"bubble.left.fill" color:UIColor.systemTealColor size:26 cornerRadius:7 symbolSize:15];
    [cell showLinkAccessoryWithText:MxTxt(@"Очистить", @"Clear") expanded:NO showChevron:NO];
  } else {
    cell.titleLabel.text = MxTxt(@"Нет записей по чатам", @"No chat entries");
    [cell configureIconSymbol:@"tray" color:UIColor.systemGrayColor size:26 cornerRadius:7 symbolSize:15];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
  }
  return cell;
}
- (void)confirmStorageAction:(NSString *)title detail:(NSString *)detail action:(void (^)(void))action {
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:detail preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
  __weak typeof(self) weakSelf = self;
  [alert addAction:[UIAlertAction actionWithTitle:MxTxt(@"Подтвердить", @"Confirm") style:UIAlertActionStyleDestructive
      handler:^(__unused UIAlertAction *item) {
    if ([weakSelf isActiveAccount]) action();
  }]];
  mxProtectMenuController(alert);
  [self presentViewController:alert animated:YES completion:nil];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
  [tableView deselectRowAtIndexPath:path animated:YES];
  if (![self isActiveAccount]) return;
  int64_t account = self.accountId;
  if (path.section == 1) {
    NSInteger days = [self daysForRow:path.row];
    if (days == [TLParser messageJournalRetentionDaysForAccountId:account]) return;
    if (days == 0) {
      [TLParser setMessageJournalRetentionDays:days forAccountId:account];
      return;
    }
    [self confirmStorageAction:MxTxt(@"Применить срок хранения?", @"Apply retention period?")
        detail:[NSString stringWithFormat:MxTxt(@"Записи старше этого срока (%ld дн.) будут удалены из журнала.", @"Journal entries older than %ld days will be removed."), (long)days]
        action:^{ [TLParser setMessageJournalRetentionDays:days forAccountId:account]; }];
  } else if (path.section == 2 && path.row < (NSInteger)self.chats.count) {
    NSDictionary *chat = self.chats[path.row];
    int64_t peer = [chat[@"peer"] longLongValue];
    [self confirmStorageAction:MxTxt(@"Очистить журнал чата?", @"Clear this chat’s journal?")
        detail:[NSString stringWithFormat:MxTxt(@"Удаления и правки в журнале «%@» будут очищены.", @"Deleted and edited records for “%@” will be cleared."), chat[@"name"]]
        action:^{ [TLParser clearMessageJournalForPeer:peer accountId:account]; }];
  }
}
@end
