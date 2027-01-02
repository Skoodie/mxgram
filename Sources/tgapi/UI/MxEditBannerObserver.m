#import "MxEditBannerObserver.h"
#import "../Headers.h"
#import "../MxProtectionPolicy.h"
#import <CommonCrypto/CommonDigest.h>
#import <math.h>
#import <stdint.h>

static const NSUInteger mxEditFingerprintLimit = 200;

// This is a digest of a persisted row, not a new copy of message history or settings.
// Including ts and both texts keeps A -> B -> A distinct from a repeated wake-up.
static NSData *mxEditRowFingerprint(NSDictionary *row) {
    NSArray *identity = @[row[@"accountId"], row[@"peer"], row[@"id"], row[@"ts"],
        row[@"oldText"] ?: NSNull.null, row[@"newText"]];
    NSData *data = [NSJSONSerialization dataWithJSONObject:identity options:0 error:nil];
    if (!data || data.length > UINT32_MAX) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

static BOOL mxEditIsNumber(id value) {
    return [value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID();
}

static BOOL mxEditIsInteger(id value) {
    return mxEditIsNumber(value) && isfinite([value doubleValue]) &&
        [value compare:@([value longLongValue])] == NSOrderedSame;
}

static BOOL mxEditRowBelongsToOwner(NSDictionary *row, int64_t owner) {
    if (![row isKindOfClass:NSDictionary.class] || owner <= 0) return NO;
    if (!mxEditIsInteger(row[@"accountId"]) || [row[@"accountId"] longLongValue] != owner) return NO;
    if (!mxEditIsInteger(row[@"peer"]) || [row[@"peer"] longLongValue] == 0) return NO;
    if (!mxEditIsInteger(row[@"id"]) || [row[@"id"] longLongValue] <= 0 || [row[@"id"] longLongValue] > INT32_MAX) return NO;
    if (!mxEditIsNumber(row[@"ts"]) || !isfinite([row[@"ts"] doubleValue]) || [row[@"ts"] doubleValue] <= 0.0) return NO;
    if (![row[@"newText"] isKindOfClass:NSString.class]) return NO;
    if (row[@"oldText"] && ![row[@"oldText"] isKindOfClass:NSString.class]) return NO;
    return ![row[@"oldText"] isEqual:row[@"newText"]];
}

@interface MxEditBannerObserver ()
// Main-thread-only lifecycle state. Queued reads never inspect these properties.
@property(nonatomic) BOOL valid;
@property(nonatomic) BOOL foreground;
@property(nonatomic) BOOL enabled;
@property(nonatomic) uint64_t generation;
@property(nonatomic, copy) void (^handler)(NSDictionary *info);
@property(nonatomic, strong) dispatch_queue_t workQueue;
// Accessed only by workQueue. At most 200 fixed-size digests for each known owner.
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSMutableOrderedSet<NSData *> *> *fingerprints;
@end

@implementation MxEditBannerObserver

- (instancetype)initWithHandler:(void (^)(NSDictionary *))handler {
    NSAssert(NSThread.isMainThread, @"The edit banner observer belongs to the main thread");
    NSParameterAssert(handler);
    self = [super init];
    if (!self) return nil;
    _valid = YES;
    _foreground = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    _enabled = [NSUserDefaults.standardUserDefaults boolForKey:kEditBanner];
    _handler = [handler copy];
    _workQueue = dispatch_queue_create("mxgram.ui.edit-banner-baseline", DISPATCH_QUEUE_SERIAL);
    _fingerprints = [NSMutableDictionary dictionary];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(mxEdited:) name:@"MxMessageEditedRealtime" object:nil];
    [center addObserver:self selector:@selector(mxReset:) name:@"MxAccountDidChange" object:nil];
    [center addObserver:self selector:@selector(mxReset:) name:@"MxProtectionPolicyDidChange" object:nil];
    [center addObserver:self selector:@selector(mxBecameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(mxResignedActive:) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(mxDefaultsChanged:) name:NSUserDefaultsDidChangeNotification object:nil];
    [self resetBaseline];
    return self;
}

- (NSArray<NSNumber *> *)mxKnownOwners {
    NSMutableArray<NSNumber *> *owners = [NSMutableArray array];
    for (id value in MxProtectionKnownAccountIds())
        if (mxEditIsInteger(value) && [value longLongValue] > 0) [owners addObject:value];
    return owners;
}

// workQueue only. The notification is deliberately just a wake-up signal: an ID
// shared by two accounts never assigns ownership to the active account.
- (NSArray<NSDictionary *> *)mxDiscoverForOwners:(NSArray<NSNumber *> *)owners
                                   messageIds:(NSSet<NSNumber *> *)messageIds
                                     baseline:(BOOL)baseline {
    NSSet *known = [NSSet setWithArray:owners];
    for (NSNumber *owner in self.fingerprints.allKeys.copy)
        if (![known containsObject:owner]) [self.fingerprints removeObjectForKey:owner];
    NSMutableArray<NSDictionary *> *discovered = [NSMutableArray array];
    for (NSNumber *owner in owners) {
        @autoreleasepool {
            NSArray *rows = [TLParser editedMessagesLogForAccountId:owner.longLongValue];
            if (![rows isKindOfClass:NSArray.class]) continue;
            BOOL seed = baseline || self.fingerprints[owner] == nil;
            NSMutableOrderedSet<NSData *> *seen = self.fingerprints[owner];
            if (!seen || baseline) seen = [NSMutableOrderedSet orderedSet];
            self.fingerprints[owner] = seen;
            NSUInteger count = MIN(rows.count, mxEditFingerprintLimit);
            // Persisted order is newest first; show concurrent discoveries chronologically.
            for (NSUInteger offset = count; offset > 0; offset--) {
                NSDictionary *row = rows[offset - 1];
                if (!mxEditRowBelongsToOwner(row, owner.longLongValue)) continue;
                NSData *fingerprint = mxEditRowFingerprint(row);
                if (!fingerprint || [seen containsObject:fingerprint]) continue;
                [seen addObject:fingerprint];
                while (seen.count > mxEditFingerprintLimit) [seen removeObjectAtIndex:0];
                // Mark every discovered row before ID filtering, policy or UI suppression.
                if (!seed && [messageIds containsObject:row[@"id"]]) [discovered addObject:row];
            }
        }
    }
    return discovered;
}

- (void)resetBaseline {
    NSAssert(NSThread.isMainThread, @"The edit banner observer belongs to the main thread");
    if (!self.valid) return;
    self.generation++;
    NSArray *owners = [self mxKnownOwners];
    dispatch_async(self.workQueue, ^{
        [self mxDiscoverForOwners:owners messageIds:[NSSet set] baseline:YES];
    });
}

- (void)mxEdited:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        __weak MxEditBannerObserver *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf mxEdited:notification]; });
        return;
    }
    if (!self.valid) return;
    NSMutableSet<NSNumber *> *messageIds = [NSMutableSet set];
    id values = notification.userInfo[@"ids"];
    if ([values isKindOfClass:NSArray.class]) {
        for (id value in values) {
            if (mxEditIsInteger(value) && [value longLongValue] > 0 && [value longLongValue] <= INT32_MAX)
                [messageIds addObject:value];
        }
    }
    if (!messageIds.count) return;
    NSSet<NSNumber *> *requestedIds = [messageIds copy];
    NSArray *owners = [self mxKnownOwners];
    uint64_t generation = self.generation;
    uint64_t stateVersion = [TLParser accountStateVersion];
    int64_t visibleOwner = [TLParser confirmedActiveAccountId];
    BOOL show = self.foreground && self.enabled &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    dispatch_async(self.workQueue, ^{
        NSArray<NSDictionary *> *rows = [self mxDiscoverForOwners:owners messageIds:requestedIds baseline:NO];
        if (!show || !rows.count) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            for (NSDictionary *row in rows) {
                if (!self.valid || generation != self.generation || !self.foreground || !self.enabled) return;
                if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
                if (stateVersion != [TLParser accountStateVersion] || visibleOwner <= 0 ||
                    visibleOwner != [TLParser confirmedActiveAccountId]) return;
                int64_t owner = [row[@"accountId"] longLongValue];
                int64_t peer = [row[@"peer"] longLongValue];
                if (owner != visibleOwner || !MxProtectionShouldProtectEdit(owner, peer) ||
                    MxProtectionIsChatSilent(owner, peer)) continue;
                NSMutableDictionary *info = [@{
                    @"accountId": row[@"accountId"], @"peer": row[@"peer"], @"id": row[@"id"],
                    @"ts": row[@"ts"], @"newText": row[@"newText"],
                    @"accountStateVersion": @(stateVersion),
                    @"chatTitle": [row[@"peerName"] isKindOfClass:NSString.class] ? row[@"peerName"] : @"",
                    @"authorName": [row[@"authorName"] isKindOfClass:NSString.class] ? row[@"authorName"] : @""
                } mutableCopy];
                if ([row[@"oldText"] isKindOfClass:NSString.class]) info[@"oldText"] = row[@"oldText"];
                if (self.handler) self.handler(info);
            }
        });
    });
}

// Provenance limitation: the unchanged parser emits MxMessageEditedRealtime for
// newly saved versions discovered by trackVersions, including a newer historical
// response. Its IDs-only payload cannot distinguish that discovery from a live
// update. This bridge promises new-since-baseline persisted edits, not server-live
// provenance. It never manufactures an owner, original text or server timestamp.
- (void)mxReset:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        __weak MxEditBannerObserver *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf resetBaseline]; });
        return;
    }
    [self resetBaseline];
}

- (void)mxBecameActive:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        __weak MxEditBannerObserver *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf mxBecameActive:notification]; });
        return;
    }
    self.foreground = YES;
    [self resetBaseline];
}

- (void)mxResignedActive:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        __weak MxEditBannerObserver *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf mxResignedActive:notification]; });
        return;
    }
    self.foreground = NO;
    [self resetBaseline];
}

- (void)mxDefaultsChanged:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        __weak MxEditBannerObserver *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf mxDefaultsChanged:notification]; });
        return;
    }
    BOOL enabled = [NSUserDefaults.standardUserDefaults boolForKey:kEditBanner];
    if (enabled == self.enabled) return;
    self.enabled = enabled;
    [self resetBaseline];
}

- (void)invalidate {
    NSAssert(NSThread.isMainThread, @"The edit banner observer belongs to the main thread");
    self.valid = NO;
    self.generation++;
    self.handler = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    dispatch_async(self.workQueue, ^{ [self.fingerprints removeAllObjects]; });
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

@end
