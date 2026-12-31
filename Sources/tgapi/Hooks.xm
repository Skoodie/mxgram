#import "Headers.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#include <stdatomic.h>
#include <zlib.h>
#define kChannelsReadHistory -871347913

static char kMxRequestNetworkContextKey;

static atomic_int_fast64_t sMxNetReqCount = 0;
static atomic_int_fast64_t sMxOutBlockedCount = 0;
static atomic_int_fast64_t sMxVoiceBlockedCount = 0;
static atomic_int_fast64_t sMxParsedRespCount = 0;
static atomic_ulong sScreenshotNotifications;
static atomic_ulong sForwardAuthorChanges;
NSUInteger mxScreenshotNotificationsSuppressed(void) { return atomic_load(&sScreenshotNotifications); }
NSUInteger mxForwardAuthorChanges(void) { return atomic_load(&sForwardAuthorChanges); }

static atomic_ulong sBlocked[MxRequestFeatureCount];
static atomic_ulong sForwarded[MxRequestFeatureCount];
static atomic_ulong sUnexpected[MxRequestFeatureCount];

MxRequestActivity mxRequestActivity(MxRequestFeature feature) {
  return (MxRequestActivity){
    atomic_load_explicit(&sBlocked[feature], memory_order_relaxed),
    atomic_load_explicit(&sForwarded[feature], memory_order_relaxed),
    atomic_load_explicit(&sUnexpected[feature], memory_order_relaxed)
  };
}

static void mxRecordRequestOutcome(MTRequest *request) {
  MxRequestFeature feature;
  switch (request.functionID.intValue) {
    case kAccountUpdateOnlineStatus: {
      NSData *payload = request.payload;
      if (payload.length < 8) return;
      uint32_t offline;
      [payload getBytes:&offline range:NSMakeRange(payload.length - 4, 4)];
      if (offline != 0xBC799737) return; // Only offline:false announces online status.
      feature = MxRequestOnline;
      break;
    }
    case kMessagesReadHistory:
    case kChannelsReadHistory:
    case kMessagesReadDiscussion:
    case kMessagesReadEncryptedHistory: feature = MxRequestRead; break;
    case kStoriesReadStories: feature = MxRequestStory; break;
    case kGetSponsoredMessages:
    case kMessagesGetSponsoredMessages: feature = MxRequestAds; break;
    case kSendScreenshotNotification: feature = MxRequestScreenshot; break;
    case kMessagesReadMessageContents:
    case kChannelsReadMessageContents: feature = MxRequestContents; break;
    default: return;
  }
  atomic_ulong *counter = request.fakeData ? &sBlocked[feature] : &sForwarded[feature];
  atomic_fetch_add_explicit(counter, 1, memory_order_relaxed);
  if (request.fakeData) return;

  // Check the setting at dispatch, not when the report is opened.
  NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
  BOOL ghost = [settings boolForKey:kGhostModeEnabled];
  BOOL expectedBlock = NO;
  switch (feature) {
    case MxRequestOnline: expectedBlock = ghost && [settings boolForKey:kDisableOnlineStatus]; break;
    case MxRequestRead:
      expectedBlock = ghost && [settings boolForKey:kDisableMessageReadReceipt] && !mxReadReceiptExplicitlyAllowed(request);
      break;
    case MxRequestStory: expectedBlock = ghost && [settings boolForKey:kDisableStoriesReadReceipt]; break;
    case MxRequestAds: expectedBlock = [settings boolForKey:kDisableAllAds]; break;
    case MxRequestScreenshot: expectedBlock = [settings boolForKey:kDisableScreenshotNotification]; break;
    case MxRequestContents:
      expectedBlock = [settings boolForKey:kKeepVoiceUnplayed] || [settings boolForKey:kAntiSelfDestruct];
      break;
    case MxRequestFeatureCount: return;
  }
  if (expectedBlock) atomic_fetch_add_explicit(&sUnexpected[feature], 1, memory_order_relaxed);
}

// Fixed-size ring buffer so recording recent function IDs allocates zero objects
// on the network hot path. Formatted to NSString only when the Mx menu reads it.
static os_unfair_lock sRecentFidsLock = OS_UNFAIR_LOCK_INIT;
static int32_t sRecentFidsBuf[40];
static NSUInteger sRecentFidsCount = 0;

static void mxRecordFunctionID(int32_t fid) {
  if (fid == kUploadGetFile || fid == kUploadGetCdnFile) return;
  os_unfair_lock_lock(&sRecentFidsLock);
  NSUInteger found = NSNotFound;
  for (NSUInteger i = 0; i < sRecentFidsCount; i++) {
    if (sRecentFidsBuf[i] == fid) {
      found = i;
      break;
    }
  }
  if (found != NSNotFound) {
    for (NSUInteger i = found; i > 0; i--) {
      sRecentFidsBuf[i] = sRecentFidsBuf[i - 1];
    }
    sRecentFidsBuf[0] = fid;
  } else {
    NSUInteger moveCount = (sRecentFidsCount < 40) ? sRecentFidsCount : 39;
    for (NSUInteger i = moveCount; i > 0; i--) {
      sRecentFidsBuf[i] = sRecentFidsBuf[i - 1];
    }
    sRecentFidsBuf[0] = fid;
    if (sRecentFidsCount < 40) sRecentFidsCount++;
  }
  os_unfair_lock_unlock(&sRecentFidsLock);
}

NSString *mxRecentFunctionIDs(void) {
  int32_t snapshot[40];
  NSUInteger count = 0;
  os_unfair_lock_lock(&sRecentFidsLock);
  count = sRecentFidsCount;
  if (count > 0) memcpy(snapshot, sRecentFidsBuf, count * sizeof(int32_t));
  os_unfair_lock_unlock(&sRecentFidsLock);
  if (count == 0) return @"нет";
  NSMutableArray<NSString *> *items = [NSMutableArray arrayWithCapacity:count];
  for (NSUInteger i = 0; i < count; i++) {
    int32_t fid = snapshot[i];
    [items addObject:[NSString stringWithFormat:@"%d (0x%08x)", fid, (uint32_t)fid]];
  }
  return [items componentsJoinedByString:@", "];
}

NSInteger mxNetworkRequestsCount(void) {
  return (NSInteger)atomic_load(&sMxNetReqCount);
}
NSInteger mxOutgoingFilteredCount(void) {
  return (NSInteger)atomic_load(&sMxOutBlockedCount);
}
NSInteger mxVoiceBlockedCount(void) {
  return (NSInteger)atomic_load(&sMxVoiceBlockedCount);
}
NSInteger mxParserResponsesCount(void) {
  return (NSInteger)atomic_load(&sMxParsedRespCount);
}

// Forward declaration — defined later in this file, used inside hooked_block
static NSData *neutralizePayload(NSData *data, BOOL antiRevoke,
                                 BOOL antiSelfDestruct);
static NSData *mxDecompressIfGzip(NSData *data);

static atomic_bool sMxDisableScreenshot = false;
static atomic_bool sMxForwardDropAuthor = false;
static atomic_bool sMxFakeDeviceEnabled = false;
static atomic_bool sMxDisableForwardRestriction = false;
static atomic_bool sMxAntiRevokeAny = false;
static atomic_bool sMxAntiSelfDestruct = false;
static atomic_bool sMxReadOnReply = false;
static atomic_bool sMxNeedsPatching = false;
static atomic_bool sMxUserIdUnknown = true;

static void mxRefreshHooksPrefs(void) {
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  BOOL disableShot = [defaults boolForKey:kDisableScreenshotNotification];
  BOOL dropAuthor = [defaults boolForKey:kForwardDropAuthor];
  BOOL fakeDev = [defaults boolForKey:kFakeDeviceEnabled];
  BOOL noFwd = [defaults boolForKey:kDisableForwardRestriction];
  BOOL antiSD = [defaults boolForKey:kAntiSelfDestruct];
  BOOL antiAuto = [defaults boolForKey:kAntiAutoDelete];
  BOOL antiEdit = [defaults boolForKey:kAntiEdit];
  BOOL antiRev = [defaults boolForKey:kAntiRevoke];
  BOOL show18 = [defaults boolForKey:kShowSensitiveContent];
  BOOL showBlocked = [defaults boolForKey:kShowBlockedChats];
  BOOL hideStories = [defaults boolForKey:kHideStories];
  BOOL customStars = [defaults boolForKey:kCustomStarsEnabled];
  BOOL profileLog = [defaults boolForKey:kProfileChangesLog];
  BOOL readOnReply = [defaults boolForKey:kReadOnReply];
  BOOL userIdUnknown = ([defaults integerForKey:@"MxLastKnownUserId"] == 0);

  BOOL prevReadOnReply = atomic_exchange(&sMxReadOnReply, readOnReply);
  if (prevReadOnReply && !readOnReply) {
    mxClearAllPendingReadReceipts();
  }

  atomic_store(&sMxDisableScreenshot, disableShot);
  atomic_store(&sMxForwardDropAuthor, dropAuthor);
  atomic_store(&sMxFakeDeviceEnabled, fakeDev);
  atomic_store(&sMxDisableForwardRestriction, noFwd);
  atomic_store(&sMxAntiRevokeAny, antiRev || antiAuto);
  atomic_store(&sMxAntiSelfDestruct, antiSD);
  atomic_store(&sMxUserIdUnknown, userIdUnknown);
  atomic_store(&sMxNeedsPatching,
               userIdUnknown || noFwd || antiSD || antiAuto || antiEdit ||
               antiRev || show18 || showBlocked || hideStories || customStars ||
               profileLog);
  [TLParser refreshFeatureFlags];
}

// YES when any feature needs server responses rewritten before Telegram parses
// them.
static inline BOOL mxNeedsResponsePatching(void) {
  return atomic_load(&sMxNeedsPatching) || atomic_load(&sMxUserIdUnknown);
}


%group MainAppHooks

%hook MTRequest %property(nonatomic, strong) NSData *fakeData;
%property(nonatomic, strong) NSNumber *functionID;

- (void)setPayload:(NSData *)payload
          metadata:(id)metadata
     shortMetadata:(id)shortMetadata
    responseParser:(id (^)(NSData *))responseParser {

  // Extract Function id
  int32_t functionID;
  [payload getBytes:&functionID length:4];
  self.functionID = [NSNumber numberWithInt:functionID];
  mxResetReadReceiptDecision(self);
  mxRecordFunctionID(functionID);
  atomic_fetch_add(&sMxNetReqCount, 1);

  if (functionID == kMessagesForwardMessages &&
      atomic_load(&sMxForwardDropAuthor) &&
      payload.length >= 8) {
    NSMutableData *mut = [payload mutableCopy];
    int32_t flags = 0;
    [mut getBytes:&flags range:NSMakeRange(4, 4)];
    if (!(flags & (1 << 11))) atomic_fetch_add(&sForwardAuthorChanges, 1);
    flags |= (1 << 11); // drop_author
    [mut replaceBytesInRange:NSMakeRange(4, 4) withBytes:&flags];
    payload = mut;
  }

  // Fake Device Name: invokeWithLayer#da9b0d0d (-627372787) -> initConnection#c1cd5ea9 (-1043505495)
  if (functionID == -627372787 &&
      atomic_load(&sMxFakeDeviceEnabled) &&
      payload.length > 24) {
    NSString *fakeDev = [[NSUserDefaults standardUserDefaults] stringForKey:kFakeDeviceName];
    if (fakeDev.length > 0 && fakeDev.length < 200) {
      int32_t innerCtor = 0;
      [payload getBytes:&innerCtor range:NSMakeRange(8, 4)];
      if (innerCtor == -1043505495) {
        // initConnection: ctor(4) + flags(4) + api_id(4) = offset 20 in invokeWithLayer
        NSUInteger strOff = 20;
        const uint8_t *b = (const uint8_t *)payload.bytes;
        uint8_t first = b[strOff];
        if (first < 0xFE) {
          NSUInteger oldTotal = ((1 + first) + 3) & ~3;
          if (strOff + oldTotal <= payload.length) {
            NSData *utf8 = [fakeDev dataUsingEncoding:NSUTF8StringEncoding];
            if (utf8.length > 0 && utf8.length < 254) {
              NSMutableData *newPayload = [NSMutableData dataWithData:[payload subdataWithRange:NSMakeRange(0, strOff)]];
              uint8_t newLenByte = (uint8_t)utf8.length;
              [newPayload appendBytes:&newLenByte length:1];
              [newPayload appendData:utf8];
              NSUInteger pad = (4 - ((1 + utf8.length) % 4)) % 4;
              uint8_t zeros[4] = {0, 0, 0, 0};
              if (pad > 0) [newPayload appendBytes:zeros length:pad];
              [newPayload appendData:[payload subdataWithRange:NSMakeRange(strOff + oldTotal, payload.length - (strOff + oldTotal))]];
              payload = newPayload;
            }
          }
        }
      }
    }
  }

  // Video to Voice: the audio is already extracted and uploading by now, but
  // Telegram described it as a plain document. Give it the voice attribute and
  // the measured waveform before the request goes out — nothing later in the
  // pipeline can still change what the recipient receives.
  if (functionID == kMessagesSendMedia || functionID == kMessagesSendMultiMedia ||
      functionID == kMessagesUploadMedia) {
    NSData *asVoice = [TLParser rewriteVoiceUpload:payload];
    if (asVoice) {
      MX_LOG_INFO(MxLogCatMedia, "Outgoing media rewritten as voice");
      payload = asVoice;
    }
  }

  switch (functionID) {
  case kAccountUpdateOnlineStatus:
    handleOnlineStatus(self, payload);
    break;
  case kMessagesSetTypingAction:
    handleSetTyping(self, payload);
    break;
  case kMessagesReadHistory:
    // Handled in MTRequestMessageService -addRequest: where the per-account
    // MTContext and service instance are known.
    break;
  case kStoriesReadStories:
    handleStoriesReadReceipt(self, payload);
    break;
  case kGetSponsoredMessages:
  case kMessagesGetSponsoredMessages:
    handleGetSponsoredMessages(self, payload);
    break;
  case kChannelsReadHistory:
  case kMessagesReadDiscussion:
  case kMessagesReadEncryptedHistory:
    handleChannelsReadReceipt(self, payload);
    break;
  case kSendScreenshotNotification:
    handleSendScreenshotNotification(self, payload);
    break;
  case kMessagesReadMessageContents:
    handleReadMessageContents(self, payload);
    break;
  case kChannelsReadMessageContents:
    handleChannelsReadMessageContents(self, payload);
    break;
  case 1047706137: // auth.logOut#3e72ba19
    {
      int64_t uid = [TLParser confirmedActiveAccountId];
      if (uid > 0) {
        [TLParser clearAccountMappingForUserId:uid];
        [TLParser invalidateConfirmedActiveAccountWithReason:@"logout"];
      } else {
        NSInteger saved = [[NSUserDefaults standardUserDefaults] integerForKey:@"MxLastKnownUserId"];
        if (saved > 0) {
          [TLParser clearAccountMappingForUserId:(int64_t)saved];
        }
      }
    }
    break;
  default:
    break;
  }

  // Skip wrapping responses for raw file downloads (upload.getFile / upload.getCdnFile)
  // and whenever no response-patching feature is enabled.
  BOOL isFileDownload = (functionID == kUploadGetFile || functionID == kUploadGetCdnFile);
  if (!isFileDownload && responseParser && mxNeedsResponsePatching()) {
    __weak MTRequest *weakRequest = self;
    id (^hooked_block)(NSData *) = ^(NSData *inputData) {
      NSData *uncompressed = mxDecompressIfGzip(inputData) ?: inputData;
      NSNumber *functionIDNumber = [NSNumber numberWithUnsignedInt:functionID];
      BOOL didParse = NO;
      id networkContext = weakRequest ? objc_getAssociatedObject(weakRequest, &kMxRequestNetworkContextKey) : nil;
      NSData *parsed =
          [TLParser handleResponse:uncompressed functionID:functionIDNumber didParse:&didParse networkContext:networkContext];
      atomic_fetch_add(&sMxParsedRespCount, 1);
      NSData *toUse = parsed ?: uncompressed;
      BOOL rawAttempted = NO;
      BOOL rawClearedOK = NO;

      // Fallback raw-TL anti-revoke only when TLParser could not parse the
      // response at all (unknown/newer layer). Parsed responses already had
      // deletions handled on the parsed path.
      BOOL antiRev = atomic_load(&sMxAntiRevokeAny);
      BOOL antiSD = atomic_load(&sMxAntiSelfDestruct);
      if (!didParse && !parsed && (antiRev || antiSD)) {
        rawAttempted = YES;
        NSData *cleared = neutralizePayload(toUse, antiRev, antiSD);
        if (cleared) {
          toUse = cleared;
          rawClearedOK = YES;
        }
      }
      if (MxTestRecorderIsActive() && (parsed != nil || rawClearedOK)) {
        const char *path = didParse ? "parsed" : (rawAttempted ? (rawClearedOK ? "raw_modified" : "raw_noop") : "none");
        MxTestRecorderTraceHook("hook_response", "mtrequest", path, "unknown",
                                didParse ? 1 : 0, (parsed != nil || rawClearedOK) ? 1 : 0);
        if (rawAttempted) {
          MxTestRecorderTraceHook("raw_fallback", "mtrequest", "raw", "unknown",
                                  didParse ? 1 : 0, rawClearedOK ? 1 : 0);
        }
      }

      return responseParser(toUse);
    };
    %orig(payload, metadata, shortMetadata, hooked_block);
  } else {
    %orig(payload, metadata, shortMetadata, responseParser);
  }
}

%end

static id mxContextForService(id service) {
  if (!service) return nil;
  Class cls = [service class];
  static CFMutableDictionaryRef ivarCache = NULL;
  static os_unfair_lock cacheLock = OS_UNFAIR_LOCK_INIT;
  static char noIvarSentinel;
  os_unfair_lock_lock(&cacheLock);
  if (!ivarCache) {
    ivarCache = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, NULL, NULL);
  }
  const void *cached = NULL;
  Ivar ivar = NULL;
  if (CFDictionaryGetValueIfPresent(ivarCache, (__bridge const void *)cls, &cached)) {
    ivar = (cached == &noIvarSentinel) ? NULL : (Ivar)cached;
  } else {
    ivar = class_getInstanceVariable(cls, "_context");
    CFDictionarySetValue(ivarCache, (__bridge const void *)cls, ivar ? (const void *)ivar : (const void *)&noIvarSentinel);
  }
  os_unfair_lock_unlock(&cacheLock);
  if (!ivar) return nil;
  return object_getIvar(service, ivar);
}

        // Manager which handles requests
        %hook MTRequestMessageService

    - (void)addRequest : (MTRequest *)request {
  if (request) {
    id networkContext = mxContextForService(self);
    if (networkContext) {
      objc_setAssociatedObject(request, &kMxRequestNetworkContextKey, networkContext, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
  }
  if (!request.fakeData && request.payload.length >= 4) {
    int32_t fid = 0;
    [request.payload getBytes:&fid length:4];
    mxRecordFunctionID(fid);
    if (!request.functionID) request.functionID = @(fid);
    switch (fid) {
    case kMessagesSendMessage:
    case kMessagesSendMedia:
    case kMessagesSendMultiMedia:
      mxWrapReplyRequest(request, mxContextForService(self), self);
      break;
    case kMessagesReadHistory:
      handleMessageReadReceipt(request, request.payload, mxContextForService(self), self);
      break;
    case kChannelsReadHistory:
    case kMessagesReadDiscussion:
    case kMessagesReadEncryptedHistory:
      handleChannelsReadReceipt(request, request.payload);
      break;
    case kMessagesReadMessageContents:
      handleReadMessageContents(request, request.payload);
      break;
    case kChannelsReadMessageContents:
      handleChannelsReadMessageContents(request, request.payload);
      break;
    case kGetSponsoredMessages:
    case kMessagesGetSponsoredMessages:
      handleGetSponsoredMessages(request, request.payload);
      break;
    default:
      break;
    }
  }
  mxRecordRequestOutcome(request);
  if (request.fakeData) {
    atomic_fetch_add(&sMxOutBlockedCount, 1);
    int32_t fid = request.functionID.intValue;
    if (fid == kMessagesReadMessageContents || fid == kChannelsReadMessageContents) {
      atomic_fetch_add(&sMxVoiceBlockedCount, 1);
    }
    @try {
      if (request.completed) {
        NSTimeInterval currentTime = [[NSDate date] timeIntervalSince1970];

        MTRequestResponseInfo *info = [[%c(MTRequestResponseInfo)
            alloc] initWithNetworkType:1 timestamp:currentTime duration:0.045];

        id result = request.responseParser ? request.responseParser(request.fakeData) : nil;
        if (request.responseParser) {
          request.completed(result, info, nil);
        }
      }
    } @catch (NSException *exception) {
      MX_LOG_ERROR(MxLogCatHooks, "Service hook exception", "ns_exception");
    }
    return;
  }
  %orig;
}

%end

        // ============================================================
        // Screenshot Protection Bypass
        // Telegram overlays a hidden UITextField with secureTextEntry=YES
        // which causes iOS to black out the screen during screenshots.
        // We hook setSecureTextEntry: and _setSecureContents: to prevent this.
        // ============================================================

        %hook UITextField

    - (void)setSecureTextEntry : (BOOL)enabled {
  if (enabled && atomic_load(&sMxDisableScreenshot)) {
    %orig(NO);
    return;
  }
  %orig;
}

%end

%hook UIView

// iOS 16+ uses _setSecureContents: instead of UITextField trick
- (void)_setSecureContents:(BOOL)secure {
  if (atomic_load(&sMxDisableScreenshot)) {
    %orig(NO);
    return;
  }
  %orig;
}

%end

%hook NSNotificationCenter

- (void)postNotificationName:(NSNotificationName)aName
                      object:(id)anObject {
  if (atomic_load(&sMxDisableScreenshot) &&
      [aName isEqualToString:UIApplicationUserDidTakeScreenshotNotification]) {
    atomic_fetch_add(&sScreenshotNotifications, 1);
    return;
  }
  %orig;
}

- (void)postNotificationName:(NSNotificationName)aName
                      object:(id)anObject
                    userInfo:(NSDictionary *)aUserInfo {
  if (atomic_load(&sMxDisableScreenshot) &&
      [aName isEqualToString:UIApplicationUserDidTakeScreenshotNotification]) {
    atomic_fetch_add(&sScreenshotNotifications, 1);
    return;
  }
  %orig;
}

- (void)postNotification:(NSNotification *)notification {
  if (atomic_load(&sMxDisableScreenshot) &&
      [notification.name isEqualToString:UIApplicationUserDidTakeScreenshotNotification]) {
    atomic_fetch_add(&sScreenshotNotifications, 1);
    return;
  }
  %orig;
}

%end

// ============================================================
// Anti-Revoke: block incoming delete-message updates from server.
// Strategy: Replace the update constructor word with an unknown
// dummy value (0x00000001) so Telegram discards the entire update.
// Zeroing IDs is unreliable — killing the constructor is definitive.
//
// updateDeleteMessages       constructor: -1576161051 (0xA20DB722)
// updateDeleteChannelMessages constructor: -1020437742 (0xC37521C9)
// ============================================================

#define kUpdateDeleteMessages -1576161051
#define kUpdateDeleteChannelMessages -1020437742

#define kUpdateEditMessage -469536605
#define kUpdateEditChannelMessage 457133559

#define kMessageConstructor -356721331
#define kChatConstructor 1103884886
#define kChannelConstructor 1954681982

#define kVectorConstructor 481674261

// Dummy constructor Telegram will not recognize — causes update to be silently
// skipped
#define kDummyConstructor 0x00000001

// gzip_packed#3072cfa1 — Telegram wraps large updates in gzip to save bandwidth
#define kGzipPackedCtor ((int32_t)0x3072CFA1)

static NSData *mxDecompressIfGzip(NSData *data) {
  if (!data || data.length < 8)
    return nil;
  int32_t top4 = 0;
  memcpy(&top4, data.bytes, 4);
  if (top4 != kGzipPackedCtor)
    return nil;
  const uint8_t *b = (const uint8_t *)data.bytes;
  uint32_t offset = 4;
  uint32_t gzipLen = 0;
  uint8_t first = b[offset];
  if (first < 0xFE) {
    gzipLen = first;
    offset += 1;
  } else if (first == 0xFE && data.length > offset + 3) {
    gzipLen = (uint32_t)b[offset + 1] | ((uint32_t)b[offset + 2] << 8) |
              ((uint32_t)b[offset + 3] << 16);
    offset += 4;
  }
  if (gzipLen > 0 && offset + gzipLen <= data.length) {
    return decompressGzip(b + offset, gzipLen);
  }
  return nil;
}

    // ============================================================
    // decompressGzip — inflate a raw gzip/zlib byte stream.
    // Returns decompressed NSData, or nil on failure.
    // ============================================================

    static NSData *neutralizePayload(NSData *data, BOOL antiRevoke,
                                     BOOL antiSelfDestruct) {
  if (!data || data.length < 8)
    return nil;

  // Handle gzip_packed: Telegram compresses large updates to save bandwidth.
  // Decompress, patch inside, return the raw (uncompressed) data so MtProtoKit
  // can still parse it — it accepts raw TL objects regardless of prior
  // compression.
  {
    int32_t top4 = 0;
    memcpy(&top4, data.bytes, 4);
    if (top4 == kGzipPackedCtor && data.length >= 8) {
      const uint8_t *b = (const uint8_t *)data.bytes;
      uint32_t offset = 4;
      uint32_t gzipLen = 0;
      uint8_t first = b[offset];
      if (first < 0xFE) {
        gzipLen = first;
        offset += 1;
      } else if (first == 0xFE && data.length > offset + 3) {
        gzipLen = (uint32_t)b[offset + 1] | ((uint32_t)b[offset + 2] << 8) |
                  ((uint32_t)b[offset + 3] << 16);
        offset += 4;
      }
      if (gzipLen > 0 && offset + gzipLen <= data.length) {
        NSData *inner = decompressGzip(b + offset, gzipLen);
        NSData *patched = neutralizePayload(inner, antiRevoke,
                                            antiSelfDestruct);
        // Return the raw decompressed+patched TL — MtProtoKit handles it fine
        return patched ? patched : nil;
      }
    }
  }

  if (data.length < 16)
    return nil;

  // Fast exit: neither flag active, nothing to neutralize here.
  if (!antiRevoke && !antiSelfDestruct)
    return nil;

  const uint8_t *roBytes = (const uint8_t *)data.bytes;
  NSUInteger len = data.length;

  int32_t top_w = 0;
  memcpy(&top_w, roBytes, 4);
  // DO NOT scan file blobs (upload.file, upload.cdnFile, etc.) to prevent false
  // positives in binary media.
  if (top_w == 157948117 || top_w == -242427324 || top_w == -1449145777 ||
      top_w == 568808380 || top_w == -290921362) {
    return nil;
  }

  // Only allocate a mutable copy lazily when a deletion ID actually needs zeroing.
  NSMutableData *mData = nil;
  uint8_t *bytes = NULL;
  BOOL modified = NO;

  for (NSUInteger i = 0; i + 8 <= len; i += 4) {
    int32_t w = 0;
    memcpy(&w, roBytes + i, 4);

    // 1. Anti-Revoke & Anti-Self-Destruct: updateDeleteMessages#A20DB0E5
    // Layout: [ctor:4][vecCtor:4][count
    // N:4][id1:4]...[idN:4][pts:4][ptsCount:4]
    if (w == kUpdateDeleteMessages && i + 12 <= len) {
      int32_t vec = 0;
      memcpy(&vec, roBytes + i + 4, 4);
      if (vec == kVectorConstructor) {
        int32_t count = 0;
        memcpy(&count, roBytes + i + 8, 4);
        if (count > 0 && count <= 65536) {
          NSUInteger idsEnd = i + 12 + (NSUInteger)count * 4;
          if (idsEnd <= len) {
            NSMutableArray *deletedIdsArr = nil;
            Class tlParser = NSClassFromString(@"TLParser");
            for (int32_t k = 0; k < count; k++) {
              int32_t origId = 0;
              memcpy(&origId, roBytes + i + 12 + k * 4, 4);
              BOOL keep = [tlParser shouldKeepDeletedId:origId peer:0];
              if (!keep) continue;
              [tlParser addDeletedId:origId peer:0];
              if (antiRevoke) {
                if (!mData) {
                  mData = [NSMutableData dataWithData:data];
                  bytes = (uint8_t *)mData.mutableBytes;
                }
                if (!deletedIdsArr) deletedIdsArr = [NSMutableArray array];
                [deletedIdsArr addObject:@(origId)];
                int32_t zero = 0;
                memcpy(bytes + i + 12 + k * 4, &zero, 4);
                modified = YES;
                MX_LOG_DEBUG(MxLogCatAntiDelete, "Raw deletion neutralized");
              } else if (antiSelfDestruct &&
                         [tlParser isMessageSelfDestructing:@(origId)]) {
                if (!mData) {
                  mData = [NSMutableData dataWithData:data];
                  bytes = (uint8_t *)mData.mutableBytes;
                }
                int32_t zero = 0;
                memcpy(bytes + i + 12 + k * 4, &zero, 4);
                modified = YES;
              }
            }
            if (antiRevoke && deletedIdsArr.count > 0) {
              dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter]
                    postNotificationName:@"MxMessageDeletedRealtime"
                                  object:nil
                                userInfo:@{@"ids" : deletedIdsArr}];
              });
            }
          }
        }
      }
    }
    // Anti-Revoke & Anti-Self-Destruct: updateDeleteChannelMessages#C32D5B12
    // Layout: [ctor:4][channelId:8][vecCtor:4][count
    // N:4][ids][pts:4][ptsCount:4]
    else if (w == kUpdateDeleteChannelMessages && i + 20 <= len) {
      int32_t vec = 0;
      memcpy(&vec, roBytes + i + 12, 4);
      if (vec == kVectorConstructor) {
        int32_t count = 0;
        memcpy(&count, roBytes + i + 16, 4);
        if (count > 0 && count <= 65536) {
          NSUInteger idsEnd = i + 20 + (NSUInteger)count * 4;
          if (idsEnd <= len) {
            NSMutableArray *deletedIdsArr = nil;
            int64_t channelId = 0;
            memcpy(&channelId, roBytes + i + 4, 8);
            int64_t channelPeer = -(1000000000000LL + channelId);
            Class tlParser = NSClassFromString(@"TLParser");
            for (int32_t k = 0; k < count; k++) {
              int32_t origId = 0;
              memcpy(&origId, roBytes + i + 20 + k * 4, 4);
              BOOL keep = [tlParser shouldKeepDeletedId:origId peer:channelPeer];
              if (!keep) continue;
              [tlParser addDeletedId:origId peer:channelPeer];
              if (antiRevoke) {
                if (!mData) {
                  mData = [NSMutableData dataWithData:data];
                  bytes = (uint8_t *)mData.mutableBytes;
                }
                if (!deletedIdsArr) deletedIdsArr = [NSMutableArray array];
                [deletedIdsArr addObject:@(origId)];
                int32_t zero = 0;
                memcpy(bytes + i + 20 + k * 4, &zero, 4);
                modified = YES;
                MX_LOG_DEBUG(MxLogCatAntiDelete, "Raw channel deletion neutralized");
              } else if (antiSelfDestruct &&
                         [tlParser isMessageSelfDestructing:@(origId)]) {
                if (!mData) {
                  mData = [NSMutableData dataWithData:data];
                  bytes = (uint8_t *)mData.mutableBytes;
                }
                int32_t zero = 0;
                memcpy(bytes + i + 20 + k * 4, &zero, 4);
                modified = YES;
              }
            }
            if (antiRevoke && deletedIdsArr.count > 0) {
              dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter]
                    postNotificationName:@"MxMessageDeletedRealtime"
                                  object:nil
                                userInfo:@{@"ids" : deletedIdsArr}];
              });
            }
          }
        }
      }
    }
  }

  return modified ? mData : nil;
}

// ============================================================
// MTProto.parseMessage: receives raw TL bytes BEFORE the Swift
// API layer parses them into objects. This is the correct hook
// point for push updates (deleteMessages, editMessage, noforwards)
// because by the time MTIncomingMessage is created the body is
// already a pre-parsed ObjC/Swift object — not NSData.
// ============================================================
%hook MTProto

    - (id)parseMessage : (NSData *)data {
  if (data && data.length >= 4) {
    int32_t ctor = 0;
    memcpy(&ctor, data.bytes, 4);
    // Skip binary file blobs immediately (upload.file / upload.cdnFile, etc.)
    if (ctor == 157948117 || ctor == -242427324 || ctor == -1449145777 ||
        ctor == 568808380 || ctor == -290921362) {
      return %orig;
    }

    BOOL antiRevoke = atomic_load(&sMxAntiRevokeAny);
    BOOL antiSelfDestruct = atomic_load(&sMxAntiSelfDestruct);
    BOOL modified = NO;
    BOOL parsed = NO;
    BOOL rawAttempted = NO;
    BOOL parsedStripped = NO;
    BOOL rawModified = NO;

    // Decompress once; the parsed path handles deletions, TTL and edits.
    // The raw byte scan is only a fallback for payloads TLParser cannot parse.
    if (antiRevoke || antiSelfDestruct || mxNeedsResponsePatching()) {
      NSData *uncompressed = mxDecompressIfGzip(data) ?: data;
      if (mxNeedsResponsePatching()) {
        BOOL didParse = NO;
        id networkContext = nil;
        @try {
          id protoSelf = (id)self;
          SEL ctxSel = NSSelectorFromString(@"context");
          if ([protoSelf respondsToSelector:ctxSel]) {
            networkContext = ((id (*)(id, SEL))objc_msgSend)(protoSelf, ctxSel);
          }
        } @catch (NSException *ignored) {}
        NSData *strippedData =
            [TLParser stripAntiSelfDestruct:uncompressed didParse:&didParse networkContext:networkContext];
        parsed = didParse;
        if (strippedData) {
          parsedStripped = YES;
          MX_LOG(MxLogLevelDebug, MxLogCatAntiDelete, "parseMessage stripped payload", NULL, NULL, -1.0, (int64_t)strippedData.length, NULL);
          MX_LOG_DEBUG(MxLogCatAntiDelete, "parseMessage TTL stripped");
          data = strippedData;
          modified = YES;
        }
      }
      if (!parsed && (antiRevoke || antiSelfDestruct)) {
        rawAttempted = YES;
        NSData *modifiedData = neutralizePayload(
            uncompressed, antiRevoke, antiSelfDestruct);
        if (modifiedData) {
          rawModified = YES;
          MX_LOG_DEBUG(MxLogCatAntiDelete, "parseMessage neutralized");
          data = modifiedData;
          modified = YES;
        }
      }
    }

    if (MxTestRecorderIsActive() && (parsedStripped || rawModified)) {
      const char *path = parsedStripped ? "parsed" : (rawAttempted ? (rawModified ? "raw_modified" : "raw_noop") : "none");
      MxTestRecorderTraceHook("hook_parse", "parseMessage", path, "unknown",
                              parsed ? 1 : 0, (parsedStripped || rawModified) ? 1 : 0);
      if (rawAttempted) {
        MxTestRecorderTraceHook("raw_fallback", "parseMessage", "raw", "unknown",
                                parsed ? 1 : 0, rawModified ? 1 : 0);
      }
    }

    if (modified) {
      return %orig(data);
    }
  }
  return %orig;
}

%end

%end // MainAppHooks

%ctor {
  if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) {
    return;
  }
  mxRefreshHooksPrefs();
  mxSyncSettingsToSharedGroup();
  [[NSNotificationCenter defaultCenter]
      addObserverForName:NSUserDefaultsDidChangeNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *note) {
                if (note.object && note.object != [NSUserDefaults standardUserDefaults]) {
                  return;
                }
                mxRefreshHooksPrefs();
                mxSyncSettingsToSharedGroup();
              }];
  [[NSNotificationCenter defaultCenter]
      addObserverForName:UIApplicationWillEnterForegroundNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *note) {
                [TLParser importBackgroundNotificationCache];
              }];
  [[NSNotificationCenter defaultCenter]
      addObserverForName:UIApplicationDidBecomeActiveNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *note) {
                [TLParser refreshFeatureFlags];
                [TLParser importBackgroundNotificationCache];
              }];
  // Flush queued JSON writes before iOS suspends the process.
  [[NSNotificationCenter defaultCenter]
      addObserverForName:UIApplicationDidEnterBackgroundNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *note) {
                UIApplication *app = UIApplication.sharedApplication;
                __block UIBackgroundTaskIdentifier bgTask = UIBackgroundTaskInvalid;
                bgTask = [app beginBackgroundTaskWithExpirationHandler:^{
                  if (bgTask != UIBackgroundTaskInvalid) {
                    [app endBackgroundTask:bgTask];
                    bgTask = UIBackgroundTaskInvalid;
                  }
                }];
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                  [TLParser flushPendingWrites];
                  if (bgTask != UIBackgroundTaskInvalid) {
                    [app endBackgroundTask:bgTask];
                    bgTask = UIBackgroundTaskInvalid;
                  }
                });
              }];
  %init(MainAppHooks);
  MxDebugLogSetModuleStatus("Hooks", YES, "MainAppHooks initialized");
  MX_LOG_INFO(MxLogCatCore, "Mx initialized");
  MX_LOG_INFO(MxLogCatHooks, "MainAppHooks installed");
  // Load persisted deleted-message IDs from UserDefaults into memory on launch.
  [TLParser loadPersistedIds];
  [TLParser importBackgroundNotificationCache];
}
