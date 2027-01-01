#import "Logger.h"
#import "../Constants.h"
#import "../MxProtectionPolicy.h"
#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>
#include <ctype.h>
#include <limits.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <zlib.h>

// Local-only UserDefaults keys for diagnostic session state.
// Intentionally excluded from MxSettingsHelpers export/import schema so debug
// sessions cannot be exported or enabled by importing an untrusted config.
static NSString *const kMxDiagEnabledKey    = @"MxDiagSessionEnabled";
static NSString *const kMxDiagLevelKey      = @"MxDiagSessionLevel";
static NSString *const kMxDiagCategoriesKey = @"MxDiagSessionCategories";
static NSString *const kMxDiagDurationKey   = @"MxDiagSessionDurationMin";
static NSString *const kMxDiagExpiresAtKey  = @"MxDiagSessionExpiresAt";
static NSString *const kMxDiagSessionStateKey = @"MxDiagSessionState";

static const char *const kMxBundledApiLayer = "236 (Telegram 13.5)";
static const NSUInteger kMxMaxTrackedTLCtors = 128;

// Storage caps: 1 MB per file x 5 files = 5 MB total cap, 7-day retention.
static const unsigned long long kMxSegmentMaxBytes = 1024ULL * 1024ULL;
static const NSUInteger kMxMaxSegmentCount = 5;
static const unsigned long long kMxTotalMaxBytes = 5ULL * 1024ULL * 1024ULL;
static const NSTimeInterval kMxMaxRetentionSeconds = 7.0 * 24.0 * 3600.0;

// Queue & ring bounds.
static const int64_t kMxMaxQueuedEvents = 512;
static const NSUInteger kMxMaxRingEntries = 500;
static const NSUInteger kMxMaxRingBytes = 256 * 1024;
static const NSTimeInterval kMxSpamWindowSeconds = 2.0;
static const NSUInteger kMxSpamMaxInWindow = 5;

#ifndef MX_BUILD_COMMIT
#define MX_BUILD_COMMIT "unknown"
#endif

#ifndef MX_BUILD_VERSION
#define MX_BUILD_VERSION "1.2.0"
#endif

// Atomic hot-path state (checked without locks or allocations).
static atomic_bool sMxLogEnabled = false;
static atomic_int sMxLogLevel = MxLogLevelInfo;
static atomic_uint_fast32_t sMxLogCategoryMask = MxLogCatAll;
static atomic_int_least64_t sMxLogExpiresAtMs = 0;
static atomic_int_least64_t sMxPendingCount = 0;
static atomic_int_least64_t sMxDroppedOverflow = 0;
static atomic_int_least64_t sMxSuppressedSpam = 0;
static atomic_int_least64_t sMxTotalEvents = 0;
static atomic_int_least64_t sMxLastErrorMs = 0;
static atomic_int_least64_t sMxSessionStartMs = 0;
static atomic_int_least64_t sMxSessionEndMs = 0;
static atomic_int_least64_t sMxSessionRestarts = 0;
static atomic_int_least64_t sMxPriorEvents = 0;
static atomic_int_least64_t sMxPriorDropped = 0;
static atomic_int_least64_t sMxPriorSuppressed = 0;
static atomic_int_least64_t sMxLastSessionSaveMs = 0;
static atomic_int_least64_t sMxTLParseAttempts = 0;
static atomic_int_least64_t sMxTLParsedOK = 0;
static atomic_int_least64_t sMxTLTransportSkipped = 0;
static atomic_int_least64_t sMxTLUnsupportedSkipped = 0;
static atomic_int_least64_t sMxTLParseErrors = 0;
static atomic_int_least64_t sMxTLUnknownCtors = 0;
static atomic_int_least64_t sMxTLMalformed = 0;
static atomic_int_least64_t sMxTLUnexpected = 0;
static atomic_int_least64_t sMxPriorTLParseAttempts = 0;
static atomic_int_least64_t sMxPriorTLParsedOK = 0;
static atomic_int_least64_t sMxPriorTLTransportSkipped = 0;
static atomic_int_least64_t sMxPriorTLUnsupportedSkipped = 0;
static atomic_int_least64_t sMxPriorTLParseErrors = 0;
static atomic_int_least64_t sMxPriorTLUnknownCtors = 0;
static atomic_int_least64_t sMxPriorTLMalformed = 0;
static atomic_int_least64_t sMxPriorTLUnexpected = 0;
static atomic_int_least64_t sMxNSEStats[28];
static atomic_int_least64_t sMxPriorNSEStats[28];
static NSString *sMxLastImportFailureReason = nil;
static atomic_int_least64_t sMxChatUIStats[15];
static atomic_int_least64_t sMxPriorChatUIStats[15];
static NSString *sMxLastRenderFailureReason = nil;
static atomic_int_least64_t sMxAccountStats[8];
static atomic_int_least64_t sMxPriorAccountStats[8];
static atomic_int_least64_t sMxProtectionStats[12];
static atomic_int_least64_t sMxPriorProtectionStats[12];
static NSString *sMxProtectionModeStr = @"all";
static atomic_bool sMxViewerActive = false;
static atomic_bool sMxNotifyScheduled = false;
static atomic_uint_fast64_t sMxClearGeneration = 0;

// Guard against recursive logging of the logger's own errors.
static pthread_key_t sMxRecursionKey;
static pthread_once_t sMxRecursionOnce = PTHREAD_ONCE_INIT;

static void mxInitRecursionKey(void) {
    pthread_key_create(&sMxRecursionKey, NULL);
}

static BOOL mxEnterLoggerGuard(void) {
    pthread_once(&sMxRecursionOnce, mxInitRecursionKey);
    if (pthread_getspecific(sMxRecursionKey) != NULL) return NO;
    pthread_setspecific(sMxRecursionKey, (void *)1);
    return YES;
}

static void mxLeaveLoggerGuard(void) {
    pthread_setspecific(sMxRecursionKey, NULL);
}

static int64_t mxNowMs(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (int64_t)tv.tv_sec * 1000LL + (int64_t)(tv.tv_usec / 1000);
}

static dispatch_queue_t mxDebugLogQueue(void) {
    static dispatch_queue_t queue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        queue = dispatch_queue_create("com.mx.debuglog", attr);
    });
    return queue;
}

// Protected by sMxMetaLock (never held across disk I/O).
static id sMxMetaLock = nil;
static NSMutableArray<NSDictionary<NSString *, id> *> *sMxRing = nil;
static NSUInteger sMxRingBytes = 0;
static NSMutableDictionary<NSString *, NSNumber *> *sMxErrorsByCat = nil;
static NSMutableDictionary<NSString *, NSNumber *> *sMxWarningsByCat = nil;
static NSMutableDictionary<NSString *, NSNumber *> *sMxSuppressedByCat = nil;
static NSMutableDictionary<NSString *, NSNumber *> *sMxPriorErrorsByCat = nil;
static NSMutableDictionary<NSString *, NSNumber *> *sMxPriorWarningsByCat = nil;
static NSMutableDictionary<NSString *, NSNumber *> *sMxPriorSuppressedByCat = nil;
static NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *sMxTLUnknownCtorMap = nil;
static NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *sMxPriorTLUnknownCtorMap = nil;
static NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *sMxModuleStatuses = nil;
static NSMutableDictionary<NSString *, NSDictionary *> *sMxSpamTracker = nil;
static NSString *sMxSessionId = nil;
static NSString *sMxSessionBuildCommit = nil;
static unsigned long long sMxCachedDiskBytes = 0;
static BOOL sMxStatsInitialized = NO;

static void mxEnsureMetaState(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sMxMetaLock = [NSObject new];
        sMxRing = [NSMutableArray array];
        sMxErrorsByCat = [NSMutableDictionary dictionary];
        sMxWarningsByCat = [NSMutableDictionary dictionary];
        sMxSuppressedByCat = [NSMutableDictionary dictionary];
        sMxPriorErrorsByCat = [NSMutableDictionary dictionary];
        sMxPriorWarningsByCat = [NSMutableDictionary dictionary];
        sMxPriorSuppressedByCat = [NSMutableDictionary dictionary];
        sMxTLUnknownCtorMap = [NSMutableDictionary dictionary];
        sMxPriorTLUnknownCtorMap = [NSMutableDictionary dictionary];
        sMxModuleStatuses = [NSMutableDictionary dictionary];
        sMxSpamTracker = [NSMutableDictionary dictionary];
    });
}

static NSString *mxLogsDirectory(void) {
    static NSString *dir = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(
            NSApplicationSupportDirectory, NSUserDomainMask, YES);
        NSString *base = paths.firstObject ?: NSTemporaryDirectory();
        dir = [base stringByAppendingPathComponent:@"mx_debug_logs"];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:dir]) {
            [fm createDirectoryAtPath:dir
          withIntermediateDirectories:YES
                           attributes:nil
                                error:nil];
        }
        NSURL *dirURL = [NSURL fileURLWithPath:dir isDirectory:YES];
        [dirURL setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    });
    return dir;
}

static NSString *mxSegmentPath(NSUInteger index) {
    NSString *name = (index == 0)
        ? @"mx_debug.log"
        : [NSString stringWithFormat:@"mx_debug.%lu.log", (unsigned long)index];
    return [mxLogsDirectory() stringByAppendingPathComponent:name];
}

// MARK: - Privacy sanitizer (enforced BEFORE disk write or ring insertion)

static BOOL mxContainsForbiddenPattern(const char *s) {
    if (!s || !*s) return NO;
    // Lowercase copy up to 160 chars for keyword scans.
    char lower[164];
    size_t len = 0;
    int digitRun = 0;
    int dotDigitSeen = 0;
    BOOL sawCommaOrSpace = NO;
    for (size_t i = 0; s[i] != '\0' && len < sizeof(lower) - 1; i++) {
        unsigned char ch = (unsigned char)s[i];
        lower[len++] = (char)tolower(ch);
        if (ch >= '0' && ch <= '9') {
            digitRun++;
            if (digitRun >= 5) {
                // Rejects user IDs, chat IDs, phone numbers, large numeric tokens.
                return YES;
            }
        } else {
            if (ch == '.' && digitRun > 0 && s[i + 1] >= '0' && s[i + 1] <= '9') {
                dotDigitSeen++;
            } else if ((ch == ',' || ch == ' ') && dotDigitSeen > 0) {
                sawCommaOrSpace = YES;
            }
            digitRun = 0;
        }
        if (ch == '@' && i + 1 < strlen(s) && isalnum((unsigned char)s[i + 1])) {
            return YES;
        }
    }
    lower[len] = '\0';

    // Reject coordinate-like pairs (e.g. "55.75,37.61").
    if (dotDigitSeen >= 2 && sawCommaOrSpace) {
        return YES;
    }

    static const char *const forbidden[] = {
        "/var/", "/private/", "/users/", "/containers/",
        "documents/", "library/", "http://", "https://",
        "token=", "auth=", "bearer ", "secret=",
        "password=", "cookie=", "apikey=", "session=",
        "key=", NULL
    };
    for (int i = 0; forbidden[i] != NULL; i++) {
        if (strstr(lower, forbidden[i]) != NULL) return YES;
    }
    return NO;
}

static BOOL mxIsExactHexCtor(const char *s) {
    if (!s) return NO;
    if (s[0] != '0' || (s[1] != 'x' && s[1] != 'X')) return NO;
    for (int i = 2; i < 10; i++) {
        if (!isxdigit((unsigned char)s[i])) return NO;
    }
    return s[10] == '\0';
}

// Strict validator for logger-generated ephemeral 8-hex-char operation/session IDs.
// Deliberately isolated from mxContainsForbiddenPattern so decimal phone numbers,
// real user/chat IDs, and arbitrary strings remain redacted everywhere else.
static BOOL mxIsExactOpId(const char *s) {
    if (!s) return NO;
    for (int i = 0; i < 8; i++) {
        unsigned char c = (unsigned char)s[i];
        BOOL isHex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (!isHex) return NO;
    }
    return s[8] == '\0';
}

static void mxSanitizeOpId(const char *input, char *outBuf, size_t outCap) {
    if (!outBuf || outCap == 0) return;
    outBuf[0] = '\0';
    if (!input || !*input) return;
    if (mxIsExactOpId(input) && outCap >= 9) {
        for (int i = 0; i < 8; i++) {
            outBuf[i] = (char)tolower((unsigned char)input[i]);
        }
        outBuf[8] = '\0';
        return;
    }
    strlcpy(outBuf, "[redacted]", outCap);
}

static NSString *mxCurrentSessionTag(void) {
    mxEnsureMetaState();
    NSString *sid = nil;
    @synchronized(sMxMetaLock) {
        sid = [sMxSessionId copy];
    }
    return (sid.length == 8) ? [NSString stringWithFormat:@"[sid=%@] ", sid] : @"";
}

static NSString *mxGenerateSessionId(void) {
    char buf[9];
    MxDebugLogNewOpId(buf);
    return [NSString stringWithUTF8String:buf];
}

static void mxSanitizeField(const char *input, char *outBuf, size_t outCap, BOOL strictIdentifier) {
    if (!outBuf || outCap == 0) return;
    outBuf[0] = '\0';
    if (!input || !*input) return;

    if (mxIsExactHexCtor(input)) {
        strlcpy(outBuf, input, outCap);
        return;
    }

    if (mxContainsForbiddenPattern(input)) {
        strlcpy(outBuf, "[redacted]", outCap);
        return;
    }

    size_t j = 0;
    for (size_t i = 0; input[i] != '\0' && j < outCap - 1; i++) {
        unsigned char c = (unsigned char)input[i];
        if (c == '\r' || c == '\n' || c == '\t') {
            c = ' ';
        }
        if (c < 32 || c > 126) {
            continue;
        }
        if (strictIdentifier) {
            BOOL ok = isalnum(c) || c == '_' || c == '-' || c == '.' || c == ':' || c == '/' || c == ' ';
            if (!ok) continue;
        }
        outBuf[j++] = (char)c;
    }
    while (j > 0 && outBuf[j - 1] == ' ') j--;
    outBuf[j] = '\0';
}

// MARK: - Formatting helpers

NSString *MxDebugLogLevelName(int32_t level) {
    switch (level) {
    case MxLogLevelError:   return @"ERROR";
    case MxLogLevelWarning: return @"WARN";
    case MxLogLevelInfo:    return @"INFO";
    case MxLogLevelDebug:   return @"DEBUG";
    case MxLogLevelVerbose: return @"VERBOSE";
    default:                return @"INFO";
    }
}

NSString *MxDebugLogCategoryName(uint32_t category) {
    switch (category) {
    case MxLogCatCore:          return @"CORE";
    case MxLogCatHooks:         return @"HOOKS";
    case MxLogCatAntiEdit:      return @"ANTI_EDIT";
    case MxLogCatAntiDelete:    return @"ANTI_DELETE";
    case MxLogCatGhost:         return @"GHOST";
    case MxLogCatReadOnReply:   return @"READ_ON_REPLY";
    case MxLogCatMedia:         return @"MEDIA";
    case MxLogCatDownload:      return @"DOWNLOAD";
    case MxLogCatLocation:      return @"LOCATION";
    case MxLogCatSettings:      return @"SETTINGS";
    case MxLogCatUI:            return @"UI";
    case MxLogCatStorage:       return @"STORAGE";
    case MxLogCatNotifications: return @"NOTIFICATIONS";
    case MxLogCatPerformance:   return @"PERFORMANCE";
    case MxLogCatFilePicker:    return @"FILE_PICKER";
    case MxLogCatTLParser:      return @"TL_PARSER";
    case MxLogCatNSE:           return @"NSE";
    case MxLogCatChatUI:        return @"CHAT_UI";
    default:                    return @"CORE";
    }
}

static NSDictionary<NSString *, NSNumber *> *mxMergeCountDicts(NSDictionary<NSString *, NSNumber *> *a,
                                                               NSDictionary<NSString *, NSNumber *> *b) {
    NSMutableDictionary<NSString *, NSNumber *> *merged = [NSMutableDictionary dictionary];
    for (NSString *k in a) {
        merged[k] = @([merged[k] unsignedLongLongValue] + [a[k] unsignedLongLongValue]);
    }
    for (NSString *k in b) {
        merged[k] = @([merged[k] unsignedLongLongValue] + [b[k] unsignedLongLongValue]);
    }
    return [merged copy];
}

static NSDictionary<NSString *, NSDictionary<NSString *, id> *> *mxMergeTLClassifiedDicts(
    NSDictionary<NSString *, NSDictionary<NSString *, id> *> *a,
    NSDictionary<NSString *, NSDictionary<NSString *, id> *> *b) {
    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *merged = [NSMutableDictionary dictionary];
    for (NSDictionary *src in @[a ?: @{}, b ?: @{}]) {
        for (NSString *k in src) {
            NSDictionary *item = src[k];
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *existing = merged[k];
            if (existing) {
                unsigned long long nextCount = [existing[@"count"] unsignedLongLongValue] + [item[@"count"] unsignedLongLongValue];
                merged[k] = @{
                    @"ctor": existing[@"ctor"] ?: item[@"ctor"] ?: @"0x00000000",
                    @"type": existing[@"type"] ?: item[@"type"] ?: @"unknown",
                    @"reason": existing[@"reason"] ?: item[@"reason"] ?: @"parse_failed",
                    @"source": existing[@"source"] ?: item[@"source"] ?: @"unknown",
                    @"outcome": existing[@"outcome"] ?: item[@"outcome"] ?: @0,
                    @"count": @(nextCount),
                };
            } else if (merged.count < kMxMaxTrackedTLCtors) {
                merged[k] = [item copy];
            }
        }
    }
    return [merged copy];
}

static void mxPersistSessionState(BOOL force) {
    mxEnsureMetaState();
    int64_t nowMs = mxNowMs();
    if (!force) {
        int64_t prev = atomic_load(&sMxLastSessionSaveMs);
        if (nowMs - prev < 500) return;
    }
    atomic_store(&sMxLastSessionSaveMs, nowMs);

    NSDictionary *errs = nil;
    NSDictionary *warns = nil;
    NSDictionary *sups = nil;
    NSDictionary *tlClassified = nil;
    NSString *sid = nil;
    NSString *commit = nil;
    @synchronized(sMxMetaLock) {
        errs = mxMergeCountDicts(sMxPriorErrorsByCat, sMxErrorsByCat);
        warns = mxMergeCountDicts(sMxPriorWarningsByCat, sMxWarningsByCat);
        sups = mxMergeCountDicts(sMxPriorSuppressedByCat, sMxSuppressedByCat);
        tlClassified = mxMergeTLClassifiedDicts(sMxPriorTLUnknownCtorMap, sMxTLUnknownCtorMap);
        sid = [sMxSessionId copy];
        commit = [sMxSessionBuildCommit copy];
    }
    NSDictionary *state = @{
        @"sessionId": sid ?: @"",
        @"buildCommit": commit ?: @MX_BUILD_COMMIT,
        @"startMs": @(atomic_load(&sMxSessionStartMs)),
        @"endMs": @(atomic_load(&sMxSessionEndMs)),
        @"restarts": @(atomic_load(&sMxSessionRestarts)),
        @"events": @(atomic_load(&sMxPriorEvents) + atomic_load(&sMxTotalEvents)),
        @"dropped": @(atomic_load(&sMxPriorDropped) + atomic_load(&sMxDroppedOverflow)),
        @"suppressed": @(atomic_load(&sMxPriorSuppressed) + atomic_load(&sMxSuppressedSpam)),
        @"errorsByCat": errs ?: @{},
        @"warningsByCat": warns ?: @{},
        @"suppressedByCat": sups ?: @{},
        @"tlAttempts": @(atomic_load(&sMxPriorTLParseAttempts) + atomic_load(&sMxTLParseAttempts)),
        @"tlParsedOK": @(atomic_load(&sMxPriorTLParsedOK) + atomic_load(&sMxTLParsedOK)),
        @"tlTransportSkipped": @(atomic_load(&sMxPriorTLTransportSkipped) + atomic_load(&sMxTLTransportSkipped)),
        @"tlUnsupportedSkipped": @(atomic_load(&sMxPriorTLUnsupportedSkipped) + atomic_load(&sMxTLUnsupportedSkipped)),
        @"tlParseErrors": @(atomic_load(&sMxPriorTLParseErrors) + atomic_load(&sMxTLParseErrors)),
        @"tlUnknownCtors": @(atomic_load(&sMxPriorTLUnknownCtors) + atomic_load(&sMxTLUnknownCtors)),
        @"tlMalformed": @(atomic_load(&sMxPriorTLMalformed) + atomic_load(&sMxTLMalformed)),
        @"tlUnexpected": @(atomic_load(&sMxPriorTLUnexpected) + atomic_load(&sMxTLUnexpected)),
        @"tlClassified": tlClassified ?: @{},
        @"nseStats": @[
            @(atomic_load(&sMxPriorNSEStats[0]) + atomic_load(&sMxNSEStats[0])),
            @(atomic_load(&sMxPriorNSEStats[1]) + atomic_load(&sMxNSEStats[1])),
            @(atomic_load(&sMxPriorNSEStats[2]) + atomic_load(&sMxNSEStats[2])),
            @(atomic_load(&sMxPriorNSEStats[3]) + atomic_load(&sMxNSEStats[3])),
            @(atomic_load(&sMxPriorNSEStats[4]) + atomic_load(&sMxNSEStats[4])),
            @(atomic_load(&sMxPriorNSEStats[5]) + atomic_load(&sMxNSEStats[5])),
            @(atomic_load(&sMxPriorNSEStats[6]) + atomic_load(&sMxNSEStats[6])),
            @(atomic_load(&sMxPriorNSEStats[7]) + atomic_load(&sMxNSEStats[7])),
            @(atomic_load(&sMxPriorNSEStats[8]) + atomic_load(&sMxNSEStats[8])),
            @(atomic_load(&sMxPriorNSEStats[9]) + atomic_load(&sMxNSEStats[9])),
            @(atomic_load(&sMxPriorNSEStats[10]) + atomic_load(&sMxNSEStats[10])),
            @(atomic_load(&sMxPriorNSEStats[11]) + atomic_load(&sMxNSEStats[11])),
            @(atomic_load(&sMxPriorNSEStats[12]) + atomic_load(&sMxNSEStats[12])),
            @(atomic_load(&sMxPriorNSEStats[13]) + atomic_load(&sMxNSEStats[13])),
            @(atomic_load(&sMxPriorNSEStats[14]) + atomic_load(&sMxNSEStats[14])),
            @(atomic_load(&sMxPriorNSEStats[15]) + atomic_load(&sMxNSEStats[15])),
            @(atomic_load(&sMxNSEStats[16])),
            @(atomic_load(&sMxPriorNSEStats[17]) + atomic_load(&sMxNSEStats[17])),
            @(atomic_load(&sMxPriorNSEStats[18]) + atomic_load(&sMxNSEStats[18])),
            @(atomic_load(&sMxPriorNSEStats[19]) + atomic_load(&sMxNSEStats[19])),
            @(atomic_load(&sMxPriorNSEStats[20]) + atomic_load(&sMxNSEStats[20])),
            @(atomic_load(&sMxPriorNSEStats[21]) + atomic_load(&sMxNSEStats[21])),
            @(atomic_load(&sMxNSEStats[22])),
            @(atomic_load(&sMxNSEStats[23])),
            @(atomic_load(&sMxPriorNSEStats[24]) + atomic_load(&sMxNSEStats[24])),
            @(atomic_load(&sMxPriorNSEStats[25]) + atomic_load(&sMxNSEStats[25])),
            @(atomic_load(&sMxPriorNSEStats[26]) + atomic_load(&sMxNSEStats[26])),
            @(atomic_load(&sMxPriorNSEStats[27]) + atomic_load(&sMxNSEStats[27])),
        ],
    };
    [[NSUserDefaults standardUserDefaults] setObject:state forKey:kMxDiagSessionStateKey];
}

static void mxRegisterLifecycleObserversOnce(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification
                        object:nil
                         queue:nil
                    usingBlock:^(__unused NSNotification *note) {
            if (atomic_load(&sMxLogEnabled)) {
                mxPersistSessionState(YES);
            }
        }];
        [nc addObserverForName:UIApplicationWillTerminateNotification
                        object:nil
                         queue:nil
                    usingBlock:^(__unused NSNotification *note) {
            if (atomic_load(&sMxLogEnabled)) {
                mxPersistSessionState(YES);
            }
        }];
    });
}

static NSString *mxFormatTimestampMsStandalone(int64_t epochMs) {
    if (epochMs <= 0) return @"none";
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    return [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:(double)epochMs / 1000.0]];
}

static NSString *mxFormatTimestampMs(int64_t epochMs) {
    // Only invoked on mxDebugLogQueue() (serial), so a static formatter is thread-safe.
    static NSDateFormatter *df = nil;
    if (!df) {
        df = [[NSDateFormatter alloc] init];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    }
    return [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:(double)epochMs / 1000.0]];
}

// MARK: - File rotation & pruning (called ONLY on mxDebugLogQueue)

static unsigned long long mxPruneAndMeasureLocked(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = mxLogsDirectory();
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:dir error:nil];
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-kMxMaxRetentionSeconds];
    NSMutableArray<NSDictionary *> *kept = [NSMutableArray array];
    unsigned long long total = 0;

    for (NSString *name in items) {
        if (![name hasPrefix:@"mx_debug"] || ![name hasSuffix:@".log"]) continue;
        NSString *full = [dir stringByAppendingPathComponent:name];
        NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
        if (!attrs) continue;
        NSDate *mod = attrs[NSFileModificationDate];
        unsigned long long sz = [attrs fileSize];
        if (mod && [mod compare:cutoff] == NSOrderedAscending) {
            [fm removeItemAtPath:full error:nil];
            continue;
        }
        [kept addObject:@{@"path": full, @"size": @(sz), @"mod": mod ?: [NSDate distantPast]}];
        total += sz;
    }

    if (total > kMxTotalMaxBytes) {
        [kept sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"mod"] compare:b[@"mod"]];
        }];
        for (NSDictionary *entry in kept) {
            if (total <= kMxTotalMaxBytes) break;
            NSString *path = entry[@"path"];
            unsigned long long sz = [entry[@"size"] unsignedLongLongValue];
            [fm removeItemAtPath:path error:nil];
            if (sz <= total) total -= sz;
            else total = 0;
        }
    }
    return total;
}

static void mxRotateIfNeeded(unsigned long long incomingBytes) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *active = mxSegmentPath(0);
    NSDictionary *attrs = [fm attributesOfItemAtPath:active error:nil];
    unsigned long long curSize = attrs ? [attrs fileSize] : 0;
    if (curSize + incomingBytes <= kMxSegmentMaxBytes) return;

    NSString *oldest = mxSegmentPath(kMxMaxSegmentCount - 1);
    if ([fm fileExistsAtPath:oldest]) {
        [fm removeItemAtPath:oldest error:nil];
    }
    for (NSInteger i = (NSInteger)kMxMaxSegmentCount - 2; i >= 0; i--) {
        NSString *src = mxSegmentPath((NSUInteger)i);
        NSString *dst = mxSegmentPath((NSUInteger)(i + 1));
        if ([fm fileExistsAtPath:src]) {
            [fm removeItemAtPath:dst error:nil];
            [fm moveItemAtPath:src toPath:dst error:nil];
        }
    }
}

static void mxWriteLineToDisk(NSString *line) {
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (!data || data.length == 0) return;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *active = mxSegmentPath(0);
    mxRotateIfNeeded((unsigned long long)data.length);

    if (![fm fileExistsAtPath:active]) {
        [fm createFileAtPath:active contents:data attributes:nil];
    } else {
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:active];
        if (fh) {
            @try {
                [fh seekToEndOfFile];
                [fh writeData:data];
            } @catch (NSException *e) {
                // Swallow inside logger to guarantee zero recursion.
            } @finally {
                [fh closeFile];
            }
        }
    }
    unsigned long long total = mxPruneAndMeasureLocked();
    @synchronized(sMxMetaLock) {
        sMxCachedDiskBytes = total;
        sMxStatsInitialized = YES;
    }
    mxPersistSessionState(NO);
}

static void mxScheduleViewerRefreshIfNeeded(void) {
    if (!atomic_load(&sMxViewerActive)) return;
    bool expected = false;
    if (!atomic_compare_exchange_strong(&sMxNotifyScheduled, &expected, true)) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        atomic_store(&sMxNotifyScheduled, false);
        if (atomic_load(&sMxViewerActive)) {
            [[NSNotificationCenter defaultCenter] postNotificationName:@"MxDebugLogDidUpdate"
                                                                object:nil];
        }
    });
}

// MARK: - Persistence & Constructor

static void mxLoadSessionStateFromDefaults(void) {
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) {
        atomic_store(&sMxLogEnabled, false);
        return;
    }
    mxEnsureMetaState();
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    int32_t level = ([defaults objectForKey:kMxDiagLevelKey] != nil)
        ? (int32_t)[defaults integerForKey:kMxDiagLevelKey]
        : MxLogLevelInfo;
    if (level < MxLogLevelError || level > MxLogLevelVerbose) level = MxLogLevelInfo;

    uint32_t mask = ([defaults objectForKey:kMxDiagCategoriesKey] != nil)
        ? (uint32_t)[[defaults objectForKey:kMxDiagCategoriesKey] unsignedIntValue]
        : MxLogCatAll;
    // Upgrade previous "All" masks (0x7FFF / 0xFFFF / 0x1FFFF) so existing
    // sessions keep receiving new categories automatically.
    if (mask == 0 || mask == 0x7FFFu || mask == 0xFFFFu || mask == 0x1FFFFu) {
        mask = MxLogCatAll;
        if ([defaults objectForKey:kMxDiagCategoriesKey] != nil) {
            [defaults setObject:@(mask) forKey:kMxDiagCategoriesKey];
        }
    }

    double expSec = [defaults doubleForKey:kMxDiagExpiresAtKey];
    int64_t expMs = (expSec > 0.0) ? (int64_t)(expSec * 1000.0) : 0;
    BOOL enabled = [defaults boolForKey:kMxDiagEnabledKey];
    int64_t nowMs = mxNowMs();
    if (enabled && expMs > 0 && nowMs >= expMs) {
        enabled = NO;
        expMs = 0;
        [defaults setBool:NO forKey:kMxDiagEnabledKey];
        [defaults removeObjectForKey:kMxDiagExpiresAtKey];
    }

    NSDictionary *saved = [defaults dictionaryForKey:kMxDiagSessionStateKey];
    NSString *currentCommit = @MX_BUILD_COMMIT;
    NSString *savedCommit = [saved[@"buildCommit"] isKindOfClass:[NSString class]] ? saved[@"buildCommit"] : @"";
    NSString *savedSid = [saved[@"sessionId"] isKindOfClass:[NSString class]] ? saved[@"sessionId"] : @"";
    BOOL sameVersionSession = (saved != nil) &&
                              (savedSid.length == 8) &&
                              (savedCommit.length == 0 || [savedCommit isEqualToString:currentCommit]);

    if (enabled && sameVersionSession) {
        int64_t startMs = [saved[@"startMs"] longLongValue];
        if (startMs <= 0) startMs = nowMs;
        int64_t restarts = [saved[@"restarts"] longLongValue] + 1;
        @synchronized(sMxMetaLock) {
            sMxSessionId = savedSid;
            sMxSessionBuildCommit = savedCommit.length ? savedCommit : currentCommit;
            [sMxPriorErrorsByCat removeAllObjects];
            [sMxPriorWarningsByCat removeAllObjects];
            [sMxPriorSuppressedByCat removeAllObjects];
            [sMxPriorTLUnknownCtorMap removeAllObjects];
            if ([saved[@"errorsByCat"] isKindOfClass:[NSDictionary class]]) {
                [sMxPriorErrorsByCat addEntriesFromDictionary:saved[@"errorsByCat"]];
            }
            if ([saved[@"warningsByCat"] isKindOfClass:[NSDictionary class]]) {
                [sMxPriorWarningsByCat addEntriesFromDictionary:saved[@"warningsByCat"]];
            }
            if ([saved[@"suppressedByCat"] isKindOfClass:[NSDictionary class]]) {
                [sMxPriorSuppressedByCat addEntriesFromDictionary:saved[@"suppressedByCat"]];
            }
            if ([saved[@"tlClassified"] isKindOfClass:[NSDictionary class]]) {
                [sMxPriorTLUnknownCtorMap addEntriesFromDictionary:saved[@"tlClassified"]];
            }
        }
        atomic_store(&sMxSessionStartMs, startMs);
        atomic_store(&sMxSessionEndMs, 0);
        atomic_store(&sMxSessionRestarts, restarts);
        atomic_store(&sMxPriorEvents, [saved[@"events"] longLongValue]);
        atomic_store(&sMxPriorDropped, [saved[@"dropped"] longLongValue]);
        atomic_store(&sMxPriorSuppressed, [saved[@"suppressed"] longLongValue]);
        atomic_store(&sMxPriorTLParseAttempts, [saved[@"tlAttempts"] longLongValue]);
        atomic_store(&sMxPriorTLParsedOK, [saved[@"tlParsedOK"] longLongValue]);
        atomic_store(&sMxPriorTLTransportSkipped, [saved[@"tlTransportSkipped"] longLongValue]);
        atomic_store(&sMxPriorTLUnsupportedSkipped, [saved[@"tlUnsupportedSkipped"] longLongValue]);
        atomic_store(&sMxPriorTLParseErrors, [saved[@"tlParseErrors"] longLongValue]);
        atomic_store(&sMxPriorTLUnknownCtors, [saved[@"tlUnknownCtors"] longLongValue]);
        atomic_store(&sMxPriorTLMalformed, [saved[@"tlMalformed"] longLongValue]);
        atomic_store(&sMxPriorTLUnexpected, [saved[@"tlUnexpected"] longLongValue]);
        if ([saved[@"nseStats"] isKindOfClass:[NSArray class]]) {
            NSArray *arr = saved[@"nseStats"];
            for (int i = 0; i < 28 && i < (int)arr.count; i++) {
                atomic_store(&sMxPriorNSEStats[i], [arr[i] longLongValue]);
            }
        }
        mxPersistSessionState(YES);
    } else if (enabled) {
        // Active session upgraded to a different build commit or lacks session ID:
        // start a fresh session so events from different versions never mix.
        @synchronized(sMxMetaLock) {
            sMxSessionId = mxGenerateSessionId();
            sMxSessionBuildCommit = currentCommit;
        }
        atomic_store(&sMxSessionStartMs, nowMs);
        atomic_store(&sMxSessionEndMs, 0);
        atomic_store(&sMxSessionRestarts, 0);
        mxPersistSessionState(YES);
    } else if (saved) {
        // Keep the last finished session available for post-stop export/report
        // without incrementing app restarts.
        @synchronized(sMxMetaLock) {
            sMxSessionId = (savedSid.length == 8) ? savedSid : nil;
            sMxSessionBuildCommit = savedCommit.length ? savedCommit : currentCommit;
            [sMxPriorErrorsByCat removeAllObjects];
            [sMxPriorWarningsByCat removeAllObjects];
            [sMxPriorSuppressedByCat removeAllObjects];
            [sMxPriorTLUnknownCtorMap removeAllObjects];
            if ([saved[@"errorsByCat"] isKindOfClass:[NSDictionary class]]) {
                [sMxPriorErrorsByCat addEntriesFromDictionary:saved[@"errorsByCat"]];
            }
            if ([saved[@"warningsByCat"] isKindOfClass:[NSDictionary class]]) {
                [sMxPriorWarningsByCat addEntriesFromDictionary:saved[@"warningsByCat"]];
            }
            if ([saved[@"suppressedByCat"] isKindOfClass:[NSDictionary class]]) {
                [sMxPriorSuppressedByCat addEntriesFromDictionary:saved[@"suppressedByCat"]];
            }
            if ([saved[@"tlClassified"] isKindOfClass:[NSDictionary class]]) {
                [sMxPriorTLUnknownCtorMap addEntriesFromDictionary:saved[@"tlClassified"]];
            }
        }
        atomic_store(&sMxSessionStartMs, [saved[@"startMs"] longLongValue]);
        int64_t endMs = [saved[@"endMs"] longLongValue];
        if (endMs <= 0) endMs = nowMs;
        atomic_store(&sMxSessionEndMs, endMs);
        atomic_store(&sMxSessionRestarts, [saved[@"restarts"] longLongValue]);
        atomic_store(&sMxPriorEvents, [saved[@"events"] longLongValue]);
        atomic_store(&sMxPriorDropped, [saved[@"dropped"] longLongValue]);
        atomic_store(&sMxPriorSuppressed, [saved[@"suppressed"] longLongValue]);
        atomic_store(&sMxPriorTLParseAttempts, [saved[@"tlAttempts"] longLongValue]);
        atomic_store(&sMxPriorTLParsedOK, [saved[@"tlParsedOK"] longLongValue]);
        atomic_store(&sMxPriorTLTransportSkipped, [saved[@"tlTransportSkipped"] longLongValue]);
        atomic_store(&sMxPriorTLUnsupportedSkipped, [saved[@"tlUnsupportedSkipped"] longLongValue]);
        atomic_store(&sMxPriorTLParseErrors, [saved[@"tlParseErrors"] longLongValue]);
        atomic_store(&sMxPriorTLUnknownCtors, [saved[@"tlUnknownCtors"] longLongValue]);
        atomic_store(&sMxPriorTLMalformed, [saved[@"tlMalformed"] longLongValue]);
        atomic_store(&sMxPriorTLUnexpected, [saved[@"tlUnexpected"] longLongValue]);
    }

    atomic_store(&sMxLogLevel, level);
    atomic_store(&sMxLogCategoryMask, mask);
    atomic_store(&sMxLogExpiresAtMs, expMs);
    atomic_store(&sMxLogEnabled, enabled);
    mxRegisterLifecycleObserversOnce();

    dispatch_async(mxDebugLogQueue(), ^{
        if (!mxEnterLoggerGuard()) return;
        unsigned long long bytes = mxPruneAndMeasureLocked();
        @synchronized(sMxMetaLock) {
            sMxCachedDiskBytes = bytes;
            sMxStatsInitialized = YES;
        }
        mxLeaveLoggerGuard();
    });
}

__attribute__((constructor(105))) static void mxInitDebugLoggerCtor(void) {
    @autoreleasepool {
        mxLoadSessionStateFromDefaults();
        MxTestRecorderOnAppLaunch();
    }
}

// MARK: - Public API

void MxDebugLogNewOpId(char outBuf[9]) {
    if (!outBuf) return;
    static const char hex[] = "0123456789abcdef";
    uint32_t r = arc4random();
    for (int i = 0; i < 8; i++) {
        outBuf[i] = hex[(r >> (i * 4)) & 0xFu];
    }
    outBuf[8] = '\0';
}

static void mxDisableExpiredAsync(void) {
    bool expected = true;
    if (!atomic_compare_exchange_strong(&sMxLogEnabled, &expected, false)) return;
    atomic_store(&sMxLogExpiresAtMs, 0);
    atomic_store(&sMxSessionEndMs, mxNowMs());
    dispatch_async(mxDebugLogQueue(), ^{
        if (!mxEnterLoggerGuard()) return;
        mxPersistSessionState(YES);
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setBool:NO forKey:kMxDiagEnabledKey];
        [defaults removeObjectForKey:kMxDiagExpiresAtKey];
        mxLeaveLoggerGuard();
        mxScheduleViewerRefreshIfNeeded();
    });
}

BOOL MxDebugLogShouldLog(int32_t level, uint32_t category) {
    if (!atomic_load_explicit(&sMxLogEnabled, memory_order_relaxed)) return NO;
    int64_t expMs = atomic_load_explicit(&sMxLogExpiresAtMs, memory_order_relaxed);
    if (expMs > 0 && mxNowMs() >= expMs) {
        mxDisableExpiredAsync();
        return NO;
    }
    int32_t maxLevel = atomic_load_explicit(&sMxLogLevel, memory_order_relaxed);
    if (level > maxLevel) return NO;
    uint32_t mask = atomic_load_explicit(&sMxLogCategoryMask, memory_order_relaxed);
    if ((mask & category) == 0) return NO;
    return YES;
}

static NSUInteger mxCheckSpamLocked(NSString *spamKey,
                                      NSTimeInterval nowSec,
                                      BOOL *outDrop) {
    NSDictionary *prev = sMxSpamTracker[spamKey];
    NSTimeInterval winStart = prev ? [prev[@"start"] doubleValue] : nowSec;
    NSUInteger winCount = prev ? [prev[@"count"] unsignedIntegerValue] : 0;
    NSUInteger supCount = prev ? [prev[@"suppressed"] unsignedIntegerValue] : 0;
    NSUInteger suppressedToNote = 0;
    BOOL dropSpam = NO;
    if (nowSec - winStart > kMxSpamWindowSeconds) {
        suppressedToNote = supCount;
        sMxSpamTracker[spamKey] = @{@"start": @(nowSec), @"count": @1, @"suppressed": @0};
    } else if (winCount >= kMxSpamMaxInWindow) {
        dropSpam = YES;
        sMxSpamTracker[spamKey] = @{
            @"start": @(winStart),
            @"count": @(winCount),
            @"suppressed": @(supCount + 1)
        };
    } else {
        sMxSpamTracker[spamKey] = @{
            @"start": @(winStart),
            @"count": @(winCount + 1),
            @"suppressed": @(supCount)
        };
    }
    if (sMxSpamTracker.count > 128) {
        NSMutableArray<NSString *> *expired = [NSMutableArray array];
        for (NSString *k in sMxSpamTracker) {
            NSTimeInterval st = [sMxSpamTracker[k][@"start"] doubleValue];
            if (nowSec - st > kMxSpamWindowSeconds) {
                [expired addObject:k];
            }
        }
        if (expired.count > 0) {
            [sMxSpamTracker removeObjectsForKeys:expired];
        }
        if (sMxSpamTracker.count > 256) {
            [sMxSpamTracker removeAllObjects];
        }
    }
    if (outDrop) *outDrop = dropSpam;
    return suppressedToNote;
}

static void mxCommitLogLineOnQueue(int32_t level,
                                   uint32_t category,
                                   NSString *spamKey,
                                   int64_t tsMs,
                                   uint64_t gen,
                                   NSString *(^buildLine)(NSUInteger suppressedToNote)) {
    dispatch_async(mxDebugLogQueue(), ^{
        if (!mxEnterLoggerGuard()) {
            atomic_fetch_sub(&sMxPendingCount, 1);
            return;
        }
        @autoreleasepool {
            if (gen != atomic_load(&sMxClearGeneration)) {
                atomic_fetch_sub(&sMxPendingCount, 1);
                mxLeaveLoggerGuard();
                return;
            }

            NSString *catName = MxDebugLogCategoryName(category);
            NSUInteger suppressedToNote = 0;
            BOOL dropSpam = NO;
            NSTimeInterval nowSec = (double)tsMs / 1000.0;
            @synchronized(sMxMetaLock) {
                suppressedToNote = mxCheckSpamLocked(spamKey, nowSec, &dropSpam);
                if (dropSpam) {
                    NSNumber *sc = sMxSuppressedByCat[catName];
                    sMxSuppressedByCat[catName] = @(sc.unsignedLongLongValue + 1);
                }
            }
            if (dropSpam) {
                atomic_fetch_add(&sMxSuppressedSpam, 1);
                atomic_fetch_sub(&sMxPendingCount, 1);
                mxLeaveLoggerGuard();
                return;
            }

            NSString *line = buildLine(suppressedToNote);
            NSString *lvlName = MxDebugLogLevelName(level);
            NSDictionary<NSString *, id> *entry = @{
                @"ts": @(tsMs),
                @"level": @(level),
                @"levelName": lvlName,
                @"category": @(category),
                @"categoryName": catName,
                @"line": [line stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]],
            };

            @synchronized(sMxMetaLock) {
                NSUInteger approxBytes = line.length * 2;
                [sMxRing addObject:entry];
                sMxRingBytes += approxBytes;
                while (sMxRing.count > kMxMaxRingEntries || sMxRingBytes > kMxMaxRingBytes) {
                    NSDictionary *first = sMxRing.firstObject;
                    NSString *fl = first[@"line"];
                    NSUInteger fb = fl.length * 2;
                    sMxRingBytes = (fb <= sMxRingBytes) ? (sMxRingBytes - fb) : 0;
                    [sMxRing removeObjectAtIndex:0];
                }
                if (level == MxLogLevelError) {
                    NSNumber *c = sMxErrorsByCat[catName];
                    sMxErrorsByCat[catName] = @(c.unsignedIntegerValue + 1);
                    atomic_store(&sMxLastErrorMs, tsMs);
                } else if (level == MxLogLevelWarning) {
                    NSNumber *c = sMxWarningsByCat[catName];
                    sMxWarningsByCat[catName] = @(c.unsignedIntegerValue + 1);
                }
            }

            atomic_fetch_add(&sMxTotalEvents, 1);
            mxWriteLineToDisk(line);
            mxScheduleViewerRefreshIfNeeded();
        }
        atomic_fetch_sub(&sMxPendingCount, 1);
        mxLeaveLoggerGuard();
    });
}

void MxDebugLogEvent(int32_t level,
                     uint32_t category,
                     const char *event,
                     const char *reason,
                     const char *code,
                     double durationMs,
                     int64_t count,
                     const char *opId) {
    if (!MxDebugLogShouldLog(level, category)) return;
    if (!mxEnterLoggerGuard()) return;

    int64_t pending = atomic_fetch_add(&sMxPendingCount, 1) + 1;
    if (pending > kMxMaxQueuedEvents) {
        atomic_fetch_sub(&sMxPendingCount, 1);
        atomic_fetch_add(&sMxDroppedOverflow, 1);
        mxLeaveLoggerGuard();
        return;
    }

    char cleanEvent[68];
    char cleanReason[52];
    char cleanCode[36];
    char cleanOp[16];
    mxSanitizeField(event, cleanEvent, sizeof(cleanEvent), YES);
    mxSanitizeField(reason, cleanReason, sizeof(cleanReason), YES);
    mxSanitizeField(code, cleanCode, sizeof(cleanCode), YES);
    mxSanitizeOpId(opId, cleanOp, sizeof(cleanOp));
    if (cleanEvent[0] == '\0') {
        strlcpy(cleanEvent, "event", sizeof(cleanEvent));
    }

    NSString *evtStr = [NSString stringWithUTF8String:cleanEvent];
    NSString *rsnStr = cleanReason[0] ? [NSString stringWithUTF8String:cleanReason] : nil;
    NSString *codeStr = cleanCode[0] ? [NSString stringWithUTF8String:cleanCode] : nil;
    NSString *opStr = cleanOp[0] ? [NSString stringWithUTF8String:cleanOp] : nil;
    int64_t tsMs = mxNowMs();
    uint64_t gen = atomic_load(&sMxClearGeneration);

    mxEnsureMetaState();
    mxLeaveLoggerGuard();

    // Spam/rate-limit key separates level, category, event, reason, and code.
    NSString *spamKey = [NSString stringWithFormat:@"%d|%u|%@|%@|%@",
                         level, category, evtStr, rsnStr ?: @"", codeStr ?: @""];
    NSString *sidTag = mxCurrentSessionTag();
    mxCommitLogLineOnQueue(level, category, spamKey, tsMs, gen, ^NSString *(NSUInteger suppressedToNote) {
        NSString *tsStr = mxFormatTimestampMs(tsMs);
        NSString *lvlName = MxDebugLogLevelName(level);
        NSString *catName = MxDebugLogCategoryName(category);
        NSMutableString *line = [NSMutableString stringWithFormat:@"[%@] %@[%@] [%@] %@",
                                 tsStr, sidTag, lvlName, catName, evtStr];
        if (count != INT64_MIN) {
            [line appendFormat:@" count=%lld", count];
        }
        if (rsnStr.length) {
            [line appendFormat:@" reason=%@", rsnStr];
        }
        if (codeStr.length) {
            [line appendFormat:@" code=%@", codeStr];
        }
        if (durationMs >= 0.0 && isfinite(durationMs)) {
            [line appendFormat:@" dur=%.1fms", durationMs];
        }
        if (opStr.length) {
            [line appendFormat:@" op=%@", opStr];
        }
        if (suppressedToNote > 0) {
            [line appendFormat:@" suppressed=%lu", (unsigned long)suppressedToNote];
        }
        [line appendString:@"\n"];
        return line;
    });
}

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
                                const char *opId) {
    if (!MxDebugLogShouldLog(level, MxLogCatReadOnReply)) return;
    if (!mxEnterLoggerGuard()) return;

    int64_t pending = atomic_fetch_add(&sMxPendingCount, 1) + 1;
    if (pending > kMxMaxQueuedEvents) {
        atomic_fetch_sub(&sMxPendingCount, 1);
        atomic_fetch_add(&sMxDroppedOverflow, 1);
        mxLeaveLoggerGuard();
        return;
    }

    char cleanEvent[68];
    char cleanReason[52];
    char cleanOp[16];
    mxSanitizeField(event, cleanEvent, sizeof(cleanEvent), YES);
    mxSanitizeField(reason, cleanReason, sizeof(cleanReason), YES);
    mxSanitizeOpId(opId, cleanOp, sizeof(cleanOp));
    NSString *evtStr = cleanEvent[0] ? [NSString stringWithUTF8String:cleanEvent] : @"read_on_reply";
    NSString *rsnStr = cleanReason[0] ? [NSString stringWithUTF8String:cleanReason] : nil;
    NSString *opStr = cleanOp[0] ? [NSString stringWithUTF8String:cleanOp] : nil;
    int64_t tsMs = mxNowMs();
    uint64_t gen = atomic_load(&sMxClearGeneration);

    mxEnsureMetaState();
    mxLeaveLoggerGuard();

    NSString *spamKey = [NSString stringWithFormat:@"ror|%d|%@|%@", level, evtStr, rsnStr ?: @""];
    NSString *sidTag = mxCurrentSessionTag();
    mxCommitLogLineOnQueue(level, MxLogCatReadOnReply, spamKey, tsMs, gen, ^NSString *(NSUInteger suppressedToNote) {
        NSString *tsStr = mxFormatTimestampMs(tsMs);
        NSString *lvlName = MxDebugLogLevelName(level);
        NSMutableString *line = [NSMutableString stringWithFormat:@"[%@] %@[%@] [READ_ON_REPLY] %@",
                                 tsStr, sidTag, lvlName, evtStr];
        if (rsnStr.length) {
            [line appendFormat:@" reason=%@", rsnStr];
        }
        [line appendFormat:@" sameOp=%d sameConv=%d sameCtx=%d sameMax=%d hiMax=%d loMax=%d exists=%d replayed=%d",
         sameOperation ? 1 : 0, sameConversation ? 1 : 0, sameContext ? 1 : 0,
         sameMaxId ? 1 : 0, higherMaxId ? 1 : 0, lowerMaxId ? 1 : 0,
         pendingAlreadyExists ? 1 : 0, replayAlreadyCompleted ? 1 : 0];
        if (elapsedMs >= 0.0 && isfinite(elapsedMs)) {
            [line appendFormat:@" dur=%.1fms", elapsedMs];
        }
        if (opStr.length) {
            [line appendFormat:@" op=%@", opStr];
        }
        if (suppressedToNote > 0) {
            [line appendFormat:@" suppressed=%lu", (unsigned long)suppressedToNote];
        }
        [line appendString:@"\n"];
        return line;
    });
}

void MxDebugLogRecordNSEStat(int32_t statKind, int64_t delta) {
    if (!MxDebugLogIsEnabled()) return;
    if (statKind < 0 || statKind >= 28 || delta == 0) return;
    atomic_fetch_add(&sMxNSEStats[statKind], delta);
}

void MxDebugLogSetNSEStatValue(int32_t statKind, int64_t value) {
    if (!MxDebugLogIsEnabled()) return;
    if (statKind < 0 || statKind >= 28) return;
    atomic_store(&sMxNSEStats[statKind], value);
    atomic_store(&sMxPriorNSEStats[statKind], 0);
}

void MxDebugLogSetNSEStringStat(const char *statName, const char *value) {
    if (!MxDebugLogIsEnabled() || !statName) return;
    mxEnsureMetaState();
    char cleanVal[52];
    mxSanitizeField(value, cleanVal, sizeof(cleanVal), YES);
    NSString *valStr = cleanVal[0] ? [NSString stringWithUTF8String:cleanVal] : @"none";
    @synchronized(sMxMetaLock) {
        if (strcmp(statName, "lastImportFailureReason") == 0) {
            sMxLastImportFailureReason = valStr;
        }
    }
}

void MxDebugLogRecordChatUIStat(int32_t statKind, int64_t delta) {
    if (!MxDebugLogIsEnabled()) return;
    if (statKind < 0 || statKind >= 15 || delta == 0) return;
    atomic_fetch_add(&sMxChatUIStats[statKind], delta);
}

void MxDebugLogSetChatUIStringStat(const char *statName, const char *value) {
    if (!MxDebugLogIsEnabled() || !statName) return;
    mxEnsureMetaState();
    char cleanVal[52];
    mxSanitizeField(value, cleanVal, sizeof(cleanVal), YES);
    NSString *valStr = cleanVal[0] ? [NSString stringWithUTF8String:cleanVal] : @"none";
    @synchronized(sMxMetaLock) {
        if (strcmp(statName, "lastRenderFailureReason") == 0) {
            sMxLastRenderFailureReason = valStr;
        }
    }
}

void MxDebugLogRecordAccountStat(int32_t statKind, int64_t delta) {
    if (!MxDebugLogIsEnabled()) return;
    if (statKind < 0 || statKind >= 8 || delta == 0) return;
    atomic_fetch_add(&sMxAccountStats[statKind], delta);
}

void MxDebugLogSetAccountStatValue(int32_t statKind, int64_t value) {
    if (!MxDebugLogIsEnabled()) return;
    if (statKind < 0 || statKind >= 8) return;
    atomic_store(&sMxAccountStats[statKind], value);
    atomic_store(&sMxPriorAccountStats[statKind], 0);
}

void MxDebugLogRecordProtectionStat(int32_t statKind, int64_t delta) {
    if (!MxDebugLogIsEnabled()) return;
    if (statKind < 0 || statKind >= 12 || delta == 0) return;
    atomic_fetch_add(&sMxProtectionStats[statKind], delta);
}

void MxDebugLogSetProtectionStatValue(int32_t statKind, int64_t value) {
    if (statKind < 0 || statKind >= 12) return;
    atomic_store(&sMxProtectionStats[statKind], value);
    atomic_store(&sMxPriorProtectionStats[statKind], 0);
}

void MxDebugLogSetProtectionStringStat(const char *statName, const char *value) {
    if (!statName || !value) return;
    mxEnsureMetaState();
    char cleanVal[32];
    mxSanitizeField(value, cleanVal, sizeof(cleanVal), YES);
    NSString *valStr = cleanVal[0] ? [NSString stringWithUTF8String:cleanVal] : @"all";
    @synchronized(sMxMetaLock) {
        if (strcmp(statName, "protectionMode") == 0) {
            sMxProtectionModeStr = valStr;
        }
    }
}

void MxDebugLogNSEEvent(int32_t level,
                        const char *event,
                        const char *reason,
                        double durationMs,
                        int64_t count,
                        int64_t nseEventTsMs,
                        const char *opId) {
    if (!MxDebugLogShouldLog(level, MxLogCatNSE)) return;
    if (!mxEnterLoggerGuard()) return;

    int64_t pending = atomic_fetch_add(&sMxPendingCount, 1) + 1;
    if (pending > kMxMaxQueuedEvents) {
        atomic_fetch_sub(&sMxPendingCount, 1);
        atomic_fetch_add(&sMxDroppedOverflow, 1);
        mxLeaveLoggerGuard();
        return;
    }

    char cleanEvent[68];
    char cleanReason[52];
    char cleanOp[16];
    mxSanitizeField(event, cleanEvent, sizeof(cleanEvent), YES);
    mxSanitizeField(reason, cleanReason, sizeof(cleanReason), YES);
    mxSanitizeOpId(opId, cleanOp, sizeof(cleanOp));
    if (cleanEvent[0] == '\0') {
        strlcpy(cleanEvent, "nse_event", sizeof(cleanEvent));
    }

    NSString *evtStr = [NSString stringWithUTF8String:cleanEvent];
    NSString *rsnStr = cleanReason[0] ? [NSString stringWithUTF8String:cleanReason] : nil;
    NSString *opStr = cleanOp[0] ? [NSString stringWithUTF8String:cleanOp] : nil;
    int64_t tsMs = mxNowMs();
    uint64_t gen = atomic_load(&sMxClearGeneration);

    mxEnsureMetaState();
    mxLeaveLoggerGuard();

    NSString *spamKey = [NSString stringWithFormat:@"nse|%d|%@|%@", level, evtStr, rsnStr ?: @""];
    NSString *sidTag = mxCurrentSessionTag();
    mxCommitLogLineOnQueue(level, MxLogCatNSE, spamKey, tsMs, gen, ^NSString *(NSUInteger suppressedToNote) {
        NSString *tsStr = mxFormatTimestampMs(tsMs);
        NSString *lvlName = MxDebugLogLevelName(level);
        NSMutableString *line = [NSMutableString stringWithFormat:@"[%@] %@[%@] [NSE] %@",
                                 tsStr, sidTag, lvlName, evtStr];
        if (count != INT64_MIN) {
            [line appendFormat:@" count=%lld", count];
        }
        if (rsnStr.length) {
            [line appendFormat:@" reason=%@", rsnStr];
        }
        if (durationMs >= 0.0 && isfinite(durationMs)) {
            [line appendFormat:@" dur=%.1fms", durationMs];
        }
        if (nseEventTsMs > 0 && nseEventTsMs != tsMs) {
            [line appendFormat:@" nseTs=%@", mxFormatTimestampMs(nseEventTsMs)];
        }
        if (opStr.length) {
            [line appendFormat:@" op=%@", opStr];
        }
        if (suppressedToNote > 0) {
            [line appendFormat:@" suppressed=%lu", (unsigned long)suppressedToNote];
        }
        [line appendString:@"\n"];
        return line;
    });
}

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
                                   BOOL localPreviewDisplayed) {
    if (!MxDebugLogShouldLog(level, category)) return;
    if (!mxEnterLoggerGuard()) return;

    int64_t pending = atomic_fetch_add(&sMxPendingCount, 1) + 1;
    if (pending > kMxMaxQueuedEvents) {
        atomic_fetch_sub(&sMxPendingCount, 1);
        atomic_fetch_add(&sMxDroppedOverflow, 1);
        mxLeaveLoggerGuard();
        return;
    }

    char cleanEvent[68];
    char cleanReason[52];
    mxSanitizeField(event, cleanEvent, sizeof(cleanEvent), YES);
    mxSanitizeField(reason, cleanReason, sizeof(cleanReason), YES);
    NSString *evtStr = cleanEvent[0] ? [NSString stringWithUTF8String:cleanEvent] : @"event";
    NSString *rsnStr = cleanReason[0] ? [NSString stringWithUTF8String:cleanReason] : nil;
    int64_t tsMs = mxNowMs();
    uint64_t gen = atomic_load(&sMxClearGeneration);

    mxEnsureMetaState();
    mxLeaveLoggerGuard();

    NSString *catName = MxDebugLogCategoryName(category);
    NSString *spamKey = [NSString stringWithFormat:@"corr|%u|%d|%@|%@", category, level, evtStr, rsnStr ?: @""];
    NSString *sidTag = mxCurrentSessionTag();
    mxCommitLogLineOnQueue(level, category, spamKey, tsMs, gen, ^NSString *(NSUInteger suppressedToNote) {
        NSString *tsStr = mxFormatTimestampMs(tsMs);
        NSString *lvlName = MxDebugLogLevelName(level);
        NSMutableString *line = [NSMutableString stringWithFormat:@"[%@] %@[%@] [%@] %@",
                                 tsStr, sidTag, lvlName, catName, evtStr];
        if (rsnStr.length) {
            [line appendFormat:@" reason=%@", rsnStr];
        }
        [line appendFormat:@" accountResolved=%d namespaceResolved=%d accountMatches=%d peerResolved=%d peerMatches=%d messageMatches=%d snapshotAvailable=%d notificationPreviewAvailable=%d reconciliationSucceeded=%d chatHistoryEntryAvailable=%d localPreviewDisplayed=%d",
         accountResolved ? 1 : 0, namespaceResolved ? 1 : 0, accountMatches ? 1 : 0,
         peerResolved ? 1 : 0, peerMatches ? 1 : 0, messageMatches ? 1 : 0,
         snapshotAvailable ? 1 : 0, notificationPreviewAvailable ? 1 : 0,
         reconciliationSucceeded ? 1 : 0, chatHistoryEntryAvailable ? 1 : 0,
         localPreviewDisplayed ? 1 : 0];
        if (suppressedToNote > 0) {
            [line appendFormat:@" suppressed=%lu", (unsigned long)suppressedToNote];
        }
        [line appendString:@"\n"];
        return line;
    });
}

void MxDebugLogRecordTLStat(int32_t outcome,
                            uint32_t ctor,
                            const char *typeName,
                            const char *reason,
                            const char *source) {
    if (!MxDebugLogIsEnabled()) return;
    atomic_fetch_add(&sMxTLParseAttempts, 1);
    switch (outcome) {
    case MxTLOutcomeParsedOK:
        atomic_fetch_add(&sMxTLParsedOK, 1);
        return;
    case MxTLOutcomeTransportSkipped:
        atomic_fetch_add(&sMxTLTransportSkipped, 1);
        break;
    case MxTLOutcomeUnsupportedSkipped:
        atomic_fetch_add(&sMxTLUnsupportedSkipped, 1);
        break;
    case MxTLOutcomeUnknownCtor:
        atomic_fetch_add(&sMxTLParseErrors, 1);
        atomic_fetch_add(&sMxTLUnknownCtors, 1);
        break;
    case MxTLOutcomeMalformed:
        atomic_fetch_add(&sMxTLParseErrors, 1);
        atomic_fetch_add(&sMxTLMalformed, 1);
        break;
    case MxTLOutcomeUnexpected:
        atomic_fetch_add(&sMxTLParseErrors, 1);
        atomic_fetch_add(&sMxTLUnexpected, 1);
        break;
    case MxTLOutcomeParseError:
    default:
        atomic_fetch_add(&sMxTLParseErrors, 1);
        break;
    }

    if (ctor == 0 && (!reason || !*reason)) return;
    mxEnsureMetaState();
    char cleanType[48];
    char cleanReason[48];
    char cleanSource[36];
    mxSanitizeField(typeName, cleanType, sizeof(cleanType), YES);
    mxSanitizeField(reason, cleanReason, sizeof(cleanReason), YES);
    mxSanitizeField(source, cleanSource, sizeof(cleanSource), YES);
    NSString *ctorHex = [NSString stringWithFormat:@"0x%08X", ctor];
    NSString *typeStr = cleanType[0] ? [NSString stringWithUTF8String:cleanType] : @"unknown";
    NSString *rsnStr = cleanReason[0] ? [NSString stringWithUTF8String:cleanReason] : @"parse_failed";
    NSString *srcStr = cleanSource[0] ? [NSString stringWithUTF8String:cleanSource] : @"unknown";
    NSString *key = [NSString stringWithFormat:@"%@|%@|%@", ctorHex, rsnStr, srcStr];

    @synchronized(sMxMetaLock) {
        NSDictionary *prev = sMxTLUnknownCtorMap[key];
        if (prev) {
            unsigned long long nextCount = [prev[@"count"] unsignedLongLongValue] + 1;
            sMxTLUnknownCtorMap[key] = @{
                @"ctor": ctorHex,
                @"type": typeStr,
                @"reason": rsnStr,
                @"source": srcStr,
                @"outcome": @(outcome),
                @"count": @(nextCount),
            };
        } else if (sMxTLUnknownCtorMap.count < kMxMaxTrackedTLCtors) {
            sMxTLUnknownCtorMap[key] = @{
                @"ctor": ctorHex,
                @"type": typeStr,
                @"reason": rsnStr,
                @"source": srcStr,
                @"outcome": @(outcome),
                @"count": @1,
            };
        }
    }
}

void MxDebugLogTLParserEvent(int32_t level,
                             uint32_t ctor,
                             const char *typeName,
                             const char *reason,
                             const char *source,
                             int64_t occurrences) {
    if (!MxDebugLogShouldLog(level, MxLogCatTLParser)) return;
    if (!mxEnterLoggerGuard()) return;

    int64_t pending = atomic_fetch_add(&sMxPendingCount, 1) + 1;
    if (pending > kMxMaxQueuedEvents) {
        atomic_fetch_sub(&sMxPendingCount, 1);
        atomic_fetch_add(&sMxDroppedOverflow, 1);
        mxLeaveLoggerGuard();
        return;
    }

    char cleanType[48];
    char cleanReason[48];
    char cleanSource[36];
    mxSanitizeField(typeName, cleanType, sizeof(cleanType), YES);
    mxSanitizeField(reason, cleanReason, sizeof(cleanReason), YES);
    mxSanitizeField(source, cleanSource, sizeof(cleanSource), YES);
    NSString *ctorHex = [NSString stringWithFormat:@"0x%08X", ctor];
    NSString *typeStr = cleanType[0] ? [NSString stringWithUTF8String:cleanType] : nil;
    NSString *rsnStr = cleanReason[0] ? [NSString stringWithUTF8String:cleanReason] : @"parse_failed";
    NSString *srcStr = cleanSource[0] ? [NSString stringWithUTF8String:cleanSource] : @"unknown";
    int64_t tsMs = mxNowMs();
    uint64_t gen = atomic_load(&sMxClearGeneration);

    mxEnsureMetaState();
    mxLeaveLoggerGuard();

    NSString *evtTitle = @"TL constructor issue";
    if ([rsnStr isEqualToString:@"unsupported_transport_object"]) {
        evtTitle = @"Transport object skipped";
    } else if ([rsnStr isEqualToString:@"unsupported_container"]) {
        evtTitle = @"TL container skipped";
    } else if ([rsnStr isEqualToString:@"unsupported_constructor"]) {
        evtTitle = @"Unsupported API constructor";
    } else if ([rsnStr isEqualToString:@"parser_not_registered"] || [rsnStr isEqualToString:@"unknown_constructor"]) {
        evtTitle = @"Unknown constructor";
    } else if ([rsnStr isEqualToString:@"decompression_failed"]) {
        evtTitle = @"Decompression failed";
    } else if ([rsnStr isEqualToString:@"truncated_data"]) {
        evtTitle = @"Truncated TL object";
    } else if ([rsnStr isEqualToString:@"invalid_object_format"]) {
        evtTitle = @"Invalid TL format";
    } else if ([rsnStr isEqualToString:@"parse_failed"]) {
        evtTitle = @"TL parse failed";
    }

    // Distinct constructors and distinct reasons NEVER merge in spam suppression.
    NSString *spamKey = [NSString stringWithFormat:@"tl|%d|%u|%@|%@|%@",
                         level, MxLogCatTLParser, ctorHex, rsnStr, srcStr];
    NSString *sidTag = mxCurrentSessionTag();
    mxCommitLogLineOnQueue(level, MxLogCatTLParser, spamKey, tsMs, gen, ^NSString *(NSUInteger suppressedToNote) {
        NSString *tsStr = mxFormatTimestampMs(tsMs);
        NSString *lvlName = MxDebugLogLevelName(level);
        NSMutableString *line = [NSMutableString stringWithFormat:@"[%@] %@[%@] [TL_PARSER] %@ ctor=%@",
                                 tsStr, sidTag, lvlName, evtTitle, ctorHex];
        if (typeStr.length) {
            [line appendFormat:@" type=%@", typeStr];
        }
        [line appendFormat:@" reason=%@ source=%@", rsnStr, srcStr];
        if (occurrences > 0) {
            [line appendFormat:@" occurrences=%lld", occurrences];
        }
        if (suppressedToNote > 0) {
            [line appendFormat:@" suppressed=%lu", (unsigned long)suppressedToNote];
        }
        [line appendString:@"\n"];
        return line;
    });
}

BOOL MxDebugLogIsEnabled(void) {
    if (!atomic_load(&sMxLogEnabled)) return NO;
    int64_t expMs = atomic_load(&sMxLogExpiresAtMs);
    if (expMs > 0 && mxNowMs() >= expMs) {
        mxDisableExpiredAsync();
        return NO;
    }
    return YES;
}

void MxDebugLogSetEnabled(BOOL enabled, NSInteger durationMinutes) {
    NSInteger clamped = durationMinutes;
    if (clamped != 5 && clamped != 15 && clamped != 30 && clamped != 60) {
        clamped = 15;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setInteger:clamped forKey:kMxDiagDurationKey];
    if (enabled) {
        BOOL wasEnabled = atomic_load(&sMxLogEnabled);
        int64_t nowMs = mxNowMs();
        int64_t expMs = nowMs + (int64_t)clamped * 60LL * 1000LL;
        if (!wasEnabled) {
            mxEnsureMetaState();
            atomic_store(&sMxSessionStartMs, nowMs);
            atomic_store(&sMxSessionEndMs, 0);
            atomic_store(&sMxSessionRestarts, 0);
            atomic_store(&sMxPriorEvents, 0);
            atomic_store(&sMxPriorDropped, 0);
            atomic_store(&sMxPriorSuppressed, 0);
            atomic_store(&sMxTotalEvents, 0);
            atomic_store(&sMxDroppedOverflow, 0);
            atomic_store(&sMxSuppressedSpam, 0);
            atomic_store(&sMxTLParseAttempts, 0);
            atomic_store(&sMxTLParsedOK, 0);
            atomic_store(&sMxTLTransportSkipped, 0);
            atomic_store(&sMxTLUnsupportedSkipped, 0);
            atomic_store(&sMxTLParseErrors, 0);
            atomic_store(&sMxTLUnknownCtors, 0);
            atomic_store(&sMxTLMalformed, 0);
            atomic_store(&sMxTLUnexpected, 0);
            atomic_store(&sMxPriorTLParseAttempts, 0);
            atomic_store(&sMxPriorTLParsedOK, 0);
            atomic_store(&sMxPriorTLTransportSkipped, 0);
            atomic_store(&sMxPriorTLUnsupportedSkipped, 0);
            atomic_store(&sMxPriorTLParseErrors, 0);
            atomic_store(&sMxPriorTLUnknownCtors, 0);
            atomic_store(&sMxPriorTLMalformed, 0);
            atomic_store(&sMxPriorTLUnexpected, 0);
            @synchronized(sMxMetaLock) {
                sMxSessionId = mxGenerateSessionId();
                sMxSessionBuildCommit = @MX_BUILD_COMMIT;
                [sMxErrorsByCat removeAllObjects];
                [sMxWarningsByCat removeAllObjects];
                [sMxSuppressedByCat removeAllObjects];
                [sMxPriorErrorsByCat removeAllObjects];
                [sMxPriorWarningsByCat removeAllObjects];
                [sMxPriorSuppressedByCat removeAllObjects];
                [sMxTLUnknownCtorMap removeAllObjects];
                [sMxPriorTLUnknownCtorMap removeAllObjects];
                [sMxSpamTracker removeAllObjects];
            }
        }
        [defaults setBool:YES forKey:kMxDiagEnabledKey];
        [defaults setDouble:(double)expMs / 1000.0 forKey:kMxDiagExpiresAtKey];
        atomic_store(&sMxLogExpiresAtMs, expMs);
        atomic_store(&sMxLogEnabled, true);
        mxPersistSessionState(YES);
        mxSyncSettingsToSharedGroup();
        MxDebugLogEvent(MxLogLevelInfo, MxLogCatCore, wasEnabled ? "Debug duration updated" : "Debug session enabled", NULL, NULL, -1.0, (int64_t)clamped, NULL);
    } else {
        MxDebugLogEvent(MxLogLevelInfo, MxLogCatCore, "Debug session disabled", NULL, NULL, -1.0, INT64_MIN, NULL);
        atomic_store(&sMxSessionEndMs, mxNowMs());
        mxPersistSessionState(YES);
        atomic_store(&sMxLogEnabled, false);
        atomic_store(&sMxLogExpiresAtMs, 0);
        [defaults setBool:NO forKey:kMxDiagEnabledKey];
        [defaults removeObjectForKey:kMxDiagExpiresAtKey];
        mxSyncSettingsToSharedGroup();
    }
    mxScheduleViewerRefreshIfNeeded();
}

int32_t MxDebugLogGetLevel(void) {
    return atomic_load(&sMxLogLevel);
}

void MxDebugLogSetLevel(int32_t level) {
    if (level < MxLogLevelError || level > MxLogLevelVerbose) level = MxLogLevelInfo;
    atomic_store(&sMxLogLevel, level);
    [[NSUserDefaults standardUserDefaults] setInteger:level forKey:kMxDiagLevelKey];
    mxSyncSettingsToSharedGroup();
    MxDebugLogEvent(MxLogLevelInfo, MxLogCatSettings, "Debug level changed", NULL, NULL, -1.0, level, NULL);
    mxScheduleViewerRefreshIfNeeded();
}

uint32_t MxDebugLogGetCategoryMask(void) {
    return atomic_load(&sMxLogCategoryMask);
}

void MxDebugLogSetCategoryMask(uint32_t mask) {
    mask &= MxLogCatAll;
    atomic_store(&sMxLogCategoryMask, mask);
    [[NSUserDefaults standardUserDefaults] setObject:@(mask) forKey:kMxDiagCategoriesKey];
    mxSyncSettingsToSharedGroup();
    mxScheduleViewerRefreshIfNeeded();
}

NSInteger MxDebugLogGetDurationMinutes(void) {
    NSInteger v = [[NSUserDefaults standardUserDefaults] integerForKey:kMxDiagDurationKey];
    if (v == 5 || v == 15 || v == 30 || v == 60) return v;
    return 15;
}

NSTimeInterval MxDebugLogGetExpiresAt(void) {
    int64_t expMs = atomic_load(&sMxLogExpiresAtMs);
    return (expMs > 0) ? ((double)expMs / 1000.0) : 0.0;
}

void MxDebugLogSetViewerActive(BOOL active) {
    atomic_store(&sMxViewerActive, active);
}

void MxDebugLogClear(void) {
    mxEnsureMetaState();
    atomic_fetch_add(&sMxClearGeneration, 1);
    @synchronized(sMxMetaLock) {
        [sMxRing removeAllObjects];
        sMxRingBytes = 0;
        [sMxErrorsByCat removeAllObjects];
        [sMxWarningsByCat removeAllObjects];
        [sMxSuppressedByCat removeAllObjects];
        [sMxPriorErrorsByCat removeAllObjects];
        [sMxPriorWarningsByCat removeAllObjects];
        [sMxPriorSuppressedByCat removeAllObjects];
        [sMxTLUnknownCtorMap removeAllObjects];
        [sMxPriorTLUnknownCtorMap removeAllObjects];
        [sMxSpamTracker removeAllObjects];
        sMxSessionId = MxDebugLogIsEnabled() ? mxGenerateSessionId() : nil;
        sMxSessionBuildCommit = MxDebugLogIsEnabled() ? @MX_BUILD_COMMIT : nil;
        sMxCachedDiskBytes = 0;
    }
    atomic_store(&sMxTotalEvents, 0);
    atomic_store(&sMxDroppedOverflow, 0);
    atomic_store(&sMxSuppressedSpam, 0);
    atomic_store(&sMxPriorEvents, 0);
    atomic_store(&sMxPriorDropped, 0);
    atomic_store(&sMxPriorSuppressed, 0);
    atomic_store(&sMxSessionRestarts, 0);
    atomic_store(&sMxSessionStartMs, MxDebugLogIsEnabled() ? mxNowMs() : 0);
    atomic_store(&sMxSessionEndMs, 0);
    atomic_store(&sMxTLParseAttempts, 0);
    atomic_store(&sMxTLParsedOK, 0);
    atomic_store(&sMxTLTransportSkipped, 0);
    atomic_store(&sMxTLUnsupportedSkipped, 0);
    atomic_store(&sMxTLParseErrors, 0);
    atomic_store(&sMxTLUnknownCtors, 0);
    atomic_store(&sMxTLMalformed, 0);
    atomic_store(&sMxTLUnexpected, 0);
    atomic_store(&sMxPriorTLParseAttempts, 0);
    atomic_store(&sMxPriorTLParsedOK, 0);
    atomic_store(&sMxPriorTLTransportSkipped, 0);
    atomic_store(&sMxPriorTLUnsupportedSkipped, 0);
    atomic_store(&sMxPriorTLParseErrors, 0);
    atomic_store(&sMxPriorTLUnknownCtors, 0);
    atomic_store(&sMxPriorTLMalformed, 0);
    atomic_store(&sMxPriorTLUnexpected, 0);
    for (int i = 0; i < 28; i++) {
        atomic_store(&sMxNSEStats[i], 0);
        atomic_store(&sMxPriorNSEStats[i], 0);
    }
    for (int i = 0; i < 15; i++) {
        atomic_store(&sMxChatUIStats[i], 0);
        atomic_store(&sMxPriorChatUIStats[i], 0);
    }
    for (int i = 0; i < 8; i++) {
        atomic_store(&sMxAccountStats[i], 0);
        atomic_store(&sMxPriorAccountStats[i], 0);
    }
    for (int i = 0; i < 12; i++) {
        atomic_store(&sMxProtectionStats[i], 0);
        atomic_store(&sMxPriorProtectionStats[i], 0);
    }
    @synchronized(sMxMetaLock) {
        sMxLastImportFailureReason = nil;
        sMxLastRenderFailureReason = nil;
    }
    atomic_store(&sMxLastErrorMs, 0);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kMxDiagSessionStateKey];

    dispatch_async(mxDebugLogQueue(), ^{
        if (!mxEnterLoggerGuard()) return;
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dir = mxLogsDirectory();
        NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:dir error:nil];
        for (NSString *name in items) {
            if ([name hasPrefix:@"mx_debug"] && [name hasSuffix:@".log"]) {
                [fm removeItemAtPath:[dir stringByAppendingPathComponent:name] error:nil];
            }
        }
        @synchronized(sMxMetaLock) {
            sMxCachedDiskBytes = 0;
            sMxStatsInitialized = YES;
        }
        mxLeaveLoggerGuard();
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:@"MxDebugLogDidUpdate" object:nil];
        });
    });
}

void MxDebugLogSetModuleStatus(const char *moduleName, BOOL ok, const char *detail) {
    if (!moduleName || !*moduleName) return;
    mxEnsureMetaState();
    char cleanMod[40];
    char cleanDetail[48];
    mxSanitizeField(moduleName, cleanMod, sizeof(cleanMod), YES);
    mxSanitizeField(detail, cleanDetail, sizeof(cleanDetail), YES);
    NSString *key = [NSString stringWithUTF8String:cleanMod];
    NSString *det = cleanDetail[0] ? [NSString stringWithUTF8String:cleanDetail] : (ok ? @"ok" : @"missing");
    @synchronized(sMxMetaLock) {
        sMxModuleStatuses[key] = @{@"ok": @(ok), @"detail": det};
    }
}

NSDictionary<NSString *, id> *MxDebugLogGetStats(void) {
    mxEnsureMetaState();
    NSDictionary *curErrCopy = nil;
    NSDictionary *curWarnCopy = nil;
    NSDictionary *curSupCopy = nil;
    NSDictionary *priErrCopy = nil;
    NSDictionary *priWarnCopy = nil;
    NSDictionary *priSupCopy = nil;
    NSDictionary *tlCtorCopy = nil;
    NSDictionary *priTLCtorCopy = nil;
    NSDictionary *modCopy = nil;
    NSString *sidCopy = nil;
    NSString *commitCopy = nil;
    unsigned long long diskBytes = 0;
    NSUInteger ringCount = 0;
    NSUInteger ringBytes = 0;
    @synchronized(sMxMetaLock) {
        curErrCopy = [sMxErrorsByCat copy];
        curWarnCopy = [sMxWarningsByCat copy];
        curSupCopy = [sMxSuppressedByCat copy];
        priErrCopy = [sMxPriorErrorsByCat copy];
        priWarnCopy = [sMxPriorWarningsByCat copy];
        priSupCopy = [sMxPriorSuppressedByCat copy];
        tlCtorCopy = [sMxTLUnknownCtorMap copy];
        priTLCtorCopy = [sMxPriorTLUnknownCtorMap copy];
        modCopy = [sMxModuleStatuses copy];
        sidCopy = [sMxSessionId copy];
        commitCopy = [sMxSessionBuildCommit copy];
        diskBytes = sMxCachedDiskBytes;
        ringCount = sMxRing.count;
        ringBytes = sMxRingBytes;
    }
    int64_t curEvents = atomic_load(&sMxTotalEvents);
    int64_t curDrop = atomic_load(&sMxDroppedOverflow);
    int64_t curSup = atomic_load(&sMxSuppressedSpam);
    int64_t priEvents = atomic_load(&sMxPriorEvents);
    int64_t priDrop = atomic_load(&sMxPriorDropped);
    int64_t priSup = atomic_load(&sMxPriorSuppressed);
    int64_t tlAttempts = atomic_load(&sMxPriorTLParseAttempts) + atomic_load(&sMxTLParseAttempts);
    int64_t tlParsedOK = atomic_load(&sMxPriorTLParsedOK) + atomic_load(&sMxTLParsedOK);
    int64_t tlTransport = atomic_load(&sMxPriorTLTransportSkipped) + atomic_load(&sMxTLTransportSkipped);
    int64_t tlUnsupported = atomic_load(&sMxPriorTLUnsupportedSkipped) + atomic_load(&sMxTLUnsupportedSkipped);
    int64_t tlErrors = atomic_load(&sMxPriorTLParseErrors) + atomic_load(&sMxTLParseErrors);
    int64_t tlUnknown = atomic_load(&sMxPriorTLUnknownCtors) + atomic_load(&sMxTLUnknownCtors);
    int64_t tlMalformed = atomic_load(&sMxPriorTLMalformed) + atomic_load(&sMxTLMalformed);
    int64_t tlUnexpected = atomic_load(&sMxPriorTLUnexpected) + atomic_load(&sMxTLUnexpected);
    int64_t tlActualParseFailures = tlErrors - tlUnknown - tlMalformed - tlUnexpected;
    if (tlActualParseFailures < 0) tlActualParseFailures = 0;
    NSDictionary *tlStats = @{
        @"bundledApiLayer": [NSString stringWithUTF8String:kMxBundledApiLayer],
        @"attempts": @(tlAttempts),
        @"parsedOK": @(tlParsedOK),
        @"transportSkipped": @(tlTransport),
        @"unsupportedSkipped": @(tlUnsupported),
        @"parseErrors": @(tlErrors),
        @"unknownCtors": @(tlUnknown),
        @"actualParseFailures": @(tlActualParseFailures),
        @"malformed": @(tlMalformed),
        @"unexpected": @(tlUnexpected),
        @"classified": mxMergeTLClassifiedDicts(priTLCtorCopy, tlCtorCopy),
    };
    return @{
        @"enabled": @(MxDebugLogIsEnabled()),
        @"level": @(MxDebugLogGetLevel()),
        @"categoryMask": @(MxDebugLogGetCategoryMask()),
        @"expiresAt": @(MxDebugLogGetExpiresAt()),
        @"sessionId": sidCopy ?: @"",
        @"buildCommit": commitCopy ?: @MX_BUILD_COMMIT,
        @"sessionStartMs": @(atomic_load(&sMxSessionStartMs)),
        @"sessionEndMs": @(atomic_load(&sMxSessionEndMs)),
        @"sessionRestarts": @(atomic_load(&sMxSessionRestarts)),
        @"diskBytes": @(diskBytes),
        @"maxBytes": @(kMxTotalMaxBytes),
        @"ringCount": @(ringCount),
        @"ringBytes": @(ringBytes),
        @"totalEvents": @(priEvents + curEvents),
        @"droppedOverflow": @(priDrop + curDrop),
        @"suppressedSpam": @(priSup + curSup),
        @"currentEvents": @(curEvents),
        @"currentDropped": @(curDrop),
        @"currentSuppressed": @(curSup),
        @"priorEvents": @(priEvents),
        @"priorDropped": @(priDrop),
        @"priorSuppressed": @(priSup),
        @"lastErrorMs": @(atomic_load(&sMxLastErrorMs)),
        @"errorsByCategory": mxMergeCountDicts(priErrCopy, curErrCopy),
        @"warningsByCategory": mxMergeCountDicts(priWarnCopy, curWarnCopy),
        @"suppressedByCategory": mxMergeCountDicts(priSupCopy, curSupCopy),
        @"currentErrorsByCategory": curErrCopy ?: @{},
        @"currentWarningsByCategory": curWarnCopy ?: @{},
        @"currentSuppressedByCategory": curSupCopy ?: @{},
        @"priorErrorsByCategory": priErrCopy ?: @{},
        @"priorWarningsByCategory": priWarnCopy ?: @{},
        @"priorSuppressedByCategory": priSupCopy ?: @{},
        @"tlStats": tlStats,
        @"nseStats": @{
            @"notificationsReceived": @(atomic_load(&sMxPriorNSEStats[0]) + atomic_load(&sMxNSEStats[0])),
            @"cacheWritesCompleted": @(atomic_load(&sMxPriorNSEStats[1]) + atomic_load(&sMxNSEStats[1])),
            @"cacheEntriesImported": @(atomic_load(&sMxPriorNSEStats[2]) + atomic_load(&sMxNSEStats[2])),
            @"importDeferred": @(atomic_load(&sMxPriorNSEStats[3]) + atomic_load(&sMxNSEStats[3])),
            @"importRetries": @(atomic_load(&sMxPriorNSEStats[4]) + atomic_load(&sMxNSEStats[4])),
            @"namespaceMismatches": @(atomic_load(&sMxPriorNSEStats[5]) + atomic_load(&sMxNSEStats[5])),
            @"accountMismatches": @(atomic_load(&sMxPriorNSEStats[6]) + atomic_load(&sMxNSEStats[6])),
            @"ownAccountUnavailable": @(atomic_load(&sMxPriorNSEStats[7]) + atomic_load(&sMxNSEStats[7])),
            @"duplicatesSkipped": @(atomic_load(&sMxPriorNSEStats[8]) + atomic_load(&sMxNSEStats[8])),
            @"expiredDropped": @(atomic_load(&sMxPriorNSEStats[9]) + atomic_load(&sMxNSEStats[9])),
            @"rejectedEntries": @(atomic_load(&sMxPriorNSEStats[10]) + atomic_load(&sMxNSEStats[10])),
            @"lateReconciliations": @(atomic_load(&sMxPriorNSEStats[11]) + atomic_load(&sMxNSEStats[11])),
            @"accountContextReceived": @(atomic_load(&sMxPriorNSEStats[12]) + atomic_load(&sMxNSEStats[12])),
            @"accountObjectResolved": @(atomic_load(&sMxPriorNSEStats[13]) + atomic_load(&sMxNSEStats[13])),
            @"accountRecordIdResolved": @(atomic_load(&sMxPriorNSEStats[14]) + atomic_load(&sMxNSEStats[14])),
            @"accountUserIdResolved": @(atomic_load(&sMxPriorNSEStats[15]) + atomic_load(&sMxNSEStats[15])),
            @"mappingsAvailable": @(atomic_load(&sMxNSEStats[16])),
            @"mappingsCreated": @(atomic_load(&sMxPriorNSEStats[17]) + atomic_load(&sMxNSEStats[17])),
            @"mappingsRestored": @(atomic_load(&sMxPriorNSEStats[18]) + atomic_load(&sMxNSEStats[18])),
            @"mappingsUpdated": @(atomic_load(&sMxPriorNSEStats[19]) + atomic_load(&sMxNSEStats[19])),
            @"mappingLookupSuccess": @(atomic_load(&sMxPriorNSEStats[20]) + atomic_load(&sMxNSEStats[20])),
            @"mappingLookupFailure": @(atomic_load(&sMxPriorNSEStats[21]) + atomic_load(&sMxNSEStats[21])),
            @"pendingCacheEntries": @(atomic_load(&sMxNSEStats[22])),
            @"uniqueDeferredEntries": @(atomic_load(&sMxNSEStats[23])),
            @"importAttempts": @(atomic_load(&sMxPriorNSEStats[24]) + atomic_load(&sMxNSEStats[24])),
            @"importSuccess": @(atomic_load(&sMxPriorNSEStats[25]) + atomic_load(&sMxNSEStats[25])),
            @"localMessagesRendered": @(atomic_load(&sMxPriorNSEStats[26]) + atomic_load(&sMxNSEStats[26])),
            @"localMessagesRenderFailed": @(atomic_load(&sMxPriorNSEStats[27]) + atomic_load(&sMxNSEStats[27])),
            @"lastImportFailureReason": ({
                NSString *v = nil;
                @synchronized(sMxMetaLock) { v = [sMxLastImportFailureReason copy]; }
                v ?: @"none";
            }),
        },
        @"modules": modCopy ?: @{},
    };
}

NSArray<NSDictionary<NSString *, id> *> *MxDebugLogRecentEntries(void) {
    mxEnsureMetaState();
    @synchronized(sMxMetaLock) {
        return [sMxRing copy];
    }
}

static NSString *mxExportLogsFiltered(BOOL allSessions, NSUInteger *outDiskLines, NSUInteger *outWarnLines, NSUInteger *outErrLines) {
    mxEnsureMetaState();
    NSString *activeSid = nil;
    @synchronized(sMxMetaLock) {
        activeSid = [sMxSessionId copy];
    }
    NSString *sidMarker = (!allSessions && activeSid.length == 8)
        ? [NSString stringWithFormat:@"[sid=%@]", activeSid]
        : nil;

    __block NSMutableString *rawAll = [NSMutableString string];
    dispatch_sync(mxDebugLogQueue(), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSInteger i = (NSInteger)kMxMaxSegmentCount - 1; i >= 0; i--) {
            NSString *path = mxSegmentPath((NSUInteger)i);
            if (![fm fileExistsAtPath:path]) continue;
            NSString *chunk = [NSString stringWithContentsOfFile:path
                                                        encoding:NSUTF8StringEncoding
                                                           error:nil];
            if (chunk.length > 0) [rawAll appendString:chunk];
        }
    });
    if (rawAll.length == 0) {
        for (NSDictionary *entry in MxDebugLogRecentEntries()) {
            [rawAll appendFormat:@"%@\n", entry[@"line"]];
        }
    }

    NSMutableString *out = [NSMutableString string];
    NSUInteger lineCount = 0, warnCount = 0, errCount = 0;
    for (NSString *ln in [rawAll componentsSeparatedByString:@"\n"]) {
        if (ln.length == 0) continue;
        if (!allSessions) {
            if (!sidMarker || ![ln containsString:sidMarker]) continue;
        }
        lineCount++;
        if ([ln containsString:@"] [WARN] ["]) warnCount++;
        else if ([ln containsString:@"] [ERROR] ["]) errCount++;
        [out appendString:ln];
        [out appendString:@"\n"];
    }
    if (outDiskLines) *outDiskLines = lineCount;
    if (outWarnLines) *outWarnLines = warnCount;
    if (outErrLines) *outErrLines = errCount;
    return [out copy];
}

NSString *MxDebugLogExportCurrentSessionText(void) {
    return mxExportLogsFiltered(NO, NULL, NULL, NULL);
}

NSString *MxDebugLogExportAllLogsText(void) {
    return mxExportLogsFiltered(YES, NULL, NULL, NULL);
}

NSString *MxDebugLogExportSanitizedText(void) {
    return MxDebugLogExportAllLogsText();
}

NSString *MxDebugLogBuildDiagnosticReport(void) {
    return MxDebugLogBuildDiagnosticReportForScope(NO);
}

NSString *MxDebugLogBuildDiagnosticReportForScope(BOOL allSessions) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary] ?: @{};
    NSString *appName = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"Telegram";
    NSString *appVer = info[@"CFBundleShortVersionString"] ?: @"?";
    NSString *buildVer = info[@"CFBundleVersion"] ?: @"?";
    NSString *iosVer = [[UIDevice currentDevice] systemVersion] ?: @"?";
#if defined(__arm64e__)
    NSString *arch = @"arm64e";
#elif defined(__arm64__) || defined(__aarch64__)
    NSString *arch = @"arm64";
#else
    NSString *arch = @"unknown";
#endif

    if (atomic_load(&sMxLogEnabled)) {
        mxPersistSessionState(YES);
    }
    NSDictionary *stats = MxDebugLogGetStats();
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    int64_t reportNowMs = mxNowMs();
    int64_t startMs = [stats[@"sessionStartMs"] longLongValue];
    int64_t endMs = [stats[@"sessionEndMs"] longLongValue];
    int64_t effectiveEndMs = (endMs > 0 && ![stats[@"enabled"] boolValue]) ? endMs : reportNowMs;
    NSString *sidStr = [stats[@"sessionId"] length] ? stats[@"sessionId"] : @"none";
    NSString *commitStr = [stats[@"buildCommit"] length] ? stats[@"buildCommit"] : @MX_BUILD_COMMIT;
    NSUInteger diskLines = 0, warnLines = 0, errLines = 0;
    NSString *logText = mxExportLogsFiltered(allSessions, &diskLines, &warnLines, &errLines);
    int64_t eventsInSession = [stats[@"totalEvents"] longLongValue];

    NSMutableString *r = [NSMutableString string];
    [r appendString:@"=== MxGram Diagnostic Report ===\n"];
    [r appendFormat:@"MxGram: %s (commit %s)\n", MX_BUILD_VERSION, MX_BUILD_COMMIT];
    [r appendFormat:@"Client: %@ %@ (%@)\n", appName, appVer, buildVer];
    [r appendFormat:@"iOS: %@ | Arch: %@\n", iosVer, arch];
    [r appendFormat:@"Session: enabled=%d level=%@ mask=0x%04x\n",
     [stats[@"enabled"] boolValue],
     MxDebugLogLevelName([stats[@"level"] intValue]),
     [stats[@"categoryMask"] unsignedIntValue]];
    [r appendFormat:@"Session ID: %@\n", sidStr];
    [r appendFormat:@"Build Commit: %@\n", commitStr];
    [r appendFormat:@"Export Scope: %@\n", allSessions ? @"all_logs" : @"current_session"];
    [r appendFormat:@"Session Start: %@\n", mxFormatTimestampMsStandalone(startMs)];
    [r appendFormat:@"Session End: %@\n", (endMs > 0 && ![stats[@"enabled"] boolValue]) ? mxFormatTimestampMsStandalone(endMs) : @"active"];
    [r appendFormat:@"ReportGenerated: %@\n", mxFormatTimestampMsStandalone(reportNowMs)];
    if (startMs > 0 && effectiveEndMs >= startMs) {
        int64_t durSec = (effectiveEndMs - startMs) / 1000LL;
        [r appendFormat:@"Session Duration: %lldm %llds\n", durSec / 60LL, durSec % 60LL];
    } else {
        [r appendString:@"Session Duration: n/a\n"];
    }
    [r appendFormat:@"App Restarts: %lld\n", [stats[@"sessionRestarts"] longLongValue]];
    [r appendFormat:@"Events In Session: %lld\n", eventsInSession];
    [r appendFormat:@"Events Available On Disk: %lu\n", (unsigned long)diskLines];
    if (!allSessions && eventsInSession > (int64_t)diskLines && sidStr.length == 8) {
        [r appendFormat:@"RotationNotice: %lld earlier session event(s) evicted by log rotation (5 MB cap)\n",
         eventsInSession - (int64_t)diskLines];
    }
    [r appendFormat:@"Stats (session total): events=%lld dropped=%lld suppressed=%lld disk=%llu/%lluB ring=%luB\n",
     eventsInSession,
     [stats[@"droppedOverflow"] longLongValue],
     [stats[@"suppressedSpam"] longLongValue],
     [stats[@"diskBytes"] unsignedLongLongValue],
     [stats[@"maxBytes"] unsignedLongLongValue],
     (unsigned long)[stats[@"ringBytes"] unsignedIntegerValue]];
    [r appendFormat:@"Stats (current process): events=%lld dropped=%lld suppressed=%lld\n",
     [stats[@"currentEvents"] longLongValue],
     [stats[@"currentDropped"] longLongValue],
     [stats[@"currentSuppressed"] longLongValue]];
    [r appendFormat:@"Stats (prior processes): events=%lld dropped=%lld suppressed=%lld\n",
     [stats[@"priorEvents"] longLongValue],
     [stats[@"priorDropped"] longLongValue],
     [stats[@"priorSuppressed"] longLongValue]];

    int64_t lastErrMs = [stats[@"lastErrorMs"] longLongValue];
    if (lastErrMs > 0) {
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
        [r appendFormat:@"LastError: %@\n",
         [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:(double)lastErrMs / 1000.0]]];
    } else {
        [r appendString:@"LastError: none\n"];
    }

    // Module initialization states (no user paths/identifiers).
    [r appendString:@"\n--- Modules ---\n"];
    NSDictionary *mods = stats[@"modules"];
    for (NSString *k in [[mods allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        NSDictionary *m = mods[k];
        [r appendFormat:@"%@: %@ (%@)\n", k, [m[@"ok"] boolValue] ? @"OK" : @"FAIL", m[@"detail"] ?: @""];
    }

    // Non-personal toggle summary (NO coords, NO device name, NO exceptions list, NO language/user ID).
    [r appendString:@"\n--- Toggles (sanitized) ---\n"];
    NSArray<NSString *> *boolKeys = @[
        kGhostModeEnabled, kDisableOnlineStatus, kDisableTypingStatus,
        kDisableMessageReadReceipt, kDisableStoriesReadReceipt,
        kReadOnReply, kKeepVoiceUnplayed, kAntiRevoke, kAntiRevokePrivate,
        kAntiRevokeGroups, kAntiRevokeChannels, kAntiEdit, kAntiAutoDelete,
        kAntiSelfDestruct, kHideDisappearingLabel, kDisableForwardRestriction,
        kForwardDropAuthor, kDisableScreenshotNotification, kDeleteBanner,
        kBackgroundNotificationCache,
        kDisableAllAds, kShowSensitiveContent, kShowBlockedChats, kHideStories,
        kShowPeerInfo, kProfileChangesLog, kVideoToVoice, kSendAsVoice,
        kConfirmCalls, kCustomStarsEnabled, FILE_PICKER_FIX_KEY,
        FAKE_LOCATION_ENABLED_KEY, kFakeDeviceEnabled, kMonochromeIcons, kHideMxBadge
    ];
    for (NSString *k in boolKeys) {
        BOOL isScopeDefaultTrue = [k isEqualToString:kAntiRevokePrivate] ||
                                  [k isEqualToString:kAntiRevokeGroups] ||
                                  [k isEqualToString:kAntiRevokeChannels];
        if (isScopeDefaultTrue && [d objectForKey:k] == nil) {
            [r appendFormat:@"%@=1 (effective default)\n", k];
        } else {
            [r appendFormat:@"%@=%d\n", k, [d boolForKey:k] ? 1 : 0];
        }
    }
    [r appendFormat:@"%@=%ld\n", kDownloadSpeedBoost, (long)[d integerForKey:kDownloadSpeedBoost]];
    BOOL hasCoords = ([d objectForKey:FAKE_LATITUDE_KEY] != nil && [d objectForKey:FAKE_LONGITUDE_KEY] != nil);
    [r appendFormat:@"fakeLocationHasSavedCoords=%d\n", hasCoords ? 1 : 0];

    [r appendString:@"\n--- Errors By Category (session total | current | prior) ---\n"];
    NSDictionary *errs = stats[@"errorsByCategory"];
    NSDictionary *curErrs = stats[@"currentErrorsByCategory"];
    NSDictionary *priErrs = stats[@"priorErrorsByCategory"];
    if (errs.count == 0) {
        [r appendString:@"none\n"];
    } else {
        for (NSString *k in [[errs allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            [r appendFormat:@"%@: %@ (cur=%@ prior=%@)\n", k, errs[k], curErrs[k] ?: @0, priErrs[k] ?: @0];
        }
    }

    [r appendString:@"\n--- Warnings By Category (session total | current | prior) ---\n"];
    NSDictionary *warns = stats[@"warningsByCategory"];
    NSDictionary *curWarns = stats[@"currentWarningsByCategory"];
    NSDictionary *priWarns = stats[@"priorWarningsByCategory"];
    if (warns.count == 0) {
        [r appendString:@"none\n"];
    } else {
        for (NSString *k in [[warns allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            [r appendFormat:@"%@: %@ (cur=%@ prior=%@)\n", k, warns[k], curWarns[k] ?: @0, priWarns[k] ?: @0];
        }
    }

    [r appendString:@"\n--- Suppressed By Category (session total | current | prior) ---\n"];
    NSDictionary *sups = stats[@"suppressedByCategory"];
    NSDictionary *curSups = stats[@"currentSuppressedByCategory"];
    NSDictionary *priSups = stats[@"priorSuppressedByCategory"];
    if (sups.count == 0) {
        [r appendString:@"none\n"];
    } else {
        for (NSString *k in [[sups allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            [r appendFormat:@"%@: %@ (cur=%@ prior=%@)\n", k, sups[k], curSups[k] ?: @0, priSups[k] ?: @0];
        }
    }

    [r appendString:@"\n--- TL Parser Statistics ---\n"];
    NSDictionary *tl = stats[@"tlStats"];
    int64_t attempts = [tl[@"attempts"] longLongValue];
    int64_t parsedOK = [tl[@"parsedOK"] longLongValue];
    int64_t transportSkipped = [tl[@"transportSkipped"] longLongValue];
    int64_t unsupportedSkipped = [tl[@"unsupportedSkipped"] longLongValue];
    int64_t unknownCtors = [tl[@"unknownCtors"] longLongValue];
    int64_t actualFailures = [tl[@"actualParseFailures"] longLongValue];
    int64_t malformed = [tl[@"malformed"] longLongValue];
    int64_t unexpected = [tl[@"unexpected"] longLongValue];
    int64_t relevantDenom = parsedOK + unknownCtors + actualFailures + malformed + unexpected;
    [r appendFormat:@"BundledAPILayer: %@\n", tl[@"bundledApiLayer"] ?: @"unknown"];
    [r appendFormat:@"Total Objects: %lld\n", attempts];
    [r appendFormat:@"Parse Attempts: %lld\n", attempts];
    [r appendFormat:@"Parsed Successfully: %lld\n", parsedOK];
    [r appendFormat:@"Expected Transport Skips: %lld\n", transportSkipped];
    [r appendFormat:@"Known Unsupported Objects: %lld\n", unsupportedSkipped];
    [r appendFormat:@"Unknown Constructors: %lld\n", unknownCtors];
    [r appendFormat:@"Actual Parse Failures: %lld\n", actualFailures];
    [r appendFormat:@"Malformed Objects: %lld\n", malformed];
    [r appendFormat:@"Unexpected Failures: %lld\n", unexpected];
    if (relevantDenom > 0) {
        double relPct = (100.0 * (double)parsedOK) / (double)relevantDenom;
        [r appendFormat:@"Relevant Parse Success Rate: %.1f%% (%lld/%lld)\n", relPct, parsedOK, relevantDenom];
    } else {
        [r appendString:@"Relevant Parse Success Rate: n/a (0/0)\n"];
    }
    if (attempts > 0) {
        int64_t handled = parsedOK + transportSkipped + unsupportedSkipped;
        double handledPct = (100.0 * (double)handled) / (double)attempts;
        [r appendFormat:@"Overall Handled Rate: %.1f%% (%lld/%lld)\n", handledPct, handled, attempts];
    } else {
        [r appendString:@"Overall Handled Rate: n/a (0/0)\n"];
    }

    NSDictionary *classified = tl[@"classified"];
    NSMutableArray<NSDictionary *> *unknownList = [NSMutableArray array];
    for (NSString *ck in classified) {
        NSDictionary *item = classified[ck];
        if ([item[@"outcome"] intValue] == MxTLOutcomeUnknownCtor) {
            [unknownList addObject:item];
        }
    }
    [unknownList sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        unsigned long long ca = [a[@"count"] unsignedLongLongValue];
        unsigned long long cb = [b[@"count"] unsignedLongLongValue];
        if (ca != cb) return (cb > ca) ? NSOrderedDescending : NSOrderedAscending;
        return [(a[@"ctor"] ?: @"") compare:(b[@"ctor"] ?: @"")];
    }];
    if (unknownList.count > 0) {
        [r appendString:@"Top-10 Unknown Constructors:\n"];
        NSUInteger limit = MIN(unknownList.count, (NSUInteger)10);
        for (NSUInteger i = 0; i < limit; i++) {
            NSDictionary *item = unknownList[i];
            [r appendFormat:@"  %lu. %@ | count=%@ | source=%@\n",
             (unsigned long)(i + 1),
             item[@"ctor"] ?: @"0x00000000",
             item[@"count"] ?: @0,
             item[@"source"] ?: @"unknown"];
        }
    } else {
        [r appendString:@"Top-10 Unknown Constructors: none\n"];
    }

    if (classified.count > 0) {
        [r appendString:@"ClassifiedConstructors:\n"];
        NSArray<NSString *> *sortedKeys = [[classified allKeys] sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *ck in sortedKeys) {
            NSDictionary *item = classified[ck];
            [r appendFormat:@"  %@ | %@ | %@ | source=%@ | count=%@\n",
             item[@"ctor"] ?: @"0x00000000",
             item[@"type"] ?: @"unknown",
             item[@"reason"] ?: @"parse_failed",
             item[@"source"] ?: @"unknown",
             item[@"count"] ?: @0];
        }
    } else {
        [r appendString:@"ClassifiedConstructors: none\n"];
    }

    [r appendString:@"\n--- NSE Statistics ---\n"];
    NSDictionary *nse = stats[@"nseStats"];
    [r appendFormat:@"NotificationsReceived: %lld\n", [nse[@"notificationsReceived"] longLongValue]];
    [r appendFormat:@"CacheWritesCompleted: %lld\n", [nse[@"cacheWritesCompleted"] longLongValue]];
    [r appendFormat:@"CacheEntriesImported: %lld\n", [nse[@"cacheEntriesImported"] longLongValue]];
    [r appendFormat:@"ImportDeferred: %lld\n", [nse[@"importDeferred"] longLongValue]];
    [r appendFormat:@"ImportRetries: %lld\n", [nse[@"importRetries"] longLongValue]];
    [r appendFormat:@"AccountNamespaceMismatches: %lld\n", [nse[@"namespaceMismatches"] longLongValue]];
    [r appendFormat:@"AccountMismatches: %lld\n", [nse[@"accountMismatches"] longLongValue]];
    [r appendFormat:@"OwnAccountUnavailable: %lld\n", [nse[@"ownAccountUnavailable"] longLongValue]];
    [r appendFormat:@"DuplicatesSkipped: %lld\n", [nse[@"duplicatesSkipped"] longLongValue]];
    [r appendFormat:@"ExpiredDropped: %lld\n", [nse[@"expiredDropped"] longLongValue]];
    [r appendFormat:@"RejectedEntries: %lld\n", [nse[@"rejectedEntries"] longLongValue]];
    [r appendFormat:@"LateReconciliations: %lld\n", [nse[@"lateReconciliations"] longLongValue]];
    [r appendFormat:@"AccountContextReceived: %lld\n", [nse[@"accountContextReceived"] longLongValue]];
    [r appendFormat:@"AccountObjectResolved: %lld\n", [nse[@"accountObjectResolved"] longLongValue]];
    [r appendFormat:@"AccountRecordIdResolved: %lld\n", [nse[@"accountRecordIdResolved"] longLongValue]];
    [r appendFormat:@"AccountUserIdResolved: %lld\n", [nse[@"accountUserIdResolved"] longLongValue]];
    [r appendFormat:@"MappingsAvailable: %lld\n", [nse[@"mappingsAvailable"] longLongValue]];
    [r appendFormat:@"MappingsCreated: %lld\n", [nse[@"mappingsCreated"] longLongValue]];
    [r appendFormat:@"MappingsRestored: %lld\n", [nse[@"mappingsRestored"] longLongValue]];
    [r appendFormat:@"MappingsUpdated: %lld\n", [nse[@"mappingsUpdated"] longLongValue]];
    [r appendFormat:@"MappingLookupSuccess: %lld\n", [nse[@"mappingLookupSuccess"] longLongValue]];
    [r appendFormat:@"MappingLookupFailure: %lld\n", [nse[@"mappingLookupFailure"] longLongValue]];
    [r appendFormat:@"PendingCacheEntries: %lld\n", [nse[@"pendingCacheEntries"] longLongValue]];
    [r appendFormat:@"UniqueDeferredEntries: %lld\n", [nse[@"uniqueDeferredEntries"] longLongValue]];
    [r appendFormat:@"ImportAttempts: %lld\n", [nse[@"importAttempts"] longLongValue]];
    [r appendFormat:@"ImportSuccess: %lld\n", [nse[@"importSuccess"] longLongValue]];
    [r appendFormat:@"ImportedEntries: %lld\n", [nse[@"cacheEntriesImported"] longLongValue]];
    [r appendFormat:@"ReconciledMessages: %lld\n", [nse[@"lateReconciliations"] longLongValue]];
    [r appendFormat:@"LocalMessagesRendered: %lld\n", [nse[@"localMessagesRendered"] longLongValue]];
    [r appendFormat:@"LocalMessagesRenderFailed: %lld\n", [nse[@"localMessagesRenderFailed"] longLongValue]];
    [r appendFormat:@"LastImportFailureReason: %@\n", nse[@"lastImportFailureReason"] ?: @"none"];

    [r appendString:@"\n--- Chat UI Statistics ---\n"];
    [r appendFormat:@"ControllersAttached: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[0]) + atomic_load(&sMxChatUIStats[0]))];
    [r appendFormat:@"ControllersVisible: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[1]) + atomic_load(&sMxChatUIStats[1]))];
    [r appendFormat:@"RefreshRequests: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[2]) + atomic_load(&sMxChatUIStats[2]))];
    [r appendFormat:@"PeerResolutionSuccess: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[3]) + atomic_load(&sMxChatUIStats[3]))];
    [r appendFormat:@"PeerResolutionFailures: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[4]) + atomic_load(&sMxChatUIStats[4]))];
    [r appendFormat:@"AccountResolutionFailures: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[5]) + atomic_load(&sMxChatUIStats[5]))];
    [r appendFormat:@"DeletedEntriesFound: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[6]) + atomic_load(&sMxChatUIStats[6]))];
    [r appendFormat:@"NativeMessagesFound: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[7]) + atomic_load(&sMxChatUIStats[7]))];
    [r appendFormat:@"NativeMessagesMissing: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[8]) + atomic_load(&sMxChatUIStats[8]))];
    [r appendFormat:@"LocalEntriesPrepared: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[9]) + atomic_load(&sMxChatUIStats[9]))];
    [r appendFormat:@"LocalEntriesInserted: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[10]) + atomic_load(&sMxChatUIStats[10]))];
    [r appendFormat:@"LocalEntriesRendered: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[11]) + atomic_load(&sMxChatUIStats[11]))];
    [r appendFormat:@"LocalEntriesVisible: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[12]) + atomic_load(&sMxChatUIStats[12]))];
    [r appendFormat:@"RenderFailures: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[13]) + atomic_load(&sMxChatUIStats[13]))];
    [r appendFormat:@"DuplicatesPrevented: %lld\n", (long long)(atomic_load(&sMxPriorChatUIStats[14]) + atomic_load(&sMxChatUIStats[14]))];
    NSString *lastRenderFail = nil;
    @synchronized(sMxMetaLock) { lastRenderFail = [sMxLastRenderFailureReason copy]; }
    [r appendFormat:@"LastRenderFailureReason: %@\n", lastRenderFail ?: @"none"];

    [r appendString:@"\n--- Account Isolation Statistics ---\n"];
    [r appendFormat:@"AccountsRecognized: %lld\n", (long long)(atomic_load(&sMxPriorAccountStats[0]) + atomic_load(&sMxAccountStats[0]))];
    [r appendFormat:@"AccountSwitches: %lld\n", (long long)(atomic_load(&sMxPriorAccountStats[1]) + atomic_load(&sMxAccountStats[1]))];
    [r appendFormat:@"ScopedDeletedEntries: %lld\n", (long long)(atomic_load(&sMxAccountStats[2]))];
    [r appendFormat:@"ScopedEditedEntries: %lld\n", (long long)(atomic_load(&sMxAccountStats[3]))];
    [r appendFormat:@"LegacyUnscopedEntries: %lld\n", (long long)(atomic_load(&sMxAccountStats[4]))];
    [r appendFormat:@"CrossAccountEntriesExcluded: %lld\n", (long long)(atomic_load(&sMxPriorAccountStats[5]) + atomic_load(&sMxAccountStats[5]))];
    [r appendFormat:@"ScopedClearOperations: %lld\n", (long long)(atomic_load(&sMxPriorAccountStats[6]) + atomic_load(&sMxAccountStats[6]))];
    [r appendFormat:@"AccountRefreshFailures: %lld\n", (long long)(atomic_load(&sMxPriorAccountStats[7]) + atomic_load(&sMxAccountStats[7]))];

    NSString *protMode = nil;
    @synchronized(sMxMetaLock) { protMode = [sMxProtectionModeStr copy]; }
    [r appendString:@"\n--- Account Protection Statistics ---\n"];
    [r appendFormat:@"ProtectionMode: %@\n", protMode ?: @"all"];
    [r appendFormat:@"KnownAccountsCount: %lld\n", (long long)(atomic_load(&sMxProtectionStats[0]))];
    [r appendFormat:@"EnabledAntiDeleteAccounts: %lld\n", (long long)(atomic_load(&sMxProtectionStats[1]))];
    [r appendFormat:@"EnabledAntiEditAccounts: %lld\n", (long long)(atomic_load(&sMxProtectionStats[2]))];
    [r appendFormat:@"ProtectionChecks: %lld\n", (long long)(atomic_load(&sMxPriorProtectionStats[3]) + atomic_load(&sMxProtectionStats[3]))];
    [r appendFormat:@"AllowedDeleteEvents: %lld\n", (long long)(atomic_load(&sMxPriorProtectionStats[4]) + atomic_load(&sMxProtectionStats[4]))];
    [r appendFormat:@"AllowedEditEvents: %lld\n", (long long)(atomic_load(&sMxPriorProtectionStats[5]) + atomic_load(&sMxProtectionStats[5]))];
    [r appendFormat:@"SkippedDisabledAccount: %lld\n", (long long)(atomic_load(&sMxPriorProtectionStats[6]) + atomic_load(&sMxProtectionStats[6]))];
    [r appendFormat:@"SkippedUnknownAccount: %lld\n", (long long)(atomic_load(&sMxPriorProtectionStats[7]) + atomic_load(&sMxProtectionStats[7]))];
    [r appendFormat:@"NSEProtectionChecks: %lld\n", (long long)(atomic_load(&sMxPriorProtectionStats[8]) + atomic_load(&sMxProtectionStats[8]))];
    [r appendFormat:@"NSESkippedDisabledAccount: %lld\n", (long long)(atomic_load(&sMxPriorProtectionStats[9]) + atomic_load(&sMxProtectionStats[9]))];
    [r appendFormat:@"AccountContextInvalidations: %lld\n", (long long)(atomic_load(&sMxPriorProtectionStats[10]) + atomic_load(&sMxProtectionStats[10]))];
    [r appendFormat:@"SettingsCacheReloads: %lld\n", (long long)(atomic_load(&sMxPriorProtectionStats[11]) + atomic_load(&sMxProtectionStats[11]))];

    [r appendString:@"\n--- Recent Events (anonymized) ---\n"];
    if (logText.length > 0) {
        [r appendFormat:@"[DiskLogSummary: lines=%lu warn=%lu error=%lu]\n",
         (unsigned long)diskLines, (unsigned long)warnLines, (unsigned long)errLines];
        if (logText.length > 100000) {
            logText = [logText substringFromIndex:logText.length - 100000];
        }
        [r appendString:logText];
    } else {
        [r appendString:@"(no events recorded for selected scope)\n"];
    }
    return [r copy];
}

// MARK: - Legacy shims (NO unconditional writes, NO free-form text capture)

void customLog(NSString *format, ...) {
    (void)format;
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;
    if (!MxDebugLogShouldLog(MxLogLevelDebug, MxLogCatCore)) return;
    MxDebugLogEvent(MxLogLevelDebug, MxLogCatCore, "legacy_call", "unstructured_suppressed", NULL, -1.0, INT64_MIN, NULL);
}

void customLog2(NSString *format, ...) {
    (void)format;
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;
    if (!MxDebugLogShouldLog(MxLogLevelDebug, MxLogCatCore)) return;
    MxDebugLogEvent(MxLogLevelDebug, MxLogCatCore, "legacy_call", "unstructured_suppressed", NULL, -1.0, INT64_MIN, NULL);
}

NSData *decompressGzip(const void *input, size_t inputLen) {
    if (!input || inputLen < 2 || inputLen > UINT_MAX) return nil;
    static const NSUInteger kMaxDecompressedBytes = 64 * 1024 * 1024;

    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    strm.next_in  = (Bytef *)input;
    strm.avail_in = (uInt)inputLen;

    if (inflateInit2(&strm, 47) != Z_OK) return nil;

    NSUInteger initialCap = inputLen <= (kMaxDecompressedBytes / 4) ? inputLen * 4 : kMaxDecompressedBytes;
    NSMutableData *result = [NSMutableData dataWithCapacity:initialCap];
    uint8_t buf[65536];
    int ret = Z_OK;
    BOOL ok = NO;
    do {
        uInt prevIn = strm.avail_in;
        strm.next_out  = buf;
        strm.avail_out = sizeof(buf);
        ret = inflate(&strm, Z_NO_FLUSH);
        if (ret < 0 && ret != Z_BUF_ERROR) break;
        NSUInteger produced = sizeof(buf) - strm.avail_out;
        if (produced > 0) {
            if (result.length > kMaxDecompressedBytes - produced) break;
            [result appendBytes:buf length:produced];
        }
        if (ret == Z_STREAM_END) {
            ok = YES;
            break;
        }
        if (ret == Z_BUF_ERROR && produced == 0 && strm.avail_in == prevIn) {
            break;
        }
        if (produced == 0 && strm.avail_in == prevIn) {
            break;
        }
    } while (strm.avail_in > 0);

    inflateEnd(&strm);
    return (ok && result.length > 0) ? result : nil;
}

// MARK: - Test Recorder ("Записать тест")
// Privacy-safe, session-scoped, bounded off-main buffer, zero background timers.

static NSString *const kMxTestRecActiveKey       = @"MxTestRecActive";
static NSString *const kMxTestRecCompletedKey    = @"MxTestRecCompleted";
static NSString *const kMxTestRecSessionIdKey    = @"MxTestRecSessionId";
static NSString *const kMxTestRecScenarioKey     = @"MxTestRecScenario";
static NSString *const kMxTestRecStartedAtKey    = @"MxTestRecStartedAt";
static NSString *const kMxTestRecExpiresAtKey    = @"MxTestRecExpiresAt";
static NSString *const kMxTestRecFinishedAtKey   = @"MxTestRecFinishedAt";
static NSString *const kMxTestRecRestartsKey     = @"MxTestRecRestarts";
static NSString *const kMxTestRecPrevEnabledKey  = @"MxTestRecPrevEnabled";
static NSString *const kMxTestRecPrevLevelKey    = @"MxTestRecPrevLevel";
static NSString *const kMxTestRecPrevMaskKey     = @"MxTestRecPrevMask";
static NSString *const kMxTestRecPrevDurationKey = @"MxTestRecPrevDuration";
static NSString *const kMxTestRecPrevHasKey      = @"MxTestRecPrevHas";
static NSString *const kMxTestRecSaltKey         = @"MxTestRecSalt";
static NSString *const kMxTestRecRolesKey        = @"MxTestRecRoles";
static NSString *const kMxTestRecAliasKey        = @"MxTestRecAlias";

static const NSUInteger kMxTestRecMaxEvents = 1024;
static atomic_bool sMxTestRecActive = false;
static dispatch_queue_t sMxTestRecQueue = nil;
static NSMutableArray<NSDictionary<NSString *, id> *> *sMxTestRecEvents = nil;
static NSString *sMxTestRecLoadedSessionId = nil;
static atomic_int_fast64_t sMxTestRecEventCount = 0;

// Last incoming message metadata is kept in memory only (never persisted or logged)
// so Start can bind message A when the scenario starts while A is still on screen.
static NSObject *sMxTestRecRolesLock = nil;
static int64_t sMxTestRecLastIncomingAccount = 0;
static int64_t sMxTestRecLastIncomingPeer = 0;
static int32_t sMxTestRecLastIncomingMsgId = 0;
static NSTimeInterval sMxTestRecLastIncomingAt = 0;

static void mxTestRecEnsureQueue(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sMxTestRecQueue = dispatch_queue_create("com.mx.testrecorder", DISPATCH_QUEUE_SERIAL);
        sMxTestRecEvents = [NSMutableArray array];
        sMxTestRecRolesLock = [NSObject new];
    });
}

static NSString *mxTestRecDir(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *base = paths.firstObject ?: NSTemporaryDirectory();
    NSString *dir = [base stringByAppendingPathComponent:@"MxTestRecorder"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *mxTestRecFilePathForSession(NSString *sessionId) {
    if (!sessionId.length) return nil;
    return [mxTestRecDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"session_%@.json", sessionId]];
}

static NSSet<NSString *> *mxTestRecAllowedFieldKeys(void) {
    static NSSet<NSString *> *allowed = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSSet setWithArray:@[
            @"setting", @"before", @"after", @"mode", @"switches",
            @"cellW", @"cellH", @"accW", @"accH", @"swW", @"swH", @"overflow",
            @"entry", @"iosStyle", @"source", @"beforeStyle", @"afterStyle",
            @"applied", @"estimated", @"expected", @"actual",
            @"reason", @"owner", @"journal", @"requested", @"attached",
            @"windowVisible", @"stageDetail", @"available",
            @"role", @"phase", @"container", @"didParse", @"modified",
            @"path", @"hook", @"tl", @"policy", @"hookOut", @"packet",
            @"delivery", @"hasText", @"status", @"deferred",
            @"reconciled", @"preview", @"cached", @"node", @"marker",
            @"present", @"loc_key", @"msg_id", @"account_id", @"peer_id",
            @"messages", @"payload", @"body", @"account_map", @"account_ns",
            @"delete_type", @"ids", @"nse_op", @"postbox", @"count",
            @"decision", @"repeat", @"state", @"chat", @"pending",
        ]];
    });
    return allowed;
}

static id mxTestRecSanitizeValue(id val) {
    if ([val isKindOfClass:[NSNumber class]]) return val;
    if (![val isKindOfClass:[NSString class]]) return nil;
    NSString *s = (NSString *)val;
    // Allow only short technical tokens (letters, digits, _, -, ., :, /).
    if (s.length == 0 || s.length > 48) return nil;
    static NSCharacterSet *forbidden = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableCharacterSet *ok = [NSMutableCharacterSet alphanumericCharacterSet];
        [ok addCharactersInString:@"_-.:/"];
        forbidden = [ok invertedSet];
    });
    if ([s rangeOfCharacterFromSet:forbidden].location != NSNotFound) {
        return nil;
    }
    return s;
}

static void mxTestRecLoadSessionLocked(NSString *sessionId) {
    if (!sessionId.length) {
        [sMxTestRecEvents removeAllObjects];
        sMxTestRecLoadedSessionId = nil;
        atomic_store(&sMxTestRecEventCount, 0);
        return;
    }
    if ([sMxTestRecLoadedSessionId isEqualToString:sessionId]) return;
    [sMxTestRecEvents removeAllObjects];
    NSString *path = mxTestRecFilePathForSession(sessionId);
    NSData *data = path ? [NSData dataWithContentsOfFile:path] : nil;
    if (data.length > 0) {
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([parsed isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)parsed) {
                if ([item isKindOfClass:[NSDictionary class]]) {
                    [sMxTestRecEvents addObject:item];
                }
            }
        }
    }
    sMxTestRecLoadedSessionId = [sessionId copy];
    atomic_store(&sMxTestRecEventCount, (int64_t)sMxTestRecEvents.count);
}

static void mxTestRecPersistLocked(NSString *sessionId) {
    NSString *path = mxTestRecFilePathForSession(sessionId);
    if (!path) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:sMxTestRecEvents options:0 error:nil];
    if (data) {
        [data writeToFile:path options:NSDataWritingAtomic error:nil];
    }
}

static void mxTestRecRestorePreviousLoggerSettings(NSUserDefaults *d) {
    if (![d boolForKey:kMxTestRecPrevHasKey]) return;
    BOOL prevEn = [d boolForKey:kMxTestRecPrevEnabledKey];
    int32_t prevLvl = (int32_t)[d integerForKey:kMxTestRecPrevLevelKey];
    uint32_t prevMask = (uint32_t)[[d objectForKey:kMxTestRecPrevMaskKey] unsignedIntValue];
    NSInteger prevDur = [d integerForKey:kMxTestRecPrevDurationKey];
    MxDebugLogSetLevel(prevLvl);
    MxDebugLogSetCategoryMask(prevMask);
    MxDebugLogSetEnabled(prevEn, prevDur > 0 ? prevDur : 15);
    [d removeObjectForKey:kMxTestRecPrevHasKey];
    [d removeObjectForKey:kMxTestRecPrevEnabledKey];
    [d removeObjectForKey:kMxTestRecPrevLevelKey];
    [d removeObjectForKey:kMxTestRecPrevMaskKey];
    [d removeObjectForKey:kMxTestRecPrevDurationKey];
}

static void mxTestRecCheckExpiry(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d boolForKey:kMxTestRecActiveKey]) {
        atomic_store(&sMxTestRecActive, false);
        return;
    }
    NSTimeInterval exp = [d doubleForKey:kMxTestRecExpiresAtKey];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (exp > 0 && now >= exp) {
        atomic_store(&sMxTestRecActive, false);
        [d setBool:NO forKey:kMxTestRecActiveKey];
        [d setBool:YES forKey:kMxTestRecCompletedKey];
        [d setDouble:exp forKey:kMxTestRecFinishedAtKey];
        mxTestRecRestorePreviousLoggerSettings(d);
    } else {
        atomic_store(&sMxTestRecActive, true);
    }
}

NSString *MxTestRecorderScenarioName(MxTestScenario scenario) {
    BOOL isRu = NO;
    NSString *lang = [[NSUserDefaults standardUserDefaults] stringForKey:@"MxLanguage"];
    if (!lang.length) lang = [NSLocale preferredLanguages].firstObject ?: @"en";
    isRu = [[lang lowercaseString] hasPrefix:@"ru"];
    switch (scenario) {
    case MxTestScenarioTheme:  return isRu ? @"Тема" : @"Theme";
    case MxTestScenarioBanner: return isRu ? @"Баннер" : @"Banner";
    case MxTestScenarioColdDelete: return isRu ? @"Закрытое приложение A/B" : @"Closed app A/B";
    default:                   return isRu ? @"Переключатели" : @"Switches";
    }
}

MxTestScenario MxTestRecorderGetScenario(void) {
    NSInteger v = [[NSUserDefaults standardUserDefaults] integerForKey:kMxTestRecScenarioKey];
    if (v < 0 || v > 3) return MxTestScenarioSwitches;
    return (MxTestScenario)v;
}

void MxTestRecorderSetScenario(MxTestScenario scenario) {
    if (scenario < 0 || scenario > 3) scenario = MxTestScenarioSwitches;
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)scenario forKey:kMxTestRecScenarioKey];
}

BOOL MxTestRecorderIsActive(void) {
    if (!atomic_load(&sMxTestRecActive)) {
        return NO;
    }
    mxTestRecCheckExpiry();
    return atomic_load(&sMxTestRecActive);
}

void MxTestRecorderOnAppLaunch(void) {
    mxTestRecEnsureQueue();
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d boolForKey:kMxTestRecActiveKey]) {
        atomic_store(&sMxTestRecActive, false);
        return;
    }
    mxTestRecCheckExpiry();
    if ([d boolForKey:kMxTestRecActiveKey]) {
        NSInteger restarts = [d integerForKey:kMxTestRecRestartsKey] + 1;
        [d setInteger:restarts forKey:kMxTestRecRestartsKey];
        NSString *sid = [d stringForKey:kMxTestRecSessionIdKey];
        if (sid.length) {
            dispatch_async(sMxTestRecQueue, ^{
                mxTestRecLoadSessionLocked(sid);
            });
        }
    }
}

NSString *MxTestRecorderNewOpId(void) {
    uint32_t rnd = arc4random();
    return [NSString stringWithFormat:@"op_%04x", (unsigned int)(rnd & 0xFFFF)];
}

static NSString *mxTestRecOpaqueHash(NSString *material) {
    NSData *data = [material dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [NSString stringWithFormat:@"%02x%02x%02x%02x", digest[0], digest[1], digest[2], digest[3]];
}

static NSString *mxTestRecOpaqueOpLocked(NSUserDefaults *d, int64_t accountId, int64_t peerId, int32_t msgId) {
    NSString *salt = [d stringForKey:kMxTestRecSaltKey];
    if (salt.length != 8) {
        uint32_t r = arc4random();
        salt = [NSString stringWithFormat:@"%08x", (unsigned int)r];
        [d setObject:salt forKey:kMxTestRecSaltKey];
    }
    NSString *material = [NSString stringWithFormat:@"%@|%lld|%lld|%d", salt, (long long)accountId, (long long)peerId, (int)msgId];
    return [@"op_" stringByAppendingString:mxTestRecOpaqueHash(material)];
}

NSString *MxTestRecorderRegisterMessage(int64_t accountId, int64_t peerId, int32_t msgId, const char *roleHint) {
    if (accountId < 0 || peerId < 0 || msgId <= 0) return nil;
    if (!MxTestRecorderIsActive()) return nil;
    mxTestRecEnsureQueue();
    @synchronized(sMxTestRecRolesLock) {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        NSString *salt = [d stringForKey:kMxTestRecSaltKey];
        if (salt.length != 8) {
            uint32_t r = arc4random();
            salt = [NSString stringWithFormat:@"%08x", (unsigned int)r];
            [d setObject:salt forKey:kMxTestRecSaltKey];
        }
        NSMutableDictionary<NSString *, NSString *> *aliases = [[d dictionaryForKey:kMxTestRecAliasKey] mutableCopy];
        if (!aliases) aliases = [NSMutableDictionary dictionary];
        NSString *msgAliasKey = mxTestRecOpaqueHash([NSString stringWithFormat:@"%@|msg|%d", salt, (int)msgId]);
        NSString *aliasKey = nil;
        if (peerId != 0) {
            // Accountless alias lets cold-launch events before account confirmation
            // resolve to the same opaque op as events after confirmation.
            aliasKey = mxTestRecOpaqueHash([NSString stringWithFormat:@"%@|alias|%lld|%d", salt, (long long)peerId, (int)msgId]);
        }
        NSString *op = nil;
        if (aliasKey.length) {
            op = aliases[aliasKey];
            if (!op.length) {
                // If only a peerless event was seen earlier, reuse its op.
                op = aliases[msgAliasKey];
            }
        } else {
            // Peerless trace event: only link to an already registered A/B op.
            op = aliases[msgAliasKey];
            if (!op.length) return nil;
        }
        if (!op.length) {
            op = mxTestRecOpaqueOpLocked(d, accountId, peerId, msgId);
            if (aliasKey.length) {
                aliases[aliasKey] = op;
                aliases[msgAliasKey] = op;
                [d setObject:aliases forKey:kMxTestRecAliasKey];
            }
        } else if (aliasKey.length && !aliases[msgAliasKey].length) {
            aliases[msgAliasKey] = op;
            [d setObject:aliases forKey:kMxTestRecAliasKey];
        }
        NSMutableDictionary<NSString *, NSString *> *roles = [[d dictionaryForKey:kMxTestRecRolesKey] mutableCopy];
        if (!roles) roles = [NSMutableDictionary dictionary];
        if (roles[op].length) return op;
        if (!aliasKey.length) return nil;

        NSArray<NSString *> *validRoles = @[@"A", @"B"];
        NSString *chosen = nil;
        if (roleHint && roleHint[0]) {
            NSString *hint = [NSString stringWithUTF8String:roleHint];
            if ([validRoles containsObject:hint] && ![roles.allValues containsObject:hint]) chosen = hint;
        }
        if (!chosen) {
            for (NSString *candidate in validRoles) {
                if (![roles.allValues containsObject:candidate]) { chosen = candidate; break; }
            }
        }
        if (!chosen) return nil;
        roles[op] = chosen;
        [d setObject:roles forKey:kMxTestRecRolesKey];
        return op;
    }
}

void MxTestRecorderNoteIncomingMessage(int64_t accountId, int64_t peerId, int32_t msgId) {
    if (accountId <= 0 || peerId == 0 || msgId <= 0) return;
    mxTestRecEnsureQueue();
    @synchronized(sMxTestRecRolesLock) {
        sMxTestRecLastIncomingAccount = accountId;
        sMxTestRecLastIncomingPeer = peerId;
        sMxTestRecLastIncomingMsgId = msgId;
        sMxTestRecLastIncomingAt = [[NSDate date] timeIntervalSince1970];
    }
    if (MxTestRecorderIsActive() && MxTestRecorderGetScenario() == MxTestScenarioColdDelete) {
        NSString *op = MxTestRecorderRegisterMessage(accountId, peerId, msgId, NULL);
        if (op.length) {
            MxTestRecorderRecordEvent("incoming", "observed", op.UTF8String, @{@"source": @"network"});
        }
    }
}

BOOL MxTestRecorderStart(MxTestScenario scenario, NSInteger durationMinutes) {
    mxTestRecEnsureQueue();
    if (durationMinutes <= 0) durationMinutes = 15;
    if (durationMinutes > 120) durationMinutes = 120;

    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    // Preserve previous logger settings only if not already inside a test.
    if (![d boolForKey:kMxTestRecPrevHasKey]) {
        [d setBool:YES forKey:kMxTestRecPrevHasKey];
        [d setBool:MxDebugLogIsEnabled() forKey:kMxTestRecPrevEnabledKey];
        [d setInteger:MxDebugLogGetLevel() forKey:kMxTestRecPrevLevelKey];
        [d setObject:@(MxDebugLogGetCategoryMask()) forKey:kMxTestRecPrevMaskKey];
        [d setInteger:MxDebugLogGetDurationMinutes() forKey:kMxTestRecPrevDurationKey];
    }

    NSString *sid = [NSString stringWithFormat:@"t%08x", (unsigned int)arc4random()];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSTimeInterval exp = now + (double)(durationMinutes * 60);

    [d setObject:sid forKey:kMxTestRecSessionIdKey];
    [d setInteger:(NSInteger)scenario forKey:kMxTestRecScenarioKey];
    [d setDouble:now forKey:kMxTestRecStartedAtKey];
    [d setDouble:exp forKey:kMxTestRecExpiresAtKey];
    [d removeObjectForKey:kMxTestRecFinishedAtKey];
    [d setInteger:0 forKey:kMxTestRecRestartsKey];
    [d setBool:NO forKey:kMxTestRecCompletedKey];
    [d setBool:YES forKey:kMxTestRecActiveKey];
    uint32_t saltRnd = arc4random();
    [d setObject:[NSString stringWithFormat:@"%08x", (unsigned int)saltRnd] forKey:kMxTestRecSaltKey];
    [d removeObjectForKey:kMxTestRecRolesKey];
    [d removeObjectForKey:kMxTestRecAliasKey];

    atomic_store(&sMxTestRecEventCount, 0);
    atomic_store(&sMxTestRecActive, true);

    MxDebugLogSetLevel(MxLogLevelDebug);
    MxDebugLogSetCategoryMask(MxLogCatAll);
    MxDebugLogSetEnabled(YES, durationMinutes);
    mxSyncSettingsToSharedGroup();

    dispatch_async(sMxTestRecQueue, ^{
        [sMxTestRecEvents removeAllObjects];
        sMxTestRecLoadedSessionId = [sid copy];
        mxTestRecPersistLocked(sid);
    });

    if (scenario == MxTestScenarioColdDelete) {
        int64_t acc = 0, peer = 0;
        int32_t msgId = 0;
        NSTimeInterval seenAt = 0;
        @synchronized(sMxTestRecRolesLock) {
            acc = sMxTestRecLastIncomingAccount;
            peer = sMxTestRecLastIncomingPeer;
            msgId = sMxTestRecLastIncomingMsgId;
            seenAt = sMxTestRecLastIncomingAt;
        }
        if (acc > 0 && peer != 0 && msgId > 0 && seenAt > 0 && (now - seenAt) <= 600.0) {
            NSString *opA = MxTestRecorderRegisterMessage(acc, peer, msgId, "A");
            if (opA.length) {
                MxTestRecorderRecordEvent("trace_armed", "confirmed", opA.UTF8String,
                                          @{@"role": @"A", @"source": @"last_incoming"});
            } else {
                MxTestRecorderRecordEvent("trace_armed", "skipped", NULL,
                                          @{@"role": @"none", @"source": @"last_incoming"});
            }
        } else {
            MxTestRecorderRecordEvent("trace_armed", "skipped", NULL,
                                      @{@"role": @"none", @"source": @"no_last_incoming"});
        }
    }
    return YES;
}

void MxTestRecorderFinish(void) {
    mxTestRecEnsureQueue();
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    BOOL wasActive = [d boolForKey:kMxTestRecActiveKey];
    atomic_store(&sMxTestRecActive, false);
    if (wasActive) {
        [d setBool:NO forKey:kMxTestRecActiveKey];
        [d setBool:YES forKey:kMxTestRecCompletedKey];
        [d setDouble:[[NSDate date] timeIntervalSince1970] forKey:kMxTestRecFinishedAtKey];
    }
    mxTestRecRestorePreviousLoggerSettings(d);
    mxSyncSettingsToSharedGroup();
    NSString *sid = [d stringForKey:kMxTestRecSessionIdKey];
    if (sid.length) {
        dispatch_async(sMxTestRecQueue, ^{
            mxTestRecLoadSessionLocked(sid);
            mxTestRecPersistLocked(sid);
        });
    }
}

NSDictionary<NSString *, id> *MxTestRecorderStatus(void) {
    mxTestRecCheckExpiry();
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    BOOL active = [d boolForKey:kMxTestRecActiveKey];
    BOOL completed = [d boolForKey:kMxTestRecCompletedKey];
    NSString *sid = [d stringForKey:kMxTestRecSessionIdKey] ?: @"";
    NSTimeInterval exp = [d doubleForKey:kMxTestRecExpiresAtKey];
    NSTimeInterval rem = active ? MAX(0.0, exp - [[NSDate date] timeIntervalSince1970]) : 0.0;
    return @{
        @"active": @(active),
        @"completed": @(completed),
        @"sessionId": sid,
        @"scenario": @((NSInteger)MxTestRecorderGetScenario()),
        @"scenarioName": MxTestRecorderScenarioName(MxTestRecorderGetScenario()),
        @"startedAt": @([d doubleForKey:kMxTestRecStartedAtKey]),
        @"expiresAt": @(exp),
        @"finishedAt": @([d doubleForKey:kMxTestRecFinishedAtKey]),
        @"remainingSeconds": @(rem),
        @"restarts": @([d integerForKey:kMxTestRecRestartsKey]),
        @"eventCount": @(atomic_load(&sMxTestRecEventCount)),
    };
}

void MxTestRecorderRecordEvent(const char *stage,
                               const char *result,
                               const char *opId,
                               NSDictionary<NSString *, id> *fields) {
    if (!atomic_load(&sMxTestRecActive)) return;
    mxTestRecCheckExpiry();
    if (!atomic_load(&sMxTestRecActive)) return;
    if (!stage || !result) return;

    mxTestRecEnsureQueue();
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *sid = [d stringForKey:kMxTestRecSessionIdKey];
    if (!sid.length) return;

    NSTimeInterval ts = [[NSDate date] timeIntervalSince1970];
    NSString *stageStr = [NSString stringWithUTF8String:stage] ?: @"event";
    NSString *resultStr = [NSString stringWithUTF8String:result] ?: @"observed";
    NSString *opStr = (opId && opId[0] != '\0') ? ([NSString stringWithUTF8String:opId] ?: @"") : @"";

    NSMutableDictionary<NSString *, id> *cleanFields = [NSMutableDictionary dictionary];
    if (fields.count > 0) {
        NSSet<NSString *> *allowed = mxTestRecAllowedFieldKeys();
        for (NSString *k in fields) {
            if (![allowed containsObject:k]) continue;
            id safe = mxTestRecSanitizeValue(fields[k]);
            if (safe) cleanFields[k] = safe;
        }
    }

    NSDictionary<NSString *, id> *entry = @{
        @"ts": @(ts),
        @"op": opStr,
        @"stage": stageStr,
        @"result": resultStr,
        @"fields": cleanFields,
    };

    dispatch_async(sMxTestRecQueue, ^{
        mxTestRecLoadSessionLocked(sid);
        if (sMxTestRecEvents.count >= kMxTestRecMaxEvents) {
            [sMxTestRecEvents removeObjectAtIndex:0];
        }
        [sMxTestRecEvents addObject:entry];
        atomic_store(&sMxTestRecEventCount, (int64_t)sMxTestRecEvents.count);
        mxTestRecPersistLocked(sid);
    });
}

static NSString *mxTestRecToken(const char *value, NSString *fallback) {
    if (!value || !value[0]) return fallback;
    NSString *s = [NSString stringWithUTF8String:value];
    return s.length ? s : fallback;
}

void MxTestRecorderTraceDelete(const char *opId,
                               const char *source,
                               const char *container,
                               const char *owner,
                               const char *policy,
                               const char *hookOut,
                               int32_t modified,
                               int32_t didParse) {
    if (!MxTestRecorderIsActive()) return;
    NSDictionary *fields = @{
        @"source": mxTestRecToken(source, @"unknown"),
        @"container": mxTestRecToken(container, @"unknown"),
        @"owner": mxTestRecToken(owner, @"unknown"),
        @"policy": mxTestRecToken(policy, @"unknown"),
        @"hookOut": mxTestRecToken(hookOut, @"unknown"),
        @"modified": @(modified ? 1 : 0),
        @"didParse": @(didParse ? 1 : 0),
        @"packet": modified ? @"rewritten" : @"unchanged",
    };
    MxTestRecorderRecordEvent("delete_decision", "observed", opId, fields);
}

void MxTestRecorderTraceJournal(const char *opId,
                                const char *outcome,
                                const char *textSource,
                                const char *status,
                                int32_t hasText,
                                int32_t deferred) {
    if (!MxTestRecorderIsActive() || !opId || !opId[0]) return;
    NSDictionary *fields = @{
        @"journal": mxTestRecToken(outcome, @"unknown"),
        @"source": mxTestRecToken(textSource, @"unknown"),
        @"status": mxTestRecToken(status, @"unknown"),
        @"hasText": @(hasText ? 1 : 0),
        @"deferred": @(deferred ? 1 : 0),
    };
    MxTestRecorderRecordEvent("journal", "observed", opId, fields);
}

void MxTestRecorderTracePreview(const char *opId,
                                const char *source,
                                const char *state,
                                int32_t reconciled) {
    if (!MxTestRecorderIsActive() || !opId || !opId[0]) return;
    NSDictionary *fields = @{
        @"source": mxTestRecToken(source, @"unknown"),
        @"preview": mxTestRecToken(state, @"unknown"),
        @"reconciled": @(reconciled ? 1 : 0),
    };
    MxTestRecorderRecordEvent("preview", "observed", opId, fields);
}

void MxTestRecorderTraceChat(const char *opId,
                             const char *stage,
                             const char *nodeState,
                             const char *markerState,
                             int32_t journalPresent) {
    if (!MxTestRecorderIsActive() || !opId || !opId[0]) return;
    NSDictionary *fields = @{
        @"node": mxTestRecToken(nodeState, @"unknown"),
        @"marker": mxTestRecToken(markerState, @"unknown"),
        @"journal": journalPresent ? @"present" : @"absent",
    };
    MxTestRecorderRecordEvent(stage && stage[0] ? stage : "chat_state", "observed", opId, fields);
}

void MxTestRecorderTraceHook(const char *stage,
                             const char *source,
                             const char *path,
                             const char *container,
                             int32_t didParse,
                             int32_t modified) {
    if (!MxTestRecorderIsActive()) return;
    NSDictionary *fields = @{
        @"source": mxTestRecToken(source, @"unknown"),
        @"path": mxTestRecToken(path, @"unknown"),
        @"container": mxTestRecToken(container, @"unknown"),
        @"didParse": @(didParse ? 1 : 0),
        @"modified": @(modified ? 1 : 0),
    };
    MxTestRecorderRecordEvent(stage && stage[0] ? stage : "hook", "observed", NULL, fields);
}

void MxTestRecorderTraceNSEEvent(const char *opId,
                                 const char *eventName,
                                 const char *reason,
                                 int64_t count) {
    if (!MxTestRecorderIsActive()) return;
    NSDictionary *fields = @{
        @"source": @"nse_diag",
        @"decision": mxTestRecToken(eventName, @"event"),
        @"reason": mxTestRecToken(reason, @"none"),
        @"count": @(count == INT64_MIN ? 0 : count),
    };
    MxTestRecorderRecordEvent("nse_event", "observed", opId, fields);
}

void MxTestRecorderTracePending(const char *opId,
                                const char *state,
                                const char *reason) {
    if (!MxTestRecorderIsActive() || !opId || !opId[0]) return;
    NSDictionary *fields = @{
        @"pending": mxTestRecToken(state, @"unknown"),
        @"reason": mxTestRecToken(reason, @"unknown"),
    };
    MxTestRecorderRecordEvent("pending_queue", "observed", opId, fields);
}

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
                                 const char *extraOp) {
    if (!MxTestRecorderIsActive() || !opId || !opId[0]) return;
    NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithDictionary:@{
        @"phase": mxTestRecToken(phase, @"unknown"),
        @"loc_key": mxTestRecToken(locKey, @"absent"),
        @"msg_id": mxTestRecToken(msgId, @"absent"),
        @"account_id": mxTestRecToken(accountId, @"absent"),
        @"peer_id": mxTestRecToken(peerId, @"absent"),
        @"messages": mxTestRecToken(messagesField, @"absent"),
        @"payload": mxTestRecToken(payload, @"none"),
        @"body": mxTestRecToken(body, @"empty"),
        @"account_map": mxTestRecToken(accountMap, @"unknown"),
        @"account_ns": mxTestRecToken(accountNs, @"unknown"),
        @"policy": mxTestRecToken(policy, @"unknown"),
        @"delete_type": mxTestRecToken(deleteType, @"none"),
        @"ids": mxTestRecToken(ids, @"absent"),
    }];
    if (extraOp && extraOp[0]) {
        fields[@"nse_op"] = [NSString stringWithUTF8String:extraOp] ?: @"";
    }
    MxTestRecorderRecordEvent("nse_probe", "observed", opId, fields);
}

NSString *MxTestRecorderBuildReport(void) {
    mxTestRecEnsureQueue();
    mxTestRecCheckExpiry();
    MxProtectionRefreshDiagStats();
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *sid = [d stringForKey:kMxTestRecSessionIdKey] ?: @"";
    MxTestScenario scenario = MxTestRecorderGetScenario();
    NSTimeInterval started = [d doubleForKey:kMxTestRecStartedAtKey];
    NSTimeInterval finished = [d doubleForKey:kMxTestRecFinishedAtKey];
    NSInteger restarts = [d integerForKey:kMxTestRecRestartsKey];

    __block NSArray<NSDictionary *> *snapshot = @[];
    dispatch_sync(sMxTestRecQueue, ^{
        mxTestRecLoadSessionLocked(sid);
        snapshot = [sMxTestRecEvents copy];
    });

    NSBundle *mb = [NSBundle mainBundle];
    NSString *sgVer = [mb objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *sgBuild = [mb objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"unknown";
    NSString *iosVer = [[UIDevice currentDevice] systemVersion] ?: @"unknown";
    int64_t knownAccounts = (int64_t)atomic_load(&sMxProtectionStats[0]);
    NSString *accText = knownAccounts > 0
        ? [NSString stringWithFormat:@"%lld", (long long)knownAccounts]
        : @"не определено";

#ifndef MX_BUILD_COMMIT
#define MX_BUILD_COMMIT "unknown"
#endif

    static NSDateFormatter *df = nil;
    static dispatch_once_t dfOnce;
    dispatch_once(&dfOnce, ^{
        df = [[NSDateFormatter alloc] init];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.dateFormat = @"HH:mm:ss.SSS";
    });

    NSUInteger okCount = 0, skipCount = 0, errCount = 0;
    for (NSDictionary *e in snapshot) {
        NSString *res = e[@"result"] ?: @"";
        if ([res isEqualToString:@"confirmed"]) okCount++;
        else if ([res isEqualToString:@"skipped"]) skipCount++;
        else if ([res isEqualToString:@"error"]) errCount++;
    }

    NSMutableString *r = [NSMutableString string];
    [r appendString:@"=== MxGram Test Report ===\n"];
    [r appendFormat:@"Swiftgram: %@ (%@)\n", sgVer, sgBuild];
    [r appendFormat:@"MxGram: 1.2.0 (commit %s)\n", MX_BUILD_COMMIT];
    [r appendFormat:@"iOS: %@\n", iosVer];
    [r appendFormat:@"KnownAccounts: %@\n", accText];
    [r appendFormat:@"SessionId: %@\n", sid.length ? sid : @"none"];
    [r appendFormat:@"Scenario: %@\n", MxTestRecorderScenarioName(scenario)];
    if (started > 0) {
        [r appendFormat:@"Started: %@\n", [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:started]]];
    }
    if (finished > 0) {
        [r appendFormat:@"Finished: %@\n", [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:finished]]];
    }
    [r appendFormat:@"Restarts: %ld\n", (long)restarts];
    [r appendFormat:@"Config: AntiRevoke=%d AntiAutoDelete=%d BackgroundCache=%d\n",
     [d boolForKey:@"MxAntiRevoke"] ? 1 : 0,
     [d boolForKey:@"MxAntiAutoDelete"] ? 1 : 0,
     [d boolForKey:@"MxBackgroundNotificationCache"] ? 1 : 0];

    [r appendString:@"\n--- Summary ---\n"];
    [r appendFormat:@"Events: %lu | подтверждено событием: %lu | пропущено: %lu | ошибка: %lu\n",
     (unsigned long)snapshot.count, (unsigned long)okCount, (unsigned long)skipCount, (unsigned long)errCount];
    if (snapshot.count >= kMxTestRecMaxEvents) {
        [r appendString:@"EventsCapped: yes (oldest events evicted)\n"];
    }
    if (knownAccounts > 1) {
        [r appendFormat:@"Warning: KnownAccounts=%lld (>1); for clean A/B logout/remove the other account in Swiftgram and restart.\n", (long long)knownAccounts];
    }
    [r appendString:@"VisualCheckRequired: белые фрагменты свитчей, фактический контраст темы и видимость баннера требуют проверки глазами на iPhone.\n"];

    NSDictionary<NSString *, NSString *> *roles = [d dictionaryForKey:kMxTestRecRolesKey];
    NSMutableDictionary<NSString *, NSString *> *roleToOp = [NSMutableDictionary dictionary];
    for (NSString *opKey in roles) {
        NSString *roleVal = roles[opKey];
        if ([roleVal isKindOfClass:[NSString class]] && ![roleToOp objectForKey:roleVal]) {
            roleToOp[roleVal] = opKey;
        }
    }
    if (scenario == MxTestScenarioColdDelete || roleToOp.count > 0) {
        [r appendString:@"\n--- A/B Summary ---\n"];
        [r appendString:@"Postbox=unchecked (не проверено): текущий .dylib не читает Postbox; минимальная точка — submodules/Postbox/Sources/Postbox.swift deleteMessagesWithGlobalIds и submodules/TelegramCore/Sources/State/Sync/UpdateInterpreter+Messages.swift applyDeleteMessages.\n"];
        NSArray<NSString *> *roleOrder = @[@"A", @"B", @"C", @"D", @"X"];
        NSUInteger mappedOps = 0;
        for (NSString *role in roleOrder) {
            NSString *op = roleToOp[role];
            if (!op.length) continue;
            mappedOps++;
            NSUInteger evTotal = 0, incoming = 0, nseCount = 0, previewCount = 0;
            NSUInteger deleteCount = 0, journalCount = 0, chatCount = 0, pendingCount = 0;
            NSMutableArray<NSString *> *deletePaths = [NSMutableArray array];
            NSDictionary *lastNSE = nil, *lastPreview = nil, *lastPending = nil;
            NSDictionary *lastJournal = nil, *lastChat = nil, *lastMarker = nil, *lastDelete = nil;
            for (NSDictionary *e in snapshot) {
                if (![e[@"op"] isEqualToString:op]) continue;
                evTotal++;
                NSString *stage = e[@"stage"] ?: @"";
                NSDictionary *f = e[@"fields"] ?: @{};
                if ([stage isEqualToString:@"incoming"]) { incoming++; }
                else if ([stage isEqualToString:@"nse_probe"]) { nseCount++; lastNSE = f; }
                else if ([stage isEqualToString:@"preview"]) { previewCount++; lastPreview = f; }
                else if ([stage isEqualToString:@"pending_queue"]) { pendingCount++; lastPending = f; }
                else if ([stage isEqualToString:@"delete_decision"]) {
                    deleteCount++; lastDelete = f;
                    NSString *src = f[@"source"];
                    if ([src isKindOfClass:[NSString class]] && src.length && ![deletePaths containsObject:src]) {
                        [deletePaths addObject:src];
                    }
                } else if ([stage isEqualToString:@"journal"]) { journalCount++; lastJournal = f; }
                else if ([stage isEqualToString:@"chat_state"]) { chatCount++; lastChat = f; }
                else if ([stage isEqualToString:@"chat_marker"]) { chatCount++; lastMarker = f; }
            }
            BOOL repeatDelete = (deleteCount > 1) || (deletePaths.count > 1);
            [r appendFormat:@"Role %@: %@\n", role, op];
            [r appendFormat:@"  events=%lu incoming=%lu nse_probe=%lu preview=%lu delete_decisions=%lu pending=%lu journal=%lu chat=%lu\n",
             (unsigned long)evTotal, (unsigned long)incoming, (unsigned long)nseCount,
             (unsigned long)previewCount, (unsigned long)deleteCount,
             (unsigned long)pendingCount, (unsigned long)journalCount, (unsigned long)chatCount];
            [r appendFormat:@"  delete_paths=%@ repeat_delete=%@\n",
             deletePaths.count ? [deletePaths componentsJoinedByString:@","] : @"none",
             repeatDelete ? @"yes" : @"no"];
            if (lastDelete) {
                [r appendFormat:@"  last_delete: source=%@ container=%@ owner=%@ policy=%@ hookOut=%@ modified=%@ packet=%@ didParse=%@\n",
                 lastDelete[@"source"] ?: @"?", lastDelete[@"container"] ?: @"?",
                 lastDelete[@"owner"] ?: @"?", lastDelete[@"policy"] ?: @"?",
                 lastDelete[@"hookOut"] ?: @"?", lastDelete[@"modified"] ?: @"?",
                 lastDelete[@"packet"] ?: @"?", lastDelete[@"didParse"] ?: @"?"];
            } else {
                [r appendString:@"  last_delete: none\n"];
            }
            if (lastNSE) {
                [r appendFormat:@"  last_nse: phase=%@ loc_key=%@ msg_id=%@ account_id=%@ peer_id=%@ account_map=%@ delete_type=%@ ids=%@ payload=%@ body=%@\n",
                 lastNSE[@"phase"] ?: @"?", lastNSE[@"loc_key"] ?: @"?",
                 lastNSE[@"msg_id"] ?: @"?", lastNSE[@"account_id"] ?: @"?",
                 lastNSE[@"peer_id"] ?: @"?", lastNSE[@"account_map"] ?: @"?",
                 lastNSE[@"delete_type"] ?: @"?", lastNSE[@"ids"] ?: @"?",
                 lastNSE[@"payload"] ?: @"?", lastNSE[@"body"] ?: @"?"];
            } else {
                [r appendString:@"  last_nse: none\n"];
            }
            if (lastPending) {
                [r appendFormat:@"  last_pending: state=%@ reason=%@\n",
                 lastPending[@"pending"] ?: @"?", lastPending[@"reason"] ?: @"?"];
            } else {
                [r appendString:@"  last_pending: none\n"];
            }
            if (lastPreview) {
                [r appendFormat:@"  last_preview: source=%@ preview=%@ reconciled=%@\n",
                 lastPreview[@"source"] ?: @"?", lastPreview[@"preview"] ?: @"?",
                 lastPreview[@"reconciled"] ?: @"?"];
            } else {
                [r appendString:@"  last_preview: none\n"];
            }
            if (lastJournal) {
                [r appendFormat:@"  last_journal: journal=%@ source=%@ status=%@ hasText=%@ deferred=%@\n",
                 lastJournal[@"journal"] ?: @"?", lastJournal[@"source"] ?: @"?",
                 lastJournal[@"status"] ?: @"?", lastJournal[@"hasText"] ?: @"?",
                 lastJournal[@"deferred"] ?: @"?"];
            } else {
                [r appendString:@"  last_journal: none\n"];
            }
            NSDictionary *chatFields = lastChat ?: lastMarker;
            if (chatFields) {
                [r appendFormat:@"  last_chat: node=%@ marker=%@ journal=%@\n",
                 chatFields[@"node"] ?: @"?", chatFields[@"marker"] ?: @"?",
                 chatFields[@"journal"] ?: @"?"];
            } else {
                [r appendString:@"  last_chat: none\n"];
            }
            [r appendString:@"  postbox=unchecked\n"];
        }
        if (mappedOps == 0) {
            [r appendString:@"(A/B ops не зарегистрированы: сценарий должен быть запущен до закрытия приложения)\n"];
        }
        NSUInteger unboundNSE = 0;
        for (NSDictionary *e in snapshot) {
            if (![e[@"stage"] isEqualToString:@"nse_probe"]) continue;
            NSString *op = e[@"op"] ?: @"";
            if (![roles objectForKey:op]) unboundNSE++;
        }
        [r appendFormat:@"NSE unbound probes: %lu (op nse_* в Chronology)\n", (unsigned long)unboundNSE];
    }

    [r appendString:@"\n--- Chronology ---\n"];
    if (snapshot.count == 0) {
        [r appendString:@"(не наблюдалось)\n"];
    } else {
        for (NSDictionary *e in snapshot) {
            NSString *tStr = [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:[e[@"ts"] doubleValue]]];
            NSString *op = [e[@"op"] length] ? e[@"op"] : @"no_op";
            NSString *res = e[@"result"] ?: @"";
            NSString *resLabel = [res isEqualToString:@"confirmed"] ? @"подтверждено событием"
                : ([res isEqualToString:@"skipped"] ? @"пропущено"
                : ([res isEqualToString:@"error"] ? @"ошибка" : res));
            NSDictionary *fields = e[@"fields"];
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            for (NSString *k in [[fields allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
                [parts addObject:[NSString stringWithFormat:@"%@=%@", k, fields[k]]];
            }
            NSString *tail = parts.count ? [NSString stringWithFormat:@" (%@)", [parts componentsJoinedByString:@", "]] : @"";
            [r appendFormat:@"[%@] [%@] %@ -> %@%@\n", tStr, op, e[@"stage"] ?: @"event", resLabel, tail];
        }
    }
    return [r copy];
}
