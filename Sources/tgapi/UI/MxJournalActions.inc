// Included inside MxSearchableLogViewController. Every delayed action carries its owner generation.
- (BOOL)canMutateJournalEntry:(NSDictionary *)entry account:(int64_t)account version:(uint64_t)version {
  NSDictionary *record = entry[@"journalRecord"];
  NSString *kind = entry[@"journalKind"];
  return self.unifiedMode && account > 0 && account == self.scopedAccountId &&
      account == [TLParser confirmedActiveAccountId] && version == [TLParser accountStateVersion] &&
      [record isKindOfClass:NSDictionary.class] && [record[@"accountId"] longLongValue] == account &&
      ([@[@"deleted", @"edited", @"profile"] containsObject:kind]);
}

- (void)removeJournalEntry:(NSDictionary *)entry account:(int64_t)account version:(uint64_t)version {
  if (![self canMutateJournalEntry:entry account:account version:version]) return;
  [TLParser removeJournalEntry:entry[@"journalRecord"] kind:entry[@"journalKind"] accountId:account];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
  NSDictionary *entry = [self journalEntryAtIndexPath:indexPath];
  int64_t account = self.scopedAccountId;
  uint64_t version = [TLParser accountStateVersion];
  if (!entry || ![self canMutateJournalEntry:entry account:account version:version]) return nil;
  __weak typeof(self) weakSelf = self;
  UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
      title:TGLoc(@"JOURNAL_DELETE_ENTRY") handler:^(__unused UIContextualAction *action, __unused UIView *view, void (^completion)(BOOL)) {
    typeof(self) owner = weakSelf;
    BOOL allowed = [owner canMutateJournalEntry:entry account:account version:version];
    if (allowed) [owner removeJournalEntry:entry account:account version:version];
    completion(allowed);
  }];
  remove.image = [UIImage systemImageNamed:@"trash"];
  UISwipeActionsConfiguration *config = [UISwipeActionsConfiguration configurationWithActions:@[remove]];
  config.performsFirstActionWithFullSwipe = NO;
  return config;
}

- (void)clearJournalExport {
  NSURL *directory = self.journalExportDirectory;
  self.journalExportDirectory = nil;
  if (directory) [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
}

- (void)exportFilteredJournal {
  if ([self hasJournalPeerFilter]) [self chooseJournalExportForPeer:self.journalPeer account:self.scopedAccountId];
}

- (void)chooseJournalExportForPeer:(int64_t)peer account:(int64_t)account {
  if (!self.unifiedMode || peer == 0 || ![self canUseJournalMenuForAccount:account] || self.presentedViewController) return;
  uint64_t version = [TLParser accountStateVersion];
  UIAlertController *sheet = [UIAlertController alertControllerWithTitle:TGLoc(@"JOURNAL_EXPORT_CHAT")
      message:TGLoc(@"JOURNAL_EXPORT_FORMAT") preferredStyle:UIAlertControllerStyleActionSheet];
  __weak typeof(self) weakSelf = self;
  __weak UIAlertController *weakSheet = sheet;
  for (NSString *format in @[@"txt", @"json"]) {
    [sheet addAction:[UIAlertAction actionWithTitle:[format isEqualToString:@"txt"] ? TGLoc(@"JOURNAL_EXPORT_TEXT") : @"JSON (.json)"
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
      void (^exportAfterDismiss)(void) = ^{
        typeof(self) owner = weakSelf;
        owner.journalExportPresentation = nil;
        if ([owner canUseJournalMenuForAccount:account] && version == [TLParser accountStateVersion]) {
          [owner exportJournalPeer:peer account:account version:version format:format];
        }
      };
      UIAlertController *picker = weakSheet;
      if (picker.presentingViewController) [picker dismissViewControllerAnimated:YES completion:exportAfterDismiss];
      else exportAfterDismiss();
    }]];
  }
  [sheet addAction:[UIAlertAction actionWithTitle:TGLoc(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
  sheet.popoverPresentationController.sourceView = self.view;
  sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), self.view.safeAreaInsets.top, 1, 1);
  self.journalExportPresentation = sheet;
  mxProtectMenuController(sheet);
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)exportJournalPeer:(int64_t)peer account:(int64_t)account version:(uint64_t)version format:(NSString *)format {
  if (![self canUseJournalMenuForAccount:account] || version != [TLParser accountStateVersion] || peer == 0 ||
      ![@[@"txt", @"json"] containsObject:format]) return;
  NSArray<NSDictionary *> *records = [TLParser messageJournalEntriesForPeer:peer accountId:account];
  if (![self canUseJournalMenuForAccount:account] || version != [TLParser accountStateVersion]) return;
  if (!records.count) { MxShowToast(TGLoc(@"JOURNAL_EXPORT_EMPTY")); return; }
  NSData *data = nil;
  if ([format isEqualToString:@"json"]) {
    data = [NSJSONSerialization dataWithJSONObject:@{@"version": @1, @"accountId": @(account), @"peer": @(peer), @"entries": records}
        options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
  } else {
    NSMutableString *text = [NSMutableString string];
    NSDateFormatter *date = [NSDateFormatter new];
    date.dateStyle = NSDateFormatterMediumStyle;
    date.timeStyle = NSDateFormatterMediumStyle;
    for (NSDictionary *entry in records) {
      NSString *timestamp = [date stringFromDate:[NSDate dateWithTimeIntervalSince1970:[entry[@"ts"] doubleValue]]];
      [text appendFormat:@"[%@] %@ · %@\n", timestamp,
          [entry[@"event"] isEqualToString:@"edited"] ? TGLoc(@"JOURNAL_EXPORT_EDITED") : TGLoc(@"JOURNAL_EXPORT_DELETED"),
          entry[@"peerName"] ?: @""];
      if ([entry[@"event"] isEqualToString:@"edited"]) {
        [text appendFormat:@"%@: %@\n%@: %@\n\n", TGLoc(@"JOURNAL_BEFORE"), entry[@"oldText"] ?: @"",
            TGLoc(@"JOURNAL_AFTER"), entry[@"newText"] ?: @""];
      } else [text appendFormat:@"%@\n\n", entry[@"text"] ?: @""];
    }
    data = [text dataUsingEncoding:NSUTF8StringEncoding];
  }
  [self clearJournalExport];
  NSURL *directory = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
      URLByAppendingPathComponent:[@"MxJournal-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
  NSURL *file = [directory URLByAppendingPathComponent:[@"journal." stringByAppendingString:format]];
  BOOL created = [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:NO
      attributes:@{NSFileProtectionKey:NSFileProtectionComplete} error:nil];
  if (!created || !data || ![data writeToURL:file options:NSDataWritingAtomic | NSDataWritingFileProtectionComplete error:nil]) {
    [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
    MxShowToast(TGLoc(@"JOURNAL_EXPORT_FAILED"));
    return;
  }
  self.journalExportDirectory = directory;
  if (![self canUseJournalMenuForAccount:account] || version != [TLParser accountStateVersion]) { [self clearJournalExport]; return; }
  UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
  activity.view.accessibilityIdentifier = @"MxJournalExportShare";
  __weak typeof(self) weakSelf = self;
  activity.completionWithItemsHandler = ^(__unused UIActivityType type, __unused BOOL completed,
      __unused NSArray *items, __unused NSError *error) {
    [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
    typeof(self) owner = weakSelf;
    if ([owner.journalExportDirectory isEqual:directory]) owner.journalExportDirectory = nil;
  };
  activity.popoverPresentationController.sourceView = self.view;
  activity.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), self.view.safeAreaInsets.top, 1, 1);
  self.journalExportPresentation = activity;
  mxProtectMenuController(activity);
  [self presentViewController:activity animated:YES completion:nil];
}

- (void)closeJournalPresentation {
  [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}
