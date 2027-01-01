#import <Foundation/Foundation.h>
#import <UserNotifications/UserNotifications.h>
#import <CommonCrypto/CommonDigest.h>
#import <os/lock.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdatomic.h>
#include <sys/time.h>
#import "Logger/Logger.h"
#import "MxProtectionPolicy.h"

// Runs ONLY inside NotificationServiceExtensionv1.appex.
// Captures decrypted notification text ONLY when:
//   - user enabled MxBackgroundNotificationCache (opt-in, default OFF)
//   - at least one of Anti-Revoke / Anti-AutoDelete / Anti-Edit is enabled
//   - notification text is not empty and not a hidden-preview privacy placeholder
//   - notification is not marked as secret/encrypted
//   - accountId > 0, peerKey != 0, and msgId > 0 are ALL explicitly present
//     (never associates unknown-account messages with an arbitrary active account)
//
// Closed-app retention limitation: upstream processes MESSAGE_DELETED and can
// delete from Postbox before our content-handler wrapper runs. Keeping those
// messages in chat requires a Swiftgram patch before its deletion transaction;
// this cache hook alone cannot provide that guarantee.
//
// Lifecycle & delivery guarantee:
//   - Persistence runs on mxNSECacheQueue() BEFORE calling origHandler so iOS
//     does not terminate the extension mid-write.
//   - Bounded 1.5s deadline ensures delivery is never stalled if disk I/O or
//     NSFileCoordinator blocks (e.g. locked device / contention).
//   - serviceExtensionTimeWillExpire flushes any pending call immediately.
//   - atomic_flag guarantees origHandler is invoked AT MOST/EXACTLY ONCE across
//     normal completion, error, timeout, and time-will-expire paths.

static const NSUInteger kMxNSEMaxEntries = 250;
static const NSUInteger kMxNSEMaxCacheBytes = 256 * 1024;
static const NSTimeInterval kMxNSEEntryTTLSeconds = 48.0 * 3600.0;
static const NSUInteger kMxNSEMaxDiagEntries = 64;
static const NSUInteger kMxNSEMaxDiagBytes = 16 * 1024;
static const int64_t kMxNSEWriteTimeoutMs = 1500;

@interface MxNSECallState : NSObject {
@public
    atomic_flag _delivered;
}
@property (nonatomic, copy) void (^origHandler)(UNNotificationContent *);
@property (atomic, copy) UNNotificationContent *bestContent;
- (instancetype)initWithHandler:(void (^)(UNNotificationContent *))handler
                 initialContent:(UNNotificationContent *)initialContent;
- (BOOL)tryDeliver:(UNNotificationContent *)content;
@end

@implementation MxNSECallState

- (instancetype)initWithHandler:(void (^)(UNNotificationContent *))handler
                 initialContent:(UNNotificationContent *)initialContent {
    self = [super init];
    if (self) {
        atomic_flag_clear(&_delivered);
        _origHandler = [handler copy];
        _bestContent = [initialContent copy];
    }
    return self;
}

- (BOOL)tryDeliver:(UNNotificationContent *)content {
    if (atomic_flag_test_and_set(&_delivered)) {
        return NO;
    }
    void (^handler)(UNNotificationContent *) = self.origHandler;
    UNNotificationContent *toSend = content ?: self.bestContent;
    self.origHandler = nil;
    if (handler) {
        handler(toSend);
    }
    return YES;
}

@end

static os_unfair_lock sActiveCallsLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<MxNSECallState *> *sActiveCalls = nil;

static void mxNSERegisterCall(MxNSECallState *call) {
    if (!call) return;
    os_unfair_lock_lock(&sActiveCallsLock);
    if (!sActiveCalls) sActiveCalls = [NSMutableArray array];
    [sActiveCalls addObject:call];
    os_unfair_lock_unlock(&sActiveCallsLock);
}

static void mxNSEUnregisterCall(MxNSECallState *call) {
    if (!call) return;
    os_unfair_lock_lock(&sActiveCallsLock);
    [sActiveCalls removeObjectIdenticalTo:call];
    os_unfair_lock_unlock(&sActiveCallsLock);
}

static NSArray<MxNSECallState *> *mxNSEDrainActiveCalls(void) {
    os_unfair_lock_lock(&sActiveCallsLock);
    NSArray<MxNSECallState *> *copy = sActiveCalls ? [sActiveCalls copy] : @[];
    [sActiveCalls removeAllObjects];
    os_unfair_lock_unlock(&sActiveCallsLock);
    return copy;
}

static int64_t mxNSENowMs(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (int64_t)tv.tv_sec * 1000LL + (int64_t)(tv.tv_usec / 1000);
}

static dispatch_queue_t mxNSECacheQueue(void) {
    static dispatch_queue_t q = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
        q = dispatch_queue_create("com.mx.nse.cache", attr);
    });
    return q;
}

static NSURL *mxNSECacheDirectory(void) {
    NSURL *groupURL = mxSharedAppGroupContainerURL();
    if (!groupURL) return nil;
    NSURL *dir = [groupURL URLByAppendingPathComponent:@"mx_nse_cache" isDirectory:YES];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir.path]) {
        NSError *dirErr = nil;
        BOOL created = [fm createDirectoryAtURL:dir
                      withIntermediateDirectories:YES
                                       attributes:@{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication}
                                            error:&dirErr];
        if (!created) return nil;
    }
    [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    return dir;
}

static NSString *mxNSESha256Prefix16(NSString *text) {
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) return @"";
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(utf8.bytes, (CC_LONG)utf8.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:16];
    for (int i = 0; i < 8; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return [hex copy];
}

static BOOL mxNSEIsPrivacyPlaceholder(NSString *body) {
    if (!body.length) return YES;
    NSString *trimmed = [[body stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (!trimmed.length) return YES;
    static NSSet<NSString *> *placeholders = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        placeholders = [NSSet setWithArray:@[
            @"message",
            @"new message",
            @"you have a new message",
            @"incoming message",
            @"locked",
            @"hidden",
            @"сообщение",
            @"новое сообщение",
            @"у вас новое сообщение",
            @"входящее сообщение",
            @"скрыто",
        ]];
    });
    return [placeholders containsObject:trimmed];
}

static BOOL mxNSEIsEncryptedOrPrivateDict(NSDictionary *userInfo, NSString *categoryId) {
    if (categoryId.length) {
        NSString *catLow = [categoryId lowercaseString];
        if ([catLow containsString:@"secret"] || [catLow containsString:@"encrypted"]) {
            return YES;
        }
    }
    if (![userInfo isKindOfClass:[NSDictionary class]]) return NO;
    for (NSString *flagKey in @[@"encrypted", @"is_secret", @"secret", @"isEncrypted"]) {
        id v = userInfo[flagKey];
        if ([v respondsToSelector:@selector(boolValue)] && [v boolValue]) {
            return YES;
        }
    }
    id aps = userInfo[@"aps"];
    if ([aps isKindOfClass:[NSDictionary class]]) {
        id alert = aps[@"alert"];
        if ([alert isKindOfClass:[NSDictionary class]]) {
            NSString *lk = [alert[@"loc-key"] isKindOfClass:[NSString class]] ? [alert[@"loc-key"] lowercaseString] : @"";
            if ([lk containsString:@"locked"] || [lk containsString:@"secret"] || [lk containsString:@"encrypted"]) {
                return YES;
            }
        }
    }
    return NO;
}

static int64_t mxNSEReadInt64FromDict(NSDictionary *dict, NSArray<NSString *> *keys) {
    if (![dict isKindOfClass:[NSDictionary class]]) return 0;
    for (NSString *k in keys) {
        id v = dict[k];
        if ([v isKindOfClass:[NSNumber class]]) {
            int64_t val = [v longLongValue];
            if (val != 0) return val;
        } else if ([v isKindOfClass:[NSString class]]) {
            NSString *s = (NSString *)v;
            if (s.length > 0) {
                long long val = [s longLongValue];
                if (val != 0) return val;
            }
        }
    }
    return 0;
}

static int64_t mxNSEParseThreadPeerKey(NSString *threadId) {
    if (![threadId isKindOfClass:[NSString class]] || threadId.length == 0) return 0;
    if ([threadId hasPrefix:@"c:"]) {
        int64_t cid = [[threadId substringFromIndex:2] longLongValue];
        return (cid > 0) ? -(1000000000000LL + cid) : 0;
    }
    if ([threadId hasPrefix:@"g:"]) {
        int64_t gid = [[threadId substringFromIndex:2] longLongValue];
        return (gid > 0) ? -gid : 0;
    }
    if ([threadId hasPrefix:@"p:"]) {
        int64_t uid = [[threadId substringFromIndex:2] longLongValue];
        return (uid > 0) ? uid : 0;
    }
    return 0;
}

static void mxNSEExtractIds(NSDictionary *deliveredInfo,
                            NSDictionary *requestInfo,
                            NSString *threadId,
                            int64_t *outAccountId,
                            NSString **outAccountKey,
                            NSString **outAccountNamespace,
                            int64_t *outPeerKey,
                            int32_t *outMsgId) {
    int64_t accountId = 0;
    NSString *accountKey = nil;
    NSString *accountNamespace = nil;
    int64_t peerKey = 0;
    int32_t msgId = 0;

    NSMutableArray<NSDictionary *> *sources = [NSMutableArray array];
    for (NSDictionary *top in @[
        [deliveredInfo isKindOfClass:[NSDictionary class]] ? deliveredInfo : @{},
        [requestInfo isKindOfClass:[NSDictionary class]] ? requestInfo : @{},
    ]) {
        [sources addObject:top];
        id custom = top[@"custom"];
        if ([custom isKindOfClass:[NSDictionary class]]) {
            [sources addObject:custom];
        }
    }

    // Prefer explicit Telegram user-id keys first ("tg_user_id" namespace)
    // before generic account_id/accountId/account keys ("account_id" namespace)
    // so main app import can distinguish a namespace mismatch from a genuinely
    // different Telegram account without guessing field semantics.
    NSArray<NSString *> *tgUserAccountKeys = @[@"to_user_id", @"uid"];
    NSArray<NSString *> *genericAccountKeys = @[@"account_id", @"accountId", @"account"];
    NSArray<NSString *> *msgKeys = @[@"msg_id", @"message_id", @"mid", @"messageId"];

    for (NSDictionary *src in sources) {
        if (accountId == 0) {
            for (NSString *k in tgUserAccountKeys) {
                int64_t a = mxNSEReadInt64FromDict(src, @[k]);
                if (a != 0) {
                    accountId = a;
                    accountKey = k;
                    accountNamespace = @"tg_user_id";
                    break;
                }
            }
        }
        if (msgId <= 0) {
            int64_t m = mxNSEReadInt64FromDict(src, msgKeys);
            if (m > 0 && m <= INT32_MAX) msgId = (int32_t)m;
        }
        if (peerKey == 0) {
            int64_t channelId = mxNSEReadInt64FromDict(src, @[@"channel_id", @"channelId"]);
            int64_t chatId = mxNSEReadInt64FromDict(src, @[@"chat_id", @"chatId"]);
            int64_t fromId = mxNSEReadInt64FromDict(src, @[@"from_id", @"fromId"]);
            int64_t directPeer = mxNSEReadInt64FromDict(src, @[@"peer_id", @"peerId"]);
            if (channelId > 0) peerKey = -(1000000000000LL + channelId);
            else if (chatId > 0) peerKey = -chatId;
            else if (fromId > 0) peerKey = fromId;
            else if (directPeer != 0) peerKey = directPeer;
        }
    }
    if (accountId == 0) {
        for (NSDictionary *src in sources) {
            for (NSString *k in genericAccountKeys) {
                int64_t a = mxNSEReadInt64FromDict(src, @[k]);
                if (a != 0) {
                    accountId = a;
                    accountKey = k;
                    accountNamespace = @"account_id";
                    break;
                }
            }
            if (accountId != 0) break;
        }
    }
    if (peerKey == 0) {
        peerKey = mxNSEParseThreadPeerKey(threadId);
    }

    if (outAccountId) *outAccountId = accountId;
    if (outAccountKey) *outAccountKey = accountKey ?: @"";
    if (outAccountNamespace) *outAccountNamespace = accountNamespace ?: @"unknown";
    if (outPeerKey) *outPeerKey = peerKey;
    if (outMsgId) *outMsgId = msgId;
}

static BOOL mxNSEDiagAllowed(void) {
    NSUserDefaults *shared = mxSharedAppGroupDefaults();
    if (!shared || ![shared boolForKey:@"MxDiagSessionEnabled"]) return NO;
    id maskObj = [shared objectForKey:@"MxDiagSessionCategories"];
    uint32_t mask = maskObj ? (uint32_t)[maskObj unsignedIntValue] : MxLogCatAll;
    return (mask & MxLogCatNSE) != 0;
}

// Structured, content-free probe for the cold-delete test. It records ONLY
// field presence/type/location and mapping/policy decisions; never values,
// message text, push bytes, account ids, peer ids or message ids.
static NSString *mxNSEProbeValueType(id value) {
    if (!value) return @"absent";
    if ([value isKindOfClass:[NSString class]]) return @"string";
    if ([value isKindOfClass:[NSNumber class]]) {
        if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return @"bool";
        return @"number";
    }
    if ([value isKindOfClass:[NSArray class]]) return @"array";
    if ([value isKindOfClass:[NSDictionary class]]) return @"dict";
    return @"other";
}

static NSString *mxNSEProbeFieldToken(NSDictionary *top, NSArray<NSString *> *keys, BOOL isLocKey) {
    if (![top isKindOfClass:[NSDictionary class]]) return @"absent";
    NSDictionary *custom = [top[@"custom"] isKindOfClass:[NSDictionary class]] ? top[@"custom"] : nil;
    NSDictionary *aps = [top[@"aps"] isKindOfClass:[NSDictionary class]] ? top[@"aps"] : nil;
    NSDictionary *alert = (aps && [aps[@"alert"] isKindOfClass:[NSDictionary class]]) ? aps[@"alert"] : nil;
    NSArray<NSDictionary *> *containers = @[top, custom ?: @{}, aps ?: @{}, alert ?: @{}];
    NSArray<NSString *> *locations = @[@"top", @"custom", @"aps", @"alert"];
    for (NSUInteger i = 0; i < containers.count; i++) {
        NSDictionary *c = containers[i];
        for (NSString *k in keys) {
            id v = c[k];
            if (!v) continue;
            NSString *type = mxNSEProbeValueType(v);
            NSString *loc = locations[i];
            if (isLocKey && [v isKindOfClass:[NSString class]]) {
                NSString *low = [(NSString *)v lowercaseString];
                NSString *kind = [low isEqualToString:@"message_deleted"] ? @"message_deleted" : @"other";
                return [NSString stringWithFormat:@"%@/%@/%@", type, loc, kind];
            }
            return [NSString stringWithFormat:@"%@/%@", type, loc];
        }
    }
    return @"absent";
}

static NSString *mxNSEProbePayloadToken(NSDictionary *top) {
    if (![top isKindOfClass:[NSDictionary class]]) return @"none";
    if (top[@"p"] != nil) return @"opaque/top";
    NSDictionary *custom = [top[@"custom"] isKindOfClass:[NSDictionary class]] ? top[@"custom"] : nil;
    if (custom && custom[@"p"] != nil) return @"opaque/custom";
    return @"none";
}

static NSDictionary *mxNSEProbeFields(NSDictionary *primaryInfo,
                                      NSDictionary *fallbackInfo,
                                      NSString *threadId,
                                      NSString *body) {
    NSDictionary *primary = [primaryInfo isKindOfClass:[NSDictionary class]] ? primaryInfo : @{};
    NSDictionary *fallback = [fallbackInfo isKindOfClass:[NSDictionary class]] ? fallbackInfo : @{};
    NSString *locKey = mxNSEProbeFieldToken(primary, @[@"loc-key", @"loc_key"], YES);
    NSString *msgId = mxNSEProbeFieldToken(primary, @[@"msg_id", @"message_id", @"mid", @"messageId"], NO);
    NSString *accountId = mxNSEProbeFieldToken(primary, @[@"accountId", @"account_id", @"to_user_id", @"uid", @"account"], NO);
    NSString *peerId = mxNSEProbeFieldToken(primary, @[@"peerId", @"peer_id", @"from_id", @"chat_id", @"channel_id"], NO);
    NSString *messagesField = mxNSEProbeFieldToken(primary, @[@"messages"], NO);
    NSString *payload = mxNSEProbePayloadToken(primary);

    NSString *deleteType = @"none";
    if ([locKey hasSuffix:@"/message_deleted"]) deleteType = @"message_deleted";
    else if (![locKey isEqualToString:@"absent"]) deleteType = @"other";

    int64_t account = 0, peer = 0;
    int32_t ignoredMsgId = 0;
    NSString *accountKey = nil, *accountNs = nil;
    mxNSEExtractIds(primary, fallback, threadId, &account, &accountKey, &accountNs, &peer, &ignoredMsgId);
    NSUserDefaults *shared = mxSharedAppGroupDefaults();
    int64_t uid = (account != 0 && shared) ? MxProtectionResolveMappedUserId(shared, account, accountNs) : 0;

    NSString *accountMap = @"missing";
    if (account != 0) accountMap = (uid > 0) ? @"resolved" : @"unresolved";
    NSString *policy = @"unknown";
    if (uid > 0 && peer != 0 && shared) {
        BOOL ok = [deleteType isEqualToString:@"message_deleted"]
            ? MxProtectionShouldProtectDeleteForDefaults(shared, uid, peer)
            : MxProtectionShouldCacheMessageForDefaults(shared, uid, peer);
        policy = ok ? @"allowed" : @"denied";
    }
    NSString *ids = @"absent";
    if (![msgId isEqualToString:@"absent"] || ![messagesField isEqualToString:@"absent"] || ignoredMsgId > 0) {
        ids = @"present";
    }
    NSString *bodyState = @"empty";
    if (body.length > 0) bodyState = mxNSEIsPrivacyPlaceholder(body) ? @"placeholder" : @"visible";

    return @{
        @"loc_key": locKey,
        @"msg_id": msgId,
        @"account_id": accountId,
        @"peer_id": peerId,
        @"messages": messagesField,
        @"payload": payload,
        @"body": bodyState,
        @"account_map": accountMap,
        @"account_ns": accountNs.length ? accountNs : @"unknown",
        @"policy": policy,
        @"delete_type": deleteType,
        @"ids": ids,
    };
}

static void mxNSEProbeWrite(NSString *phase, NSDictionary *fields, const char *corrId) {
    if (!mxNSEDiagAllowed()) return;
    NSURL *dir = mxNSECacheDirectory();
    if (!dir) return;
    NSURL *fileURL = [dir URLByAppendingPathComponent:@"nse_probe.json"];
    int64_t tsMs = mxNSENowMs();
    NSString *op = (corrId && corrId[0]) ? [NSString stringWithUTF8String:corrId] : @"";
    NSFileCoordinator *coord = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSError *coordErr = nil;
    [coord coordinateWritingItemAtURL:fileURL
                              options:NSFileCoordinatorWritingForReplacing
                                error:&coordErr
                           byAccessor:^(NSURL *newURL) {
        NSMutableArray *entries = [NSMutableArray array];
        NSData *existingData = [NSData dataWithContentsOfURL:newURL];
        if (existingData.length > 0 && existingData.length <= kMxNSEMaxDiagBytes * 2) {
            id obj = [NSJSONSerialization JSONObjectWithData:existingData options:0 error:nil];
            if ([obj isKindOfClass:[NSArray class]]) [entries addObjectsFromArray:obj];
        }
        NSMutableDictionary *rec = [NSMutableDictionary dictionaryWithDictionary:@{
            @"ts": @(tsMs),
            @"phase": phase.length ? phase : @"unknown",
            @"fields": fields ?: @{},
        }];
        if (op.length == 8) rec[@"op"] = op;
        [entries addObject:rec];
        while (entries.count > kMxNSEMaxDiagEntries) [entries removeObjectAtIndex:0];
        NSData *out = [NSJSONSerialization dataWithJSONObject:entries options:0 error:nil];
        if (!out) return;
        while (out.length > kMxNSEMaxDiagBytes && entries.count > 1) {
            [entries removeObjectAtIndex:0];
            out = [NSJSONSerialization dataWithJSONObject:entries options:0 error:nil];
        }
        if (out) {
            [out writeToURL:newURL
                    options:(NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication)
                      error:nil];
            [newURL setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        }
    }];
}

static void mxNSENewCorrId(char outBuf[9]) {
    static const char hex[] = "0123456789abcdef";
    uint32_t r = arc4random();
    for (int i = 0; i < 8; i++) {
        outBuf[i] = hex[(r >> (i * 4)) & 0xFu];
    }
    outBuf[8] = '\0';
}

// MX-81 diagnostic only. Presence is NOT proof of a callable Swift ABI.
// Never loads an image, searches all images, calls a Swift address or installs a
// trampoline. See docs/MX81_NSE_HOOK.md for the binary evidence and stop reason.
static BOOL mxNSELoadedSymbolMatchesImage(NSString *imagePath, const char *symbol) {
    if (!imagePath.length || !symbol) return NO;
    void *handle = dlopen(imagePath.fileSystemRepresentation, RTLD_LAZY | RTLD_NOLOAD);
    if (!handle) return NO;
    void *address = dlsym(handle, symbol);
    Dl_info info = {};
    BOOL matches = NO;
    if (address && dladdr(address, &info) != 0 && info.dli_fname) {
        NSString *ownerPath = [NSString stringWithUTF8String:info.dli_fname];
        matches = [ownerPath.stringByStandardizingPath isEqualToString:imagePath.stringByStandardizingPath];
    }
    dlclose(handle);
    return matches;
}

static NSString *mxNSEPreDeleteDisabledReason(NSUserDefaults *shared) {
    NSBundle *extension = NSBundle.mainBundle;
    NSURL *pluginsURL = extension.bundleURL.URLByDeletingLastPathComponent;
    NSURL *appURL = pluginsURL.URLByDeletingLastPathComponent;
    if (![extension.bundleURL.lastPathComponent isEqualToString:@"NotificationServiceExtensionv1.appex"] ||
        ![pluginsURL.lastPathComponent isEqualToString:@"PlugIns"] ||
        ![appURL.pathExtension isEqualToString:@"app"] ||
        ![extension.bundleIdentifier isEqualToString:@"app.swiftgram.ios.NotificationService"] ||
        ![extension.executableURL.lastPathComponent isEqualToString:@"NotificationServiceExtensionv1"]) {
        return @"unsupported_process";
    }
    NSBundle *host = [NSBundle bundleWithURL:appURL];
    if (![host.bundleIdentifier isEqualToString:@"app.swiftgram.ios"]) return @"unsupported_process";
    for (NSBundle *bundle in @[extension, host]) {
        if (![[bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] isEqual:@"13.5.1"] ||
            ![[bundle objectForInfoDictionaryKey:@"CFBundleVersion"] isEqual:@"374"]) {
            return @"unsupported_version";
        }
    }
#if !defined(__arm64__) || defined(__arm64e__)
    return @"unsupported_arch";
#endif
    if (![shared boolForKey:@"MxBackgroundNotificationCache"] ||
        !([shared boolForKey:@"MxAntiRevoke"] || [shared boolForKey:@"MxAntiAutoDelete"])) {
        return @"feature_disabled";
    }
    // These are exact dlsym names (without Mach-O's extra leading underscore).
    // A failed lookup remains disabled for the lifetime of this NSE process.
    static dispatch_once_t symbolsOnce;
    static NSString *reason = nil;
    dispatch_once(&symbolsOnce, ^{
        NSString *frameworks = host.privateFrameworksPath;
        NSString *deleteImage = [frameworks stringByAppendingPathComponent:@"TelegramCoreFramework.framework/TelegramCoreFramework"];
        NSString *readImage = [frameworks stringByAppendingPathComponent:@"PostboxFramework.framework/PostboxFramework"];
        if (!mxNSELoadedSymbolMatchesImage(deleteImage,
            "$s12TelegramCore24_internal_deleteMessages11transaction8mediaBox3ids0D5Media37manualAddMessageThreadStatsDifferencey7Postbox11TransactionC_AH0jH0CSayAH0M2IdVGSbyAH0mN3KeyV_S2itcSgtF")) {
            reason = @"delete_symbol_unavailable";
        } else if (!mxNSELoadedSymbolMatchesImage(readImage,
            "$s7Postbox11TransactionC10getMessageyAA0D0CSgAA0D2IdVF")) {
            reason = @"read_symbol_unavailable";
        } else {
            // No approved lowered ABI/ownership bridge or Transaction -> owner
            // mapping exists here. There is intentionally NO enabled state.
            reason = @"abi_owner_unverified";
        }
    });
    return reason;
}

// Writes ONLY anonymized technical tokens (never message text, peerId, accountId, or msgId).
static void mxNSERecordDiagEx(int32_t level, const char *event, const char *reason, double durMs, int64_t count, const char *corrId) {
    if (!mxNSEDiagAllowed()) return;
    NSURL *dir = mxNSECacheDirectory();
    if (!dir) return;
    NSURL *fileURL = [dir URLByAppendingPathComponent:@"nse_diag.json"];
    int64_t tsMs = mxNSENowMs();
    NSString *evt = event ? [NSString stringWithUTF8String:event] : @"nse_event";
    NSString *rsn = reason ? [NSString stringWithUTF8String:reason] : @"";
    NSString *op = (corrId && corrId[0]) ? [NSString stringWithUTF8String:corrId] : @"";
    NSString *preDeleteReason = mxNSEPreDeleteDisabledReason(mxSharedAppGroupDefaults());

    NSFileCoordinator *coord = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSError *coordErr = nil;
    [coord coordinateWritingItemAtURL:fileURL
                              options:NSFileCoordinatorWritingForReplacing
                                error:&coordErr
                           byAccessor:^(NSURL *newURL) {
        NSMutableArray *entries = [NSMutableArray array];
        NSData *existingData = [NSData dataWithContentsOfURL:newURL];
        if (existingData.length > 0 && existingData.length <= kMxNSEMaxDiagBytes * 2) {
            id obj = [NSJSONSerialization JSONObjectWithData:existingData options:0 error:nil];
            if ([obj isKindOfClass:[NSArray class]]) {
                [entries addObjectsFromArray:obj];
            }
        }
        // Reuse this coordinated atomic write; no new I/O or completion path.
        // Only fixed status tokens, with no correlation to an account/message.
        BOOL hasPreDeleteStatus = NO;
        for (id item in entries) {
            if ([item isKindOfClass:NSDictionary.class] &&
                [item[@"event"] isEqual:@"NSE pre-delete disabled"] &&
                [item[@"reason"] isEqual:preDeleteReason]) {
                hasPreDeleteStatus = YES;
                break;
            }
        }
        if (!hasPreDeleteStatus) {
            [entries addObject:@{@"ts": @(tsMs), @"level": @(MxLogLevelDebug),
                                 @"event": @"NSE pre-delete disabled", @"reason": preDeleteReason,
                                 @"durMs": @(-1), @"count": @0}];
        }
        NSMutableDictionary *rec = [NSMutableDictionary dictionaryWithDictionary:@{
            @"ts": @(tsMs),
            @"level": @(level),
            @"event": evt,
            @"reason": rsn,
            @"durMs": @(durMs >= 0.0 ? durMs : -1.0),
            @"count": @(count),
        }];
        if (op.length == 8) {
            rec[@"op"] = op;
        }
        [entries addObject:rec];
        while (entries.count > kMxNSEMaxDiagEntries) {
            [entries removeObjectAtIndex:0];
        }
        NSData *out = [NSJSONSerialization dataWithJSONObject:entries options:0 error:nil];
        if (!out) return;
        while (out.length > kMxNSEMaxDiagBytes && entries.count > 1) {
            [entries removeObjectAtIndex:0];
            out = [NSJSONSerialization dataWithJSONObject:entries options:0 error:nil];
        }
        if (out) {
            [out writeToURL:newURL
                    options:(NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication)
                      error:nil];
            [newURL setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        }
    }];
}

static void mxNSERecordDiag(int32_t level, const char *event, const char *reason, double durMs, int64_t count) {
    mxNSERecordDiagEx(level, event, reason, durMs, count, NULL);
}

static void mxNSEPersistCachedMessage(int64_t accountId,
                                      NSString *accountKey,
                                      NSString *accountNamespace,
                                      int64_t peerKey,
                                      int32_t msgId,
                                      NSString *text,
                                      NSArray<NSNumber *> *deletedIds,
                                      int64_t startMs,
                                      const char *corrId) {
    NSURL *dir = mxNSECacheDirectory();
    if (!dir) {
        mxNSERecordDiagEx(MxLogLevelWarning, "nse_appgroup_missing", "container_nil", -1.0, 0, corrId);
        return;
    }
    NSURL *cacheURL = [dir URLByAppendingPathComponent:@"pending_cache.json"];
    NSString *ns = accountNamespace.length ? accountNamespace : @"unknown";
    NSString *ak = accountKey.length ? accountKey : @"";
    NSString *dedupKey = [NSString stringWithFormat:@"%@:%lld:%lld:%d", ns, accountId, peerKey, msgId];
    // A deletion and its preview must coexist, regardless of arrival order.
    if (deletedIds.count) {
        dedupKey = [NSString stringWithFormat:@"delete:%@:%@", dedupKey,
                    mxNSESha256Prefix16([deletedIds componentsJoinedByString:@","])];
    }
    NSString *textHash = mxNSESha256Prefix16(text);
    NSTimeInterval nowSec = [[NSDate date] timeIntervalSince1970];
    NSTimeInterval cutoff = nowSec - kMxNSEEntryTTLSeconds;
    NSString *safeText = (text.length > 4096) ? [text substringToIndex:4096] : text;
    NSString *corrStr = (corrId && corrId[0]) ? [NSString stringWithUTF8String:corrId] : @"";

    NSFileCoordinator *coord = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSError *coordErr = nil;
    __block NSString *outcomeEvent = @"nse_write_failed";
    __block NSString *outcomeReason = @"storage_error";
    __block int32_t outcomeLevel = MxLogLevelWarning;
    __block int64_t outcomeCount = 0;

    [coord coordinateWritingItemAtURL:cacheURL
                              options:NSFileCoordinatorWritingForReplacing
                                error:&coordErr
                           byAccessor:^(NSURL *newURL) {
        NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
        NSData *existing = [NSData dataWithContentsOfURL:newURL];
        if (existing.length > 0 && existing.length <= kMxNSEMaxCacheBytes * 2) {
            id parsed = [NSJSONSerialization JSONObjectWithData:existing options:0 error:nil];
            if ([parsed isKindOfClass:[NSArray class]]) {
                for (id el in parsed) {
                    if (![el isKindOfClass:[NSDictionary class]]) continue;
                    double ts = [el[@"ts"] doubleValue];
                    if (ts > 0 && ts < cutoff) continue;
                    [items addObject:el];
                }
            }
        }

        for (NSDictionary *el in items) {
            if ([el[@"key"] isEqualToString:dedupKey]) {
                BOOL sameHash = [el[@"hash"] isEqualToString:textHash];
                outcomeEvent = @"nse_skipped_duplicate";
                outcomeReason = sameHash ? @"already_imported" : @"original_already_cached";
                outcomeLevel = MxLogLevelDebug;
                outcomeCount = (int64_t)items.count;
                return;
            }
        }

        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:@{
            @"key": dedupKey,
            @"accountId": @(accountId),
            @"accountKey": ak,
            @"accountNamespace": ns,
            @"peer": @(peerKey),
            @"msgId": @(msgId),
            @"text": safeText,
            @"hash": textHash,
            @"ts": @(nowSec),
            @"cachedAtMs": @(mxNSENowMs()),
        }];
        if (deletedIds.count) entry[@"deletedIds"] = deletedIds;
        if (corrStr.length == 8) {
            entry[@"corrId"] = corrStr;
        }
        [items addObject:entry];
        while (items.count > kMxNSEMaxEntries) {
            [items removeObjectAtIndex:0];
        }

        NSError *serErr = nil;
        NSData *out = [NSJSONSerialization dataWithJSONObject:items options:0 error:&serErr];
        if (!out || serErr) {
            outcomeEvent = @"nse_write_failed";
            outcomeReason = @"json_serialize";
            outcomeLevel = MxLogLevelError;
            return;
        }
        while (out.length > kMxNSEMaxCacheBytes && items.count > 1) {
            [items removeObjectAtIndex:0];
            out = [NSJSONSerialization dataWithJSONObject:items options:0 error:&serErr];
        }
        NSError *writeErr = nil;
        BOOL ok = [out writeToURL:newURL
                          options:(NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication)
                            error:&writeErr];
        if (ok) {
            [newURL setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
            outcomeEvent = deletedIds.count ? @"Deletion marker stored" : @"Cache write completed";
            outcomeReason = [ns isEqualToString:@"tg_user_id"] ? @"tg_user_id_scoped" : @"account_id_scoped";
            outcomeLevel = MxLogLevelInfo;
            outcomeCount = (int64_t)items.count;
        } else {
            BOOL locked = (writeErr &&
                           [writeErr.domain isEqualToString:NSCocoaErrorDomain] &&
                           writeErr.code == NSFileWriteNoPermissionError);
            outcomeEvent = @"nse_write_failed";
            outcomeReason = locked ? @"device_locked" : @"storage_error";
            outcomeLevel = locked ? MxLogLevelWarning : MxLogLevelError;
        }
    }];

    double dur = (double)(mxNSENowMs() - startMs);
    mxNSERecordDiagEx(outcomeLevel, outcomeEvent.UTF8String, outcomeReason.UTF8String, dur, outcomeCount, corrId);
}

// Only a typed deletion with a scoped identity is evidence. A blank
// notification, a read receipt or a missing preview alone proves nothing.
static BOOL mxNSEHandleDeletion(NSUserDefaults *shared, UNNotificationContent *content,
                                int64_t startMs, const char *corrId) {
    NSDictionary *top = content.userInfo;
    if (![top isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *custom = [top[@"custom"] isKindOfClass:[NSDictionary class]] ? top[@"custom"] : @{};
    NSDictionary *aps = [top[@"aps"] isKindOfClass:[NSDictionary class]] ? top[@"aps"] : @{};
    NSDictionary *alert = [aps[@"alert"] isKindOfClass:[NSDictionary class]] ? aps[@"alert"] : @{};
    BOOL explicitDelete = NO;
    for (NSDictionary *part in @[top, custom, aps, alert]) {
        if ([@"MESSAGE_DELETED" isEqual:part[@"loc_key"]] ||
            [@"MESSAGE_DELETED" isEqual:part[@"loc-key"]]) {
            explicitDelete = YES;
            break;
        }
    }
    if (!explicitDelete) return NO;
    mxNSERecordDiagEx(MxLogLevelDebug, "Deletion marker detected", "explicit_type", -1, 1, corrId);
    if (![shared boolForKey:@"MxAntiRevoke"] &&
        ![shared boolForKey:@"MxAntiAutoDelete"]) return YES;
    int64_t account = 0, peer = 0;
    int32_t ignored = 0;
    NSString *key = nil, *ns = nil;
    mxNSEExtractIds(top, @{}, content.threadIdentifier, &account, &key, &ns, &peer, &ignored);
    int64_t uid = account ? MxProtectionResolveMappedUserId(shared, account, ns) : 0;
    if (!peer || uid <= 0 || !MxProtectionShouldProtectDeleteForDefaults(shared, uid, peer)) {
        mxNSERecordDiagEx(MxLogLevelDebug, "Deletion marker skipped", "scope_or_policy", -1, 0, corrId);
        return YES;
    }
    id raw = top[@"messages"] ?: custom[@"messages"] ?: top[@"msg_id"] ?: custom[@"msg_id"];
    if (!raw) raw = top[@"message_id"] ?: custom[@"message_id"] ?: top[@"mid"] ?: custom[@"mid"] ?: top[@"messageId"] ?: custom[@"messageId"];
    if ([raw isKindOfClass:NSArray.class]) {
        NSArray *values = raw;
        if (!values.count || values.count > 200) return YES;
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (id value in values) {
            if (![value isKindOfClass:NSString.class] && ![value isKindOfClass:NSNumber.class]) return YES;
            if ([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return YES;
            [parts addObject:[value description]];
        }
        raw = [parts componentsJoinedByString:@","];
    }
    if ([raw isKindOfClass:[NSNumber class]]) {
        if (CFGetTypeID((__bridge CFTypeRef)raw) == CFBooleanGetTypeID()) return YES;
        raw = [raw stringValue];
    }
    if (![raw isKindOfClass:[NSString class]] || [raw length] > 4096) {
        mxNSERecordDiagEx(MxLogLevelDebug, "Deletion marker skipped", "missing_or_invalid_ids", -1, 0, corrId);
        return YES;
    }
    NSMutableOrderedSet<NSNumber *> *ids = [NSMutableOrderedSet orderedSet];
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
    for (NSString *part in [raw componentsSeparatedByString:@","]) {
        if (!part.length || part.length > 10 || [part rangeOfCharacterFromSet:invalid].location != NSNotFound) return YES;
        int64_t value = part.longLongValue;
        if (value <= 0 || value > INT32_MAX) return YES;
        [ids addObject:@(value)];
        if (ids.count > 200) return YES;
    }
    if (ids.count) {
        mxNSEPersistCachedMessage(account, key, ns, peer, ids.firstObject.intValue,
                                  @"", ids.array, startMs, corrId);
    }
    return YES;
}

static void mxNSEProcessDeliveredContent(UNNotificationContent *delivered,
                                         UNNotificationContent *originalReq,
                                         int64_t startMs,
                                         const char *corrId) {
    NSUserDefaults *shared = mxSharedAppGroupDefaults();
    if (!shared) {
        mxNSERecordDiagEx(MxLogLevelWarning, "nse_appgroup_missing", "defaults_nil", -1.0, 0, corrId);
        return;
    }
    if (![shared boolForKey:@"MxBackgroundNotificationCache"]) {
        mxNSERecordDiagEx(MxLogLevelVerbose, "nse_skipped_disabled", "toggle_off", -1.0, 0, corrId);
        return;
    }
    BOOL wantFeatures = [shared boolForKey:@"MxAntiRevoke"] ||
                        [shared boolForKey:@"MxAntiAutoDelete"] ||
                        [shared boolForKey:@"MxAntiEdit"];
    if (!wantFeatures) {
        mxNSERecordDiagEx(MxLogLevelVerbose, "nse_skipped_disabled", "features_off", -1.0, 0, corrId);
        return;
    }
    mxNSERecordDiagEx(MxLogLevelDebug, "Notification received", "nse_processing", -1.0, 1, corrId);
    if (mxNSEIsEncryptedOrPrivateDict(delivered.userInfo, delivered.categoryIdentifier) ||
        mxNSEIsEncryptedOrPrivateDict(originalReq.userInfo, originalReq.categoryIdentifier)) {
        mxNSERecordDiagEx(MxLogLevelDebug, "nse_skipped_privacy", "encrypted_or_locked", -1.0, 0, corrId);
        return;
    }
    if (mxNSEHandleDeletion(shared, delivered, startMs, corrId) ||
        mxNSEHandleDeletion(shared, originalReq, startMs, corrId)) return;
    NSString *body = delivered.body;
    if (!body.length) {
        // Diagnostic categories only. No raw fields, text, account or message IDs.
        BOOL hasType = NO, hasIds = NO, hasEnvelope = NO;
        for (NSDictionary *payload in @[delivered.userInfo ?: @{}, originalReq.userInfo ?: @{}]) {
            NSDictionary *custom = [payload[@"custom"] isKindOfClass:NSDictionary.class] ? payload[@"custom"] : @{};
            NSDictionary *aps = [payload[@"aps"] isKindOfClass:NSDictionary.class] ? payload[@"aps"] : @{};
            NSDictionary *alert = [aps[@"alert"] isKindOfClass:NSDictionary.class] ? aps[@"alert"] : @{};
            for (NSDictionary *part in @[payload, custom, aps, alert]) {
                if (part[@"loc_key"] || part[@"loc-key"]) hasType = YES;
                if (part[@"msg_id"] || part[@"messages"] || part[@"message_id"]) hasIds = YES;
            }
            if (payload[@"p"]) hasEnvelope = YES;
        }
        const char *reason = hasType ? "other_notification_type" : (hasIds ? "ids_without_type" :
                             (hasEnvelope ? "opaque_payload" : "no_action_metadata"));
        mxNSERecordDiagEx(MxLogLevelDebug, "nse_skipped_empty", reason, -1.0, 0, corrId);
        return;
    }
    if (mxNSEIsPrivacyPlaceholder(body)) {
        mxNSERecordDiagEx(MxLogLevelDebug, "nse_skipped_privacy", "notification_preview_hidden", -1.0, 0, corrId);
        return;
    }

    int64_t accountId = 0;
    NSString *accountKey = nil;
    NSString *accountNamespace = nil;
    int64_t peerKey = 0;
    int32_t msgId = 0;
    mxNSEExtractIds(delivered.userInfo, originalReq.userInfo, delivered.threadIdentifier,
                    &accountId, &accountKey, &accountNamespace, &peerKey, &msgId);
    // Strict account isolation: refuse to cache messages whose owning account
    // cannot be established, so they can never be imported into another account.
    // Note: AccountRecordId in Telegram/Postbox is a signed Int64 and can be negative.
    if (accountId == 0) {
        mxNSERecordDiagEx(MxLogLevelDebug, "nse_skipped_unscoped_account", "missing_account_id", -1.0, 0, corrId);
        return;
    }
    if (peerKey == 0 || msgId <= 0) {
        const char *rsn = (peerKey == 0 && msgId <= 0) ? "missing_both"
                        : (peerKey == 0 ? "missing_peer" : "missing_message_id");
        mxNSERecordDiagEx(MxLogLevelDebug, "nse_skipped_no_ids", rsn, -1.0, 0, corrId);
        return;
    }

    // Check unified Account & Chat Protection Policy before persisting preview text.
    int64_t resolvedUid = MxProtectionResolveMappedUserId(shared, accountId, accountNamespace);
    if (!MxProtectionShouldCacheMessageForDefaults(shared, resolvedUid, peerKey)) {
        mxNSERecordDiagEx(MxLogLevelDebug, "nse_skipped_disabled", "protection_policy", -1.0, 0, corrId);
        return;
    }

    mxNSEPersistCachedMessage(accountId, accountKey, accountNamespace, peerKey, msgId, body, nil, startMs, corrId);
}

%group MxNSECacheHooks

%hook NotificationService

- (void)didReceiveNotificationRequest:(UNNotificationRequest *)request
                   withContentHandler:(void (^)(UNNotificationContent *contentToDeliver))contentHandler {
    if (!contentHandler) {
        %orig;
        return;
    }
    int64_t startMs = mxNSENowMs();
    UNNotificationContent *origContent = request.content;
    char corrBuf[9];
    mxNSENewCorrId(corrBuf);
    NSString *corrObj = [NSString stringWithUTF8String:corrBuf];
    NSDictionary *rawInfo = [origContent.userInfo isKindOfClass:[NSDictionary class]] ? origContent.userInfo : @{};
    mxNSEProbeWrite(@"request", mxNSEProbeFields(rawInfo, rawInfo, origContent.threadIdentifier, nil), corrBuf);
    MxNSECallState *call = [[MxNSECallState alloc] initWithHandler:contentHandler
                                                    initialContent:origContent];
    mxNSERegisterCall(call);

    void (^wrappedHandler)(UNNotificationContent *) = ^(UNNotificationContent *contentToDeliver) {
        UNNotificationContent *finalContent = contentToDeliver ?: call.bestContent;
        call.bestContent = finalContent;

        // Probe the content Swiftgram actually generated (after upstream handling)
        // before any Mx fast-path return. Fields only; no push text or raw values.
        NSDictionary *deliveredInfo = [finalContent.userInfo isKindOfClass:[NSDictionary class]] ? finalContent.userInfo : @{};
        NSString *threadId = finalContent.threadIdentifier.length ? finalContent.threadIdentifier : origContent.threadIdentifier;
        mxNSEProbeWrite(@"delivered", mxNSEProbeFields(deliveredInfo, rawInfo, threadId, finalContent.body), corrObj.UTF8String);

        // Fast path: if feature is disabled or App Group is absent, deliver immediately.
        NSUserDefaults *shared = mxSharedAppGroupDefaults();
        BOOL shouldAttempt = shared &&
                             [shared boolForKey:@"MxBackgroundNotificationCache"] &&
                             ([shared boolForKey:@"MxAntiRevoke"] ||
                              [shared boolForKey:@"MxAntiAutoDelete"] ||
                              [shared boolForKey:@"MxAntiEdit"]);
        if (!shouldAttempt) {
            mxNSEUnregisterCall(call);
            [call tryDeliver:finalContent];
            if (shared && mxNSEDiagAllowed()) {
                dispatch_async(mxNSECacheQueue(), ^{
                    @autoreleasepool {
                        mxNSERecordDiag(MxLogLevelVerbose, "nse_skipped_disabled", "toggle_off", -1.0, 0);
                    }
                });
            }
            return;
        }

        UNNotificationContent *capturedDelivered = [finalContent copy];
        UNNotificationContent *capturedReq = [origContent copy];

        // Bounded deadline guarantees delivery even if disk I/O or file coordination stalls.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kMxNSEWriteTimeoutMs * NSEC_PER_MSEC),
                       dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if ([call tryDeliver:finalContent]) {
                mxNSEUnregisterCall(call);
                mxNSERecordDiagEx(MxLogLevelWarning, "nse_write_timeout", "delivered_before_write_end",
                                  (double)(mxNSENowMs() - startMs), 0, corrObj.UTF8String);
            }
        });

        // Perform persistence BEFORE invoking origHandler so iOS cannot terminate
        // the extension process mid-write.
        dispatch_async(mxNSECacheQueue(), ^{
            @autoreleasepool {
                @try {
                    mxNSEProcessDeliveredContent(capturedDelivered, capturedReq, startMs, corrObj.UTF8String);
                } @catch (NSException *e) {
                    mxNSERecordDiagEx(MxLogLevelError, "nse_write_failed", "exception", -1.0, 0, corrObj.UTF8String);
                } @finally {
                    [call tryDeliver:finalContent];
                    mxNSEUnregisterCall(call);
                }
            }
        });
    };

    %orig(request, wrappedHandler);
}

- (void)serviceExtensionTimeWillExpire {
    // Guarantee every pending notification is delivered once before iOS kills NSE.
    NSArray<MxNSECallState *> *pending = mxNSEDrainActiveCalls();
    for (MxNSECallState *call in pending) {
        [call tryDeliver:call.bestContent];
    }
    %orig;
}

%end

// Diagnostic-only observer: Swiftgram's NotificationService calls
// removeDeliveredNotifications(withIdentifiers:) from deleteMessage (line 2596),
// readReactions (2633), readHistory (2691), readStories (2724), and empty-cleanup
// (2792/2822). We NEVER treat removal alone as a confirmed deletion and NEVER log
// identifiers, peerIds, msgIds, accountIds, or message text.
%hook UNUserNotificationCenter

- (void)removeDeliveredNotificationsWithIdentifiers:(NSArray<NSString *> *)identifiers {
    NSUInteger count = [identifiers isKindOfClass:[NSArray class]] ? identifiers.count : 0;
    if (count > 0) {
        NSUserDefaults *shared = mxSharedAppGroupDefaults();
        if (shared && [shared boolForKey:@"MxBackgroundNotificationCache"]) {
            mxNSERecordDiag(MxLogLevelDebug, "nse_delivered_removed", "center_api_ambiguous", -1.0, (int64_t)count);
        }
    }
    %orig(identifiers);
}

%end

%end // MxNSECacheHooks

%ctor {
    if (![NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) {
        return;
    }
    Class nseCls = objc_getClass("NotificationService");
    if (nseCls) {
        %init(MxNSECacheHooks, NotificationService = nseCls);
    }
}
