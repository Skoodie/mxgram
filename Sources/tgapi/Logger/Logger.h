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
    MxLogCatAll           = 0xFFFFu,
};

typedef NS_ENUM(int32_t, MxTLParseOutcome) {
    MxTLOutcomeParsedOK           = 0,
    MxTLOutcomeTransportSkipped   = 1,
    MxTLOutcomeUnsupportedSkipped = 2,
    MxTLOutcomeParseError         = 3,
    MxTLOutcomeUnknownCtor        = 4,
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
NSString *MxDebugLogBuildDiagnosticReport(void);
NSString *MxDebugLogCategoryName(uint32_t category);
NSString *MxDebugLogLevelName(int32_t level);

// Module status hook updated by runtime/init checks.
void MxDebugLogSetModuleStatus(const char *moduleName, BOOL ok, const char *detail);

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
