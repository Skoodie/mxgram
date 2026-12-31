#import <Foundation/Foundation.h>
#import <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Severity levels for centralized MX Debug Logger.
typedef NS_ENUM(int32_t, MxLogLevel) {
    MxLogLevelError   = 0,
    MxLogLevelWarning = 1,
    MxLogLevelInfo    = 2,
    MxLogLevelDebug   = 3,
    MxLogLevelVerbose = 4,
};

// Module categories (bitmask) for centralized MX Debug Logger.
typedef NS_OPTIONS(uint32_t, MxLogCategory) {
    MxLogCatCore          = (1u << 0),
    MxLogCatHooks         = (1u << 1),
    MxLogCatAntiEdit      = (1u << 2),
    MxLogCatAntiDelete    = (1u << 3),
    MxLogCatGhost         = (1u << 4),
    MxLogCatReadOnReply   = (1u << 5),
    MxLogCatMedia         = (1u << 6),
    MxLogCatDownload      = (1u << 7),
    MxLogCatLocation      = (1u << 8),
    MxLogCatSettings      = (1u << 9),
    MxLogCatUI            = (1u << 10),
    MxLogCatStorage       = (1u << 11),
    MxLogCatNotifications = (1u << 12),
    MxLogCatPerformance   = (1u << 13),
    MxLogCatFilePicker    = (1u << 14),
    MxLogCatTLParser      = (1u << 15),
    MxLogCatNSE           = (1u << 16),
    MxLogCatChatUI        = (1u << 17),
    MxLogCatAll           = 0x3FFFFu,
};

typedef NS_ENUM(int32_t, MxTLParseOutcome) {
    MxTLOutcomeParsedOK           = 0,
    MxTLOutcomeTransportSkipped   = 1,
    MxTLOutcomeUnsupportedSkipped = 2,
    MxTLOutcomeParseError         = 3,
    MxTLOutcomeUnknownCtor        = 4,
    MxTLOutcomeMalformed          = 5,
    MxTLOutcomeUnexpected         = 6,
};

// Fast atomic gate: call before formatting any diagnostic fields.
BOOL MxDebugLogShouldLog(int32_t level, uint32_t category);

// Structured, privacy-safe event logging (usable from ObjC, ObjC++, Logos, and Swift).
// Only short sanitized technical tokens are accepted; message text, real IDs,
// coordinates, paths, tokens, and payloads are redacted before hitting disk.
void MxDebugLogEvent(int32_t level,
                     uint32_t category,
                     const char *event,
                     const char *reason,
                     const char *code,
                     double durationMs,
                     int64_t count,
                     const char *opId);

// Generates a random 8-hex-char ephemeral operation correlation ID.
void MxDebugLogNewOpId(char outBuf[9]);

// TL parser telemetry & structured constructor events (zero private data).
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

// NSE background cache telemetry & timestamp-preserving structured events.
typedef NS_ENUM(int32_t, MxNSEStatKind) {
    MxNSEStatNotificationsReceived  = 0,
    MxNSEStatCacheWritesCompleted   = 1,
    MxNSEStatCacheEntriesImported   = 2,
    MxNSEStatImportDeferred         = 3,
    MxNSEStatImportRetries          = 4,
    MxNSEStatNamespaceMismatches    = 5,
    MxNSEStatAccountMismatches      = 6,
    MxNSEStatOwnAccountUnavailable  = 7,
    MxNSEStatDuplicatesSkipped      = 8,
    MxNSEStatExpiredDropped         = 9,
    MxNSEStatRejectedEntries        = 10,
    MxNSEStatLateReconciliations    = 11,
    MxNSEStatAccountContextReceived = 12,
    MxNSEStatAccountObjectResolved  = 13,
    MxNSEStatAccountRecordIdResolved = 14,
    MxNSEStatAccountUserIdResolved  = 15,
    MxNSEStatMappingsAvailable      = 16,
    MxNSEStatMappingsCreated        = 17,
    MxNSEStatMappingsRestored       = 18,
    MxNSEStatMappingsUpdated        = 19,
    MxNSEStatMappingLookupSuccess   = 20,
    MxNSEStatMappingLookupFailure   = 21,
    MxNSEStatPendingCacheEntries    = 22,
    MxNSEStatUniqueDeferredEntries  = 23,
    MxNSEStatImportAttempts         = 24,
    MxNSEStatImportSuccess          = 25,
    MxNSEStatLocalMessagesRendered  = 26,
    MxNSEStatLocalMessagesRenderFailed = 27,
};

typedef NS_ENUM(int32_t, MxChatUIStatKind) {
    MxChatUIStatControllersAttached   = 0,
    MxChatUIStatControllersVisible    = 1,
    MxChatUIStatRefreshRequests       = 2,
    MxChatUIStatPeerResolutionSuccess = 3,
    MxChatUIStatPeerResolutionFailure = 4,
    MxChatUIStatAccountResFailure     = 5,
    MxChatUIStatDeletedEntriesFound   = 6,
    MxChatUIStatNativeMessagesFound   = 7,
    MxChatUIStatNativeMessagesMissing = 8,
    MxChatUIStatLocalEntriesPrepared  = 9,
    MxChatUIStatLocalEntriesInserted  = 10,
    MxChatUIStatLocalEntriesRendered  = 11,
    MxChatUIStatLocalEntriesVisible   = 12,
    MxChatUIStatRenderFailures        = 13,
    MxChatUIStatDuplicatesPrevented   = 14,
};

void MxDebugLogRecordChatUIStat(int32_t statKind, int64_t delta);
void MxDebugLogSetChatUIStringStat(const char *statName, const char *value);

typedef NS_ENUM(int32_t, MxAccountStatKind) {
    MxAccountStatRecognized           = 0,
    MxAccountStatSwitches             = 1,
    MxAccountStatScopedDeleted        = 2,
    MxAccountStatScopedEdited         = 3,
    MxAccountStatLegacyUnscoped       = 4,
    MxAccountStatCrossAccountExcluded = 5,
    MxAccountStatScopedClearOps       = 6,
    MxAccountStatRefreshFailures      = 7,
};

void MxDebugLogRecordAccountStat(int32_t statKind, int64_t delta);
void MxDebugLogSetAccountStatValue(int32_t statKind, int64_t value);

typedef NS_ENUM(int32_t, MxProtectionStatKind) {
    MxProtStatKnownAccountsCount       = 0,
    MxProtStatEnabledAntiDeleteAccounts = 1,
    MxProtStatEnabledAntiEditAccounts  = 2,
    MxProtStatChecks                   = 3,
    MxProtStatAllowedDelete            = 4,
    MxProtStatAllowedEdit              = 5,
    MxProtStatSkippedDisabled          = 6,
    MxProtStatSkippedUnknown           = 7,
    MxProtStatNSEChecks                = 8,
    MxProtStatNSESkippedDisabled       = 9,
    MxProtStatAccountCtxInvalidations  = 10,
    MxProtStatSettingsCacheReloads     = 11,
};

void MxDebugLogRecordProtectionStat(int32_t statKind, int64_t delta);
void MxDebugLogSetProtectionStatValue(int32_t statKind, int64_t value);
void MxDebugLogSetProtectionStringStat(const char *statName, const char *value);

void MxDebugLogSetNSEStringStat(const char *statName, const char *value);
void MxDebugLogSetNSEStatValue(int32_t statKind, int64_t value);

void MxDebugLogRecordNSEStat(int32_t statKind, int64_t delta);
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

// Privacy-safe boolean correlation flags for Read on Reply diagnostics.
// Never logs peerId, accountId, or messageId.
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

// Runtime control (persisted locally, excluded from settings backup/import).
BOOL MxDebugLogIsEnabled(void);
void MxDebugLogSetEnabled(BOOL enabled, NSInteger durationMinutes);
int32_t MxDebugLogGetLevel(void);
void MxDebugLogSetLevel(int32_t level);
uint32_t MxDebugLogGetCategoryMask(void);
void MxDebugLogSetCategoryMask(uint32_t mask);
NSInteger MxDebugLogGetDurationMinutes(void);
NSTimeInterval MxDebugLogGetExpiresAt(void);

// Viewer lifecycle hint: coalesced UI refresh notifications only fire while active.
void MxDebugLogSetViewerActive(BOOL active);

// Maintenance & readback API (thread-safe).
void MxDebugLogClear(void);
NSDictionary<NSString *, id> *MxDebugLogGetStats(void);
NSArray<NSDictionary<NSString *, id> *> *MxDebugLogRecentEntries(void);
NSString *MxDebugLogExportSanitizedText(void);
NSString *MxDebugLogExportCurrentSessionText(void);
NSString *MxDebugLogExportAllLogsText(void);
NSString *MxDebugLogBuildDiagnosticReport(void);
NSString *MxDebugLogBuildDiagnosticReportForScope(BOOL allSessions);
NSString *MxDebugLogCategoryName(uint32_t category);
NSString *MxDebugLogLevelName(int32_t level);

// Module status hook updated by runtime/init checks.
void MxDebugLogSetModuleStatus(const char *moduleName, BOOL ok, const char *detail);

// Test Recorder ("Записать тест") — session-scoped, privacy-safe, zero background timers.
typedef NS_ENUM(NSInteger, MxTestScenario) {
    MxTestScenarioSwitches = 0,
    MxTestScenarioTheme    = 1,
    MxTestScenarioBanner   = 2,
    MxTestScenarioColdDelete = 3,
};

BOOL MxTestRecorderIsActive(void);
MxTestScenario MxTestRecorderGetScenario(void);
void MxTestRecorderSetScenario(MxTestScenario scenario);
NSString *MxTestRecorderScenarioName(MxTestScenario scenario);
BOOL MxTestRecorderStart(MxTestScenario scenario, NSInteger durationMinutes);
void MxTestRecorderFinish(void);
void MxTestRecorderOnAppLaunch(void);
NSDictionary<NSString *, id> *MxTestRecorderStatus(void);
NSString *MxTestRecorderNewOpId(void);
void MxTestRecorderRecordEvent(const char *stage,
                               const char *result,
                               const char *opId,
                               NSDictionary<NSString *, id> *fields);
NSString *MxTestRecorderBuildReport(void);

// Cold-delete trace helpers (privacy-safe: only opaque op ids and technical tokens).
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

// Shared App Group helpers (implemented in SideloadAppGroupFix.xm).
NSString *mxSharedAppGroupId(void);
NSURL *mxSharedAppGroupContainerURL(void);
NSUserDefaults *mxSharedAppGroupDefaults(void);
void mxSyncSettingsToSharedGroup(void);

// Legacy compatibility shims — now gated by MX Debug Logger and sanitized.
void customLog(NSString *format, ...);
void customLog2(NSString *format, ...);

// Helper shared with Swift via tgapiC.
NSData *decompressGzip(const void *input, size_t inputLen);

#ifdef __cplusplus
}
#endif

// Zero-overhead convenience macro: does not evaluate arguments when disabled.
#define MX_LOG(lvl, cat, evt, rsn, cd, dur, cnt, op)                        \
    do {                                                                    \
        if (MxDebugLogShouldLog((lvl), (cat))) {                            \
            MxDebugLogEvent((lvl), (cat), (evt), (rsn), (cd), (dur), (cnt), (op)); \
        }                                                                   \
    } while (0)

#define MX_LOG_INFO(cat, evt)        MX_LOG(MxLogLevelInfo, (cat), (evt), NULL, NULL, -1.0, INT64_MIN, NULL)
#define MX_LOG_DEBUG(cat, evt)       MX_LOG(MxLogLevelDebug, (cat), (evt), NULL, NULL, -1.0, INT64_MIN, NULL)
#define MX_LOG_WARN(cat, evt, rsn)   MX_LOG(MxLogLevelWarning, (cat), (evt), (rsn), NULL, -1.0, INT64_MIN, NULL)
#define MX_LOG_ERROR(cat, evt, cd)   MX_LOG(MxLogLevelError, (cat), (evt), NULL, (cd), -1.0, INT64_MIN, NULL)
#define MX_LOG_VERBOSE(cat, evt)     MX_LOG(MxLogLevelVerbose, (cat), (evt), NULL, NULL, -1.0, INT64_MIN, NULL)

// Keep legacy MX_DIAG flag compile-safe; new diagnostics use MX Debug Logger.
#define MX_DIAG 0
#define mxDiag(fmt, ...) do { } while (0)
