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

// Test Recorder bridge for Swift cold-delete diagnostics.
BOOL MxTestRecorderIsActive(void);
NSString *MxTestRecorderRegisterMessage(int64_t accountId, int64_t peerId, int32_t msgId, const char *roleHint);
void MxTestRecorderNoteIncomingMessage(int64_t accountId, int64_t peerId, int32_t msgId);
void MxTestRecorderTraceDelete(const char *opId,
                               const char *source,
                               const char *container,
                               const char *owner,
                               const char *policy,
                               const char *hookOut,
                               int32_t modified,
                               int32_t didParse);
void MxTestRecorderTraceJournal(const char *opId,
                                const char *outcome,
                                const char *textSource,
                                const char *status,
                                int32_t hasText,
                                int32_t deferred);
void MxTestRecorderTracePreview(const char *opId,
                                const char *source,
                                const char *state,
                                int32_t reconciled);
void MxTestRecorderTraceChat(const char *opId,
                             const char *stage,
                             const char *nodeState,
                             const char *markerState,
                             int32_t journalPresent);
void MxTestRecorderTraceHook(const char *stage,
                             const char *source,
                             const char *path,
                             const char *container,
                             int32_t didParse,
                             int32_t modified);
void MxTestRecorderTraceNSEEvent(const char *opId,
                                 const char *eventName,
                                 const char *reason,
                                 int64_t count);
void MxTestRecorderTracePending(const char *opId,
                                const char *state,
                                const char *reason);
void MxTestRecorderTraceNSEProbe(const char *opId,
                                 const char *phase,
                                 const char *locKey,
                                 const char *msgId,
                                 const char *accountId,
                                 const char *peerId,
                                 const char *messagesField,
                                 const char *payload,
                                 const char *body,
                                 const char *accountMap,
                                 const char *accountNs,
                                 const char *policy,
                                 const char *deleteType,
                                 const char *ids,
                                 const char *extraOp);

#ifdef __cplusplus
}
#endif
