#import "GhostExceptions.h"
#import "Headers.h"
#import "MxProtectionPolicy.h"
#import "Constants.h"
#import "Logger/Logger.h"

NSString *const kMxGhostExceptionId = @"id";
NSString *const kMxGhostExceptionAccountId = @"accountId";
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
static NSMutableDictionary<NSNumber *, NSMutableSet<NSNumber *> *> *sIdCache = nil;

+ (void)initialize {
  if (self == [MxGhostExceptions class]) {
    sLock = [NSObject new];
  }
}

// Must be called with sLock held.
static void rebuildCacheLocked(void) {
  NSMutableDictionary<NSNumber *, NSMutableSet<NSNumber *> *> *cache =
      [NSMutableDictionary dictionary];
  for (NSDictionary *entry in sEntries) {
    NSNumber *acc = entry[kMxGhostExceptionAccountId];
    NSNumber *peer = entry[kMxGhostExceptionId];
    if (![acc isKindOfClass:[NSNumber class]] || ![peer isKindOfClass:[NSNumber class]]) continue;
    if (acc.longLongValue <= 0) continue; // legacy unscoped entries never match
    NSMutableSet<NSNumber *> *set = cache[acc];
    if (!set) {
      set = [NSMutableSet set];
      cache[acc] = set;
    }
    [set addObject:peer];
  }
  sIdCache = cache;
}

// Must be called with sLock held.
static void loadIfNeeded(void) {
  if (sEntries)
    return;

  NSArray *stored =
      [[NSUserDefaults standardUserDefaults] arrayForKey:kGhostExceptions];
  sEntries = [NSMutableArray array];

  // Legacy entries have no accountId. Only migrate them when there is a single
  // confirmed account; otherwise keep them unscoped/hidden rather than guess.
  int64_t active = [TLParser confirmedActiveAccountId];
  int64_t legacyAccountId = 0;
  if (active > 0 && [MxProtectionKnownAccountIds() count] <= 1) {
    legacyAccountId = active;
  }
  BOOL migrated = NO;

  for (id entry in stored) {
    // Defensive: a malformed defaults value must not take the tweak down.
    if (![entry isKindOfClass:[NSDictionary class]])
      continue;
    NSNumber *peerId = entry[kMxGhostExceptionId];
    if (![peerId isKindOfClass:[NSNumber class]])
      continue;
    NSMutableDictionary *normalized = [entry mutableCopy];
    NSNumber *accNum = entry[kMxGhostExceptionAccountId];
    int64_t accId = [accNum isKindOfClass:[NSNumber class]] ? accNum.longLongValue : 0;
    if (accId <= 0) {
      if (legacyAccountId > 0) {
        accId = legacyAccountId;
        migrated = YES;
      } else {
        accId = 0;
      }
    }
    normalized[kMxGhostExceptionAccountId] = @(accId);
    [sEntries addObject:[normalized copy]];
  }
  rebuildCacheLocked();
  if (migrated) {
    [[NSUserDefaults standardUserDefaults] setObject:[sEntries copy]
                                              forKey:kGhostExceptions];
  }
}

// Must be called with sLock held.
static void persistLocked(void) {
  rebuildCacheLocked();
  [[NSUserDefaults standardUserDefaults] setObject:[sEntries copy]
                                            forKey:kGhostExceptions];
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter]
        postNotificationName:kMxGhostExceptionsChangedNotification
                      object:nil];
  });
}

// Must be called with sLock held. Returns NSNotFound when absent.
static NSUInteger indexOfPeerId(int64_t peerId, int64_t accountId) {
  if (peerId == 0 || accountId <= 0) return NSNotFound;
  for (NSUInteger i = 0; i < sEntries.count; i++) {
    NSDictionary *entry = sEntries[i];
    NSNumber *acc = entry[kMxGhostExceptionAccountId];
    if (![acc isKindOfClass:[NSNumber class]] || acc.longLongValue != accountId) continue;
    if ([entry[kMxGhostExceptionId] longLongValue] == peerId) {
      return i;
    }
  }
  return NSNotFound;
}

+ (BOOL)containsPeerId:(int64_t)peerId accountId:(int64_t)accountId {
  if (peerId == 0 || accountId <= 0)
    return NO;
  @synchronized(sLock) {
    loadIfNeeded();
    NSMutableSet<NSNumber *> *set = sIdCache[@(accountId)];
    return [set containsObject:@(peerId)];
  }
}

+ (BOOL)containsPeerId:(int64_t)peerId {
  int64_t accountId = [TLParser confirmedActiveAccountId];
  if (accountId <= 0) return NO;
  return [self containsPeerId:peerId accountId:accountId];
}

+ (void)addPeerId:(int64_t)peerId
        accountId:(int64_t)accountId
             name:(NSString *)name
         username:(NSString *)username {
  if (peerId == 0 || accountId <= 0)
    return;

  NSUInteger logCount = 0;
  @synchronized(sLock) {
    loadIfNeeded();

    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[kMxGhostExceptionId] = @(peerId);
    entry[kMxGhostExceptionAccountId] = @(accountId);
    if (name.length)
      entry[kMxGhostExceptionName] = name;
    if (username.length)
      entry[kMxGhostExceptionUsername] = username;

    NSUInteger existing = indexOfPeerId(peerId, accountId);
    if (existing != NSNotFound) {
      // Re-adding refreshes name/username but keeps any manual rename.
      NSString *custom = sEntries[existing][kMxGhostExceptionCustom];
      if (custom.length)
        entry[kMxGhostExceptionCustom] = custom;
      sEntries[existing] = entry;
    } else {
      [sEntries addObject:entry];
    }

    persistLocked();
    logCount = sEntries.count;
  }
  MX_LOG(MxLogLevelInfo, MxLogCatGhost, "Ghost exception updated", NULL, NULL, -1.0, (int64_t)logCount, NULL);
}

+ (void)addPeerId:(int64_t)peerId
             name:(NSString *)name
         username:(NSString *)username {
  int64_t accountId = [TLParser confirmedActiveAccountId];
  if (accountId <= 0) return;
  [self addPeerId:peerId accountId:accountId name:name username:username];
}

+ (void)removePeerId:(int64_t)peerId accountId:(int64_t)accountId {
  if (peerId == 0 || accountId <= 0) return;
  NSUInteger logCount = 0;
  BOOL removed = NO;
  @synchronized(sLock) {
    loadIfNeeded();
    NSUInteger index = indexOfPeerId(peerId, accountId);
    if (index == NSNotFound)
      return;
    [sEntries removeObjectAtIndex:index];
    persistLocked();
    removed = YES;
    logCount = sEntries.count;
  }
  if (removed) {
    MX_LOG(MxLogLevelInfo, MxLogCatGhost, "Ghost exception removed", NULL, NULL, -1.0, (int64_t)logCount, NULL);
  }
}

+ (void)removePeerId:(int64_t)peerId {
  int64_t accountId = [TLParser confirmedActiveAccountId];
  if (accountId <= 0) return;
  [self removePeerId:peerId accountId:accountId];
}

+ (void)setCustomName:(NSString *)customName
           forPeerId:(int64_t)peerId
           accountId:(int64_t)accountId {
  if (peerId == 0 || accountId <= 0) return;
  @synchronized(sLock) {
    loadIfNeeded();
    NSUInteger index = indexOfPeerId(peerId, accountId);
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
    persistLocked();
  }
}

+ (void)setCustomName:(NSString *)customName forPeerId:(int64_t)peerId {
  int64_t accountId = [TLParser confirmedActiveAccountId];
  if (accountId <= 0) return;
  [self setCustomName:customName forPeerId:peerId accountId:accountId];
}

+ (NSArray<NSDictionary *> *)allForAccountId:(int64_t)accountId {
  if (accountId <= 0) return @[];
  @synchronized(sLock) {
    loadIfNeeded();
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (NSDictionary *entry in sEntries) {
      NSNumber *acc = entry[kMxGhostExceptionAccountId];
      if ([acc isKindOfClass:[NSNumber class]] && acc.longLongValue == accountId) {
        [out addObject:entry];
      }
    }
    return [out copy];
  }
}

+ (NSArray<NSDictionary *> *)all {
  int64_t accountId = [TLParser confirmedActiveAccountId];
  if (accountId <= 0) return @[];
  return [self allForAccountId:accountId];
}

+ (void)resetAllForAccountId:(int64_t)accountId {
  if (accountId <= 0) return;
  @synchronized(sLock) {
    loadIfNeeded();
    NSMutableArray<NSDictionary *> *kept = [NSMutableArray array];
    for (NSDictionary *entry in sEntries) {
      NSNumber *acc = entry[kMxGhostExceptionAccountId];
      if ([acc isKindOfClass:[NSNumber class]] && acc.longLongValue == accountId) continue;
      [kept addObject:entry];
    }
    sEntries = kept;
    persistLocked();
  }
}

+ (void)resetAll {
  @synchronized(sLock) {
    sEntries = [NSMutableArray array];
    rebuildCacheLocked();
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kGhostExceptions];
  }
  MX_LOG_INFO(MxLogCatGhost, "Ghost exceptions reset");
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter]
        postNotificationName:kMxGhostExceptionsChangedNotification
                      object:nil];
  });
}

+ (NSString *)displayNameForEntry:(NSDictionary *)entry {
  if (![entry isKindOfClass:[NSDictionary class]]) return @"";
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
