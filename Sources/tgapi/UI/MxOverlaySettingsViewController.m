#import "MxOverlaySettingsViewController.h"
#import "MxDesignSystem.h"
#import "Headers.h"
#import "../Constants.h"

#define MxOverlayLoc(key) [MxLocalization localizedStringForKey:(key)]

@implementation MxOverlaySettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxOverlayLoc(@"MX_OVERLAYS_TITLE");
    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60.0;
    [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"mxOverlaySetting"];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(mxSettingsDidChange:)
        name:NSUserDefaultsDidChangeNotification object:NSUserDefaults.standardUserDefaults];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(mxSettingsDidChange:)
        name:@"LanguageChangedNotification" object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)mxSettingsDidChange:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf mxSettingsDidChange:notification]; });
        return;
    }
    self.title = MxOverlayLoc(@"MX_OVERLAYS_TITLE");
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 2) return 1;
    return section == 0 ? 5 : 4;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 2) return MxOverlayLoc(@"MX_OVERLAYS_CAPTURE");
    return MxOverlayLoc(section == 0 ? @"MX_OVERLAYS_VISIBILITY" : @"MX_OVERLAYS_LAYOUT");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section != 0) return nil;
    return [NSString stringWithFormat:@"%@\n%@", MxOverlayLoc(@"MX_OVERLAYS_HINT"), MxOverlayLoc(@"MX_OVERLAYS_HIDDEN_ALL")];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mxOverlaySetting" forIndexPath:path];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    cell.titleLabel.textColor = UIColor.labelColor;
    cell.titleLabel.alpha = 1.0;
    cell.subtitleLabel.alpha = 1.0;
    cell.toggleSwitch.alpha = 1.0;
    cell.toggleSwitch.onTintColor = UIColor.systemGreenColor;
    cell.toggleSwitch.thumbTintColor = nil;
    if (path.section == 2) {
        cell.titleLabel.text = MxOverlayLoc(@"MX_OVERLAYS_CAPTURE_BUTTONS");
        cell.subtitleLabel.text = MxOverlayLoc(@"MX_OVERLAYS_CAPTURE_BUTTONS_HINT");
        cell.subtitleLabel.hidden = NO;
        [cell configureIconSymbol:@"camera.badge.ellipsis" color:UIColor.systemPurpleColor
            size:[MXSettingsStyle iconSizeRegular] cornerRadius:[MXSettingsStyle iconRadiusRegular]
            symbolSize:[MXSettingsStyle iconSymbolRegular]];
        [cell showToggleAccessory];
        [cell.toggleSwitch removeTarget:nil action:NULL forControlEvents:UIControlEventValueChanged];
        [cell.toggleSwitch setOn:[defaults boolForKey:kProtectMxButtonsCapture] animated:NO];
        cell.toggleSwitch.enabled = ![defaults boolForKey:kHideAllOverlays];
        [self mxApplyEnabledAppearanceToCell:cell];
        [cell.toggleSwitch addTarget:self action:@selector(mxCaptureChanged:) forControlEvents:UIControlEventValueChanged];
        return cell;
    }
    if (path.section == 0) {
        NSArray *titles = @[@"MX_OVERLAYS_HIDE_ALL", @"MX_OVERLAYS_TRASH", @"MX_OVERLAYS_SHIELD", @"MX_OVERLAYS_PROFILE_ID", @"MX_OVERLAYS_PROFILE_GHOST"];
        NSArray *symbols = @[@"eye.slash", @"trash", @"shield", @"number", @"eye"];
        cell.titleLabel.text = MxOverlayLoc(titles[path.row]);
        [cell configureIconSymbol:symbols[path.row] color:UIColor.systemBlueColor
            size:[MXSettingsStyle iconSizeRegular] cornerRadius:[MXSettingsStyle iconRadiusRegular]
            symbolSize:[MXSettingsStyle iconSymbolRegular]];
        cell.subtitleLabel.hidden = YES;
        [cell showToggleAccessory];
        BOOL visible = NO;
        switch (path.row) {
            case 0: visible = [defaults boolForKey:kHideAllOverlays]; break;
            case 1: visible = [defaults objectForKey:kShowDeletedPill] == nil || [defaults boolForKey:kShowDeletedPill]; break;
            case 2: visible = ![defaults boolForKey:kHideChatShieldButton]; break;
            case 3: visible = ![defaults boolForKey:kHideProfileIdBadge]; break;
            case 4: visible = ![defaults boolForKey:kHideProfileGhostButton]; break;
        }
        [cell.toggleSwitch removeTarget:nil action:NULL forControlEvents:UIControlEventValueChanged];
        cell.toggleSwitch.tag = path.row;
        [cell.toggleSwitch setOn:visible animated:NO];
        cell.toggleSwitch.enabled = path.row == 0 || ![defaults boolForKey:kHideAllOverlays];
        [self mxApplyEnabledAppearanceToCell:cell];
        [cell.toggleSwitch addTarget:self action:@selector(mxVisibilityChanged:) forControlEvents:UIControlEventValueChanged];
        return cell;
    }
    BOOL size = path.row < 2;
    BOOL alternate = path.row % 2 != 0;
    cell.titleLabel.text = MxOverlayLoc(size ? (alternate ? @"CHAT_BUTTON_COMPACT" : @"CHAT_BUTTON_NORMAL")
                                           : (alternate ? @"CHAT_BUTTON_LEFT" : @"CHAT_BUTTON_RIGHT"));
    cell.subtitleLabel.text = MxOverlayLoc(size ? @"CHAT_BUTTON_SIZE" : @"CHAT_BUTTON_POSITION");
    cell.subtitleLabel.hidden = NO;
    [cell configureIconSymbol:size ? @"arrow.down.right.and.arrow.up.left" : @"arrow.left.and.right"
        color:UIColor.systemTealColor size:[MXSettingsStyle iconSizeRegular]
        cornerRadius:[MXSettingsStyle iconRadiusRegular] symbolSize:[MXSettingsStyle iconSymbolRegular]];
    BOOL selected = [defaults boolForKey:(size ? kChatButtonsCompact : kChatButtonsOnLeft)] == alternate;
    [cell showCheckmarkAccessory:selected];
    return cell;
}

- (void)mxApplyEnabledAppearanceToCell:(MXSettingsRowCell *)cell {
    BOOL enabled = cell.toggleSwitch.enabled;
    cell.titleLabel.alpha = enabled ? 1.0 : 0.45;
    cell.subtitleLabel.alpha = enabled ? 1.0 : 0.45;
    cell.toggleSwitch.alpha = enabled ? 1.0 : 0.55;
    cell.toggleSwitch.onTintColor = enabled ? UIColor.systemGreenColor : UIColor.systemGrayColor;
    cell.toggleSwitch.thumbTintColor = enabled ? nil : UIColor.systemGray3Color;
}

- (void)mxCaptureChanged:(UISwitch *)sender {
    if ([NSUserDefaults.standardUserDefaults boolForKey:kHideAllOverlays]) {
        [sender setOn:[NSUserDefaults.standardUserDefaults boolForKey:kProtectMxButtonsCapture] animated:NO];
        return;
    }
    [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:kProtectMxButtonsCapture];
    [self mxPublishChanges];
    // Unsupported secure canvases can roll the preference back during refresh.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
}

- (void)mxVisibilityChanged:(UISwitch *)sender {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    // Hide all overrides display only: preserve every individual preference.
    if (sender.tag != 0 && [defaults boolForKey:kHideAllOverlays]) return;
    switch (sender.tag) {
        case 0: [defaults setBool:sender.on forKey:kHideAllOverlays]; break;
        case 1: [defaults setBool:sender.on forKey:kShowDeletedPill]; break;
        case 2: [defaults setBool:!sender.on forKey:kHideChatShieldButton]; break;
        case 3: [defaults setBool:!sender.on forKey:kHideProfileIdBadge]; break;
        case 4: [defaults setBool:!sender.on forKey:kHideProfileGhostButton]; break;
        default: return;
    }
    [self mxPublishChanges];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:NO];
    if (path.section != 1) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL alternate = path.row % 2 != 0;
    if (path.row < 2) [defaults setBool:alternate forKey:kChatButtonsCompact];
    else [defaults setBool:alternate forKey:kChatButtonsOnLeft];
    [self mxPublishChanges];
}

- (void)mxPublishChanges {
    // Deliver live refresh before returning to an already mounted chat/profile.
    [NSNotificationCenter.defaultCenter postNotificationName:NSUserDefaultsDidChangeNotification
        object:NSUserDefaults.standardUserDefaults];
    [self.tableView reloadData];
}

@end
