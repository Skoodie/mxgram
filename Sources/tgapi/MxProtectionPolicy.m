#import "MxProtectionPolicy.h"
#import "Constants.h"
#import "Logger/Logger.h"
#import <os/lock.h>

NSString *const kMxProtectionPolicyKey = @"MxAccountProtectionPolicy";
NSString *const kMxKnownAccountsKey = @"MxKnownAccountIds";

typedef struct {
    BOOL antiDelete;
    BOOL antiEdit;
} MxPeerRuleFlags;

@interface MxCachedAccountRule : NSObject
@property (nonatomic, readonly) MxPeerRuleFlags blockedForUnknownPeer;
@property (nonatomic, assign) BOOL antiDelete;
@property (nonatomic, assign) BOOL antiEdit;
@property (nonatomic, assign) BOOL hasExplicitFlags;
@property (nonatomic, assign) MxChatProtectionMode chatMode;
@property (nonatomic, strong) NSDictionary<NSString *, NSDictionary *> *peers;
@property (nonatomic, copy) NSSet<NSString *> *silentPeers;
@end

@implementation MxCachedAccountRule
@synthesize peers = _peers;

// Recompute only when rules change, never scan the chat list per incoming message.
- (void)setPeers:(NSDictionary<NSString *, NSDictionary *> *)peers {
    MxPeerRuleFlags blocked = {NO, NO};
    for (NSDictionary *entry in peers.objectEnumerator) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        if (entry[@"antiDelete"] && ![entry[@"antiDelete"] boolValue]) blocked.antiDelete = YES;
        if (entry[@"antiEdit"] && ![entry[@"antiEdit"] boolValue]) blocked.antiEdit = YES;
        if (blocked.antiDelete && blocked.antiEdit) break;
    }
    _peers = peers;
    _blockedForUnknownPeer = blocked;
}
@end

static os_unfair_lock sPolicyLock = OS_UNFAIR_LOCK_INIT;
static BOOL sPolicyLoaded = NO;
static MxAccountProtectionMode sCachedMode = MxAccountProtectionModeAll;
static NSMutableDictionary<NSNumber *, MxCachedAccountRule *> *sCachedAccounts = nil;
static NSMutableOrderedSet<NSNumber *> *sKnownAccounts = nil;
static BOOL sGlobalAntiDelete = NO;
static BOOL sGlobalAntiEdit = NO;

NSString *MxProtectionPeerNamespaceKey(int64_t peerId) {
    if (peerId < -1000000000000LL) {
        int64_t cid = -peerId - 1000000000000LL;
        return [NSString stringWithFormat:@"channel:%lld", cid];
    }
    if (peerId < 0) {
        return [NSString stringWithFormat:@"group:%lld", -peerId];
    }
    if (peerId > 0) {
        return [NSString stringWithFormat:@"user:%lld", peerId];
    }
    return @"";
}

static NSString *mxProtectionModeString(MxAccountProtectionMode mode) {
    switch (mode) {
        case MxAccountProtectionModeSelected: return @"selected";
        case MxAccountProtectionModeOff:      return @"off";
        default:                              return @"all";
    }
}

static void mxReloadCacheLocked(NSUserDefaults *defaults) {
    if (!defaults) defaults = [NSUserDefaults standardUserDefaults];
    sGlobalAntiDelete = [defaults boolForKey:kAntiRevoke] || [defaults boolForKey:kAntiAutoDelete];
    sGlobalAntiEdit = [defaults boolForKey:kAntiEdit];

    NSDictionary *raw = [defaults dictionaryForKey:kMxProtectionPolicyKey];
    NSInteger modeVal = raw[@"mode"] ? [raw[@"mode"] integerValue] : MxAccountProtectionModeAll;
    if (modeVal < MxAccountProtectionModeAll || modeVal > MxAccountProtectionModeOff) {
        modeVal = MxAccountProtectionModeAll;
    }
    sCachedMode = (MxAccountProtectionMode)modeVal;

    sCachedAccounts = [NSMutableDictionary dictionary];
    NSDictionary *accDict = [raw[@"accounts"] isKindOfClass:[NSDictionary class]] ? raw[@"accounts"] : nil;
    for (id k in accDict) {
        int64_t accId = [k longLongValue];
        if (accId <= 0) continue;
        NSDictionary *entry = accDict[k];
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        MxCachedAccountRule *rule = [[MxCachedAccountRule alloc] init];
        rule.hasExplicitFlags = entry[@"hasExplicitFlags"] ? [entry[@"hasExplicitFlags"] boolValue] : NO;
        rule.antiDelete = entry[@"antiDelete"] ? [entry[@"antiDelete"] boolValue] : NO;
        rule.antiEdit = entry[@"antiEdit"] ? [entry[@"antiEdit"] boolValue] : NO;
        NSInteger cm = entry[@"chatMode"] ? [entry[@"chatMode"] integerValue] : MxChatProtectionModeAll;
        if (cm < MxChatProtectionModeAll || cm > MxChatProtectionModeOff) {
            cm = MxChatProtectionModeAll;
        }
        rule.chatMode = (MxChatProtectionMode)cm;
        if ([entry[@"peers"] isKindOfClass:[NSDictionary class]]) {
            rule.peers = [entry[@"peers"] copy];
        } else {
            rule.peers = @{};
        }
        NSMutableSet *silentPeers = [NSMutableSet set];
        if ([entry[@"silentPeers"] isKindOfClass:NSArray.class]) {
            for (id peerKey in entry[@"silentPeers"]) {
                if ([peerKey isKindOfClass:NSString.class] && [peerKey length] > 0)
                    [silentPeers addObject:peerKey];
            }
        }
        rule.silentPeers = silentPeers;
        sCachedAccounts[@(accId)] = rule;
    }

    sKnownAccounts = [NSMutableOrderedSet orderedSet];
    NSArray *savedKnown = [defaults arrayForKey:kMxKnownAccountsKey];
    if ([savedKnown isKindOfClass:[NSArray class]]) {
        for (id obj in savedKnown) {
            int64_t aid = [obj longLongValue];
            if (aid > 0) [sKnownAccounts addObject:@(aid)];
        }
    }
    // Saved per-account protection rules (sCachedAccounts) are configuration,
    // not proof that the account is still signed in. Logged-out accounts must
    // not be re-added to the active known-account list on reload.

    sPolicyLoaded = YES;
    MxDebugLogRecordProtectionStat(MxProtStatSettingsCacheReloads, 1);
    MxDebugLogSetProtectionStringStat("protectionMode", mxProtectionModeString(sCachedMode).UTF8String);
    MxDebugLogSetProtectionStatValue(MxProtStatKnownAccountsCount, (int64_t)sKnownAccounts.count);
    int64_t enDel = 0, enEdit = 0;
    for (NSNumber *aid in sKnownAccounts) {
        MxCachedAccountRule *r = sCachedAccounts[aid];
        if (sCachedMode == MxAccountProtectionModeAll) {
            if (sGlobalAntiDelete && (!r || r.chatMode != MxChatProtectionModeOff)) enDel++;
            if (sGlobalAntiEdit && (!r || r.chatMode != MxChatProtectionModeOff)) enEdit++;
        } else if (sCachedMode == MxAccountProtectionModeSelected && r && r.chatMode != MxChatProtectionModeOff) {
            if (r.antiDelete) enDel++;
            if (r.antiEdit) enEdit++;
        }
    }
    MxDebugLogSetProtectionStatValue(MxProtStatEnabledAntiDeleteAccounts, enDel);
    MxDebugLogSetProtectionStatValue(MxProtStatEnabledAntiEditAccounts, enEdit);
}

static void mxEnsureLoadedLocked(void) {
    if (!sPolicyLoaded) {
        mxReloadCacheLocked([NSUserDefaults standardUserDefaults]);
    }
}

static NSDictionary *mxSerializeLocked(void) {
    NSMutableDictionary *accountsOut = [NSMutableDictionary dictionary];
    for (NSNumber *aid in sCachedAccounts) {
        MxCachedAccountRule *r = sCachedAccounts[aid];
        accountsOut[[NSString stringWithFormat:@"%lld", aid.longLongValue]] = @{
            @"hasExplicitFlags": @(r.hasExplicitFlags),
            @"antiDelete": @(r.antiDelete),
            @"antiEdit": @(r.antiEdit),
            @"chatMode": @(r.chatMode),
            @"peers": r.peers ?: @{},
            @"silentPeers": r.silentPeers.allObjects ?: @[],
        };
    }
    return @{
        @"version": @1,
        @"mode": @(sCachedMode),
        @"accounts": accountsOut,
    };
}

static void mxPersistLocked(void) {
    NSDictionary *serialized = mxSerializeLocked();
    NSArray *knownArr = [sKnownAccounts array];
    NSUserDefaults *std = [NSUserDefaults standardUserDefaults];
    [std setObject:serialized forKey:kMxProtectionPolicyKey];
    [std setObject:knownArr forKey:kMxKnownAccountsKey];

    // Update anonymized counters
    MxDebugLogSetProtectionStringStat("protectionMode", mxProtectionModeString(sCachedMode).UTF8String);
    MxDebugLogSetProtectionStatValue(MxProtStatKnownAccountsCount, (int64_t)sKnownAccounts.count);
    int64_t enDel = 0, enEdit = 0;
    for (NSNumber *aid in sKnownAccounts) {
        MxCachedAccountRule *r = sCachedAccounts[aid];
        if (sCachedMode == MxAccountProtectionModeAll) {
            if (sGlobalAntiDelete && (!r || r.chatMode != MxChatProtectionModeOff)) enDel++;
            if (sGlobalAntiEdit && (!r || r.chatMode != MxChatProtectionModeOff)) enEdit++;
        } else if (sCachedMode == MxAccountProtectionModeSelected && r && r.chatMode != MxChatProtectionModeOff) {
            if (r.antiDelete) enDel++;
            if (r.antiEdit) enEdit++;
        }
    }
    MxDebugLogSetProtectionStatValue(MxProtStatEnabledAntiDeleteAccounts, enDel);
    MxDebugLogSetProtectionStatValue(MxProtStatEnabledAntiEditAccounts, enEdit);
}

static BOOL mxEvalRuleForFeature(MxAccountProtectionMode mode,
                                 BOOL globalEnabled,
                                 MxCachedAccountRule *rule,
                                 int64_t accountId,
                                 int64_t peerId,
                                 BOOL isDelete,
                                 BOOL isNSE) {
    if (isNSE) {
        MxDebugLogRecordProtectionStat(MxProtStatNSEChecks, 1);
    } else {
        MxDebugLogRecordProtectionStat(MxProtStatChecks, 1);
    }
    if (!globalEnabled) return NO;
    if (mode == MxAccountProtectionModeOff) {
        MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedDisabled, 1);
        return NO;
    }
    if (accountId <= 0) {
        // Strict rule: never attribute unknown event to arbitrary active account.
        MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedUnknown, 1);
        return NO;
    }
    // Always respect explicit per-account OFF flags when set, even in All mode.
    if (mode == MxAccountProtectionModeSelected) {
        if (!rule) {
            // New/unconfigured account defaults to OFF in Selected mode.
            MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedDisabled, 1);
            return NO;
        }
        BOOL accFlag = isDelete ? rule.antiDelete : rule.antiEdit;
        if (!accFlag) {
            MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedDisabled, 1);
            return NO;
        }
    } else if (rule && rule.hasExplicitFlags) {
        BOOL accFlag = isDelete ? rule.antiDelete : rule.antiEdit;
        if (!accFlag) {
            MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedDisabled, 1);
            return NO;
        }
    }

    if (rule) {
        if (rule.chatMode == MxChatProtectionModeOff) {
            MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedDisabled, 1);
            if (!isNSE && MxDebugLogShouldLog(MxLogLevelDebug, MxLogCatCore)) {
                MX_LOG_DEBUG(MxLogCatCore, "Chat protection disabled");
            }
            return NO;
        }
        if (peerId == 0) {
            MxPeerRuleFlags blocked = rule.blockedForUnknownPeer;
            if (rule.chatMode == MxChatProtectionModeSelected ||
                (isDelete ? blocked.antiDelete : blocked.antiEdit)) {
                MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedUnknown, 1);
                if (!isNSE && MxDebugLogShouldLog(MxLogLevelDebug, MxLogCatCore)) {
                    MX_LOG_DEBUG(MxLogCatCore, "Unknown peer rejected");
                }
                return NO;
            }
        }
        if (rule.chatMode == MxChatProtectionModeSelected) {
            NSString *pk = MxProtectionPeerNamespaceKey(peerId);
            NSDictionary *pr = rule.peers[pk];
            if (![pr isKindOfClass:[NSDictionary class]]) {
                MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedDisabled, 1);
                return NO;
            }
            BOOL peerFlag = isDelete
                ? (pr[@"antiDelete"] ? [pr[@"antiDelete"] boolValue] : YES)
                : (pr[@"antiEdit"] ? [pr[@"antiEdit"] boolValue] : YES);
            if (!peerFlag) {
                MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedDisabled, 1);
                return NO;
            }
        } else if (rule.chatMode == MxChatProtectionModeAllExcept || rule.chatMode == MxChatProtectionModeAll) {
            // In BOTH All and AllExcept modes, respect explicit per-peer overrides
            // (so the shield button "Disable for this chat" works immediately!).
            if (peerId != 0 && rule.peers.count > 0) {
                NSString *pk = MxProtectionPeerNamespaceKey(peerId);
                NSDictionary *pr = rule.peers[pk];
                if ([pr isKindOfClass:[NSDictionary class]]) {
                    BOOL peerFlag = isDelete
                        ? (pr[@"antiDelete"] ? [pr[@"antiDelete"] boolValue] : YES)
                        : (pr[@"antiEdit"] ? [pr[@"antiEdit"] boolValue] : YES);
                    if (!peerFlag) {
                        MxDebugLogRecordProtectionStat(isNSE ? MxProtStatNSESkippedDisabled : MxProtStatSkippedDisabled, 1);
                        if (!isNSE && MxDebugLogShouldLog(MxLogLevelDebug, MxLogCatCore)) {
                            MX_LOG_DEBUG(MxLogCatCore, isDelete ? "Delete skipped by chat policy" : "Edit skipped by chat policy");
                        }
                        return NO;
                    }
                }
            }
        }
    }

    if (!isNSE) {
        MxDebugLogRecordProtectionStat(isDelete ? MxProtStatAllowedDelete : MxProtStatAllowedEdit, 1);
    }
    return YES;
}

BOOL MxProtectionShouldProtectDelete(int64_t accountId, int64_t peerId) {
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    MxAccountProtectionMode mode = sCachedMode;
    BOOL glob = sGlobalAntiDelete;
    MxCachedAccountRule *rule = (accountId > 0) ? sCachedAccounts[@(accountId)] : nil;
    // Evaluate while holding the lock: rule fields/peers are mutated by UI
    // updates and must not be read after unlocking.
    BOOL result = mxEvalRuleForFeature(mode, glob, rule, accountId, peerId, YES, NO);
    os_unfair_lock_unlock(&sPolicyLock);
    return result;
}

BOOL MxProtectionShouldProtectEdit(int64_t accountId, int64_t peerId) {
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    MxAccountProtectionMode mode = sCachedMode;
    BOOL glob = sGlobalAntiEdit;
    MxCachedAccountRule *rule = (accountId > 0) ? sCachedAccounts[@(accountId)] : nil;
    BOOL result = mxEvalRuleForFeature(mode, glob, rule, accountId, peerId, NO, NO);
    os_unfair_lock_unlock(&sPolicyLock);
    return result;
}

BOOL MxProtectionShouldCacheMessage(int64_t accountId, int64_t peerId) {
    return MxProtectionShouldProtectDelete(accountId, peerId) ||
           MxProtectionShouldProtectEdit(accountId, peerId);
}

static BOOL mxEvalFromDefaults(NSUserDefaults *defaults, int64_t accountId, int64_t peerId, BOOL isDelete) {
    if (!defaults) return NO;
    BOOL glob = isDelete
        ? ([defaults boolForKey:kAntiRevoke] || [defaults boolForKey:kAntiAutoDelete])
        : [defaults boolForKey:kAntiEdit];
    if (!glob) return NO;

    NSDictionary *raw = [defaults dictionaryForKey:kMxProtectionPolicyKey];
    MxAccountProtectionMode mode = raw[@"mode"] ? (MxAccountProtectionMode)[raw[@"mode"] integerValue] : MxAccountProtectionModeAll;
    MxCachedAccountRule *rule = nil;
    if (accountId > 0 && [raw[@"accounts"] isKindOfClass:[NSDictionary class]]) {
        NSDictionary *entry = raw[@"accounts"][[NSString stringWithFormat:@"%lld", accountId]];
        if ([entry isKindOfClass:[NSDictionary class]]) {
            rule = [[MxCachedAccountRule alloc] init];
            rule.hasExplicitFlags = entry[@"hasExplicitFlags"] ? [entry[@"hasExplicitFlags"] boolValue] : NO;
            rule.antiDelete = entry[@"antiDelete"] ? [entry[@"antiDelete"] boolValue] : NO;
            rule.antiEdit = entry[@"antiEdit"] ? [entry[@"antiEdit"] boolValue] : NO;
            rule.chatMode = entry[@"chatMode"] ? (MxChatProtectionMode)[entry[@"chatMode"] integerValue] : MxChatProtectionModeAll;
            rule.peers = [entry[@"peers"] isKindOfClass:[NSDictionary class]] ? entry[@"peers"] : @{};
        }
    }
    return mxEvalRuleForFeature(mode, glob, rule, accountId, peerId, isDelete, YES);
}

BOOL MxProtectionShouldProtectDeleteForDefaults(NSUserDefaults *defaults, int64_t accountId, int64_t peerId) {
    return mxEvalFromDefaults(defaults, accountId, peerId, YES);
}

BOOL MxProtectionShouldProtectEditForDefaults(NSUserDefaults *defaults, int64_t accountId, int64_t peerId) {
    return mxEvalFromDefaults(defaults, accountId, peerId, NO);
}

BOOL MxProtectionShouldCacheMessageForDefaults(NSUserDefaults *defaults, int64_t accountId, int64_t peerId) {
    return mxEvalFromDefaults(defaults, accountId, peerId, YES) ||
           mxEvalFromDefaults(defaults, accountId, peerId, NO);
}

int64_t MxProtectionResolveMappedUserId(NSUserDefaults *defaults, int64_t rawAccountId, NSString *accountNamespace) {
    if (rawAccountId == 0) return 0;
    if ([accountNamespace isEqualToString:@"tg_user_id"] && rawAccountId > 0) {
        return rawAccountId;
    }
    if (!defaults) return 0;
    NSDictionary *map = [defaults dictionaryForKey:@"MxAccountMappingTable"];
    if (![map isKindOfClass:[NSDictionary class]]) return 0;
    id mapped = map[[NSString stringWithFormat:@"%lld", rawAccountId]];
    if ([mapped respondsToSelector:@selector(longLongValue)]) {
        int64_t uid = [mapped longLongValue];
        if (uid > 0) return uid;
    }
    return 0;
}

MxAccountProtectionMode MxProtectionGetMode(void) {
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    MxAccountProtectionMode m = sCachedMode;
    os_unfair_lock_unlock(&sPolicyLock);
    return m;
}

void MxProtectionSetMode(MxAccountProtectionMode mode) {
    if (mode < MxAccountProtectionModeAll || mode > MxAccountProtectionModeOff) {
        mode = MxAccountProtectionModeAll;
    }
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    sCachedMode = mode;
    mxPersistLocked();
    MxDebugLogRecordProtectionStat(MxProtStatSettingsCacheReloads, 1);
    os_unfair_lock_unlock(&sPolicyLock);
    MX_LOG_INFO(MxLogCatCore, "Protection rule updated");
    MX_LOG_DEBUG(MxLogCatCore, "Protection cache reloaded");
    MxProtectionSyncToSharedGroup();
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MxProtectionPolicyDidChange" object:nil];
}

NSDictionary *MxProtectionGetAccountRule(int64_t accountId) {
    if (accountId <= 0) return @{@"antiDelete": @NO, @"antiEdit": @NO, @"chatMode": @(MxChatProtectionModeAll), @"peers": @{}};
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    MxCachedAccountRule *r = sCachedAccounts[@(accountId)];
    NSDictionary *res = r
        ? @{@"hasExplicitFlags": @(r.hasExplicitFlags), @"antiDelete": @(r.antiDelete), @"antiEdit": @(r.antiEdit), @"chatMode": @(r.chatMode), @"peers": [r.peers copy] ?: @{}}
        : @{@"antiDelete": @NO, @"antiEdit": @NO, @"chatMode": @(MxChatProtectionModeAll), @"peers": @{}};
    os_unfair_lock_unlock(&sPolicyLock);
    return res;
}

void MxProtectionSetAccountFlags(int64_t accountId, BOOL antiDelete, BOOL antiEdit) {
    if (accountId <= 0) return;
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    [sKnownAccounts addObject:@(accountId)];
    MxCachedAccountRule *r = sCachedAccounts[@(accountId)];
    if (!r) {
        r = [[MxCachedAccountRule alloc] init];
        r.chatMode = MxChatProtectionModeAll;
        r.peers = @{};
        sCachedAccounts[@(accountId)] = r;
    }
    r.hasExplicitFlags = YES;
    r.antiDelete = antiDelete;
    r.antiEdit = antiEdit;
    mxPersistLocked();
    MxDebugLogRecordProtectionStat(MxProtStatSettingsCacheReloads, 1);
    os_unfair_lock_unlock(&sPolicyLock);
    MX_LOG_INFO(MxLogCatCore, "Protection rule updated");
    MX_LOG_DEBUG(MxLogCatCore, "Protection cache reloaded");
    MxProtectionSyncToSharedGroup();
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MxProtectionPolicyDidChange" object:nil];
}

void MxProtectionSetAccountChatMode(int64_t accountId, MxChatProtectionMode chatMode) {
    if (accountId <= 0) return;
    if (chatMode < MxChatProtectionModeAll || chatMode > MxChatProtectionModeOff) {
        chatMode = MxChatProtectionModeAll;
    }
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    [sKnownAccounts addObject:@(accountId)];
    MxCachedAccountRule *r = sCachedAccounts[@(accountId)];
    if (!r) {
        r = [[MxCachedAccountRule alloc] init];
        // Inherit existing global flags when switching chat mode on an account.
        r.antiDelete = sGlobalAntiDelete;
        r.antiEdit = sGlobalAntiEdit;
        r.peers = @{};
        sCachedAccounts[@(accountId)] = r;
    }
    r.chatMode = chatMode;
    mxPersistLocked();
    MxDebugLogRecordProtectionStat(MxProtStatSettingsCacheReloads, 1);
    os_unfair_lock_unlock(&sPolicyLock);
    MX_LOG_INFO(MxLogCatCore, "Protection rule updated");
    MX_LOG_DEBUG(MxLogCatCore, "Protection cache reloaded");
    MxProtectionSyncToSharedGroup();
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MxProtectionPolicyDidChange" object:nil];
}

NSDictionary *MxProtectionGetPeerRule(int64_t accountId, int64_t peerId) {
    if (accountId <= 0 || peerId == 0) return nil;
    NSString *pk = MxProtectionPeerNamespaceKey(peerId);
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    MxCachedAccountRule *r = sCachedAccounts[@(accountId)];
    NSDictionary *pr = r ? [r.peers[pk] copy] : nil;
    os_unfair_lock_unlock(&sPolicyLock);
    return pr;
}

void MxProtectionSetPeerRule(int64_t accountId, int64_t peerId, BOOL antiDelete, BOOL antiEdit) {
    if (accountId <= 0 || peerId == 0) return;
    NSString *pk = MxProtectionPeerNamespaceKey(peerId);
    NSString *ns = (peerId < -1000000000000LL) ? @"channel" : ((peerId < 0) ? @"group" : @"user");
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    [sKnownAccounts addObject:@(accountId)];
    MxCachedAccountRule *r = sCachedAccounts[@(accountId)];
    if (!r) {
        r = [[MxCachedAccountRule alloc] init];
        r.antiDelete = sGlobalAntiDelete;
        r.antiEdit = sGlobalAntiEdit;
        r.chatMode = MxChatProtectionModeAll;
        r.peers = @{};
        sCachedAccounts[@(accountId)] = r;
    }
    NSMutableDictionary *mp = [r.peers mutableCopy] ?: [NSMutableDictionary dictionary];
    mp[pk] = @{
        @"antiDelete": @(antiDelete),
        @"antiEdit": @(antiEdit),
        @"peerId": @(peerId),
        @"ns": ns,
    };
    r.peers = [mp copy];
    mxPersistLocked();
    MxDebugLogRecordProtectionStat(MxProtStatSettingsCacheReloads, 1);
    os_unfair_lock_unlock(&sPolicyLock);
    MX_LOG_INFO(MxLogCatCore, "Protection rule updated");
    MX_LOG_DEBUG(MxLogCatCore, "Protection cache reloaded");
    MxProtectionSyncToSharedGroup();
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MxProtectionPolicyDidChange" object:nil];
}

BOOL MxProtectionIsChatSilent(int64_t accountId, int64_t peerId) {
    if (accountId <= 0 || peerId == 0) return NO;
    NSString *key = MxProtectionPeerNamespaceKey(peerId);
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    BOOL silent = [sCachedAccounts[@(accountId)].silentPeers containsObject:key];
    os_unfair_lock_unlock(&sPolicyLock);
    return silent;
}

void MxProtectionSetChatSilent(int64_t accountId, int64_t peerId, BOOL silent) {
    if (accountId <= 0 || peerId == 0) return;
    NSString *key = MxProtectionPeerNamespaceKey(peerId);
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    MxCachedAccountRule *rule = sCachedAccounts[@(accountId)];
    if (!rule && !silent) { os_unfair_lock_unlock(&sPolicyLock); return; }
    if (!rule) {
        rule = [MxCachedAccountRule new];
        // A banner preference must never enable saving in Selected accounts mode.
        rule.chatMode = MxChatProtectionModeAll;
        rule.peers = @{};
        sCachedAccounts[@(accountId)] = rule;
    }
    NSMutableSet *peers = [rule.silentPeers mutableCopy] ?: [NSMutableSet set];
    if (silent) [peers addObject:key]; else [peers removeObject:key];
    rule.silentPeers = peers;
    mxPersistLocked();
    os_unfair_lock_unlock(&sPolicyLock);
    MxProtectionSyncToSharedGroup();
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MxProtectionPolicyDidChange" object:nil];
}

void MxProtectionRemovePeerRule(int64_t accountId, int64_t peerId) {
    if (accountId <= 0 || peerId == 0) return;
    NSString *pk = MxProtectionPeerNamespaceKey(peerId);
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    MxCachedAccountRule *r = sCachedAccounts[@(accountId)];
    if (r && (r.peers[pk] || [r.silentPeers containsObject:pk])) {
        NSMutableDictionary *mp = [r.peers mutableCopy];
        [mp removeObjectForKey:pk];
        r.peers = [mp copy];
        NSMutableSet *silentPeers = [r.silentPeers mutableCopy];
        [silentPeers removeObject:pk];
        r.silentPeers = silentPeers;
        mxPersistLocked();
        MxDebugLogRecordProtectionStat(MxProtStatSettingsCacheReloads, 1);
    }
    os_unfair_lock_unlock(&sPolicyLock);
    MX_LOG_INFO(MxLogCatCore, "Protection rule updated");
    MX_LOG_DEBUG(MxLogCatCore, "Protection cache reloaded");
    MxProtectionSyncToSharedGroup();
    [[NSNotificationCenter defaultCenter] postNotificationName:@"MxProtectionPolicyDidChange" object:nil];
}

NSArray<NSNumber *> *MxProtectionKnownAccountIds(void) {
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    NSArray<NSNumber *> *arr = [sKnownAccounts array];
    os_unfair_lock_unlock(&sPolicyLock);
    return arr;
}

void MxProtectionRegisterKnownAccountId(int64_t accountId) {
    if (accountId <= 0) return;
    BOOL added = NO;
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    if (![sKnownAccounts containsObject:@(accountId)]) {
        [sKnownAccounts addObject:@(accountId)];
        mxPersistLocked();
        added = YES;
    }
    os_unfair_lock_unlock(&sPolicyLock);
    if (added) {
        MxProtectionSyncToSharedGroup();
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MxProtectionPolicyDidChange" object:nil];
    }
}

void MxProtectionRemoveKnownAccountId(int64_t accountId) {
    if (accountId <= 0) return;
    BOOL removed = NO;
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    if ([sKnownAccounts containsObject:@(accountId)]) {
        [sKnownAccounts removeObject:@(accountId)];
        mxPersistLocked();
        removed = YES;
    }
    os_unfair_lock_unlock(&sPolicyLock);
    if (removed) {
        MxProtectionSyncToSharedGroup();
        [[NSNotificationCenter defaultCenter] postNotificationName:@"MxProtectionPolicyDidChange" object:nil];
    }
}

void MxProtectionReloadCache(void) {
    os_unfair_lock_lock(&sPolicyLock);
    mxReloadCacheLocked([NSUserDefaults standardUserDefaults]);
    os_unfair_lock_unlock(&sPolicyLock);
}

void MxProtectionSyncToSharedGroup(void) {
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;
    NSUserDefaults *shared = mxSharedAppGroupDefaults();
    if (!shared) return;
    NSUserDefaults *std = [NSUserDefaults standardUserDefaults];
    id policy = [std objectForKey:kMxProtectionPolicyKey];
    if (policy) {
        id cur = [shared objectForKey:kMxProtectionPolicyKey];
        if (!cur || ![cur isEqual:policy]) {
            [shared setObject:policy forKey:kMxProtectionPolicyKey];
        }
    }
    id mapping = [std objectForKey:@"MxAccountMappingTable"];
    if (mapping) {
        id cur = [shared objectForKey:@"MxAccountMappingTable"];
        if (!cur || ![cur isEqual:mapping]) {
            [shared setObject:mapping forKey:@"MxAccountMappingTable"];
        }
    }
}

void MxProtectionRefreshDiagStats(void) {
    os_unfair_lock_lock(&sPolicyLock);
    mxEnsureLoadedLocked();
    MxDebugLogSetProtectionStringStat("protectionMode", mxProtectionModeString(sCachedMode).UTF8String);
    MxDebugLogSetProtectionStatValue(MxProtStatKnownAccountsCount, (int64_t)sKnownAccounts.count);
    os_unfair_lock_unlock(&sPolicyLock);
}
