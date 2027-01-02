"""Native execution of production receipt policy, plus integration contracts.

Swift and Objective-C fixtures skip explicitly without the relevant toolchain.
These checks do not replace Theos/iPhone/two-session validation.
"""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Sources/tgapi"
POLICY = SRC / "MxContentReceiptPolicy.swift"
SWIFTC = shutil.which("swiftc")

HARNESS = r'''
import Foundation
import Dispatch
func i32(_ n: Int32) -> Data { var n = n.littleEndian; return withUnsafeBytes(of: &n) { Data($0) } }
func i64(_ n: Int64) -> Data { var n = n.littleEndian; return withUnsafeBytes(of: &n) { Data($0) } }
func channel(_ n: Int64) -> Data { i32(-212145112) + i64(n) + i64(123) }
func rpc(_ ids: [Int32], _ ch: Data? = nil) -> Data {
    var d = ch.map { i32(-357180360) + $0 } ?? i32(916930423)
    d += i32(481674261) + i32(Int32(ids.count))
    for n in ids { d += i32(n) }; return d
}
func remember(_ p: MxContentReceiptPolicy, _ account: Int64, _ peer: Int64, _ id: Int32,
              _ voice: Bool = false, _ timed: Bool = false) {
    p.remember(account: account, peer: peer, id: id, voice: voice, timed: timed, namespace: .normalCloud)
}
func filter(_ p: MxContentReceiptPolicy, _ d: Data, _ account: Int64 = 100,
            _ voice: Bool = true, _ timed: Bool = false) -> Data? {
    p.filteredPayload(d, account: account, keepVoice: voice, antiTimed: timed)
}
let p = MxContentReceiptPolicy()
let test = CommandLine.arguments[1]
if test == "namespace-default" {
    p.remember(account: 100, peer: 55, id: 1, voice: false, timed: false)
    p.remember(account: 100, peer: 55, id: 2, voice: false, timed: false, namespace: .excluded)
    precondition(filter(p, rpc([1, 2])) == nil)
    remember(p, 100, 55, 1)
    precondition(filter(p, rpc([1, 2])) == rpc([1]))
} else if test == "mixed" {
    remember(p, 100, 55, 1); remember(p, 100, 55, 2, true)
    remember(p, 100, 55, 3, false, true); remember(p, 100, 55, 4, true, true)
    precondition(filter(p, rpc([2, 1, 3, 1, 4])) == rpc([1, 3, 1]))
    precondition(filter(p, rpc([2, 1, 3, 1, 4]), 100, false, true) == rpc([2, 1, 1]))
    precondition(filter(p, rpc([2, 1, 3, 4]), 100, true, true) == rpc([1]))
    precondition(filter(p, rpc([2, 4])) == nil)
    remember(p, 100, 55, 2)
    precondition(filter(p, rpc([2])) == nil) // Stale ordinary must not downgrade.
    precondition(filter(p, Data([1, 2]), 0, false, false) == Data([1, 2]))
} else if test == "scopes" {
    remember(p, 100, 55, 7); remember(p, 100, -1_000_000_000_001, 7, true)
    remember(p, 100, -1_000_000_000_002, 7); remember(p, 200, -1_000_000_000_001, 7)
    precondition(filter(p, rpc([7])) == rpc([7]))
    precondition(filter(p, rpc([7], channel(1))) == nil)
    precondition(filter(p, rpc([7], channel(2))) == rpc([7], channel(2)))
    precondition(filter(p, rpc([7], channel(1)), 200) == rpc([7], channel(1)))
    precondition(filter(p, rpc([7]), 200) == nil)
    precondition(filter(p, rpc([7]), 0) == nil && filter(p, rpc([7]), 300) == nil)
    p.clear(account: 100)
    precondition(filter(p, rpc([7])) == nil)
    precondition(filter(p, rpc([7], channel(1)), 200) != nil)
} else if test == "ambiguity-eviction" {
    let q = MxContentReceiptPolicy(capacity: 2)
    remember(q, 100, 55, 7, true); remember(q, 100, -66, 7)
    precondition(filter(q, rpc([7])) == nil)
    remember(q, 100, -66, 8)
    precondition(filter(q, rpc([7])) == nil)
    remember(q, 100, -66, 9)
    precondition(filter(q, rpc([7])) == nil) // All facts evicted -> unknown.
    precondition(filter(q, rpc([8, 9])) == rpc([8, 9]))
    for capacity in [1, 2, 8] {
        let full = MxContentReceiptPolicy(capacity: capacity)
        remember(full, 100, 55, 7, true)
        if capacity > 1 {
            for id in 100..<(100 + capacity - 1) { remember(full, 100, 55, Int32(id)) }
        }
        // Inserting the conflicting ordinary fact evicts the protected sibling.
        remember(full, 100, -66, 7)
        precondition(filter(full, rpc([7])) == nil)
        remember(full, 100, -66, 7)
        precondition(filter(full, rpc([7])) == nil)
    }
} else if test == "unknown-replacement" {
    remember(p, 100, 55, 7)
    remember(p, 100, -1_000_000_000_001, 7)
    remember(p, 200, 55, 7)
    precondition(filter(p, rpc([7])) == rpc([7]))
    p.remember(account: 100, peer: 55, id: 7, voice: false, timed: false, unknown: true, namespace: .normalCloud)
    precondition(filter(p, rpc([7])) == nil)
    remember(p, 100, 55, 7) // A later stale/compact ordinary fact cannot downgrade unknown.
    precondition(filter(p, rpc([7])) == nil)
    precondition(filter(p, rpc([7]), 100, false, true) == nil)
    precondition(filter(p, rpc([7], channel(1))) == rpc([7], channel(1)))
    precondition(filter(p, rpc([7]), 200) == rpc([7]))
    p.remember(account: 100, peer: -1_000_000_000_001, id: 7, voice: false, timed: false, unknown: true, namespace: .normalCloud)
    remember(p, 100, -1_000_000_000_001, 7)
    precondition(filter(p, rpc([7], channel(1))) == nil)
    remember(p, 100, -66, 7)
    precondition(filter(p, rpc([7])) == nil) // Unknown must not erase cloud ambiguity.
    p.clear(account: 100)
    remember(p, 100, 55, 7)
    precondition(filter(p, rpc([7])) == rpc([7]))
} else if test == "malformed" {
    remember(p, 100, 55, 1)
    let valid = rpc([1])
    for n in 0..<valid.count { precondition(filter(p, Data(valid.prefix(n))) == nil) }
    precondition(filter(p, valid + Data([0])) == nil)
    for count: Int32 in [0, -1, 100001, 2] {
        precondition(filter(p, i32(916930423) + i32(481674261) + i32(count) + i32(1)) == nil)
    }
    for id: Int32 in [0, -1] { precondition(filter(p, rpc([id])) == nil) }
    for ch: Int64 in [0, -1, Int64.max] { precondition(filter(p, rpc([1], channel(ch))) == nil) }
    precondition(filter(p, Data(repeating: 0, count: 400513)) == nil)
    precondition(filter(p, rpc([99, 1])) == rpc([1]))
    remember(p, 0, 55, 99); remember(p, 100, 0, 99)
    precondition(filter(p, rpc([99])) == nil)
} else if test == "from-message" {
    remember(p, 100, -1_000_000_000_002, 1)
    remember(p, 100, -1_000_000_000_002, 2, true)
    var peers = [i32(2134579434), i32(2107670217), i32(900291769) + i64(4),
                 i32(-571955892) + i64(4) + i64(5), i32(666680316) + i64(4) + i64(5)]
    peers.append(i32(-1468331492) + peers[1] + i32(9) + i64(6))
    peers.append(i32(-1121318848) + peers[1] + i32(9) + i64(6))
    for peer in peers {
        let input = i32(1536380829) + peer + i32(99) + i64(2)
        precondition(filter(p, rpc([2, 1], input)) == rpc([1], input))
        for n in 0..<input.count { precondition(filter(p, rpc([1], Data(input.prefix(n)))) == nil) }
    }
    var nested = i32(2107670217)
    for _ in 0..<8 { nested = i32(-1468331492) + nested + i32(9) + i64(6) }
    precondition(filter(p, rpc([1], i32(1536380829) + nested + i32(9) + i64(2))) == nil)
} else if test == "atomic" {
    let batch = rpc(Array(repeating: 1, count: 2048))
    for _ in 0..<32 {
        let q = MxContentReceiptPolicy(); remember(q, 100, 55, 1)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { remember(q, 100, 55, 1, true); done.signal() }
        let result = filter(q, batch)
        precondition(result == nil || result == batch)
        precondition(done.wait(timeout: .now() + 10) == .success)
        precondition(filter(q, batch) == nil)
    }
} else { fatalError("unknown case") }
print("PASS")
'''


def receipt_recorder_harness():
    """Execute production recorder and entry gates, with only surrounding API/owner seams stubbed.

    This is not the full TL parser or generated API decoder. The RPC/raw prefixes,
    provenance gates, media classifier and scoped writer come from TLParser verbatim.
    """
    swift = (SRC / "TLParser.swift").read_text(encoding="utf-8")
    declarations = swift[swift.index('    private static let responseAccountGateKey ='):
                         swift.index('    // Storage follows the transport owner')]
    gates = swift[swift.index('    private static func pushResponseAccountGate('):
                  swift.index('    private static func responseAccountContextAllowed(')]
    recorder = swift[swift.index('    private static func contentReceiptMediaFacts('):
                     swift.index('    private static func rememberCompactContentReceipt(')]
    response = swift.split('    private static func handleResponseInternal(', 1)[1]
    response_entry = response.split('-> NSData? {', 1)[1].split('        if diagEnabled', 1)[0]
    raw = swift.split('    @objc static func stripAntiSelfDestruct(_ data: NSData,\n', 1)[1]
    raw_entry = raw.split('-> NSData? {', 1)[1].split('        var parsed = false', 1)[0]
    return r'''
import Foundation
// Boundary stubs: production policy/recorder/gates below remain unmodified.
enum Api {
    struct Audio { let flags: Int32 }
    struct Video { let flags: Int32 }
    enum DocumentAttribute { case documentAttributeAudio(Audio), documentAttributeVideo(Video), other }
    struct DocumentData { let attributes: [DocumentAttribute] }
    enum Document { case document(DocumentData), empty }
    struct DocumentMedia { let document: Document?; let ttlSeconds: Int32? }
    struct PhotoMedia { let video: Document?; let ttlSeconds: Int32? }
    struct PollMedia { let attachedMedia: MessageMedia? }
    indirect enum MessageMedia {
        case messageMediaDocument(DocumentMedia), messageMediaPhoto(PhotoMedia), messageMediaPoll(PollMedia)
        case messageMediaUnsupported, messageMediaPaidMedia, messageMediaInvoice, ordinary
    }
    struct MessageData {
        let id: Int32; let peerId: Int64; let media: MessageMedia?
        let ttlPeriod: Int32?; let flags: Int32; let flags2: Int32; let quickReplyShortcutId: Int32?
    }
    enum Message { case message(MessageData), empty }
}
final class MxSavedMediaLifecycle {
    final class Operation: NSObject {}
    func beginOperation(enabled: Bool) -> Operation? { return enabled ? Operation() : nil }
}
final class FixtureContextMap {
    var owners: [ObjectIdentifier: NSNumber] = [:]
    func object(forKey key: AnyObject) -> NSNumber? { return owners[ObjectIdentifier(key)] }
}
enum RecorderFixture {
    private static let contentReceiptPolicy = MxContentReceiptPolicy()
    private static let networkContextLock = NSLock()
    private static let networkContextToUserId = FixtureContextMap()
    private static let savedMediaLifecycle = MxSavedMediaLifecycle()
    private static let savedMediaKey = "MxReceiptFixtureSavedMedia"
    private struct Flags { let keepVoiceUnplayed: Bool; let antiSelfDestruct: Bool }
    private static func featureFlags() -> Flags { return Flags(keepVoiceUnplayed: true, antiSelfDestruct: true) }
    private static func peerKey(_ peer: Int64) -> Int64 { return peer }
    private static func currentParsingNetworkContext() -> Any? {
        return Thread.current.threadDictionary[currentNetworkContextKey]
    }
    private static func isForeignResponseContext(_ context: Any?) -> Bool { return false }
''' + declarations + gates + recorder + r'''
    private static func rpcEntry(functionID: NSNumber, networkContext: Any?, body: () -> Void) {
''' + response_entry + r'''
        body()
    }
    private static func rawEntry(networkContext: Any?, body: () -> Void) {
''' + raw_entry + r'''
        body()
    }
    private static func context(_ account: Int64) -> NSObject {
        let result = NSObject()
        networkContextToUserId.owners[ObjectIdentifier(result)] = NSNumber(value: account)
        return result
    }
    static func record(_ message: Api.Message, rpc: UInt32, account: Int64 = 100) {
        rpcEntry(functionID: NSNumber(value: Int32(bitPattern: rpc)), networkContext: context(account)) {
            rememberContentReceiptFacts(message, normalCloudSource: currentNormalCloudReceiptSource())
        }
    }
    static func recordRaw(_ message: Api.Message, knownNormalUpdate: Bool = false, account: Int64 = 100) {
        rawEntry(networkContext: context(account)) {
            rememberContentReceiptFacts(message, normalCloudSource: knownNormalUpdate || currentNormalCloudReceiptSource())
        }
    }
    static func clear(_ account: Int64 = 100) { contentReceiptPolicy.clear(account: account) }
    static func filter(_ data: Data, account: Int64 = 100, voice: Bool = true, timed: Bool = false) -> Data? {
        return contentReceiptPolicy.filteredPayload(data, account: account, keepVoice: voice, antiTimed: timed)
    }
    static func testEntryRestoration() {
        let dict = Thread.current.threadDictionary
        let keys = [responseAccountGateKey, currentNetworkContextKey, responseParsingKey,
                    savedMediaOperationKey, contentReceiptSourceKey]
        let original = keys.map { dict[$0] }
        defer {
            for (key, value) in zip(keys, original) {
                if let value = value { dict[key] = value } else { dict.removeObject(forKey: key) }
            }
        }
        for key in keys { dict.removeObject(forKey: key) }
        precondition(!currentNormalCloudReceiptSource())
        let outer = context(100), inner = context(200)
        let sentinel = NSObject()
        dict[responseAccountGateKey] = sentinel
        rpcEntry(functionID: NSNumber(value: Int32(bitPattern: 0x4423e6c5)), networkContext: outer) {
            precondition(currentNormalCloudReceiptSource())
            precondition((currentParsingNetworkContext() as? NSObject) === outer)
            rawEntry(networkContext: inner) {
                precondition(!currentNormalCloudReceiptSource())
                precondition((currentParsingNetworkContext() as? NSObject) === inner)
                rememberContentReceiptFacts(message(71), normalCloudSource: currentNormalCloudReceiptSource())
                rpcEntry(functionID: NSNumber(value: Int32(bitPattern: 0xf516760b)), networkContext: outer) {
                    precondition(!currentNormalCloudReceiptSource())
                    rememberContentReceiptFacts(message(72), normalCloudSource: currentNormalCloudReceiptSource())
                }
                precondition(!currentNormalCloudReceiptSource())
                precondition((currentParsingNetworkContext() as? NSObject) === inner)
            }
            precondition(currentNormalCloudReceiptSource())
            precondition((currentParsingNetworkContext() as? NSObject) === outer)
            rememberContentReceiptFacts(message(73), normalCloudSource: currentNormalCloudReceiptSource())
        }
        precondition(!currentNormalCloudReceiptSource())
        precondition(currentParsingNetworkContext() == nil)
        precondition(dict[responseParsingKey] == nil && dict[savedMediaOperationKey] == nil)
        precondition((dict[responseAccountGateKey] as? NSObject) === sentinel)
        precondition(filter(rpc([71, 72, 73])) == rpc([73]))
        precondition(filter(rpc([71]), account: 200) == nil)
    }
}
func i32(_ n: Int32) -> Data { var n = n.littleEndian; return withUnsafeBytes(of: &n) { Data($0) } }
func i64(_ n: Int64) -> Data { var n = n.littleEndian; return withUnsafeBytes(of: &n) { Data($0) } }
func rpc(_ ids: [Int32], channel: Int64? = nil) -> Data {
    var data = channel.map { i32(-357180360) + i32(-212145112) + i64($0) + i64(123) } ?? i32(916930423)
    data += i32(481674261) + i32(Int32(ids.count))
    for id in ids { data += i32(id) }; return data
}
func message(_ id: Int32 = 7, peer: Int64 = 55, flags2: Int32 = 0,
             shortcut: Int32? = nil, media: Api.MessageMedia? = nil, ttl: Int32? = nil) -> Api.Message {
    return .message(Api.MessageData(id: id, peerId: peer, media: media, ttlPeriod: ttl,
                                   flags: 0, flags2: flags2, quickReplyShortcutId: shortcut))
}
let voice = Api.MessageMedia.messageMediaDocument(Api.DocumentMedia(
    document: .document(Api.DocumentData(attributes: [.documentAttributeAudio(Api.Audio(flags: 1 << 10))])),
    ttlSeconds: nil))
let timed = Api.MessageMedia.messageMediaPhoto(Api.PhotoMedia(video: nil, ttlSeconds: 30))
let normal: UInt32 = 0x4423e6c5
let allowed: [UInt32] = [0x63c66506, 0xad8c9a23, 0x4423e6c5, 0x29ee847a, 0x6126a43c,
                         0xa0f4cb4f, 0xe470bcfd, 0xf107e790, 0xbd7f90ac, 0x22ddd30c,
                         0x446972fd, 0x19c2f763, 0x03173d78]
let excluded: [UInt32] = [0xf516760b, 0xbdbb0464, 0x94a495c3, 0, 0x12345678]
let channelPeer: Int64 = -1_000_000_000_001
for constructor in allowed {
    RecorderFixture.clear()
    RecorderFixture.record(message(), rpc: constructor)
    precondition(RecorderFixture.filter(rpc([7])) == rpc([7]))
}
for constructor in excluded {
    RecorderFixture.clear()
    // Flagless scheduled/quick-reply RPC results cannot seed cloud permission.
    RecorderFixture.record(message(), rpc: constructor)
    RecorderFixture.record(message(peer: channelPeer), rpc: constructor)
    precondition(RecorderFixture.filter(rpc([7])) == nil)
    precondition(RecorderFixture.filter(rpc([7], channel: 1)) == nil)
}
for excludedMessage in [message(flags2: 1 << 4), message(shortcut: 0), message(shortcut: 42)] {
    RecorderFixture.clear()
    RecorderFixture.record(excludedMessage, rpc: normal)
    precondition(RecorderFixture.filter(rpc([7])) == nil)
}
RecorderFixture.clear()
RecorderFixture.recordRaw(message()) // Untyped raw Messages must start unknown.
precondition(RecorderFixture.filter(rpc([7])) == nil)
RecorderFixture.recordRaw(message(), knownNormalUpdate: true)
precondition(RecorderFixture.filter(rpc([7])) == rpc([7]))
RecorderFixture.record(message(media: .messageMediaUnsupported), rpc: normal)
RecorderFixture.record(message(), rpc: normal)
precondition(RecorderFixture.filter(rpc([7])) == nil) // Actual full recorder revokes ordinary.
RecorderFixture.clear()
RecorderFixture.record(message(media: voice), rpc: normal)
RecorderFixture.record(message(), rpc: 0xf516760b)
RecorderFixture.record(message(flags2: 1 << 4), rpc: normal)
precondition(RecorderFixture.filter(rpc([7])) == nil)
RecorderFixture.clear()
RecorderFixture.record(message(), rpc: normal)
RecorderFixture.record(message(media: voice), rpc: 0x94a495c3)
RecorderFixture.record(message(flags2: 1 << 4, media: .messageMediaUnsupported), rpc: normal)
RecorderFixture.record(message(shortcut: 42, media: voice), rpc: normal)
precondition(RecorderFixture.filter(rpc([7])) == rpc([7])) // Excluded namespace cannot poison cloud facts.
RecorderFixture.clear()
RecorderFixture.record(message(media: timed), rpc: normal)
precondition(RecorderFixture.filter(rpc([7]), voice: false, timed: true) == nil)
RecorderFixture.clear()
RecorderFixture.record(message(), rpc: normal, account: 0)
RecorderFixture.record(message(), rpc: normal, account: -1)
precondition(RecorderFixture.filter(rpc([7])) == nil)
RecorderFixture.record(message(), rpc: normal, account: 200)
RecorderFixture.record(message(peer: channelPeer, media: voice), rpc: normal)
precondition(RecorderFixture.filter(rpc([7])) == nil)
precondition(RecorderFixture.filter(rpc([7]), account: 200) == rpc([7]))
precondition(RecorderFixture.filter(rpc([7], channel: 1)) == nil)
RecorderFixture.record(message(peer: channelPeer), rpc: normal, account: 200)
precondition(RecorderFixture.filter(rpc([7], channel: 1), account: 200) == rpc([7], channel: 1))
RecorderFixture.clear(); RecorderFixture.clear(200)
RecorderFixture.testEntryRestoration()
print("PASS: production full recorder, namespace provenance, account/channel scopes and nested entry restoration")
'''


def receipt_handler_harness():
    handler = (SRC / "FunctionHandler.m").read_text(encoding="utf-8")
    affected = handler[handler.index("static NSData *mxAffectedMessagesEmpty("):handler.index("static NSData *mxEmptyVector(")]
    boolean = handler[handler.index("NSData *boolTrue()"):handler.index("NSData *boolFalse()")]
    receipts = "static char kMxContentReceiptRewriteKey" + handler.split("static char kMxContentReceiptRewriteKey", 1)[1]
    return r'''#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <assert.h>
@class MTRequest;
BOOL mxIsRewritingContentReceiptPayload(MTRequest *request);
BOOL mxContentReceiptExplicitlyAllowed(MTRequest *request);
static NSData *nextFiltered;
static id lastContext;
@interface TLParser : NSObject
+ (NSData *)filteredContentReceiptPayload:(NSData *)payload networkContext:(id)context;
@end
@implementation TLParser
+ (NSData *)filteredContentReceiptPayload:(NSData *)payload networkContext:(id)context {
    lastContext = context;
    return nextFiltered;
}
@end
@interface MTRequest : NSObject
@property(nonatomic, strong) NSData *payload;
@property(nonatomic, strong) NSData *fakeData;
@property(nonatomic, strong) id metadata;
@property(nonatomic, strong) id shortMetadata;
@property(nonatomic, copy) id (^responseParser)(NSData *);
@property(nonatomic) NSUInteger calls;
@property(nonatomic) BOOL throwOnSet;
@property(nonatomic) BOOL sawMarker;
- (void)setPayload:(NSData *)payload metadata:(id)metadata shortMetadata:(id)shortMetadata responseParser:(id (^)(NSData *))parser;
@end
@implementation MTRequest
- (void)setPayload:(NSData *)payload metadata:(id)metadata shortMetadata:(id)shortMetadata responseParser:(id (^)(NSData *))parser {
    assert(mxIsRewritingContentReceiptPayload(self));
    assert(!mxContentReceiptExplicitlyAllowed(self));
    assert(metadata == self.metadata && shortMetadata == self.shortMetadata && parser == self.responseParser);
    self.sawMarker = YES; self.calls++;
    if (self.throwOnSet) @throw [NSException exceptionWithName:@"fixture" reason:nil userInfo:nil];
    self.payload = payload; self.metadata = metadata; self.shortMetadata = shortMetadata; self.responseParser = parser;
}
@end
''' + affected + boolean + receipts + r'''
int main(void) { @autoreleasepool {
    id context = [NSObject new];
    NSData *original = [@"original" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *mixed = [@"filtered" dataUsingEncoding:NSUTF8StringEncoding];
    MTRequest *request = [MTRequest new]; request.payload = original;
    request.metadata = [NSObject new]; request.shortMetadata = [NSObject new];
    request.responseParser = ^id(NSData *data) { return data; };
    id (^parser)(NSData *) = request.responseParser;
    nextFiltered = original;
    handleReadMessageContents(request, original, context);
    assert(lastContext == context && request.calls == 0 && request.fakeData == nil);
    assert(mxContentReceiptExplicitlyAllowed(request) && !mxIsRewritingContentReceiptPayload(request));
    nextFiltered = mixed;
    handleChannelsReadMessageContents(request, original, context);
    assert(request.calls == 1 && request.sawMarker && request.payload == mixed && request.responseParser == parser);
    assert(mxContentReceiptExplicitlyAllowed(request) && !mxIsRewritingContentReceiptPayload(request));
    mxResetContentReceiptDecision(request);
    assert(!mxContentReceiptExplicitlyAllowed(request));
    request.throwOnSet = YES; request.sawMarker = NO;
    BOOL caught = NO;
    @try { handleReadMessageContents(request, original, context); }
    @catch (NSException *exception) { caught = [exception.name isEqual:@"fixture"]; }
    assert(caught && request.sawMarker && !mxIsRewritingContentReceiptPayload(request));
    assert(!mxContentReceiptExplicitlyAllowed(request));
    request.throwOnSet = NO; nextFiltered = mixed;
    handleReadMessageContents(request, original, context); // Retry after exception.
    assert(mxContentReceiptExplicitlyAllowed(request) && !mxIsRewritingContentReceiptPayload(request));
    request = [MTRequest new]; nextFiltered = nil;
    handleReadMessageContents(request, original, nil);
    uint32_t affected[3] = {0, 1, 1};
    assert(request.fakeData.length == sizeof(affected));
    [request.fakeData getBytes:affected length:sizeof(affected)];
    assert(affected[0] == 0x84D19185 && affected[1] == 0 && affected[2] == 0);
    assert(!mxContentReceiptExplicitlyAllowed(request) && request.calls == 0);
    request = [MTRequest new];
    handleChannelsReadMessageContents(request, original, context);
    uint32_t boolean = 0;
    assert(request.fakeData.length == sizeof(boolean));
    [request.fakeData getBytes:&boolean length:sizeof(boolean)];
    assert(boolean == 0x997275B5 && !mxContentReceiptExplicitlyAllowed(request));
    puts("PASS: production receipt handler schemas, metadata, markers and exception cleanup");
} return 0; }
'''


class NativeReceiptHandlerTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("clang++"),
                         "requires macOS Foundation/ObjC; receipt handler fixture not executed")
    def test_production_handler(self):
        with tempfile.TemporaryDirectory() as work:
            source, binary = Path(work) / "handler.mm", Path(work) / "handler"
            source.write_text(receipt_handler_harness(), encoding="utf-8")
            subprocess.run(["clang++", "-fobjc-arc", "-fblocks", "-framework", "Foundation",
                            str(source), "-o", str(binary)], check=True, capture_output=True, text=True, timeout=90)
            result = subprocess.run([str(binary)], check=True, capture_output=True, text=True, timeout=30)
            self.assertIn("PASS: production receipt handler", result.stdout)


class NativeReceiptRecorderTests(unittest.TestCase):
    @unittest.skipUnless(SWIFTC, "Swift compiler unavailable; production full-recorder fixture not executed")
    def test_production_full_recorder_and_entry_provenance(self):
        with tempfile.TemporaryDirectory() as work:
            work = Path(work)
            source = work / "main.swift"
            binary = work / ("recorder.exe" if os.name == "nt" else "recorder")
            source.write_text(receipt_recorder_harness(), encoding="utf-8")
            compiled = subprocess.run([SWIFTC, "-swift-version", "5", "-module-cache-path", str(work / "cache"),
                                       str(POLICY), str(source), "-o", str(binary)],
                                      capture_output=True, text=True, timeout=90)
            self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS: production full recorder", result.stdout)


@unittest.skipUnless(SWIFTC, "Swift compiler unavailable; production receipt fixture not executed")
class NativeReceiptTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temp.cleanup)
        work = Path(cls.temp.name)
        main = work / "main.swift"
        main.write_text(HARNESS, encoding="utf-8")
        cls.binary = work / ("receipts.exe" if os.name == "nt" else "receipts")
        result = subprocess.run([SWIFTC, "-swift-version", "5", "-module-cache-path", str(work / "cache"),
                                 str(POLICY), str(main), "-o", str(cls.binary)],
                                capture_output=True, text=True, timeout=90)
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)

    def test_production_policy(self):
        for case in ("namespace-default", "mixed", "scopes", "ambiguity-eviction", "unknown-replacement", "malformed", "from-message", "atomic"):
            with self.subTest(case=case):
                result = subprocess.run([str(self.binary), case], capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("PASS", result.stdout)


class ReceiptIntegrationTests(unittest.TestCase):
    def test_namespace_provenance_is_explicit_at_actual_entries(self):
        swift = (SRC / "TLParser.swift").read_text(encoding="utf-8")
        response = swift.split("private static func handleResponseInternal(", 1)[1]
        self.assertIn("normalCloudReceiptSource: MxContentReceiptPolicy.permitsNormalCloudFacts(functionID: functionID.int32Value)", response)
        push = swift.split("private static func pushResponseAccountGate(", 1)[1].split("private static func popResponseAccountGate", 1)[0]
        self.assertIn("normalCloudReceiptSource: Bool = false", push)
        self.assertIn("dict[contentReceiptSourceKey] = NSNumber(value: normalCloudReceiptSource)", push)
        pop = swift.split("private static func popResponseAccountGate(", 1)[1].split("private static func responseAccountContextAllowed", 1)[0]
        self.assertIn("dict[contentReceiptSourceKey] = receipt", pop)
        self.assertIn("dict.removeObject(forKey: contentReceiptSourceKey)", pop)
        full = swift.split("private static func rememberContentReceiptFacts(", 1)[1].split("private static func rememberContentReceipt(id:", 1)[0]
        self.assertIn("flags2: data.flags2, quickReplyShortcutId: data.quickReplyShortcutId", full)
        self.assertIn("guard case .normalCloud = namespace else { return }", full)
        for update in ("updateNewMessage", "updateNewChannelMessage"):
            branch = swift.split(f"case let .{update}(data):", 1)[1].split("case let .", 1)[0]
            self.assertIn("stripTTLMessage(data.message, normalCloudReceiptSource: true)", branch)
        for update in ("updateEditMessage", "updateEditChannelMessage"):
            branch = swift.split(f"case let .{update}(data):", 1)[1].split("case let .", 1)[0]
            self.assertIn("rememberContentReceiptFacts(data.message, normalCloudSource: true)", branch)
        # Exercise extraction even on hosts where the native execution is skipped.
        fixture = receipt_recorder_harness()
        self.assertIn("private static func rememberContentReceiptFacts(_ message: Api.Message, normalCloudSource: Bool)", fixture)
        self.assertIn("private static func pushResponseAccountGate(", fixture)
        self.assertIn("normalCloudReceiptSource: MxContentReceiptPolicy.permitsNormalCloudFacts(functionID: functionID.int32Value)", fixture)
        self.assertNotIn("@objc", fixture)

    def test_unknown_full_metadata_revokes_ordinary_facts(self):
        swift = (SRC / "TLParser.swift").read_text(encoding="utf-8")
        full = swift.split("private static func rememberContentReceiptFacts(", 1)[1].split("private static func rememberContentReceipt(id:", 1)[0]
        self.assertIn("let media = contentReceiptMediaFacts(data.media)", full)
        self.assertIn("unknown: media == nil", full)
        self.assertNotIn("let media = contentReceiptMediaFacts(data.media) else", full)
        recorder = swift.split("private static func rememberContentReceipt(id:", 1)[1].split("private static func rememberCompact", 1)[0]
        self.assertIn("unknown: unknown", recorder)

    def test_layer236_constructor_contract(self):
        source = POLICY.read_text(encoding="utf-8")
        for file, values in (("Api7.swift", (-212145112, 1536380829)),
                             ("Api8.swift", (2134579434, 2107670217, 900291769, -571955892,
                                            666680316, -1468331492, -1121318848))):
            generated = (SRC / "api_sources" / file).read_text(encoding="utf-8")
            for value in values:
                self.assertIn(str(value), source)
                self.assertIn(f"buffer.appendInt32({value})", generated)

    def test_context_only_at_dispatch_and_no_double_response_wrap(self):
        hooks = (SRC / "Hooks.xm").read_text(encoding="utf-8")
        setter, dispatch = hooks.split("static id mxContextForService", 1)
        self.assertNotIn("handleReadMessageContents(self,", setter)
        self.assertNotIn("handleChannelsReadMessageContents(self,", setter)
        for method in ("handleReadMessageContents", "handleChannelsReadMessageContents"):
            self.assertIn(f"{method}(request, request.payload, mxContextForService(self))", dispatch)
        self.assertIn("if (mxIsRewritingContentReceiptPayload(self))", setter)
        self.assertIn("noFwd || antiSD || keepVoice", hooks)
        self.assertIn("!mxContentReceiptExplicitlyAllowed(request)", hooks)
        handler = (SRC / "FunctionHandler.m").read_text(encoding="utf-8").split("static void mxHandleContentReceipt", 1)[1]
        self.assertIn("setPayload:filtered metadata:request.metadata shortMetadata:request.shortMetadata responseParser:request.responseParser", handler)
        self.assertNotIn("request.payload =", handler)
        self.assertIn("channel ? boolTrue() : mxAffectedMessagesEmpty()", handler)
        self.assertIn("@finally", handler)

    def test_facts_before_rewrite_and_strict_transport_retirement(self):
        swift = (SRC / "TLParser.swift").read_text(encoding="utf-8")
        strip = swift.split("private static func stripTTLMessage(", 1)[1].split("// Only the users", 1)[0]
        self.assertLess(strip.index("rememberContentReceiptFacts(apiMsg, normalCloudSource:"), strip.index("guard stripNoForwards"))
        self.assertIn('f.keepVoiceUnplayed = d.bool(forKey: "MxKeepVoiceUnplayed")', swift)
        self.assertIn("flags.profileChangesLog || flags.keepVoiceUnplayed", swift)
        recorder = swift.split("private static func rememberContentReceipt(id:", 1)[1].split("private static func rememberCompact", 1)[0]
        self.assertIn("currentParsingNetworkContext()", recorder)
        self.assertIn("networkContextLock.lock()", recorder)
        self.assertNotIn("currentAccountId()", recorder)
        retirement = swift.split("private static func invalidateNetworkContexts(", 1)[1].split("private static func registerNetworkContext", 1)[0]
        self.assertIn("contentReceiptPolicy.clear(account: userId)", retirement)
        self.assertIn("networkContextLock.lock()", retirement)
        for marker in ("case let .updateShortMessage(data):", "case let .updateShortChatMessage(data):"):
            body = swift.split(marker, 1)[1].split("let antiSelfDestruct", 1)[0]
            self.assertIn("rememberCompactContentReceipt", body)


if __name__ == "__main__":
    unittest.main()
