#import <UIKit/UIKit.h>

@interface MxProfileTrackingViewController : UITableViewController
@property (nonatomic, copy) void (^onOpenProfileLog)(void);
@end

@interface MxProfileUserPickerViewController : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, assign) int64_t accountId;
@property (nonatomic, copy) void (^onPickUser)(int64_t userId);
@end
