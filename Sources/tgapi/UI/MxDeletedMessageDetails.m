#import "MxDeletedMessageDetails.h"
#import "MxContentSheet.h"
#import "MxDesignSystem.h"
#import "Headers.h"
#import "../Headers.h"
#import <math.h>

static NSString *MxDetailText(NSString *key) { return [MxLocalization localizedStringForKey:key]; }

@interface MxDeletedMessageDetailsController : UITableViewController
@property(nonatomic) int64_t accountId;
@property(nonatomic) int64_t peerId;
@property(nonatomic, copy) NSNumber *messageId;
@property(nonatomic) uint64_t version;
@property(nonatomic, copy) NSDictionary *entry;
@property(nonatomic, copy) NSString *detectedText;
@property(nonatomic, copy) NSString *sourceText;
@property(nonatomic, copy) NSString *chatTitle;
@end

@implementation MxDeletedMessageDetailsController
- (BOOL)mxStillCurrent {
    return self.accountId > 0 && self.peerId != 0 && self.messageId.intValue > 0 &&
        self.accountId == [TLParser confirmedActiveAccountId] && self.version == [TLParser accountStateVersion];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxDetailText(@"MX84_DELETE_DETAILS");
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        target:self action:@selector(mxClose)];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(mxAccountChanged:) name:@"MxAccountDidChange" object:nil];
    self.detectedText = MxDetailText(@"MX84_TIME_UNKNOWN");
    self.sourceText = MxDetailText(@"MX84_SOURCE_UNKNOWN");
    [self mxLoadRecord];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)mxAccountChanged:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{ if (![self mxStillCurrent]) [self mxClose]; });
}
- (void)mxClose { [self.navigationController dismissViewControllerAnimated:YES completion:nil]; }
- (void)mxLoadRecord {
    int64_t account = self.accountId, peer = self.peerId;
    NSNumber *messageId = self.messageId;
    uint64_t version = self.version;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *matched = nil;
        for (NSDictionary *row in [TLParser deletedMessagesLogForAccountId:account]) {
            if (![row isKindOfClass:NSDictionary.class] ||
                [row[@"accountId"] longLongValue] != account || [row[@"peer"] longLongValue] != peer ||
                ![row[@"id"] isEqual:messageId]) continue;
            matched = row;
            break;
        }
        // A missing exact record remains unknown. Never show a different
        // message's metadata just because it belongs to the same chat.
        NSDictionary *copy = [matched copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            MxDeletedMessageDetailsController *controller = weakSelf;
            if (!controller || ![controller mxStillCurrent] || controller.version != version ||
                controller.accountId != account || controller.peerId != peer ||
                ![controller.messageId isEqual:messageId]) return;
            controller.entry = copy;
            NSString *source = [copy[@"timestampSource"] isKindOfClass:NSString.class] ? copy[@"timestampSource"] : @"";
            BOOL observed = [source isEqualToString:@"deletion"] || [source isEqualToString:@"notification_delete"];
            // Legacy ts may describe a message or an import. Only the explicit
            // deletionTimestamp + known source can describe local detection.
            id rawTime = copy[@"deletionTimestamp"];
            double timestamp = [rawTime isKindOfClass:NSNumber.class] ? [rawTime doubleValue] : 0;
            if (observed && isfinite(timestamp) && timestamp > 0 && timestamp <= NSDate.date.timeIntervalSince1970 + 60) {
                NSDateFormatter *formatter = [NSDateFormatter new];
                formatter.dateStyle = NSDateFormatterMediumStyle;
                formatter.timeStyle = NSDateFormatterMediumStyle;
                controller.detectedText = [NSString stringWithFormat:MxDetailText(@"MX84_DELETE_DETECTED"),
                    [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:timestamp]]];
                controller.sourceText = MxDetailText([source isEqualToString:@"notification_delete"] ?
                    @"MX84_SOURCE_NOTIFICATION" : @"MX84_SOURCE_UPDATE");
            }
            controller.chatTitle = [copy[@"peerName"] isKindOfClass:NSString.class] ? copy[@"peerName"] : @"";
            [controller.tableView reloadData];
        });
    });
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 4; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.numberOfLines = 0;
    cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    if (path.row == 0) {
        cell.textLabel.text = self.detectedText;
        cell.detailTextLabel.text = MxDetailText(@"MX84_DETECTION_HINT");
    } else if (path.row == 1) {
        cell.textLabel.text = MxDetailText(@"MX84_SOURCE");
        cell.detailTextLabel.text = self.sourceText;
    } else {
        cell.textLabel.text = MxDetailText(path.row == 2 ? @"MX84_COPY" : @"MX84_OPEN_JOURNAL");
        cell.textLabel.textColor = UIColor.systemBlueColor;
        cell.imageView.image = [UIImage systemImageNamed:path.row == 2 ? @"doc.on.doc" : @"book"];
        cell.accessibilityTraits |= UIAccessibilityTraitButton;
        cell.userInteractionEnabled = path.row != 2 || self.entry != nil;
        cell.textLabel.enabled = cell.userInteractionEnabled;
    }
    cell.selectionStyle = path.row < 2 ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    if (![self mxStillCurrent]) { [self mxClose]; return; }
    if (path.row == 2 && self.entry) {
        NSString *text = [self.entry[@"text"] isKindOfClass:NSString.class] ? self.entry[@"text"] : @"";
        UIPasteboard.generalPasteboard.string = [NSString stringWithFormat:@"%@\n%@: %@\n%@",
            self.detectedText, MxDetailText(@"MX84_SOURCE"), self.sourceText, text];
        MxShowToast(MxDetailText(@"MX84_COPIED"));
    } else if (path.row == 3) {
        int64_t account = self.accountId, peer = self.peerId;
        uint64_t version = self.version;
        NSString *title = self.chatTitle;
        [self.navigationController dismissViewControllerAnimated:YES completion:^{
            if (account == [TLParser confirmedActiveAccountId] && version == [TLParser accountStateVersion])
                MxPresentJournalForChat(account, peer, title);
        }];
    }
}
@end

void MxPresentDeletedMessageDetails(UIViewController *presenter, UIView *anchor, int64_t accountId, int64_t peerId, NSNumber *messageId) {
    // UI-local entry point; callers capture identity on the rendering main thread.
    if (!NSThread.isMainThread || ![messageId isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)messageId) == CFBooleanGetTypeID() ||
        messageId.longLongValue <= 0 || messageId.longLongValue > INT32_MAX ||
        messageId.doubleValue != (double)messageId.longLongValue) return;
    if (!presenter.viewIfLoaded.window || presenter.presentedViewController || !anchor.window ||
        presenter.viewIfLoaded.window != anchor.window || accountId <= 0 || !peerId ||
        accountId != [TLParser confirmedActiveAccountId]) return;
    MxDeletedMessageDetailsController *controller = [[MxDeletedMessageDetailsController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    controller.accountId = accountId;
    controller.peerId = peerId;
    controller.messageId = messageId;
    controller.version = [TLParser accountStateVersion];
    MxContentSheetNavigationController *navigation = [[MxContentSheetNavigationController alloc] initWithRootViewController:controller];
    mxApplyClientThemeToViewController(navigation, presenter);
    mxProtectMenuController(navigation);
    if (presenter.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad) {
        navigation.modalPresentationStyle = UIModalPresentationPopover;
        navigation.popoverPresentationController.sourceView = anchor;
        navigation.popoverPresentationController.sourceRect = anchor.bounds;
    }
    [presenter presentViewController:navigation animated:YES completion:nil];
}
