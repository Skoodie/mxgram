#import "Headers.h"
#import "MxSettingsHelpers.h"
#import <objc/runtime.h>
#import <CoreLocation/CoreLocation.h>
#import <MapKit/MapKit.h>
#import <os/lock.h>

static os_unfair_lock sMxFakeLocLock = OS_UNFAIR_LOCK_INIT;
static BOOL sMxFakeLocEnabled = NO;
static BOOL sMxHasFakeCoord = NO;
static double sMxFakeLat = 0.0;
static double sMxFakeLon = 0.0;

static void mxRefreshFakeLocationCache(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    double lat = 0.0;
    double lon = 0.0;
    BOOL hasValidCoord = mxReadSavedFakeCoordinate(defaults, &lat, &lon);
    BOOL enabled = [defaults boolForKey:FAKE_LOCATION_ENABLED_KEY];
    BOOL shouldClearFlag = (enabled && !hasValidCoord);
    if (shouldClearFlag) {
        enabled = NO;
    }
    BOOL effectiveEnabled = enabled && hasValidCoord;

    os_unfair_lock_lock(&sMxFakeLocLock);
    sMxFakeLocEnabled = effectiveEnabled;
    sMxHasFakeCoord = hasValidCoord;
    sMxFakeLat = hasValidCoord ? lat : 0.0;
    sMxFakeLon = hasValidCoord ? lon : 0.0;
    os_unfair_lock_unlock(&sMxFakeLocLock);

    if (shouldClearFlag) {
        // Re-check through the helper so a coordinate saved between the read
        // and this write is not overwritten with flag=NO.
        if (mxSyncFakeLocationFlagWithSavedCoordinate(defaults)) {
            MX_LOG_WARN(MxLogCatLocation, "Fake location cleared", "missing_valid_coord");
        }
    }
    MX_LOG(MxLogLevelVerbose, MxLogCatLocation, "Fake location cache refreshed",
           hasValidCoord ? "coord_valid" : "coord_missing", NULL, -1.0, effectiveEnabled ? 1 : 0, NULL);
}

static CLLocation *mxMakeFakeCLLocation(double latitude, double longitude) {
    return [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(latitude, longitude)
                                          altitude:0.0
                                horizontalAccuracy:10.0
                                  verticalAccuracy:-1.0
                                         timestamp:[NSDate date]];
}

static BOOL mxGetFakeCoordinate(double *outLat, double *outLon) {
    os_unfair_lock_lock(&sMxFakeLocLock);
    BOOL enabled = sMxFakeLocEnabled;
    BOOL hasCoord = sMxHasFakeCoord;
    double lat = sMxFakeLat;
    double lon = sMxFakeLon;
    os_unfair_lock_unlock(&sMxFakeLocLock);
    if (!enabled || !hasCoord || !mxIsValidCoordinate(lat, lon)) return NO;
    if (outLat) *outLat = lat;
    if (outLon) *outLon = lon;
    return YES;
}

bool shouldFakeLocation() {
    os_unfair_lock_lock(&sMxFakeLocLock);
    BOOL enabled = sMxFakeLocEnabled && sMxHasFakeCoord;
    os_unfair_lock_unlock(&sMxFakeLocLock);
    return enabled;
}

@interface MKCoreLocationProvider : NSObject
- (id)_clLocationManager;
@end

@interface MxFakeLocationManager : NSObject
@property (nonatomic, strong) NSHashTable<CLLocationManager *> *locationManagers;
@property (nonatomic, strong) NSTimer *lieToDelegateTimer;
+ (instancetype)shared;
- (void)registerManager:(CLLocationManager *)manager;
- (void)syncTimerState;
@end

@implementation MxFakeLocationManager

- (instancetype)init {
    self = [super init];
    if (self) {
        self.locationManagers = [NSHashTable weakObjectsHashTable];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self
               selector:@selector(appDidEnterBackground)
                   name:UIApplicationDidEnterBackgroundNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(appDidBecomeActive)
                   name:UIApplicationDidBecomeActiveNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(settingsDidChange)
                   name:NSUserDefaultsDidChangeNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(settingsDidChange)
                   name:@"MxLocationChanged"
                 object:nil];

        [self syncTimerState];
    }
    return self;
}

+ (instancetype)shared {
    static dispatch_once_t token;
    static MxFakeLocationManager *instance;
    dispatch_once(&token, ^{
        instance = [[MxFakeLocationManager alloc] init];
    });
    return instance;
}

- (void)registerManager:(CLLocationManager *)manager {
    if (!manager || ![manager isKindOfClass:[CLLocationManager class]]) return;
    @synchronized(self) {
        [self.locationManagers addObject:manager];
    }
}

- (void)stopTimer {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf stopTimer];
        });
        return;
    }
    if (self.lieToDelegateTimer) {
        [self.lieToDelegateTimer invalidate];
        self.lieToDelegateTimer = nil;
    }
}

- (void)setupTimer {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf setupTimer];
        });
        return;
    }
    if (!mxGetFakeCoordinate(NULL, NULL)) {
        [self stopTimer];
        return;
    }
    if (self.lieToDelegateTimer) return;
    __weak typeof(self) weakSelf = self;
    self.lieToDelegateTimer = [NSTimer scheduledTimerWithTimeInterval:20.0
                                                              repeats:YES
                                                                block:^(NSTimer * _Nonnull timer) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !mxGetFakeCoordinate(NULL, NULL)) {
            [timer invalidate];
            if (strongSelf) strongSelf.lieToDelegateTimer = nil;
            return;
        }
        [strongSelf lieToDelegates];
    }];
    self.lieToDelegateTimer.tolerance = 2.0;
}

- (void)syncTimerState {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf syncTimerState];
        });
        return;
    }
    if (mxGetFakeCoordinate(NULL, NULL) &&
        UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) {
        [self setupTimer];
    } else {
        [self stopTimer];
    }
}

- (void)settingsDidChange {
    mxRefreshFakeLocationCache();
    [self syncTimerState];
}

- (void)lieToDelegates {
    double savedLatitude = 0.0, savedLongitude = 0.0;
    if (!mxGetFakeCoordinate(&savedLatitude, &savedLongitude)) {
        [self stopTimer];
        return;
    }

    NSArray *managers = nil;
    @synchronized(self) {
        managers = [self.locationManagers allObjects];
    }
    if (managers.count == 0) return;

    CLLocation *fakeLocation = mxMakeFakeCLLocation(savedLatitude, savedLongitude);
    NSArray *fakeLocations = @[fakeLocation];

    for (CLLocationManager *manager in managers) {
        if (!manager) continue;
        id<CLLocationManagerDelegate> delegate = manager.delegate;
        if (!delegate) continue;
        if ([delegate respondsToSelector:@selector(locationManager:didUpdateLocations:)]) {
            [delegate locationManager:manager didUpdateLocations:fakeLocations];
        }
    }
}

- (void)appDidEnterBackground {
    [self stopTimer];
}

- (void)appDidBecomeActive {
    [self syncTimerState];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.lieToDelegateTimer invalidate];
    self.lieToDelegateTimer = nil;
}

@end

%group LocationHooks

%hook DeviceLocationManager

- (void)locationManager:(id)manager didUpdateLocations:(id)locations {
    double savedLatitude = 0.0, savedLongitude = 0.0;
    if (mxGetFakeCoordinate(&savedLatitude, &savedLongitude)) {
        CLLocation *fakeLocation = mxMakeFakeCLLocation(savedLatitude, savedLongitude);
        %orig(manager, @[fakeLocation]);
        return;
    }
    %orig;
}

%end

%hook MKCoreLocationProvider

- (void)locationManager:(id)manager didUpdateLocations:(id)locations {
    double savedLatitude = 0.0, savedLongitude = 0.0;
    if (mxGetFakeCoordinate(&savedLatitude, &savedLongitude)) {
        CLLocation *fakeLocation = mxMakeFakeCLLocation(savedLatitude, savedLongitude);
        %orig(manager, @[fakeLocation]);
        return;
    }
    %orig;
}

- (id)initWithCLLocationManager:(id)locationManager {
    self = %orig;
    if (self) {
        MxFakeLocationManager *mgr = [MxFakeLocationManager shared];
        [mgr registerManager:(CLLocationManager *)locationManager];

        __weak MKCoreLocationProvider *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong MKCoreLocationProvider *strongSelf = weakSelf;
            if (!strongSelf) return;
            CLLocationManager *innerLocationManager = [strongSelf _clLocationManager];
            if (innerLocationManager) {
                [[MxFakeLocationManager shared] registerManager:innerLocationManager];
            }
        });
    }
    return self;
}

%end

%hook CLLocationManager

- (id)init {
    self = %orig;
    if (self) {
        [[MxFakeLocationManager shared] registerManager:self];
    }
    return self;
}

- (void)setDelegate:(id)delegate {
    %orig;
    [[MxFakeLocationManager shared] registerManager:self];
}

%end

%end // LocationHooks

__attribute__((constructor))
static void initLocationHooks() {
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) {
        return;
    }
    if (mxIsSafeModeThisLaunch()) {
        return;
    }
    mxRefreshFakeLocationCache();
    %init(LocationHooks,
          DeviceLocationManager = objc_getClass("DeviceLocationManager.DeviceLocationManager"));
    MxDebugLogSetModuleStatus("FakeLocation", YES, "LocationHooks initialized");
    MX_LOG_INFO(MxLogCatHooks, "LocationHooks installed");
    [MxFakeLocationManager shared];
}
