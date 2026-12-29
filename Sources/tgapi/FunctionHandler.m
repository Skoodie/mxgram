#import "Headers.h"
#import "GhostExceptions.h"
#import <objc/runtime.h>
#include <stdatomic.h>

static NSData *mxAffectedMessagesEmpty(void) {
    static NSData *data = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uint8_t bytes[] = {0x85, 0x91, 0xD1, 0x84, 0, 0, 0, 0, 0, 0, 0, 0};
        data = [NSData dataWithBytes:bytes length:sizeof(bytes)];
    });
    return data;
}

static NSData *mxEmptyVector(void) {
    static NSData *data = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uint8_t bytes[] = {0x15, 0xC4, 0xB5, 0x1C, 0, 0, 0, 0};
        data = [NSData dataWithBytes:bytes length:sizeof(bytes)];
    });
    return data;
}

static NSData *mxEmptySponsored(void) {
    static NSData *data = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uint8_t bytes[] = {0x0F, 0x49, 0x39, 0x18};
        data = [NSData dataWithBytes:bytes length:sizeof(bytes)];
    });
    return data;
}

NSData *boolTrue() {
    static NSData *data = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uint8_t bytes[] = {0xB5, 0x75, 0x72, 0x99}; // boolTrue#997275b5
        data = [NSData dataWithBytes:bytes length:sizeof(bytes)];
    });
    return data;
}

NSData *boolFalse() {
    static NSData *data = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uint8_t bytes[] = {0x37, 0x97, 0x79, 0xBC}; // boolFalse#bc799737
        data = [NSData dataWithBytes:bytes length:sizeof(bytes)];
    });
    return data;
}

// Handlers
void handleOnlineStatus(MTRequest *request, NSData *payload) {
	NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
	if (![defaults boolForKey:kGhostModeEnabled]) {
		MX_LOG_VERBOSE(MxLogCatGhost, "Online status ignored");
		return;
	}

	if (payload.length < 4) return;

	NSData *isOfflineData = [payload subdataWithRange:NSMakeRange(payload.length - 4, 4)];
	uint32_t isOffline = 0;
	[isOfflineData getBytes:&isOffline length:4];

	BOOL wantsHidden = [defaults boolForKey:kDisableOnlineStatus];
	// 3162085175 == 0xBC799737 == boolFalse, i.e. offline:false — the client is
	// announcing that it just came online.
	BOOL goingOnline = (isOffline == 3162085175);

	if (goingOnline && wantsHidden) {
		request.fakeData = boolTrue();
		MX_LOG_INFO(MxLogCatGhost, "Online status blocked");
	} else {
		MX_LOG_VERBOSE(MxLogCatGhost, "Online status passed");
	}
}

// Walks an InputPeer, advancing *offset past it.
//
// outUserId, when non-NULL, receives the target user_id for inputPeerUser and
// inputPeerUserFromMessage, and 0 for every other peer type. Ghost Exceptions
// only cover user peers (see GhostExceptions.h), so group/channel constructors
// deliberately report 0 rather than their chat_id/channel_id.
static void read_Input_Peer_impl(NSData *data, int *offset, int64_t *outUserId, int depth) {
	#define InputPeerEmpty 2134579434
	#define InputPeerSelf 2107670217
	#define InputPeerChat 900291769
	#define InputPeerUser -571955892
	#define InputPeerChannel 666680316
	#define InputPeerUserFromMessage -1468331492
	#define InputPeerChannelFromMessage -1121318848

	if (outUserId) *outUserId = 0;
	if (!data || !offset || depth > 8) return;

	// A truncated payload must not read past the buffer.
	if (*offset < 0 || (NSUInteger)(*offset) + 4 > data.length) return;

	int32_t peerConstructorID = 0;
	[data getBytes:&peerConstructorID range:NSMakeRange(*offset, 4)];
	*offset += 4;

	switch (peerConstructorID) {
		case InputPeerEmpty:
		case InputPeerSelf:
		    return;
		case InputPeerChat:
		    if ((NSUInteger)(*offset) + 8 > data.length) {
		        *offset = (int)data.length;
		        return;
		    }
		    *offset += 8;
		    return;
		case InputPeerUser:
		    // inputPeerUser#dde8a54c user_id:long access_hash:long
		    if ((NSUInteger)(*offset) + 16 > data.length) {
		        *offset = (int)data.length;
		        return;
		    }
		    if (outUserId) {
		        [data getBytes:outUserId range:NSMakeRange(*offset, 8)];
		    }
		    *offset += 16;
		    return;
		case InputPeerChannel:
		    if ((NSUInteger)(*offset) + 16 > data.length) {
		        *offset = (int)data.length;
		        return;
		    }
		    *offset += 16;
		    return;
		case InputPeerUserFromMessage: {
		    // inputPeerUserFromMessage#a87b0a1c peer:InputPeer msg_id:int user_id:long
		    // Discard the nested peer's ID (enclosing channel/group), then read
		    // user_id (8 bytes) right after msg_id (4 bytes).
		    read_Input_Peer_impl(data, offset, NULL, depth + 1);
		    if (*offset < 0 || (NSUInteger)(*offset) + 12 > data.length) {
		        *offset = (int)data.length;
		        return;
		    }
		    *offset += 4; // msg_id:int
		    if (outUserId) {
		        [data getBytes:outUserId range:NSMakeRange(*offset, 8)];
		    }
		    *offset += 8; // user_id:long
		    return;
		}
		case InputPeerChannelFromMessage:
		    // inputPeerChannelFromMessage#bd2a0840 peer:InputPeer msg_id:int channel_id:long
		    read_Input_Peer_impl(data, offset, NULL, depth + 1);
		    if (*offset < 0 || (NSUInteger)(*offset) + 12 > data.length) {
		        *offset = (int)data.length;
		        return;
		    }
		    *offset += 12;
		    return;
		default:
		    return;
	}
}

void read_Input_Peer(NSData *data, int *offset, int64_t *outUserId) {
	read_Input_Peer_impl(data, offset, outUserId, 0);
}

// YES when this peer is on the Ghost Exceptions list and must therefore see
// your real activity.
static BOOL isGhostException(int64_t userId) {
	BOOL hit = userId != 0 && [MxGhostExceptions containsPeerId:userId];
	if (hit) {
		MX_LOG_DEBUG(MxLogCatGhost, "Ghost exception matched");
	}
	return hit;
}

void handleSetTyping(MTRequest *request, NSData *payload) {
	if (!payload || payload.length < 12) return;
	NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
	if (![defaults boolForKey:kGhostModeEnabled]) return;

	int offset = 0;
	offset += 4; // Skip First 4 Bytes of constructor id;
	if ((NSUInteger)offset + 4 > payload.length) return;
	int32_t flags = 0;
	[payload getBytes:&flags range:NSMakeRange(offset, 4)];
	offset += 4;

	int64_t peerUserId = 0;
	read_Input_Peer(payload, &offset, &peerUserId); // Read Peer

	MX_LOG_VERBOSE(MxLogCatGhost, "Typing action evaluated");

	// Ghost Exception: this peer keeps seeing your real typing indicators.
	if (isGhostException(peerUserId)) return;

	if ((flags & (1 << 0)) != 0) {
		offset += 4; // Topic id
	}

	if (offset < 0 || (NSUInteger)offset + 4 > payload.length) return;
	int32_t actionID = 0;
	[payload getBytes:&actionID range:NSMakeRange(offset, 4)];

	bool shouldBlockAction = false;
	
	//customLog(@"Handle Set Typing action : %d actionData:%@", actionID, [payload description]);
	switch (actionID) {
		case kActionIDTyping:
		shouldBlockAction = [defaults boolForKey:kDisableTypingStatus];
		  break;
		case kActionIDRecordingVideo:
		  shouldBlockAction = [defaults boolForKey:kDisableRecordingVideoStatus];
		  break;
		case kActionIDUploadingVideo:
		  shouldBlockAction = [defaults boolForKey:kDisableUploadingVideoStatus];
		  break;
		case kActionIDRecordingAudio:
		  shouldBlockAction = [defaults boolForKey:kDisableRecordingVoiceStatus];
		  break;
		case kActionIDUploadingVoice:
		  shouldBlockAction = [defaults boolForKey:kDisableUploadingVoiceStatus];
		  break;
		case kActionIDUploadingPhoto:
		  shouldBlockAction = [defaults boolForKey:kDisableUploadingPhotoStatus];
		  break;
		case kActionIDUploadingFile:
		  shouldBlockAction = [defaults boolForKey:kDisableUploadingFileStatus];
		  break;
		case kActionIDChoosingLocation:
		  shouldBlockAction = [defaults boolForKey:kDisableChoosingLocationStatus];
		  break;
		case kActionIDChoosingContact:
		  shouldBlockAction = [defaults boolForKey:kDisableChoosingContactStatus];
		  break;
		case kActionIDPlayingGame:
		  shouldBlockAction = [defaults boolForKey:kDisablePlayingGameStatus];
		  break;
		case kActionIDRecordingRoundVideo:
		  shouldBlockAction = [defaults boolForKey:kDisableRecordingRoundVideoStatus];
		  break;
		case kActionIDUploadingRoundVideo:
		  shouldBlockAction = [defaults boolForKey:kDisableUploadingRoundVideoStatus];
		  break;
		case kActionIDSpeakingInGroupCall:
		  shouldBlockAction = [defaults boolForKey:kDisableSpeakingInGroupCallStatus];
		  break;
		case kActionIDReserverHistoryImport:
		  shouldBlockAction = [defaults boolForKey:@"reserverHistroyImport"];
		  break;
		case kActionIDChoosingSticker:
		  shouldBlockAction = [defaults boolForKey:kDisableChoosingStickerStatus];
		  break;
		case kActionIDEmojiInteraction:
		  shouldBlockAction = [defaults boolForKey:kDisableEmojiInteractionStatus];
		  break;
		case kActionIDEmojiAcknowledgement:
		  shouldBlockAction = [defaults boolForKey:kDisableEmojiAcknowledgementStatus];
		  break;
	}
	
	if (shouldBlockAction) {
		request.fakeData = boolTrue();
	}
}

@interface MxPendingRead : NSObject
@property (nonatomic, copy) NSData *payload;
@property (nonatomic, assign) int32_t maxId;
@property (nonatomic, assign) uint64_t generation;
@property (nonatomic, assign) BOOL replayed;
@property (nonatomic, copy) NSString *opId;
@property (nonatomic, strong) id metadata;
@property (nonatomic, strong) id shortMetadata;
@property (nonatomic, copy) id (^responseParser)(NSData *);
@property (nonatomic, weak) MTRequestMessageService *service;
@end

@implementation MxPendingRead
@end

static id sPendingLock = nil;
static uint64_t sPendingGeneration = 0;
// Weak MTContext* -> (NSNumber(peerUserId) -> MxPendingRead*)
// Weak keys automatically drop state when an account's MTContext is torn down
// on logout, and strictly isolate concurrent/background requests per account.
static NSMapTable<id, NSMutableDictionary<NSNumber *, MxPendingRead *> *> *sPendingReadsByContext = nil;

static void mxEnsurePendingStorage(void) {
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		sPendingLock = [NSObject new];
		sPendingReadsByContext = [NSMapTable weakToStrongObjectsMapTable];
	});
}

static id mxFallbackContext(void) {
	static id fallback = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{ fallback = [NSObject new]; });
	return fallback;
}

void mxClearAllPendingReadReceipts(void) {
	mxEnsurePendingStorage();
	@synchronized(sPendingLock) {
		sPendingGeneration++;
		[sPendingReadsByContext removeAllObjects];
	}
	MX_LOG_INFO(MxLogCatReadOnReply, "Pending reads cleared");
}

static void mxSavePendingRead(id accountContext,
                              int64_t peerUserId,
                              MTRequest *request,
                              NSData *payload,
                              int32_t maxId,
                              MTRequestMessageService *service) {
	if (peerUserId == 0 || !payload || !service) return;
	mxEnsurePendingStorage();
	id keyCtx = accountContext ?: mxFallbackContext();
	NSString *savedOpId = nil;
	BOOL replacedExisting = NO;
	@synchronized(sPendingLock) {
		NSMutableDictionary<NSNumber *, MxPendingRead *> *perPeer = [sPendingReadsByContext objectForKey:keyCtx];
		if (!perPeer) {
			perPeer = [NSMutableDictionary dictionary];
			[sPendingReadsByContext setObject:perPeer forKey:keyCtx];
		}
		NSNumber *peerKey = @(peerUserId);
		MxPendingRead *existing = perPeer[peerKey];
		if (existing && maxId > 0 && existing.maxId >= maxId) {
			MX_LOG(MxLogLevelVerbose, MxLogCatReadOnReply, "Pending read kept existing", "not_newer", NULL, -1.0, INT64_MIN, existing.opId.UTF8String);
			return;
		}
		replacedExisting = (existing != nil);
		char opBuf[9];
		MxDebugLogNewOpId(opBuf);
		savedOpId = [NSString stringWithUTF8String:opBuf];
		MxPendingRead *pending = [MxPendingRead new];
		pending.payload = [payload copy];
		pending.maxId = maxId;
		pending.generation = sPendingGeneration;
		pending.replayed = NO;
		pending.opId = savedOpId;
		pending.metadata = request.metadata;
		pending.shortMetadata = request.shortMetadata;
		pending.responseParser = request.responseParser;
		pending.service = service;
		perPeer[peerKey] = pending;
	}
	MX_LOG(MxLogLevelDebug, MxLogCatReadOnReply, "Pending read saved", replacedExisting ? "updated_higher_max_id" : "new_pending", NULL, -1.0, INT64_MIN, savedOpId.UTF8String);
}

static MxPendingRead *mxPeekPendingRead(id accountContext, int64_t peerUserId) {
	if (peerUserId == 0) return nil;
	mxEnsurePendingStorage();
	id keyCtx = accountContext ?: mxFallbackContext();
	@synchronized(sPendingLock) {
		NSMutableDictionary<NSNumber *, MxPendingRead *> *perPeer = [sPendingReadsByContext objectForKey:keyCtx];
		if (!perPeer) return nil;
		return perPeer[@(peerUserId)];
	}
}

static BOOL mxClaimPendingReadForReplay(id accountContext,
                                        int64_t peerUserId,
                                        MxPendingRead *captured) {
	if (peerUserId == 0 || !captured) return NO;
	mxEnsurePendingStorage();
	id keyCtx = accountContext ?: mxFallbackContext();
	@synchronized(sPendingLock) {
		if (captured.replayed || captured.generation != sPendingGeneration) {
			MX_LOG(MxLogLevelDebug, MxLogCatReadOnReply, "Pending replay skipped", captured.replayed ? "already_replayed" : "stale_generation", NULL, -1.0, INT64_MIN, captured.opId.UTF8String);
			return NO;
		}
		captured.replayed = YES;
		NSMutableDictionary<NSNumber *, MxPendingRead *> *perPeer = [sPendingReadsByContext objectForKey:keyCtx];
		if (perPeer) {
			NSNumber *peerKey = @(peerUserId);
			// Leave any newer pending read (higher maxId) intact so a message
			// arriving while this reply was in flight stays unread.
			if (perPeer[peerKey] == captured) {
				[perPeer removeObjectForKey:peerKey];
				if (perPeer.count == 0) {
					[sPendingReadsByContext removeObjectForKey:keyCtx];
				}
			}
		}
		return YES;
	}
}

static void mxReplayPendingRead(MxPendingRead *pending, id accountContext) {
	if (!pending || !pending.payload || !pending.responseParser) return;
	MTRequestMessageService *service = pending.service;
	if (!service) return;
	Class reqCls = NSClassFromString(@"MTRequest");
	if (!reqCls) return;
	MTRequest *replayReq = [[reqCls alloc] init];
	if (!replayReq) return;
	[replayReq setPayload:pending.payload
	             metadata:pending.metadata
	        shortMetadata:pending.shortMetadata
	       responseParser:pending.responseParser];
	replayReq.completed = ^(__unused id r, __unused MTRequestResponseInfo *i, __unused MTRpcError *e) {};
	mxAllowReadReceiptRequest(replayReq);
	[service addRequest:replayReq];
	MX_LOG(MxLogLevelInfo, MxLogCatReadOnReply, "Pending read replayed", "reply_succeeded", NULL, -1.0, INT64_MIN, pending.opId.UTF8String);
}

void mxMarkPeerReplied(NSData *payload) {
	// Kept for header/binary compatibility. Actual Read on Reply replay is now
	// driven by mxWrapReplyRequest upon successful completion (error == nil)
	// scoped to the request's MTContext.
	(void)payload;
}

static const void *kMxReadReceiptDecisionKey = &kMxReadReceiptDecisionKey;
static const void *kMxReplyWrappedKey = &kMxReplyWrappedKey;
// Values stored under kMxReadReceiptDecisionKey:
//   @1 = allow readHistory through
//   @2 = block readHistory (fake empty affectedMessages)
static const NSInteger kMxReadDecisionAllow = 1;
static const NSInteger kMxReadDecisionBlock = 2;

void mxAllowReadReceiptRequest(MTRequest *request) {
	if (!request) return;
	@synchronized(request) {
		request.fakeData = nil;
		objc_setAssociatedObject(request, kMxReadReceiptDecisionKey, @(kMxReadDecisionAllow), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
}

void mxResetReadReceiptDecision(MTRequest *request) {
	if (!request) return;
	@synchronized(request) {
		// Only clear fakeData if it was set by handleMessageReadReceipt itself.
		// Never wipe fakeData installed by other handlers (typing/online/ads).
		NSNumber *prev = objc_getAssociatedObject(request, kMxReadReceiptDecisionKey);
		if (prev && prev.integerValue == kMxReadDecisionBlock) {
			request.fakeData = nil;
		}
		objc_setAssociatedObject(request, kMxReadReceiptDecisionKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		objc_setAssociatedObject(request, kMxReplyWrappedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
}

void mxWrapReplyRequest(MTRequest *request, id accountContext, MTRequestMessageService *service) {
	if (!request || !request.payload || request.payload.length < 12) return;
	if (![[NSUserDefaults standardUserDefaults] boolForKey:kReadOnReply]) return;

	int offset = 8; // 4 bytes constructor + 4 bytes flags
	int64_t peerUserId = 0;
	read_Input_Peer(request.payload, &offset, &peerUserId);
	if (peerUserId == 0) return;

	@synchronized(request) {
		if (objc_getAssociatedObject(request, kMxReplyWrappedKey)) return;
		objc_setAssociatedObject(request, kMxReplyWrappedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

		// Snapshot the pending read present when the reply starts sending so a
		// newer incoming message arriving before completion stays unread.
		MxPendingRead *capturedPending = mxPeekPendingRead(accountContext, peerUserId);
		NSString *capturedOpId = capturedPending.opId;
		void (^origCompleted)(id, MTRequestResponseInfo *, MTRpcError *) = [request.completed copy];
		BOOL hadContext = (accountContext != nil);
		__weak id weakContext = accountContext;
		request.completed = ^(id boxedResponse, MTRequestResponseInfo *info, MTRpcError *error) {
			if (error) {
				MX_LOG(MxLogLevelWarning, MxLogCatReadOnReply, "Reply failed", "rpc_error", NULL, -1.0, INT64_MIN, capturedOpId.UTF8String);
			} else if ([[NSUserDefaults standardUserDefaults] boolForKey:kReadOnReply] && capturedPending) {
				id ctx = weakContext;
				if (!hadContext || ctx != nil) {
					if (mxClaimPendingReadForReplay(ctx, peerUserId, capturedPending)) {
						mxReplayPendingRead(capturedPending, ctx);
					}
				} else {
					MX_LOG(MxLogLevelDebug, MxLogCatReadOnReply, "Reply context released", "context_deallocated", NULL, -1.0, INT64_MIN, capturedOpId.UTF8String);
				}
			}
			if (origCompleted) {
				origCompleted(boxedResponse, info, error);
			}
		};
	}
}

void handleMessageReadReceipt(MTRequest *request, NSData *payload, id accountContext, MTRequestMessageService *service) {
	if (!request || !payload || payload.length < 4) return;

	@synchronized(request) {
		// Idempotent per MTRequest: repeated calls for the same request reuse
		// the stored decision without mutating pending read state.
		NSNumber *existing = objc_getAssociatedObject(request, kMxReadReceiptDecisionKey);
		if (existing) {
			if (existing.integerValue == kMxReadDecisionBlock && !request.fakeData) {
				request.fakeData = mxAffectedMessagesEmpty();
			}
			return;
		}

		NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
		BOOL readOnReply = [defaults boolForKey:kReadOnReply];
		BOOL hideRead = [defaults boolForKey:kGhostModeEnabled] &&
		                [defaults boolForKey:kDisableMessageReadReceipt];
		if (!hideRead && !readOnReply) {
			objc_setAssociatedObject(request, kMxReadReceiptDecisionKey, @(kMxReadDecisionAllow), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			return;
		}

		// messages.readHistory#0e306d3a peer:InputPeer max_id:int
		int offset = 4; // skip constructor id
		int64_t peerUserId = 0;
		read_Input_Peer(payload, &offset, &peerUserId);
		int32_t maxId = 0;
		if (offset >= 0 && (NSUInteger)offset + 4 <= payload.length) {
			[payload getBytes:&maxId range:NSMakeRange(offset, 4)];
		}

		// Read on Reply only supports user-addressed dialogs (inputPeerUser and
		// inputPeerUserFromMessage). For groups/channels (peerUserId == 0),
		// fall back to standard Ghost Mode behavior so groups are never locked
		// unread when Ghost Mode is off.
		BOOL readOnReplyApplies = readOnReply && (peerUserId != 0);
		if (!hideRead && !readOnReplyApplies) {
			objc_setAssociatedObject(request, kMxReadReceiptDecisionKey, @(kMxReadDecisionAllow), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			MX_LOG_VERBOSE(MxLogCatGhost, "Read receipt allowed");
			return;
		}

		if (isGhostException(peerUserId)) {
			objc_setAssociatedObject(request, kMxReadReceiptDecisionKey, @(kMxReadDecisionAllow), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
			MX_LOG_DEBUG(MxLogCatGhost, "Read receipt exception allow");
			return;
		}

		if (readOnReplyApplies) {
			mxSavePendingRead(accountContext, peerUserId, request, payload, maxId, service);
		}

		request.fakeData = mxAffectedMessagesEmpty();
		objc_setAssociatedObject(request, kMxReadReceiptDecisionKey, @(kMxReadDecisionBlock), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		MX_LOG_DEBUG(MxLogCatGhost, readOnReplyApplies ? "Read receipt held pending" : "Read receipt blocked");
	}
}

void handleStoriesReadReceipt(MTRequest *request, NSData *payload) {
	NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
	if (![defaults boolForKey:kGhostModeEnabled]) return;
	if ([defaults boolForKey:kDisableStoriesReadReceipt]) {
		request.fakeData = mxEmptyVector();
	}
}

void handleGetSponsoredMessages(MTRequest *request, NSData *payload) {
	if ([[NSUserDefaults standardUserDefaults] boolForKey:kDisableAllAds]) {
		request.fakeData = mxEmptySponsored();
	}
}

void handleChannelsReadReceipt(MTRequest *request, NSData *payload) {
	NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
	if (![defaults boolForKey:kGhostModeEnabled]) return;
	if ([defaults boolForKey:kDisableMessageReadReceipt]) {
		request.fakeData = boolTrue();
	}
}

void handleSendScreenshotNotification(MTRequest *request, NSData *payload) {
	if ([[NSUserDefaults standardUserDefaults] boolForKey:kDisableScreenshotNotification]) {
		request.fakeData = boolTrue();
	}
}

// Anti-Self-Destruct: intercept messages.readMessageContents
// This call tells the server a TTL/disappearing message was opened.
// Blocking it prevents the server from starting the deletion timer.
// The media can be viewed locally without triggering server-side expiry.
void handleReadMessageContents(MTRequest *request, NSData *payload) {
	NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
	if ([defaults boolForKey:kAntiSelfDestruct] ||
	    [defaults boolForKey:kKeepVoiceUnplayed]) {
		request.fakeData = mxAffectedMessagesEmpty();
	}
}

void handleChannelsReadMessageContents(MTRequest *request, NSData *payload) {
	NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
	if ([defaults boolForKey:kAntiSelfDestruct] ||
	    [defaults boolForKey:kKeepVoiceUnplayed]) {
		request.fakeData = boolTrue();
	}
}