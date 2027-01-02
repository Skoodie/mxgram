#import "MxContentSheet.h"
#import "MxDesignSystem.h"
#import "Headers.h"
#import <math.h>

static void *MxSheetContentSizeContext = &MxSheetContentSizeContext;

@interface MxContentSheetNavigationController ()
@property(nonatomic, strong) UIScrollView *observedScrollView;
@property(nonatomic, assign) CGFloat measuredHeight;
@property(nonatomic, assign) BOOL updateScheduled;
@end

@implementation MxContentSheetNavigationController

- (instancetype)initWithRootViewController:(UIViewController *)rootViewController {
    if ((self = [super initWithRootViewController:rootViewController])) {
        self.modalPresentationStyle = UIModalPresentationPageSheet;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.measuredHeight = 320.0;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIContentSizeCategoryDidChangeNotification,
            UIKeyboardWillChangeFrameNotification, UIKeyboardWillHideNotification,
            @"LanguageChangedNotification"]) {
        [center addObserver:self selector:@selector(mxContentDidChange:) name:name object:nil];
    }
    if (@available(iOS 16.0, *)) {
        __weak typeof(self) weakSelf = self;
        UISheetPresentationControllerDetent *content =
            [UISheetPresentationControllerDetent customDetentWithIdentifier:@"MxContentHeight"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                    return MIN(context.maximumDetentValue, MAX(1.0, weakSelf.measuredHeight));
                }];
        self.sheetPresentationController.detents = @[content, UISheetPresentationControllerDetent.largeDetent];
        self.sheetPresentationController.selectedDetentIdentifier = @"MxContentHeight";
        self.sheetPresentationController.prefersScrollingExpandsWhenScrolledToEdge = NO;
        self.sheetPresentationController.prefersGrabberVisible = YES;
    } else if (@available(iOS 15.0, *)) {
        self.sheetPresentationController.detents = @[
            UISheetPresentationControllerDetent.mediumDetent,
            UISheetPresentationControllerDetent.largeDetent];
        self.sheetPresentationController.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
        self.sheetPresentationController.prefersGrabberVisible = YES;
    }
}

- (void)dealloc {
    [_observedScrollView removeObserver:self forKeyPath:@"contentSize" context:MxSheetContentSizeContext];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (UIScrollView *)mxScrollViewInView:(UIView *)view {
    if ([view isKindOfClass:UIScrollView.class]) return (UIScrollView *)view;
    for (UIView *child in view.subviews) {
        UIScrollView *found = [self mxScrollViewInView:child];
        if (found) return found;
    }
    return nil;
}

- (void)mxContentDidChange:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf mxContentDidChange:notification]; });
        return;
    }
    if ([notification.name isEqualToString:UIContentSizeCategoryDidChangeNotification] &&
        [self.topViewController isKindOfClass:UITableViewController.class]) {
        [((UITableViewController *)self.topViewController).tableView reloadData];
    }
    [self mxScheduleMeasurement];
}

- (void)mxScheduleMeasurement {
    if (self.updateScheduled) return;
    self.updateScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) owner = weakSelf;
        owner.updateScheduled = NO;
        [owner.viewIfLoaded setNeedsLayout];
    });
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                      change:(NSDictionary<NSKeyValueChangeKey, id> *)change context:(void *)context {
    if (context == MxSheetContentSizeContext) {
        if ([change[NSKeyValueChangeOldKey] isEqual:change[NSKeyValueChangeNewKey]]) return;
        [self mxContentDidChange:nil];
        return;
    }
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIViewController *top = self.topViewController;
    UIScrollView *scroll = [self mxScrollViewInView:top.view];
    if (scroll != self.observedScrollView) {
        [self.observedScrollView removeObserver:self forKeyPath:@"contentSize" context:MxSheetContentSizeContext];
        self.observedScrollView = scroll;
        [scroll addObserver:self forKeyPath:@"contentSize"
            options:NSKeyValueObservingOptionOld | NSKeyValueObservingOptionNew context:MxSheetContentSizeContext];
    }
    [scroll layoutIfNeeded];
    CGFloat height;
    if (scroll) {
        // adjustedContentInset includes navigation chrome when the scroll view
        // extends beneath it. Account for the other container chrome exactly once.
        UIEdgeInsets inset = scroll.adjustedContentInset;
        CGFloat chrome = MAX(0.0, CGRectGetHeight(self.view.bounds) - CGRectGetHeight(scroll.bounds));
        height = scroll.contentSize.height + inset.top + inset.bottom + chrome;
    } else {
        height = [top.view systemLayoutSizeFittingSize:CGSizeMake(CGRectGetWidth(top.view.bounds),
                    UILayoutFittingCompressedSize.height)
                    withHorizontalFittingPriority:UILayoutPriorityRequired
                    verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
        height += self.navigationBarHidden ? 0.0 : CGRectGetHeight(self.navigationBar.bounds);
    }
    // System sheets add the bottom safe area to detent heights themselves.
    height -= self.view.safeAreaInsets.top + self.view.safeAreaInsets.bottom;
    height = ceil(MAX(1.0, height));
    if (!isfinite(height) || fabs(height - self.measuredHeight) < 1.0) return;
    self.measuredHeight = height;
    self.preferredContentSize = CGSizeMake(CGRectGetWidth(self.view.bounds), height);
    top.preferredContentSize = self.preferredContentSize;
    if (@available(iOS 16.0, *)) [self.sheetPresentationController invalidateDetents];
}

- (void)viewWillTransitionToSize:(CGSize)size
      withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak typeof(self) weakSelf = self;
    [coordinator animateAlongsideTransition:nil completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
        [weakSelf mxScheduleMeasurement];
    }];
}

@end

void MxInvalidateContentSheet(UIViewController *controller) {
    if (!NSThread.isMainThread) {
        __weak UIViewController *weakController = controller;
        dispatch_async(dispatch_get_main_queue(), ^{ MxInvalidateContentSheet(weakController); });
        return;
    }
    UINavigationController *nav = [controller isKindOfClass:UINavigationController.class]
        ? (UINavigationController *)controller : controller.navigationController;
    if ([nav isKindOfClass:MxContentSheetNavigationController.class]) {
        [(MxContentSheetNavigationController *)nav mxScheduleMeasurement];
    }
}

@interface MxChoiceSheetViewController : UITableViewController
@property(nonatomic, copy) NSArray<NSString *> *choices;
@property(nonatomic, assign) NSInteger selectedIndex;
@property(nonatomic, copy) void (^selection)(NSInteger index);
@end

@implementation MxChoiceSheetViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52.0;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:[MxLocalization localizedStringForKey:@"CANCEL"]
        style:UIBarButtonItemStyleDone target:self action:@selector(mxClose)];
}
- (void)mxClose { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.choices.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"MxChoice"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"MxChoice"];
    cell.textLabel.text = self.choices[path.row];
    cell.textLabel.textColor = UIColor.labelColor;
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.numberOfLines = 0;
    cell.backgroundColor = [MXSettingsStyle cardBackgroundColor];
    cell.accessoryType = path.row == self.selectedIndex ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    void (^selection)(NSInteger) = self.selection;
    self.selection = nil;
    [self dismissViewControllerAnimated:YES completion:^{ if (selection) selection(path.row); }];
}
@end

void MxPresentChoiceSheet(UIViewController *presenter, NSString *title,
                         NSArray<NSString *> *choices, NSInteger selectedIndex,
                         void (^selection)(NSInteger), UIView *sourceView, CGRect sourceRect) {
    if (!NSThread.isMainThread || presenter.presentedViewController || !choices.count) return;
    MxChoiceSheetViewController *page = [[MxChoiceSheetViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    page.title = title;
    page.choices = choices;
    page.selectedIndex = selectedIndex;
    page.selection = selection;
    MxContentSheetNavigationController *nav = [[MxContentSheetNavigationController alloc] initWithRootViewController:page];
    if (presenter.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad && sourceView) {
        nav.modalPresentationStyle = UIModalPresentationPopover;
        nav.popoverPresentationController.sourceView = sourceView;
        nav.popoverPresentationController.sourceRect = sourceRect;
    }
    mxApplyClientThemeToViewController(nav, presenter);
    mxProtectMenuController(nav);
    [presenter presentViewController:nav animated:YES completion:nil];
}
