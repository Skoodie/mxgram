// The existing profile button supplies the data; this screen only presents it.
@interface MXPeerDetailsController : UITableViewController
@property(nonatomic,copy) NSArray<NSArray *> *details;
@property(nonatomic,copy) NSString *peerIdText;
@property(nonatomic,assign) int64_t accountId;
@property(nonatomic,assign) uint64_t accountVersion;
@property(nonatomic,copy) void (^showChanges)(void);
@end

@implementation MXPeerDetailsController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 54;
    [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"mx.peer.details"];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        target:self action:@selector(closePeerDetails)];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(peerAccountDidChange:)
        name:@"MxAccountDidChange" object:nil];
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)closePeerDetails {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (BOOL)accountScopeIsCurrent {
    return self.accountId > 0 && [TLParser confirmedActiveAccountId] == self.accountId &&
        [TLParser accountStateVersion] == self.accountVersion;
}
- (void)peerAccountDidChange:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf peerAccountDidChange:note]; });
        return;
    }
    self.details = @[];
    self.peerIdText = nil;
    self.showChanges = nil;
    [self.tableView reloadData];
    [self closePeerDetails];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? self.details.count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? MxHookTxt(@"Год регистрации приблизительный и рассчитан по ID.",
                                    @"The registration year is an estimate based on the ID.") : nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mx.peer.details" forIndexPath:path];
    [cell hideAllAccessories];
    cell.accessoryView = nil;
    cell.accessibilityHint = nil;
    cell.accessibilityValue = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.isAccessibilityElement = YES;
    cell.accessibilityTraits = UIAccessibilityTraitButton;
    if (path.section == 0) {
        NSArray *item = self.details[path.row];
        BOOL canCopy = item.count > 5 && [item[4] length] > 0;
        [cell configureIconSymbol:item[0] color:item[1] size:26 cornerRadius:7 symbolSize:15];
        cell.titleLabel.text = item[2];
        cell.subtitleLabel.text = item[3];
        cell.subtitleLabel.hidden = NO;
        cell.selectionStyle = canCopy ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
        cell.accessibilityTraits = canCopy ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
        cell.accessibilityLabel = item[2];
        cell.accessibilityValue = item[3];
        if (canCopy) {
            UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightRegular];
            UIImageView *copyIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"doc.on.doc" withConfiguration:config]];
            copyIcon.tintColor = UIColor.secondaryLabelColor;
            copyIcon.contentMode = UIViewContentModeScaleAspectFit;
            copyIcon.frame = CGRectMake(0, 0, 22, 22);
            copyIcon.isAccessibilityElement = NO;
            cell.accessoryView = copyIcon;
            cell.accessibilityHint = [MxLocalization localizedStringForKey:@"PROFILE_COPY_HINT"];
        }
    } else {
        BOOL copyAll = path.section == 2;
        [cell configureIconSymbol:(copyAll ? @"doc.on.doc" : @"clock.arrow.circlepath")
                            color:(copyAll ? UIColor.systemBlueColor : UIColor.systemTealColor)
                             size:26 cornerRadius:7 symbolSize:15];
        cell.titleLabel.text = copyAll ? [MxLocalization localizedStringForKey:@"PROFILE_COPY_ALL"] : MxHookTxt(@"Изменения профиля", @"Profile changes");
        cell.subtitleLabel.text = nil;
        cell.subtitleLabel.hidden = YES;
        cell.accessibilityLabel = cell.titleLabel.text;
        [cell showLinkAccessoryWithText:nil expanded:NO showChevron:!copyAll];
    }
    return cell;
}
- (void)copyDetailAtIndex:(NSUInteger)index {
    if (![self accountScopeIsCurrent] || index >= self.details.count) return;
    NSArray *item = self.details[index];
    if (item.count <= 5 || [item[4] length] == 0) return;
    if (index == 0) {
        UIPasteboard.generalPasteboard.string = self.peerIdText;
    } else {
        UIPasteboard.generalPasteboard.string = item[4];
    }
    MxHapticLight();
    MxShowToast([MxLocalization localizedStringForKey:item[5]]);
}
- (void)copyAllDetails {
    if (![self accountScopeIsCurrent]) return;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSArray *item in self.details) {
        if (item.count >= 4) [lines addObject:[NSString stringWithFormat:@"%@: %@", item[2], item[3]]];
    }
    if (lines.count == 0) return;
    UIPasteboard.generalPasteboard.string = [lines componentsJoinedByString:@"\n"];
    MxHapticLight();
    MxShowToast([MxLocalization localizedStringForKey:@"PROFILE_ALL_COPIED"]);
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    if (![self accountScopeIsCurrent]) { [self closePeerDetails]; return; }
    if (path.section == 0) {
        [self copyDetailAtIndex:path.row];
    } else if (path.section == 2) {
        [self copyAllDetails];
    } else if (self.showChanges) {
        self.showChanges();
    }
}
@end
