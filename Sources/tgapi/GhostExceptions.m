#import "GhostExceptions.h"
#import "Constants.h"
#import "Logger/Logger.h"
#import "Headers.h"

NSString *const kMxGhostExceptionId = @"id";
NSString *const kMxGhostExceptionName = @"name";
NSString *const kMxGhostExceptionUsername = @"username";
NSString *const kMxGhostExceptionCustom = @"customName";

NSString *const kMxGhostExceptionsChangedNotification =
    @"MxGhostExceptionsChanged";

@implementation MxGhostExceptions

// One lock guards both caches. Contention is negligible: reads only happen for
// requests that already passed the Ghost Mode gate, and writes only happen when
// the user taps something.
static NSObject *sLock = nil;
static NSMutableArray<NSDictionary *> *sEntries = nil;
static NSSet<NSString *> *sIdCache = nil;

static int64_t mxGhostUIAccountId(void) {
  return NSThread.isMainThread ? [TLParser confirmedActiveAccountId] : 0;
}

static BOOL mxGhostCanMutateUIAccount(int64_t accountId) {
  return accountId > 0 && accountId == mxGhostUIAccountId();
}

static NSString *mxGhostKey(int64_t accountId, int64_t peerId) {
  return [NSString stringWithFormat:@"%lld:%lld", (long long)accountId, (long long)peerId];
}

+ (void)initialize {
  if (self == [MxGhostExceptions class]) {
    sLock = [NSObject new];
  }
}

// Must be called with sLock held.
static void loadIfNeeded(void) {
  if (sEntries)
    return;

  // Legacy kGhostExceptions has no provable owner: leave it inactive.
  // Users must explicitly re-add peers for each account; never fan it out.
  NSArray *stored =
      [[NSUserDefaults standardUserDefaults] arrayForKey:kGhostExceptionsByAccount];
  sEntries = [NSMutableArray array];

  for (id entry in stored) {
    // Defensive: a malformed defaults value must not take the tweak down.
    if (![entry isKindOfClass:[NSDictionary class]])
      continue;
    NSNumber *peerId = entry[kMxGhostExceptionId];
    NSNumber *owner = entry[@"accountId"];
    if (![peerId isKindOfClass:[NSNumber class]] || peerId.longLongValue <= 0 ||
        ![owner isKindOfClass:NSNumber.class] || owner.longLongValue <= 0)
      continue;
    [sEntries addObject:entry];
  }

  NSMutableSet *ids = [NSMutableSet set];
  for (NSDictionary *entry in sEntries) {
    [ids addObject:mxGhostKey([entry[@"accountId"] longLongValue], [entry[kMxGhostExceptionId] longLongValue])];
  }
  sIdCache = ids;
}

// Must be called with sLock held.
static void persist(void) {
  NSMutableSet *ids = [NSMutableSet set];
  for (NSDictionary *entry in sEntries) {
    [ids addObject:mxGhostKey([entry[@"accountId"] longLongValue], [entry[kMxGhostExceptionId] longLongValue])];
  }
  sIdCache = ids;

  [[NSUserDefaults standardUserDefaults] setObject:[sEntries copy]
                                            forKey:kGhostExceptionsByAccount];

  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter]
        postNotificationName:kMxGhostExceptionsChangedNotification
                      object:nil];
  });
}

// Must be called with sLock held. Returns NSNotFound when absent.
static NSUInteger indexOfPeerId(int64_t accountId, int64_t peerId) {
  for (NSUInteger i = 0; i < sEntries.count; i++) {
    if ([sEntries[i][@"accountId"] longLongValue] == accountId && [sEntries[i][kMxGhostExceptionId] longLongValue] == peerId) {
      return i;
    }
  }
  return NSNotFound;
}

+ (BOOL)containsPeerId:(int64_t)peerId {
  return [self containsPeerId:peerId accountId:mxGhostUIAccountId()];
}

+ (BOOL)containsPeerId:(int64_t)peerId accountId:(int64_t)accountId {
  if (accountId <= 0 || peerId <= 0) return NO;
  @synchronized(sLock) {
    loadIfNeeded();
    return [sIdCache containsObject:mxGhostKey(accountId, peerId)];
  }
}

+ (void)addPeerId:(int64_t)peerId
             name:(NSString *)name
         username:(NSString *)username {
  [self addPeerId:peerId accountId:mxGhostUIAccountId() name:name username:username];
}

+ (void)addPeerId:(int64_t)peerId accountId:(int64_t)accountId
             name:(NSString *)name username:(NSString *)username {
  if (accountId <= 0 || peerId <= 0) return;

  NSUInteger count = 0;
  @synchronized(sLock) {
    loadIfNeeded();

    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[kMxGhostExceptionId] = @(peerId);
    entry[@"accountId"] = @(accountId);
    if (name.length)
      entry[kMxGhostExceptionName] = name;
    if (username.length)
      entry[kMxGhostExceptionUsername] = username;

    NSUInteger existing = indexOfPeerId(accountId, peerId);
    if (existing != NSNotFound) {
      // Re-adding refreshes name/username but keeps any manual rename.
      NSString *custom = sEntries[existing][kMxGhostExceptionCustom];
      if (custom.length)
        entry[kMxGhostExceptionCustom] = custom;
      sEntries[existing] = entry;
    } else {
      [sEntries addObject:entry];
    }

    persist();
    count = sEntries.count;
  }
  MX_LOG(MxLogLevelInfo, MxLogCatGhost, "Ghost exception updated", NULL, NULL, -1.0, (int64_t)count, NULL);
}

+ (void)removePeerId:(int64_t)peerId {
  [self removePeerId:peerId accountId:mxGhostUIAccountId()];
}

+ (void)removePeerId:(int64_t)peerId accountId:(int64_t)accountId {
  if (peerId <= 0 || !mxGhostCanMutateUIAccount(accountId)) return;
  NSUInteger count = 0;
  BOOL removed = NO;
  @synchronized(sLock) {
    loadIfNeeded();
    NSUInteger index = indexOfPeerId(accountId, peerId);
    if (index == NSNotFound)
      return;
    [sEntries removeObjectAtIndex:index];
    persist();
    count = sEntries.count;
    removed = YES;
  }
  if (removed) {
    MX_LOG(MxLogLevelInfo, MxLogCatGhost, "Ghost exception removed", NULL, NULL, -1.0, (int64_t)count, NULL);
  }
}

+ (void)setCustomName:(NSString *)customName forPeerId:(int64_t)peerId {
  [self setCustomName:customName forPeerId:peerId accountId:mxGhostUIAccountId()];
}

+ (void)setCustomName:(NSString *)customName forPeerId:(int64_t)peerId accountId:(int64_t)accountId {
  if (peerId <= 0 || !mxGhostCanMutateUIAccount(accountId)) return;
  @synchronized(sLock) {
    loadIfNeeded();
    NSUInteger index = indexOfPeerId(accountId, peerId);
    if (index == NSNotFound)
      return;

    NSMutableDictionary *entry = [sEntries[index] mutableCopy];
    NSString *trimmed = [customName
        stringByTrimmingCharactersInSet:[NSCharacterSet
                                            whitespaceAndNewlineCharacterSet]];
    if (trimmed.length) {
      entry[kMxGhostExceptionCustom] = trimmed;
    } else {
      [entry removeObjectForKey:kMxGhostExceptionCustom];
    }

    sEntries[index] = entry;
    persist();
  }
}

+ (NSArray<NSDictionary *> *)all {
  return [self allForAccountId:mxGhostUIAccountId()];
}

+ (NSArray<NSDictionary *> *)allForAccountId:(int64_t)accountId {
  if (accountId <= 0) return @[];
  @synchronized(sLock) {
    loadIfNeeded();
    NSPredicate *scope = [NSPredicate predicateWithBlock:^BOOL(NSDictionary *entry, __unused NSDictionary *bindings) {
      return [entry[@"accountId"] longLongValue] == accountId;
    }];
    return [sEntries filteredArrayUsingPredicate:scope];
  }
}

+ (void)resetAll {
  @synchronized(sLock) {
    sEntries = [NSMutableArray array];
    sIdCache = [NSSet set];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kGhostExceptions];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kGhostExceptionsByAccount];
  }
  MX_LOG_INFO(MxLogCatGhost, "Ghost exceptions reset");
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter]
        postNotificationName:kMxGhostExceptionsChangedNotification
                      object:nil];
  });
}

+ (NSString *)displayNameForEntry:(NSDictionary *)entry {
  NSString *custom = entry[kMxGhostExceptionCustom];
  if (custom.length)
    return custom;

  NSString *name = entry[kMxGhostExceptionName];
  if (name.length)
    return name;

  NSString *username = entry[kMxGhostExceptionUsername];
  if (username.length)
    return [@"@" stringByAppendingString:username];

  return [NSString
      stringWithFormat:@"ID %@", entry[kMxGhostExceptionId] ?: @"?"];
}

@end
