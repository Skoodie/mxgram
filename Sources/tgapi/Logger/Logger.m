#import "Logger.h"
#import "../Constants.h"
#import <UIKit/UIKit.h>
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
static NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *sMxModuleStatuses = nil;
static NSMutableDictionary<NSString *, NSDictionary *> *sMxSpamTracker = nil;
static unsigned long long sMxCachedDiskBytes = 0;
static BOOL sMxStatsInitialized = NO;

static void mxEnsureMetaState(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sMxMetaLock = [NSObject new];
        sMxRing = [NSMutableArray array];
        sMxErrorsByCat = [NSMutableDictionary dictionary];
        sMxWarningsByCat = [NSMutableDictionary dictionary];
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

static void mxSanitizeField(const char *input, char *outBuf, size_t outCap, BOOL strictIdentifier) {
    if (!outBuf || outCap == 0) return;
    outBuf[0] = '\0';
    if (!input || !*input) return;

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
    default:                    return @"CORE";
    }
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
    if (mask == 0) mask = MxLogCatAll;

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

    atomic_store(&sMxLogLevel, level);
    atomic_store(&sMxLogCategoryMask, mask);
    atomic_store(&sMxLogExpiresAtMs, expMs);
    atomic_store(&sMxLogEnabled, enabled);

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
    dispatch_async(mxDebugLogQueue(), ^{
        if (!mxEnterLoggerGuard()) return;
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
    mxSanitizeField(opId, cleanOp, sizeof(cleanOp), YES);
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

            // Spam/rate-limit identical events within 2s window (max 5 per key).
            NSString *spamKey = [NSString stringWithFormat:@"%d|%u|%@|%@|%@",
                                 level, category, evtStr, rsnStr ?: @"", codeStr ?: @""];
            NSUInteger suppressedToNote = 0;
            BOOL dropSpam = NO;
            NSTimeInterval nowSec = (double)tsMs / 1000.0;
            @synchronized(sMxMetaLock) {
                NSDictionary *prev = sMxSpamTracker[spamKey];
                NSTimeInterval winStart = prev ? [prev[@"start"] doubleValue] : nowSec;
                NSUInteger winCount = prev ? [prev[@"count"] unsignedIntegerValue] : 0;
                NSUInteger supCount = prev ? [prev[@"suppressed"] unsignedIntegerValue] : 0;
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
                    [sMxSpamTracker removeAllObjects];
                }
            }
            if (dropSpam) {
                atomic_fetch_add(&sMxSuppressedSpam, 1);
                atomic_fetch_sub(&sMxPendingCount, 1);
                mxLeaveLoggerGuard();
                return;
            }

            NSString *tsStr = mxFormatTimestampMs(tsMs);
            NSString *lvlName = MxDebugLogLevelName(level);
            NSString *catName = MxDebugLogCategoryName(category);
            NSMutableString *line = [NSMutableString stringWithFormat:@"[%@] [%@] [%@] %@",
                                     tsStr, lvlName, catName, evtStr];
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
        int64_t expMs = mxNowMs() + (int64_t)clamped * 60LL * 1000LL;
        [defaults setBool:YES forKey:kMxDiagEnabledKey];
        [defaults setDouble:(double)expMs / 1000.0 forKey:kMxDiagExpiresAtKey];
        atomic_store(&sMxLogExpiresAtMs, expMs);
        atomic_store(&sMxLogEnabled, true);
        MxDebugLogEvent(MxLogLevelInfo, MxLogCatCore, "Debug session enabled", NULL, NULL, -1.0, (int64_t)clamped, NULL);
    } else {
        MxDebugLogEvent(MxLogLevelInfo, MxLogCatCore, "Debug session disabled", NULL, NULL, -1.0, INT64_MIN, NULL);
        atomic_store(&sMxLogEnabled, false);
        atomic_store(&sMxLogExpiresAtMs, 0);
        [defaults setBool:NO forKey:kMxDiagEnabledKey];
        [defaults removeObjectForKey:kMxDiagExpiresAtKey];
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
        [sMxSpamTracker removeAllObjects];
        sMxCachedDiskBytes = 0;
    }
    atomic_store(&sMxTotalEvents, 0);
    atomic_store(&sMxDroppedOverflow, 0);
    atomic_store(&sMxSuppressedSpam, 0);
    atomic_store(&sMxLastErrorMs, 0);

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
    NSDictionary *errCopy = nil;
    NSDictionary *warnCopy = nil;
    NSDictionary *modCopy = nil;
    unsigned long long diskBytes = 0;
    NSUInteger ringCount = 0;
    NSUInteger ringBytes = 0;
    @synchronized(sMxMetaLock) {
        errCopy = [sMxErrorsByCat copy];
        warnCopy = [sMxWarningsByCat copy];
        modCopy = [sMxModuleStatuses copy];
        diskBytes = sMxCachedDiskBytes;
        ringCount = sMxRing.count;
        ringBytes = sMxRingBytes;
    }
    return @{
        @"enabled": @(MxDebugLogIsEnabled()),
        @"level": @(MxDebugLogGetLevel()),
        @"categoryMask": @(MxDebugLogGetCategoryMask()),
        @"expiresAt": @(MxDebugLogGetExpiresAt()),
        @"diskBytes": @(diskBytes),
        @"maxBytes": @(kMxTotalMaxBytes),
        @"ringCount": @(ringCount),
        @"ringBytes": @(ringBytes),
        @"totalEvents": @(atomic_load(&sMxTotalEvents)),
        @"droppedOverflow": @(atomic_load(&sMxDroppedOverflow)),
        @"suppressedSpam": @(atomic_load(&sMxSuppressedSpam)),
        @"lastErrorMs": @(atomic_load(&sMxLastErrorMs)),
        @"errorsByCategory": errCopy ?: @{},
        @"warningsByCategory": warnCopy ?: @{},
        @"modules": modCopy ?: @{},
    };
}

NSArray<NSDictionary<NSString *, id> *> *MxDebugLogRecentEntries(void) {
    mxEnsureMetaState();
    @synchronized(sMxMetaLock) {
        return [sMxRing copy];
    }
}

NSString *MxDebugLogExportSanitizedText(void) {
    mxEnsureMetaState();
    __block NSMutableString *out = [NSMutableString string];
    dispatch_sync(mxDebugLogQueue(), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSInteger i = (NSInteger)kMxMaxSegmentCount - 1; i >= 0; i--) {
            NSString *path = mxSegmentPath((NSUInteger)i);
            if (![fm fileExistsAtPath:path]) continue;
            NSString *chunk = [NSString stringWithContentsOfFile:path
                                                        encoding:NSUTF8StringEncoding
                                                           error:nil];
            if (chunk.length > 0) [out appendString:chunk];
        }
    });
    if (out.length == 0) {
        for (NSDictionary *entry in MxDebugLogRecentEntries()) {
            [out appendFormat:@"%@\n", entry[@"line"]];
        }
    }
    return [out copy];
}

NSString *MxDebugLogBuildDiagnosticReport(void) {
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

    NSDictionary *stats = MxDebugLogGetStats();
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];

    NSMutableString *r = [NSMutableString string];
    [r appendString:@"=== MxGram Diagnostic Report ===\n"];
    [r appendFormat:@"MxGram: %s (commit %s)\n", MX_BUILD_VERSION, MX_BUILD_COMMIT];
    [r appendFormat:@"Client: %@ %@ (%@)\n", appName, appVer, buildVer];
    [r appendFormat:@"iOS: %@ | Arch: %@\n", iosVer, arch];
    [r appendFormat:@"Session: enabled=%d level=%@ mask=0x%04x\n",
     [stats[@"enabled"] boolValue],
     MxDebugLogLevelName([stats[@"level"] intValue]),
     [stats[@"categoryMask"] unsignedIntValue]];
    [r appendFormat:@"Stats: events=%lld dropped=%lld suppressed=%lld disk=%llu/%lluB ring=%luB\n",
     [stats[@"totalEvents"] longLongValue],
     [stats[@"droppedOverflow"] longLongValue],
     [stats[@"suppressedSpam"] longLongValue],
     [stats[@"diskBytes"] unsignedLongLongValue],
     [stats[@"maxBytes"] unsignedLongLongValue],
     (unsigned long)[stats[@"ringBytes"] unsignedIntegerValue]];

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
        kDisableAllAds, kShowSensitiveContent, kShowBlockedChats, kHideStories,
        kShowPeerInfo, kProfileChangesLog, kVideoToVoice, kSendAsVoice,
        kConfirmCalls, kCustomStarsEnabled, FILE_PICKER_FIX_KEY,
        FAKE_LOCATION_ENABLED_KEY, kFakeDeviceEnabled, kMonochromeIcons, kHideMxBadge
    ];
    for (NSString *k in boolKeys) {
        [r appendFormat:@"%@=%d\n", k, [d boolForKey:k] ? 1 : 0];
    }
    [r appendFormat:@"%@=%ld\n", kDownloadSpeedBoost, (long)[d integerForKey:kDownloadSpeedBoost]];
    BOOL hasCoords = ([d objectForKey:FAKE_LATITUDE_KEY] != nil && [d objectForKey:FAKE_LONGITUDE_KEY] != nil);
    [r appendFormat:@"fakeLocationHasSavedCoords=%d\n", hasCoords ? 1 : 0];

    [r appendString:@"\n--- Errors By Category ---\n"];
    NSDictionary *errs = stats[@"errorsByCategory"];
    if (errs.count == 0) {
        [r appendString:@"none\n"];
    } else {
        for (NSString *k in [[errs allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            [r appendFormat:@"%@: %@\n", k, errs[k]];
        }
    }

    [r appendString:@"\n--- Warnings By Category ---\n"];
    NSDictionary *warns = stats[@"warningsByCategory"];
    if (warns.count == 0) {
        [r appendString:@"none\n"];
    } else {
        for (NSString *k in [[warns allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            [r appendFormat:@"%@: %@\n", k, warns[k]];
        }
    }

    [r appendString:@"\n--- Recent Events (anonymized) ---\n"];
    NSString *logText = MxDebugLogExportSanitizedText();
    if (logText.length > 0) {
        if (logText.length > 100000) {
            logText = [logText substringFromIndex:logText.length - 100000];
        }
        [r appendString:logText];
    } else {
        [r appendString:@"(no events recorded)\n"];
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
    if (!input || inputLen < 2) return nil;

    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    strm.next_in  = (Bytef *)input;
    strm.avail_in = (uInt)inputLen;

    if (inflateInit2(&strm, 47) != Z_OK) return nil;

    NSMutableData *result = [NSMutableData dataWithCapacity:inputLen * 4];
    uint8_t buf[65536];
    int ret;
    do {
        strm.next_out  = buf;
        strm.avail_out = sizeof(buf);
        ret = inflate(&strm, Z_NO_FLUSH);
        if (ret < 0 && ret != Z_BUF_ERROR) { inflateEnd(&strm); return nil; }
        NSUInteger produced = sizeof(buf) - strm.avail_out;
        if (produced > 0) [result appendBytes:buf length:produced];
    } while (ret != Z_STREAM_END && strm.avail_in > 0);

    inflateEnd(&strm);
    return (result.length > 0) ? result : nil;
}
