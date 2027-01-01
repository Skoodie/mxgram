/*
 * Direct Objective-C regression tests for Sources/tgapi/FunctionHandler.m.
 *
 * Build & run on macOS (or Linux with GNUstep/libobjc2):
 *   clang -fobjc-arc -framework Foundation \
 *     -ISources/tgapi \
 *     tests/test_function_handler.m \
 *     Sources/tgapi/FunctionHandler.m \
 *     Sources/tgapi/GhostExceptions.m \
 *     -o /tmp/test_function_handler && /tmp/test_function_handler
 */
#import <Foundation/Foundation.h>
#import <assert.h>
#import <stdio.h>
#import "../Sources/tgapi/Headers.h"
#import "../Sources/tgapi/GhostExceptions.h"

// Explicit identities for the native fixture; production resolves real MTContext.
@implementation TLParser
+ (int64_t)confirmedActiveAccountId { return 100; }
+ (int64_t)accountIdForNetworkContext:(id)context {
    if ([context isKindOfClass:NSNumber.class]) return [context longLongValue];
    return context ? 100 : 0;
}
@end

@implementation MTRpcError
- (id)initWithErrorCode:(int)code errorDescription:(id)desc { return [super init]; }
@end

@implementation MTRequestResponseInfo
- (id)initWithNetworkType:(int)a timestamp:(CGFloat)b duration:(CGFloat)c { return [super init]; }
@end

@implementation MTRequest
- (void)setPayload:(NSData *)payload
          metadata:(id)metadata
     shortMetadata:(id)shortMetadata
    responseParser:(id (^)(NSData *))responseParser {
    self.payload = payload;
    self.metadata = metadata;
    self.shortMetadata = shortMetadata;
    _responseParser = responseParser;
}
@end

@interface FakeService : MTRequestMessageService
@property (nonatomic, strong) id accountContext;
@property (nonatomic, strong) NSMutableArray<MTRequest *> *forwardedRequests;
@property (nonatomic, assign) NSInteger blockedCount;
@end

@implementation FakeService
- (instancetype)initWithAccountContext:(id)ctx {
    self = [super init];
    if (self) {
        _accountContext = ctx;
        _forwardedRequests = [NSMutableArray array];
    }
    return self;
}
- (void)addRequest:(MTRequest *)request {
    if (!request.fakeData && request.payload.length >= 4) {
        int32_t fid = 0;
        [request.payload getBytes:&fid length:4];
        if (fid == kMessagesSendMessage || fid == kMessagesSendMedia || fid == kMessagesSendMultiMedia) {
            mxWrapReplyRequest(request, self.accountContext, self);
        } else if (fid == kMessagesReadHistory) {
            handleMessageReadReceipt(request, request.payload, self.accountContext, self);
        }
    }
    if (request.fakeData) {
        self.blockedCount++;
        return;
    }
    [self.forwardedRequests addObject:request];
}
@end

static NSData *packUser(int64_t uid) {
    NSMutableData *d = [NSMutableData data];
    int32_t ctor = -571955892;
    int64_t hash = 0x11223344;
    [d appendBytes:&ctor length:4];
    [d appendBytes:&uid length:8];
    [d appendBytes:&hash length:8];
    return d;
}

static NSData *packChat(int64_t cid) {
    NSMutableData *d = [NSMutableData data];
    int32_t ctor = 900291769;
    [d appendBytes:&ctor length:4];
    [d appendBytes:&cid length:8];
    return d;
}

static NSData *packChannel(int64_t cid) {
    NSMutableData *d = [NSMutableData data];
    int32_t ctor = 666680316;
    int64_t hash = 0x55667788;
    [d appendBytes:&ctor length:4];
    [d appendBytes:&cid length:8];
    [d appendBytes:&hash length:8];
    return d;
}

static NSData *packUserFromMessage(NSData *nested, int32_t msgId, int64_t uid) {
    NSMutableData *d = [NSMutableData data];
    int32_t ctor = -1468331492;
    [d appendBytes:&ctor length:4];
    [d appendData:nested];
    [d appendBytes:&msgId length:4];
    [d appendBytes:&uid length:8];
    return d;
}

static NSData *packReadHistory(NSData *peer, int32_t maxId) {
    NSMutableData *d = [NSMutableData data];
    int32_t ctor = kMessagesReadHistory;
    [d appendBytes:&ctor length:4];
    [d appendData:peer];
    [d appendBytes:&maxId length:4];
    return d;
}

static NSData *packSend(int32_t ctor, NSData *peer) {
    NSMutableData *d = [NSMutableData data];
    int32_t flags = 0;
    [d appendBytes:&ctor length:4];
    [d appendBytes:&flags length:4];
    [d appendData:peer];
    return d;
}

static MTRequest *makeRequest(NSData *payload) {
    MTRequest *r = [MTRequest new];
    [r setPayload:payload metadata:nil shortMetadata:nil responseParser:^id(NSData *d) { return d; }];
    r.completed = ^(id res, MTRequestResponseInfo *info, MTRpcError *err) {};
    return r;
}

static void resetDefaults(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:NO forKey:kGhostModeEnabled];
    [d setBool:NO forKey:kDisableMessageReadReceipt];
    [d setBool:NO forKey:kReadOnReply];
    mxClearAllPendingReadReceipts();
}

int main(void) {
    @autoreleasepool {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];

        // 1. inputPeerUserFromMessage extracts target user_id, not channel_id
        {
            NSData *p = packReadHistory(packUserFromMessage(packChannel(999), 12, 4242), 77);
            int off = 4;
            int64_t uid = 0;
            read_Input_Peer(p, &off, &uid);
            assert(uid == 4242);
            assert((NSUInteger)off == p.length - 4);
        }

        // 2. Group InputPeerChat NOT blocked when Ghost Mode OFF & Read on Reply ON
        {
            resetDefaults();
            [d setBool:YES forKey:kReadOnReply];
            NSObject *ctx = [NSObject new];
            FakeService *svc = [[FakeService alloc] initWithAccountContext:ctx];
            MTRequest *req = makeRequest(packReadHistory(packChat(555), 10));
            [svc addRequest:req];
            assert(req.fakeData == nil);
            assert(svc.forwardedRequests.count == 1);
        }

        // 3. Group InputPeerChat IS blocked when Ghost Mode ON & Hide Read ON
        {
            resetDefaults();
            [d setBool:YES forKey:kGhostModeEnabled];
            [d setBool:YES forKey:kDisableMessageReadReceipt];
            [d setBool:YES forKey:kReadOnReply];
            NSObject *ctx = [NSObject new];
            FakeService *svc = [[FakeService alloc] initWithAccountContext:ctx];
            MTRequest *req = makeRequest(packReadHistory(packChat(555), 10));
            [svc addRequest:req];
            assert(req.fakeData != nil);
            assert(svc.forwardedRequests.count == 0);
        }

        // 4. Read on Reply replays real readHistory after successful send; failed send does NOT replay
        {
            resetDefaults();
            [d setBool:YES forKey:kReadOnReply];
            NSObject *ctx = [NSObject new];
            FakeService *svc = [[FakeService alloc] initWithAccountContext:ctx];
            NSData *peer = packUser(1001);

            MTRequest *readReq = makeRequest(packReadHistory(peer, 100));
            [svc addRequest:readReq];
            assert(readReq.fakeData != nil);
            assert(svc.forwardedRequests.count == 0);

            // Failed send does not replay
            MTRequest *failedSend = makeRequest(packSend(kMessagesSendMessage, peer));
            [svc addRequest:failedSend];
            failedSend.completed(nil, nil, [MTRpcError new]);
            assert(svc.forwardedRequests.count == 1); // only send itself

            // Successful send replays exact readHistory(peer, 100)
            MTRequest *okSend = makeRequest(packSend(kMessagesSendMedia, peer));
            [svc addRequest:okSend];
            okSend.completed(@YES, nil, nil);
            assert(svc.forwardedRequests.count == 3); // failedSend + okSend + replayed readHistory

            // Next incoming message is blocked again
            MTRequest *nextRead = makeRequest(packReadHistory(peer, 105));
            [svc addRequest:nextRead];
            assert(nextRead.fakeData != nil);
        }

        // 5. Multi-account isolation: replying on ctxA must not replay pending read on ctxB
        {
            resetDefaults();
            [d setBool:YES forKey:kReadOnReply];
            NSObject *ctxA = [NSObject new];
            NSObject *ctxB = [NSObject new];
            FakeService *svcA = [[FakeService alloc] initWithAccountContext:ctxA];
            FakeService *svcB = [[FakeService alloc] initWithAccountContext:ctxB];
            NSData *peer = packUser(2002);

            [svcB addRequest:makeRequest(packReadHistory(peer, 50))];
            MTRequest *sendA = makeRequest(packSend(kMessagesSendMessage, peer));
            [svcA addRequest:sendA];
            sendA.completed(@YES, nil, nil);
            assert(svcB.forwardedRequests.count == 0);
        }

        // 6. mxResetReadReceiptDecision preserves fakeData owned by other handlers
        {
            resetDefaults();
            MTRequest *otherReq = makeRequest(packUser(1));
            NSData *sentinel = [@"other" dataUsingEncoding:NSUTF8StringEncoding];
            otherReq.fakeData = sentinel;
            mxResetReadReceiptDecision(otherReq);
            assert(otherReq.fakeData == sentinel);

            // But clears fakeData owned by handleMessageReadReceipt
            [d setBool:YES forKey:kReadOnReply];
            NSObject *ctx = [NSObject new];
            FakeService *svc = [[FakeService alloc] initWithAccountContext:ctx];
            MTRequest *readReq = makeRequest(packReadHistory(packUser(3003), 9));
            [svc addRequest:readReq];
            assert(readReq.fakeData != nil);
            mxResetReadReceiptDecision(readReq);
            assert(readReq.fakeData == nil);
        }

        // 7. Disabling Read on Reply clears pending reads
        {
            resetDefaults();
            [d setBool:YES forKey:kReadOnReply];
            NSObject *ctx = [NSObject new];
            FakeService *svc = [[FakeService alloc] initWithAccountContext:ctx];
            NSData *peer = packUser(4004);
            [svc addRequest:makeRequest(packReadHistory(peer, 20))];
            mxClearAllPendingReadReceipts();
            MTRequest *send = makeRequest(packSend(kMessagesSendMultiMedia, peer));
            [svc addRequest:send];
            send.completed(@YES, nil, nil);
            assert(svc.forwardedRequests.count == 1); // send only, no stale replay
        }

        // 8. Ghost Exceptions with inputPeerUserFromMessage
        {
            resetDefaults();
            [d setBool:YES forKey:kGhostModeEnabled];
            [d setBool:YES forKey:kDisableMessageReadReceipt];
            [MxGhostExceptions addPeerId:7777 name:@"Test" username:@"test"];
            NSObject *ctx = [NSObject new];
            FakeService *svc = [[FakeService alloc] initWithAccountContext:ctx];
            MTRequest *req = makeRequest(packReadHistory(packUserFromMessage(packChannel(123), 4, 7777), 30));
            [svc addRequest:req];
            assert(req.fakeData == nil);
            assert(svc.forwardedRequests.count == 1);
            // The same peer must not bypass Ghost for B or an unknown context.
            FakeService *other = [[FakeService alloc] initWithAccountContext:@200];
            MTRequest *otherRead = makeRequest(packReadHistory(packUser(7777), 30));
            [other addRequest:otherRead];
            assert(otherRead.fakeData != nil);
            assert(![MxGhostExceptions containsPeerId:7777 accountId:0]);
            assert([MxGhostExceptions containsPeerId:7777 accountId:100]);
            assert(![MxGhostExceptions containsPeerId:7777 accountId:200]);
            [MxGhostExceptions removePeerId:7777];
        }

        // 9. Mid-flight incoming message (higher maxId) stays unread when earlier reply finishes
        {
            resetDefaults();
            [d setBool:YES forKey:kReadOnReply];
            NSObject *ctx = [NSObject new];
            FakeService *svc = [[FakeService alloc] initWithAccountContext:ctx];
            NSData *peer = packUser(9001);

            [svc addRequest:makeRequest(packReadHistory(peer, 100))];
            MTRequest *reply1 = makeRequest(packSend(kMessagesSendMessage, peer));
            MTRequest *reply2 = makeRequest(packSend(kMessagesSendMessage, peer));
            [svc addRequest:reply1];
            [svc addRequest:reply2];

            // Newer message arrives while reply1/reply2 are in flight.
            [svc addRequest:makeRequest(packReadHistory(peer, 105))];

            reply1.completed(@YES, nil, nil);
            assert(svc.forwardedRequests.count == 3); // reply1 + reply2 + replayed readHistory(100)
            int32_t replayedMax = 0;
            NSData *replayedPayload = svc.forwardedRequests.lastObject.payload;
            [replayedPayload getBytes:&replayedMax range:NSMakeRange(replayedPayload.length - 4, 4)];
            assert(replayedMax == 100);

            // Parallel reply2 must NOT double-replay maxId 100 or consume maxId 105.
            reply2.completed(@YES, nil, nil);
            assert(svc.forwardedRequests.count == 3);

            // Next reply after msg 105 arrived replays maxId 105.
            MTRequest *reply3 = makeRequest(packSend(kMessagesSendMessage, peer));
            [svc addRequest:reply3];
            reply3.completed(@YES, nil, nil);
            assert(svc.forwardedRequests.count == 5); // + reply3 + replayed readHistory(105)
            replayedPayload = svc.forwardedRequests.lastObject.payload;
            [replayedPayload getBytes:&replayedMax range:NSMakeRange(replayedPayload.length - 4, 4)];
            assert(replayedMax == 105);
        }

        // 10. Toggle Read on Reply OFF -> ON mid-flight invalidates stale snapshot
        {
            resetDefaults();
            [d setBool:YES forKey:kReadOnReply];
            NSObject *ctx = [NSObject new];
            FakeService *svc = [[FakeService alloc] initWithAccountContext:ctx];
            NSData *peer = packUser(9002);
            [svc addRequest:makeRequest(packReadHistory(peer, 42))];
            MTRequest *inFlight = makeRequest(packSend(kMessagesSendMessage, peer));
            [svc addRequest:inFlight];
            mxClearAllPendingReadReceipts(); // simulates toggle OFF -> ON
            inFlight.completed(@YES, nil, nil);
            assert(svc.forwardedRequests.count == 1); // send only
        }

        printf("ALL 10 Objective-C regression tests passed!\n");
    }
    return 0;
}
