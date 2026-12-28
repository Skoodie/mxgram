#import "Headers.h"
#import <objc/runtime.h>
#import <CoreLocation/CoreLocation.h>
#import <MapKit/MapKit.h>
#import <os/lock.h>
#include <stdatomic.h>

static atomic_bool sMxFakeLocEnabled = false;
static os_unfair_lock sMxFakeLocLock = OS_UNFAIR_LOCK_INIT;
static double sMxFakeLat = 0.0;
static double sMxFakeLon = 0.0;

static void mxRefreshFakeLocationCache(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL enabled = [defaults boolForKey:FAKE_LOCATION_ENABLED_KEY];
    double lat = [defaults doubleForKey:FAKE_LATITUDE_KEY];
    double lon = [defaults doubleForKey:FAKE_LONGITUDE_KEY];
    atomic_store(&sMxFakeLocEnabled, enabled);
    os_unfair_lock_lock(&sMxFakeLocLock);
    sMxFakeLat = lat;
    sMxFakeLon = lon;
    os_unfair_lock_unlock(&sMxFakeLocLock);
}

static BOOL mxGetFakeCoordinate(double *outLat, double *outLon) {
    if (!atomic_load(&sMxFakeLocEnabled)) return NO;
    os_unfair_lock_lock(&sMxFakeLocLock);
    double lat = sMxFakeLat;
    double lon = sMxFakeLon;
    os_unfair_lock_unlock(&sMxFakeLocLock);
    if (lat == 0.0 && lon == 0.0) return NO;
    if (outLat) *outLat = lat;
    if (outLon) *outLon = lon;
    return YES;
}

bool shouldFakeLocation() {
    return atomic_load(&sMxFakeLocEnabled);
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

    CLLocation *fakeLocation = [[CLLocation alloc] initWithLatitude:savedLatitude longitude:savedLongitude];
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
        CLLocation *fakeLocation = [[CLLocation alloc] initWithLatitude:savedLatitude longitude:savedLongitude];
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
        CLLocation *fakeLocation = [[CLLocation alloc] initWithLatitude:savedLatitude longitude:savedLongitude];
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
    mxRefreshFakeLocationCache();
    %init(LocationHooks,
          DeviceLocationManager = objc_getClass("DeviceLocationManager.DeviceLocationManager"));
    [MxFakeLocationManager shared];
}
