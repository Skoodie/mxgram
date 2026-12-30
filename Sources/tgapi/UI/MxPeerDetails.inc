// The existing profile button supplies the data; this screen only presents it.
@interface MXPeerDetailsController : UITableViewController
@property(nonatomic,copy) NSArray<NSArray *> *details;
@property(nonatomic,copy) NSString *peerIdText;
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
}
- (void)closePeerDetails {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? self.details.count : 2;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? MxHookTxt(@"Год регистрации приблизительный и рассчитан по ID.",
                                    @"The registration year is an estimate based on the ID.") : nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mx.peer.details" forIndexPath:path];
    if (path.section == 0) {
        NSArray *item = self.details[path.row];
        [cell configureIconSymbol:item[0] color:item[1] size:26 cornerRadius:7 symbolSize:15];
        cell.titleLabel.text = item[2];
        cell.subtitleLabel.text = item[3];
        cell.subtitleLabel.hidden = NO;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        BOOL copy = path.row == 0;
        [cell configureIconSymbol:(copy ? @"doc.on.doc" : @"clock.arrow.circlepath")
                            color:(copy ? UIColor.systemBlueColor : UIColor.systemTealColor)
                             size:26 cornerRadius:7 symbolSize:15];
        cell.titleLabel.text = copy ? MxHookTxt(@"Скопировать ID", @"Copy ID") : MxHookTxt(@"Изменения профиля", @"Profile changes");
        [cell showLinkAccessoryWithText:nil expanded:NO showChevron:!copy];
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    if (path.section != 1) return;
    if (path.row == 0) {
        UIPasteboard.generalPasteboard.string = self.peerIdText;
        MxShowToast(MxHookTxt(@"ID скопирован", @"ID copied"));
    } else if (self.showChanges) {
        self.showChanges();
    }
}
@end
