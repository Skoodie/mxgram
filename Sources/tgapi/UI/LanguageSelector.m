#import "Headers.h"
#import "MxDesignSystem.h"
#import <objc/runtime.h>
#import "EmbeddedLangs.h"

@interface LanguageSelector ()
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *languages;
@property (nonatomic, strong) NSString *initialLanguageCode;
@property (nonatomic, strong) NSString *selectedLanguageCode;
@end

@implementation LanguageSelector

- (void)viewDidLoad {
    [super viewDidLoad];

    self.initialLanguageCode = [[NSUserDefaults standardUserDefaults] stringForKey:@"MxLanguage"] ?: @"en";
    self.selectedLanguageCode = self.initialLanguageCode;

    // Only English and Russian are shipped
    self.languages = @[
        @{@"name": @"English", @"code": @"en", @"flag": @"🇺🇸"},
        @{@"name": @"Русский", @"code": @"ru", @"flag": @"🇷🇺"}
    ];

    self.title = [MxLocalization localizedStringForKey:@"LANGUAGE_SECTION_HEADER"] ?: @"Language";
    
    // Close Button (Cross icon)
    UIButton *closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *closeImage = [UIImage systemImageNamed:@"xmark"];
    closeImage = [closeImage imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    [closeButton setImage:closeImage forState:UIControlStateNormal];
    [closeButton sizeToFit];
    closeButton.accessibilityLabel = [MxLocalization localizedStringForKey:@"CLOSE"] ?: @"Close";
    [closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:closeButton];

    // Apply Button (Checkmark icon matching main menu)
    UIButton *applyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightSemibold];
    UIImage *applyImage = [[UIImage systemImageNamed:@"checkmark" withConfiguration:cfg] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    applyButton.tintColor = [UIColor systemBlueColor];
    [applyButton setImage:applyImage forState:UIControlStateNormal];
    [applyButton sizeToFit];
    [applyButton addTarget:self action:@selector(applyTapped) forControlEvents:UIControlEventTouchUpInside];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:applyButton];

    [self setupTableView];
}

- (void)setupTableView {
    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.separatorInset = [MXSettingsStyle separatorInset];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52.0;
    [self.tableView registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@"langRow"];
    self.tableView.delegate = self;
    self.tableView.dataSource = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;

    [self.view addSubview:self.tableView];

    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.languages.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    MXSettingsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"langRow" forIndexPath:indexPath];
    NSDictionary *languageData = self.languages[indexPath.row];
    BOOL isRu = [languageData[@"code"] isEqualToString:@"ru"];
    [cell configureIconSymbol:@"globe"
                        color:(isRu ? UIColor.systemBlueColor : UIColor.systemIndigoColor)
                         size:26.0
                 cornerRadius:6.5
                   symbolSize:14.0];
    cell.titleLabel.text = [NSString stringWithFormat:@"%@ %@", languageData[@"flag"], languageData[@"name"]];
    cell.titleLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
    cell.subtitleLabel.text = isRu ? @"Русский интерфейс MxGram" : @"English MxGram interface";
    cell.subtitleLabel.hidden = NO;
    [cell showCheckmarkAccessory:[self.selectedLanguageCode isEqualToString:languageData[@"code"]]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *languageData = self.languages[indexPath.row];
    self.selectedLanguageCode = languageData[@"code"];
    
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [tableView reloadData];
}

- (void)closeTapped {
    if ([self.selectedLanguageCode isEqualToString:self.initialLanguageCode]) {
        [self dismissViewControllerAnimated:YES completion:nil];
    } else {
        [self applyTapped];
    }
}

- (void)applyTapped {
    if ([self.selectedLanguageCode isEqualToString:self.initialLanguageCode]) {
        [self dismissViewControllerAnimated:YES completion:nil];
        return;
    }

    NSString *title = [MxLocalization localizedStringForKey:@"APPLY"] ?: @"Apply";
    NSString *message = [MxLocalization localizedStringForKey:@"APPLY_CHANGES"] ?: @"To apply the language, you need to restart the app.";
    
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];

    NSString *restartTitle = [self.selectedLanguageCode isEqualToString:@"ru"] ? @"Перезапустить" : @"Restart";
    __weak typeof(self) weakSelf = self;
    UIAlertAction *restartAction = [UIAlertAction actionWithTitle:restartTitle
                                                            style:UIAlertActionStyleDestructive
                                                          handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [[NSUserDefaults standardUserDefaults] setObject:strongSelf.selectedLanguageCode forKey:@"MxLanguage"];
        [[NSUserDefaults standardUserDefaults] synchronize];
        
        [[UIApplication sharedApplication] performSelector:@selector(suspend)];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            exit(0);
        });
    }];

    UIAlertAction *cancelAction = [UIAlertAction actionWithTitle:[MxLocalization localizedStringForKey:@"CANCEL"] ?: @"Cancel"
                                                           style:UIAlertActionStyleCancel
                                                         handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.selectedLanguageCode = strongSelf.initialLanguageCode;
        [strongSelf.tableView reloadData];
        [strongSelf dismissViewControllerAnimated:YES completion:nil];
    }];

    [alert addAction:restartAction];
    [alert addAction:cancelAction];

    [self presentViewController:alert animated:YES completion:nil];
}

@end
