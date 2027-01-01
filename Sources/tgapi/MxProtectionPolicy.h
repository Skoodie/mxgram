#import <Foundation/Foundation.h>
#import <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef NS_ENUM(int32_t, MxAccountProtectionMode) {
    MxAccountProtectionModeAll      = 0,
    MxAccountProtectionModeSelected = 1,
    MxAccountProtectionModeOff      = 2,
};

typedef NS_ENUM(int32_t, MxChatProtectionMode) {
    MxChatProtectionModeAll       = 0,
    MxChatProtectionModeSelected  = 1,
    MxChatProtectionModeAllExcept = 2,
    MxChatProtectionModeOff       = 3,
};

// Persistent keys (excluded from ordinary settings export to protect account/peer IDs).
extern NSString *const kMxProtectionPolicyKey;
extern NSString *const kMxKnownAccountsKey;

// Peer namespace helper: "user:<id>", "group:<id>", "channel:<id>".
NSString *MxProtectionPeerNamespaceKey(int64_t peerId);

// Core fast-path checks (O(1) in-memory cache, thread-safe, zero disk I/O per message).
BOOL MxProtectionShouldProtectDelete(int64_t accountId, int64_t peerId);
BOOL MxProtectionShouldProtectEdit(int64_t accountId, int64_t peerId);
BOOL MxProtectionShouldCacheMessage(int64_t accountId, int64_t peerId);

// Defaults-backed checks for NotificationServiceExtension (uses App Group defaults).
BOOL MxProtectionShouldProtectDeleteForDefaults(NSUserDefaults *defaults, int64_t accountId, int64_t peerId);
BOOL MxProtectionShouldProtectEditForDefaults(NSUserDefaults *defaults, int64_t accountId, int64_t peerId);
BOOL MxProtectionShouldCacheMessageForDefaults(NSUserDefaults *defaults, int64_t accountId, int64_t peerId);

// Policy mutation helpers (persist, sync to App Group, reload in-memory cache).
MxAccountProtectionMode MxProtectionGetMode(void);
void MxProtectionSetMode(MxAccountProtectionMode mode);

NSDictionary *MxProtectionGetAccountRule(int64_t accountId);
void MxProtectionSetAccountFlags(int64_t accountId, BOOL antiDelete, BOOL antiEdit);
void MxProtectionSetAccountChatMode(int64_t accountId, MxChatProtectionMode chatMode);

// Peer rules scoped strictly by (accountId, peerNamespace, peerId).
NSDictionary *MxProtectionGetPeerRule(int64_t accountId, int64_t peerId);
void MxProtectionSetPeerRule(int64_t accountId, int64_t peerId, BOOL antiDelete, BOOL antiEdit);
void MxProtectionRemovePeerRule(int64_t accountId, int64_t peerId);
// Private per-account chat preferences; excluded from ordinary settings backup.
BOOL MxProtectionIsChatSilent(int64_t accountId, int64_t peerId);
void MxProtectionSetChatSilent(int64_t accountId, int64_t peerId, BOOL silent);

// Known authorized accounts registry (user IDs only; no names/phones stored as keys).
NSArray<NSNumber *> *MxProtectionKnownAccountIds(void);
void MxProtectionRegisterKnownAccountId(int64_t accountId);
void MxProtectionRemoveKnownAccountId(int64_t accountId);

// Force reload of in-memory cache after external changes / migration.
void MxProtectionReloadCache(void);

// Sync minimal non-PII protection policy & account mapping to App Group for NSE.
void MxProtectionSyncToSharedGroup(void);

// Resolve signed AccountRecordId -> Telegram User ID using mapping dict in defaults.
int64_t MxProtectionResolveMappedUserId(NSUserDefaults *defaults, int64_t rawAccountId, NSString *accountNamespace);

// Snapshot summary for diagnostics (anonymized counts only, zero IDs).
void MxProtectionRefreshDiagStats(void);

#ifdef __cplusplus
}
#endif
