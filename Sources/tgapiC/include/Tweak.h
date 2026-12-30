#import <Foundation/Foundation.h>
#import <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

NSData *decompressGzip(const void *input, size_t inputLen);

// Centralized MX Debug Logger C bridge for Swift (`import tgapiC`).
BOOL MxDebugLogIsEnabled(void);
BOOL MxDebugLogShouldLog(int32_t level, uint32_t category);
void MxDebugLogEvent(int32_t level,
                     uint32_t category,
                     const char *event,
                     const char *reason,
                     const char *code,
                     double durationMs,
                     int64_t count,
                     const char *opId);
void MxDebugLogNewOpId(char outBuf[9]);
void MxDebugLogSetModuleStatus(const char *moduleName, BOOL ok, const char *detail);
void MxDebugLogRecordTLStat(int32_t outcome,
                            uint32_t ctor,
                            const char *typeName,
                            const char *reason,
                            const char *source);
void MxDebugLogTLParserEvent(int32_t level,
                             uint32_t ctor,
                             const char *typeName,
                             const char *reason,
                             const char *source,
                             int64_t occurrences);
void MxDebugLogRecordNSEStat(int32_t statKind, int64_t delta);
void MxDebugLogSetNSEStatValue(int32_t statKind, int64_t value);
void MxDebugLogSetNSEStringStat(const char *statName, const char *value);
void MxDebugLogRecordChatUIStat(int32_t statKind, int64_t delta);
void MxDebugLogSetChatUIStringStat(const char *statName, const char *value);
void MxDebugLogRecordAccountStat(int32_t statKind, int64_t delta);
void MxDebugLogSetAccountStatValue(int32_t statKind, int64_t value);
void MxDebugLogRecordProtectionStat(int32_t statKind, int64_t delta);
void MxDebugLogSetProtectionStatValue(int32_t statKind, int64_t value);
void MxDebugLogSetProtectionStringStat(const char *statName, const char *value);

// Unified Account & Chat Protection Policy bridge for Swift (`import tgapiC`).
BOOL MxProtectionShouldProtectDelete(int64_t accountId, int64_t peerId);
BOOL MxProtectionShouldProtectEdit(int64_t accountId, int64_t peerId);
BOOL MxProtectionShouldCacheMessage(int64_t accountId, int64_t peerId);
void MxProtectionRegisterKnownAccountId(int64_t accountId);
void MxProtectionRemoveKnownAccountId(int64_t accountId);
NSArray<NSNumber *> *MxProtectionKnownAccountIds(void);
void MxProtectionReloadCache(void);
void MxProtectionSyncToSharedGroup(void);
void MxDebugLogNSEEvent(int32_t level,
                        const char *event,
                        const char *reason,
                        double durationMs,
                        int64_t count,
                        int64_t nseEventTsMs,
                        const char *opId);
void MxDebugLogNSECorrelationEvent(int32_t level,
                                   uint32_t category,
                                   const char *event,
                                   const char *reason,
                                   BOOL accountResolved,
                                   BOOL namespaceResolved,
                                   BOOL accountMatches,
                                   BOOL peerResolved,
                                   BOOL peerMatches,
                                   BOOL messageMatches,
                                   BOOL snapshotAvailable,
                                   BOOL notificationPreviewAvailable,
                                   BOOL reconciliationSucceeded,
                                   BOOL chatHistoryEntryAvailable,
                                   BOOL localPreviewDisplayed);
void MxDebugLogReadOnReplyEvent(int32_t level,
                                const char *event,
                                const char *reason,
                                BOOL sameOperation,
                                BOOL sameConversation,
                                BOOL sameContext,
                                BOOL sameMaxId,
                                BOOL higherMaxId,
                                BOOL lowerMaxId,
                                BOOL pendingAlreadyExists,
                                BOOL replayAlreadyCompleted,
                                double elapsedMs,
                                const char *opId);

// Shared App Group helpers for NSE <-> main app background notification cache.
NSString *mxSharedAppGroupId(void);
NSURL *mxSharedAppGroupContainerURL(void);
NSUserDefaults *mxSharedAppGroupDefaults(void);
void mxSyncSettingsToSharedGroup(void);

#ifdef __cplusplus
}
#endif
