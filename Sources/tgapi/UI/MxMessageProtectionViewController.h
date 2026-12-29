#import <UIKit/UIKit.h>

@interface MxMessageProtectionViewController : UITableViewController
@end

@interface MxAccountChatProtectionViewController : UITableViewController
@property (nonatomic, assign) int64_t accountId;
@property (nonatomic, copy) NSString *accountDisplayName;
@end

@interface MxChatPickerViewController : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, assign) int64_t accountId;
@property (nonatomic, copy) void (^onPickPeer)(int64_t peerId, NSString *name, NSString *ptype);
@end
