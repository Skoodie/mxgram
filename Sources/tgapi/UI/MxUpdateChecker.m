#import "MxUpdateChecker.h"
#import "MxBuildInfo.h"
#import "MxUpdateVersion.h"
#import "MxDesignSystem.h"
#import "MxContentSheet.h"
#import "Headers.h"

#define MxUpdateLoc(key) [MxLocalization localizedStringForKey:(key)]

static NSString *const MxUpdateFeedURL = @"https://raw.githubusercontent.com/Skoodie/mxgram/main/repo.json";
static NSString *const MxUpdateReleaseListURL = @"https://github.com/Skoodie/mxgram/releases";
static const NSUInteger MxUpdateFeedByteLimit = 256 * 1024;

static NSString *MxUpdateString(id value, NSUInteger limit) {
    return [value isKindOfClass:NSString.class] && [value length] <= limit ? value : nil;
}

static NSURL *MxUpdateDownloadURL(id value) {
    NSString *text = MxUpdateString(value, 2048);
    NSURLComponents *parts = text ? [NSURLComponents componentsWithString:text] : nil;
    if (![parts.scheme.lowercaseString isEqualToString:@"https"] ||
        ![parts.host.lowercaseString isEqualToString:@"github.com"] ||
        parts.user || parts.password || parts.port || parts.query || parts.fragment) return nil;
    NSString *encodedPath = parts.percentEncodedPath.lowercaseString;
    if ([encodedPath containsString:@"%2f"] || [encodedPath containsString:@"%5c"] ||
        [parts.path containsString:@"\\"]) return nil;
    NSArray<NSString *> *path = [parts.path componentsSeparatedByString:@"/"];
    if (path.count != 7 || ![path[1] isEqualToString:@"Skoodie"] ||
        ![path[2] isEqualToString:@"mxgram"] || ![path[3] isEqualToString:@"releases"] ||
        ![path[4] isEqualToString:@"download"] || ![path[6].pathExtension.lowercaseString isEqualToString:@"ipa"])
        return nil;
    NSCharacterSet *tagCharacters = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    NSString *tag = path[5];
    if (!tag.length || tag.length > 128 || [tag isEqualToString:@"."] || [tag isEqualToString:@".."] ||
        [tag rangeOfCharacterFromSet:tagCharacters.invertedSet].location != NSNotFound) return nil;
    return parts.URL;
}

static NSDictionary *MxUpdateParseFeed(NSData *data) {
    if (!data.length || data.length > MxUpdateFeedByteLimit) return nil;
    id decoded = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![decoded isKindOfClass:NSDictionary.class]) return nil;
    id apps = decoded[@"apps"];
    if (![apps isKindOfClass:NSArray.class] || [apps count] == 0 ||
        ![apps[0] isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *app = apps[0];
    if (![app[@"bundleIdentifier"] isEqual:@"app.swiftgram.ios"]) return nil;
    NSString *version = MxUpdateString(app[@"version"], 96);
    const char *versionBytes = version.UTF8String;
    if (!versionBytes || strlen(versionBytes) != version.length ||
        !MxReleaseVersionIsValid(versionBytes)) return nil;
    NSMutableDictionary *result = [@{@"version": version} mutableCopy];
    NSString *notes = MxUpdateString(app[@"versionDescription"], 32768);
    if (notes.length) result[@"notes"] = notes;
    NSString *date = MxUpdateString(app[@"versionDate"], 64);
    if (date.length) result[@"date"] = date;
    NSURL *download = MxUpdateDownloadURL(app[@"downloadURL"]);
    result[@"releaseURL"] = [NSURL URLWithString:MxUpdateReleaseListURL];
    if (download) {
        result[@"downloadURL"] = download;
        NSString *tag = download.path.pathComponents[5];
        result[@"releaseURL"] = [NSURL URLWithString:[@"https://github.com/Skoodie/mxgram/releases/tag/"
            stringByAppendingString:tag]];
        result[@"specificRelease"] = @YES;
    }
    return result;
}

@interface MxUpdateCheckerController : UIViewController <NSURLSessionDataDelegate>
@property(nonatomic, strong) NSURLSession *session;
@property(nonatomic, strong) NSURLSessionDataTask *task;
@property(nonatomic, strong) NSMutableData *receivedData;
@property(nonatomic, assign) NSUInteger generation;
@property(nonatomic, assign) BOOL requestRejected;
@property(nonatomic, strong) UILabel *statusLabel;
@property(nonatomic, strong) UILabel *detailsLabel;
@property(nonatomic, strong) UIActivityIndicatorView *spinner;
@property(nonatomic, strong) UIButton *retryButton;
@property(nonatomic, strong) UIButton *releaseButton;
@property(nonatomic, strong) UIButton *downloadButton;
@property(nonatomic, strong) NSDictionary *feed;
- (void)mxBeginCheck;
- (void)mxCancel;
- (void)mxShowFeed:(NSDictionary *)feed;
@end

static __weak MxUpdateCheckerController *MxActiveUpdateController;

@implementation MxUpdateCheckerController

- (UIButton *)mxButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.titleLabel.numberOfLines = 0;
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    button.contentEdgeInsets = UIEdgeInsetsMake(12, 12, 12, 12);
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MxUpdateLoc(@"MX_UPDATES_TITLE");
    self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:MxUpdateLoc(@"MX_UPDATES_CLOSE") style:UIBarButtonItemStyleDone
        target:self action:@selector(mxClose)];
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    [self.view addSubview:scroll];
    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spinner.hidesWhenStopped = YES;
    self.statusLabel = [UILabel new];
    self.statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    self.statusLabel.textColor = UIColor.labelColor;
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.adjustsFontForContentSizeCategory = YES;
    self.detailsLabel = [UILabel new];
    self.detailsLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.detailsLabel.textColor = UIColor.secondaryLabelColor;
    self.detailsLabel.numberOfLines = 0;
    self.detailsLabel.adjustsFontForContentSizeCategory = YES;
    self.retryButton = [self mxButtonWithTitle:MxUpdateLoc(@"MX_UPDATES_RETRY") action:@selector(mxBeginCheck)];
    self.releaseButton = [self mxButtonWithTitle:MxUpdateLoc(@"MX_UPDATES_RELEASE") action:@selector(mxOpenRelease)];
    self.downloadButton = [self mxButtonWithTitle:MxUpdateLoc(@"MX_UPDATES_DOWNLOAD") action:@selector(mxDownload)];
    for (UIView *view in @[self.spinner, self.statusLabel, self.detailsLabel, self.retryButton,
                           self.releaseButton, self.downloadButton]) [stack addArrangedSubview:view];
    [stack addArrangedSubview:[self mxButtonWithTitle:MxUpdateLoc(@"MX_UPDATES_LATER") action:@selector(mxClose)]];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-24],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-48]
    ]];
    self.retryButton.hidden = self.releaseButton.hidden = self.downloadButton.hidden = YES;
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self mxCancel];
}

- (void)mxCancel {
    self.generation++;
    [self.task cancel];
    self.task = nil;
    [self.session invalidateAndCancel];
    self.session = nil;
    self.receivedData = nil;
}

- (void)mxClose {
    [self mxCancel];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)mxBeginCheck {
    // No caller except explicit presentation/retry; repeated taps share one task.
    if (self.task || !self.view.window) return;
    [self mxCancel];
    self.feed = nil;
    self.requestRejected = NO;
    self.retryButton.hidden = self.releaseButton.hidden = self.downloadButton.hidden = YES;
    self.statusLabel.text = MxUpdateLoc(@"MX_UPDATES_CHECKING");
    self.detailsLabel.text = nil;
    [self.spinner startAnimating];
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.timeoutIntervalForRequest = 8;
    configuration.timeoutIntervalForResource = 12;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    configuration.URLCache = nil;
    configuration.HTTPCookieStorage = nil;
    configuration.HTTPShouldSetCookies = NO;
    configuration.waitsForConnectivity = NO;
    self.session = [NSURLSession sessionWithConfiguration:configuration delegate:self
        delegateQueue:NSOperationQueue.mainQueue];
    self.receivedData = [NSMutableData data];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:MxUpdateFeedURL]];
    request.timeoutInterval = 8;
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    self.task = [self.session dataTaskWithRequest:request];
    [self.task resume];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    // A fixed public feed has no reason to redirect to another source.
    completionHandler(nil);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveResponse:(NSURLResponse *)response
    completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if (dataTask != self.task) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    BOOL valid = [response isKindOfClass:NSHTTPURLResponse.class] &&
        [(NSHTTPURLResponse *)response statusCode] == 200 &&
        [response.URL.absoluteString isEqualToString:MxUpdateFeedURL] &&
        response.expectedContentLength <= (int64_t)MxUpdateFeedByteLimit;
    if (!valid) self.requestRejected = YES;
    completionHandler(valid ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    if (dataTask != self.task) return;
    if (data.length > MxUpdateFeedByteLimit - self.receivedData.length) {
        self.requestRejected = YES;
        [dataTask cancel];
        return;
    }
    [self.receivedData appendData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (task != self.task) return;
    NSUInteger generation = self.generation;
    NSData *data = [self.receivedData copy];
    BOOL rejected = self.requestRejected;
    self.task = nil;
    self.receivedData = nil;
    self.session = nil;
    [session finishTasksAndInvalidate];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *feed = !error && !rejected ? MxUpdateParseFeed(data) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            MxUpdateCheckerController *strongSelf = weakSelf;
            if (!strongSelf || generation != strongSelf.generation || !strongSelf.view.window) return;
            [strongSelf.spinner stopAnimating];
            if (!feed) {
                NSString *key = rejected || !error ? @"MX_UPDATES_INVALID_FEED" :
                    (error.code == NSURLErrorTimedOut ? @"MX_UPDATES_TIMEOUT" : @"MX_UPDATES_ERROR");
                strongSelf.statusLabel.text = MxUpdateLoc(key);
                strongSelf.retryButton.hidden = NO;
                return;
            }
            [strongSelf mxShowFeed:feed];
        });
    });
}

- (void)mxShowFeed:(NSDictionary *)feed {
    self.feed = feed;
    NSString *version = feed[@"version"], *installed = MxBuildReleaseVersion();
    int order = 0;
    BOOL comparable = MxCompareReleaseVersions(installed.UTF8String, version.UTF8String, &order);
    NSString *statusKey = !comparable ? @"MX_UPDATES_UNKNOWN" : order < 0 ? @"MX_UPDATES_AVAILABLE" :
        order == 0 ? @"MX_UPDATES_LATEST" : @"MX_UPDATES_OLDER";
    NSString *format = MxUpdateLoc(statusKey);
    self.statusLabel.text = !comparable || order < 0 ? [NSString stringWithFormat:format, version] : format;
    NSMutableArray<NSString *> *details = [NSMutableArray array];
    if (installed) [details addObject:[NSString stringWithFormat:MxUpdateLoc(@"MX_UPDATES_INSTALLED"), installed]];
    NSString *dateText = feed[@"date"];
    if (dateText) {
        NSISO8601DateFormatter *parser = [NSISO8601DateFormatter new];
        NSDate *date = [parser dateFromString:dateText];
        if (!date) {
            parser.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
            date = [parser dateFromString:dateText];
        }
        if (date) {
            NSString *localizedDate = [NSDateFormatter localizedStringFromDate:date
                dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
            [details addObject:[NSString stringWithFormat:MxUpdateLoc(@"MX_UPDATES_RELEASE_DATE"), localizedDate]];
        }
    }
    [details addObject:feed[@"notes"] ?: MxUpdateLoc(@"MX_UPDATES_NO_NOTES")];
    self.detailsLabel.text = [details componentsJoinedByString:@"\n\n"];
    BOOL offerRelease = !comparable || order < 0;
    self.releaseButton.hidden = !offerRelease;
    [self.releaseButton setTitle:MxUpdateLoc([feed[@"specificRelease"] boolValue] ?
        @"MX_UPDATES_RELEASE" : @"MX_UPDATES_ALL_RELEASES") forState:UIControlStateNormal];
    self.downloadButton.hidden = !offerRelease || !feed[@"downloadURL"];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, self.statusLabel.text);
}

- (void)mxOpenRelease {
    NSURL *url = self.feed[@"releaseURL"];
    if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
}

- (void)mxDownload {
    NSURL *url = MxUpdateDownloadURL([self.feed[@"downloadURL"] absoluteString]);
    if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
}

@end

void MxPresentUpdateChecker(UIViewController *presenter) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ MxPresentUpdateChecker(presenter); });
        return;
    }
    if (!presenter.view.window || presenter.presentedViewController || MxActiveUpdateController) return;
    MxUpdateCheckerController *checker = [MxUpdateCheckerController new];
    MxActiveUpdateController = checker;
    MxContentSheetNavigationController *navigation =
        [[MxContentSheetNavigationController alloc] initWithRootViewController:checker];
    navigation.modalPresentationStyle = UIModalPresentationFormSheet;
    mxApplyClientThemeToViewController(navigation, presenter);
    mxProtectMenuController(navigation);
    [presenter presentViewController:navigation animated:YES completion:^{ [checker mxBeginCheck]; }];
}
