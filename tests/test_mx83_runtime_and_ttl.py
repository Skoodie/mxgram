"""MX83 runtime snapshots and exact TTL UI identities.

Native fixtures compile extracted production code, not a duplicate algorithm.
The snapshot fixture injects a growing class registry; the Swift fixture uses
isolated in-memory accounts. macOS-only checks skip honestly on other hosts.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Sources/tgapi"
PICKER = (SRC / "FilePickerFix.xm").read_text(encoding="utf-8")
BOOST = (SRC / "UI/MxDownloadBoost.m").read_text(encoding="utf-8")
HOOKS = (SRC / "UI/UIHooks.xm").read_text(encoding="utf-8")
SWIFT = (SRC / "TLParser.swift").read_text(encoding="utf-8")
HEADER = (SRC / "Headers.h").read_text(encoding="utf-8")


def region(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


def swift_function(signature):
    start = SWIFT.index(signature)
    return SWIFT[start:SWIFT.index("\n    }", start) + 6]


def scan_body(source, count_name):
    # Include allocation, nil handling, the actual name predicates, loop and free.
    start = re.search(rf"(?:unsigned )?int {count_name} =", source).start()
    end = source.index("free(classes);", start) + len("free(classes);")
    return source[start:end]


def snapshot_harness():
    picker = scan_body(PICKER, "numClasses")
    boost = scan_body(BOOST, "classCount")
    return r'''#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#define MX_LOG_DEBUG(...) do {} while (0)
@interface LegacyMediaPickerUI_DocumentPickerViewController_Test : NSObject @end
@implementation LegacyMediaPickerUI_DocumentPickerViewController_Test @end
@interface LegacyMediaPickerUI_LegacyICloudFileController_Test : NSObject @end
@implementation LegacyMediaPickerUI_LegacyICloudFileController_Test @end
@interface TelegramCore_FetchImpl_FetchingState_Test : NSObject @end
@implementation TelegramCore_FetchImpl_FetchingState_Test @end

static Class registry[4];
static unsigned int registeredCount, snapshotCount, nameVisits, frees;
static BOOL copyFails;
static unsigned int result;
static void reset(BOOL fail, unsigned int count) {
    copyFails = fail; registeredCount = count; snapshotCount = nameVisits = frees = result = 0;
}
static Class *testCopyClassList(unsigned int *outCount) {
    if (copyFails) { *outCount = 0; return NULL; }
    snapshotCount = registeredCount;
    Class *snapshot = (__unsafe_unretained Class *)malloc(sizeof(Class) * (snapshotCount ?: 1));
    assert(snapshot);
    for (unsigned int i = 0; i < snapshotCount; i++) snapshot[i] = registry[i];
    *outCount = snapshotCount;
    // A class registers immediately after the snapshot. Its storage is absent
    // from the returned allocation, while the live runtime count is now larger.
    registeredCount++;
    return snapshot;
}
static int testGetClassList(Class *buffer, int capacity) {
    if (!buffer) { registeredCount++; return (int)registeredCount - 1; }
    for (unsigned int i = 0; i < registeredCount && i < (unsigned int)capacity; i++) buffer[i] = registry[i];
    return (int)registeredCount;
}
static const char *testClassName(Class cls) { nameVisits++; return class_getName(cls); }
static void testFree(void *buffer) { frees++; free(buffer); }
#define objc_copyClassList testCopyClassList
#define objc_getClassList testGetClassList
#define class_getName testClassName
#define free testFree
static void pickerScan(void) {
''' + picker + r'''
    result = (DocumentPickerViewController ? 1u : 0u) | (LegacyICloudFileController ? 2u : 0u);
}
static void boostScan(void) {
''' + boost + r'''
    result = target ? 1u : 0u;
}
int main(void) { @autoreleasepool {
    registry[0] = NSObject.class; registry[1] = NSString.class;
    reset(NO, 1); pickerScan();
    assert(registeredCount == 2 && result == 0 && nameVisits == 1 && frees == 1);
    reset(NO, 1); boostScan();
    assert(registeredCount == 2 && result == 0 && nameVisits == 1 && frees == 1);
    reset(NO, 0); pickerScan(); assert(result == 0 && nameVisits == 0 && frees == 1);
    reset(NO, 0); boostScan(); assert(result == 0 && nameVisits == 0 && frees == 1);
    reset(YES, 0); pickerScan(); assert(nameVisits == 0 && frees == 0);
    reset(YES, 0); boostScan(); assert(nameVisits == 0 && frees == 0);
    registry[0] = LegacyMediaPickerUI_DocumentPickerViewController_Test.class;
    registry[1] = LegacyMediaPickerUI_LegacyICloudFileController_Test.class;
    reset(NO, 1); pickerScan(); assert(result == 1 && nameVisits == 1 && frees == 1);
    reset(NO, 2); pickerScan(); assert(result == 3 && nameVisits == 2 && frees == 1);
    registry[0] = TelegramCore_FetchImpl_FetchingState_Test.class;
    reset(NO, 1); boostScan(); assert(result == 1 && nameVisits == 1 && frees == 1);
    puts("PASS: production class scans use their returned snapshot bounds");
} return 0; }
'''


def ttl_harness():
    declarations = [swift_function(signature) for signature in (
        "private static func isSelfDestructingMessageId(",
        "private static func adoptUnscopedSelfDestructIds(",
        "private static func clearSelfDestructIds(",
        "@objc static func isMessageSelfDestructing(")]
    return '''import Foundation
class Fixture: NSObject {
    private static let selfDestructLock = NSLock()
    private static let selfDestructUnknownAccountKey: Int64 = 0
    private static var selfDestructIdsByAccount: [Int64: [Int64: Set<Int32>]] = [:]
    private static var active: Int64 = 100
    private static func currentAccountId() -> Int64 { active }
    private static func confirmedActiveAccountId() -> Int64 { active }
''' + "\n".join(declarations) + '''
    static func run() {
        let channelA: Int64 = -1_000_000_000_001
        let channelB: Int64 = -1_000_000_000_002
        selfDestructIdsByAccount = [100: [channelA: [7]], 200: [channelB: [7]], 0: [channelA: [8]]]
        precondition(isMessageSelfDestructing(7, peer: NSNumber(value: channelA), accountId: 100))
        precondition(!isMessageSelfDestructing(7, peer: NSNumber(value: channelB), accountId: 100))
        precondition(!isMessageSelfDestructing(7, peer: NSNumber(value: channelA), accountId: 200))
        precondition(!isMessageSelfDestructing(7, peer: nil, accountId: 100))
        precondition(!isMessageSelfDestructing(7, peer: 0, accountId: 100))
        precondition(!isMessageSelfDestructing(0, peer: NSNumber(value: channelA), accountId: 100))
        precondition(!isMessageSelfDestructing(8, peer: NSNumber(value: channelA), accountId: 0))
        // Explicit owner never falls back to whichever account is now active.
        active = 200
        precondition(!isMessageSelfDestructing(7, peer: NSNumber(value: channelA), accountId: 100))
        precondition(!isMessageSelfDestructing(7, peer: NSNumber(value: channelA), accountId: 200))
        precondition(isMessageSelfDestructing(7, peer: NSNumber(value: channelB), accountId: 200))
        active = 0
        precondition(!isMessageSelfDestructing(7, peer: NSNumber(value: channelB), accountId: 200))
        // Existing per-account lifecycle behavior is retained.
        adoptUnscopedSelfDestructIds(for: 100)
        active = 100
        precondition(isMessageSelfDestructing(8, peer: NSNumber(value: channelA), accountId: 100))
        clearSelfDestructIds(forAccountId: 100)
        precondition(!isMessageSelfDestructing(7, peer: NSNumber(value: channelA), accountId: 100))
        active = 200
        precondition(isMessageSelfDestructing(7, peer: NSNumber(value: channelB), accountId: 200))
        print("PASS: production TTL bridge preserves account/peer identity")
    }
}
Fixture.run()
'''


def ui_guard_harness():
    refresh = region(HOOKS, "- (void)handleMessagesChanged:(NSNotification *)note {", "\n@end")
    refresh_guard = "if (markerAccount <= 0" + region(refresh, "if (markerAccount <= 0", "            BOOL deleted")
    layout = region(HOOKS, "    int64_t markerAccount = [TLParser confirmedActiveAccountId];\n    uint64_t markerVersion", "\n%end")
    layout_guard = "if (markerAccount <= 0" + region(layout, "if (markerAccount <= 0", "        mxRenderMessageStatus(node")
    return r'''#import <Foundation/Foundation.h>
#include <assert.h>
@interface ASDisplayNode : NSObject
@property(nonatomic, strong) NSNumber *message;
@property(nonatomic, strong) NSNumber *peer;
@end
@implementation ASDisplayNode @end
static int64_t active = 100;
static uint64_t version = 1;
static BOOL rendered;
@interface TLParser : NSObject
+ (int64_t)confirmedActiveAccountId;
+ (uint64_t)accountStateVersion;
+ (NSNumber *)getMessageIdFromNode:(ASDisplayNode *)node;
+ (NSNumber *)getMessagePeerKeyFromNode:(ASDisplayNode *)node;
@end
@implementation TLParser
+ (int64_t)confirmedActiveAccountId { return active; }
+ (uint64_t)accountStateVersion { return version; }
+ (NSNumber *)getMessageIdFromNode:(ASDisplayNode *)node { return node.message; }
+ (NSNumber *)getMessagePeerKeyFromNode:(ASDisplayNode *)node { return node.peer; }
@end
static void applyRefresh(ASDisplayNode *n, NSNumber *identifier, NSNumber *peerKey,
                         int64_t markerAccount, uint64_t markerVersion) {
''' + refresh_guard + r'''
    rendered = YES;
}
static void applyLayout(ASDisplayNode *node, NSNumber *msgId, NSNumber *nodePeerKey,
                        int64_t markerAccount, uint64_t markerVersion) {
''' + layout_guard + r'''
    rendered = YES;
}
int main(void) { @autoreleasepool {
    ASDisplayNode *node = [ASDisplayNode new]; node.message = @7; node.peer = @-101;
    rendered = NO; applyRefresh(node, @7, @-101, 100, 1); assert(rendered);
    rendered = NO; applyLayout(node, @7, @-101, 100, 1); assert(rendered);
    // Same numeric ID, reused for a different peer.
    node.peer = @-102;
    rendered = NO; applyRefresh(node, @7, @-101, 100, 1); assert(!rendered);
    rendered = NO; applyLayout(node, @7, @-101, 100, 1); assert(!rendered);
    // An unresolved peer acquiring a real identity is also reuse.
    rendered = NO; applyLayout(node, @7, nil, 100, 1); assert(!rendered);
    node.peer = @-101; node.message = @8;
    rendered = NO; applyRefresh(node, @7, @-101, 100, 1); assert(!rendered);
    rendered = NO; applyLayout(node, @7, @-101, 100, 1); assert(!rendered);
    node.message = @7; active = 200; version = 2;
    rendered = NO; applyRefresh(node, @7, @-101, 100, 1); assert(!rendered);
    rendered = NO; applyLayout(node, @7, @-101, 100, 1); assert(!rendered);
    // Switch away and back: the account ID matches, generation does not.
    active = 100; version = 3;
    rendered = NO; applyRefresh(node, @7, @-101, 100, 1); assert(!rendered);
    rendered = NO; applyLayout(node, @7, @-101, 100, 1); assert(!rendered);
    rendered = NO; applyRefresh(node, @7, @-101, 0, 3); assert(!rendered);
    rendered = NO; applyLayout(node, @7, @-101, 0, 3); assert(!rendered);
    puts("PASS: production UI guards reject reused nodes and stale accounts");
} return 0; }
'''


class RuntimeSnapshotTests(unittest.TestCase):
    def test_both_scans_use_one_owned_snapshot_and_free_it(self):
        for source, count in ((PICKER, "numClasses"), (BOOST, "classCount")):
            with self.subTest(count=count):
                scan = scan_body(source, count)
                self.assertIn(f"objc_copyClassList(&{count})", scan)
                self.assertNotIn("objc_getClassList(", source)
                self.assertIn("if (!classes) return", scan)
                self.assertIn(f"i < {count}", scan)
                self.assertEqual(scan.count("free(classes)"), 1)
                self.assertLess(source.index("dispatch_get_global_queue("), source.index("objc_copyClassList("))
        ctor = PICKER.split("static void initFileHooks()", 1)[1]
        self.assertLess(ctor.index("mxIsSafeModeThisLaunch()"), ctor.index("objc_copyClassList("))
        self.assertIn("hasSuffix:@\".appex\"", ctor)
        self.assertIn("if (DocumentPickerViewController && LegacyICloudFileController)", ctor)
        self.assertIn('"required classes missing"', ctor)
        ui_ctor = HOOKS.split("static void hook()", 1)[1]
        self.assertLess(ui_ctor.index("mxIsSafeModeThisLaunch()"), ui_ctor.index("[MxDownloadBoost install]"))
        self.assertIn('"FetchingState missing"', BOOST)
        self.assertIn("method_getNumberOfArguments(m) != 10", BOOST)

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("clang++"),
                         "requires macOS Foundation and clang++/ASan")
    def test_production_scans_with_growing_registry_under_asan(self):
        with tempfile.TemporaryDirectory() as work:
            source, executable = Path(work) / "scans.mm", Path(work) / "scans"
            source.write_text(snapshot_harness(), encoding="utf-8")
            subprocess.run(["clang++", "-fobjc-arc", "-fsanitize=address", "-g", "-framework", "Foundation",
                            str(source), "-o", str(executable)], check=True, capture_output=True, text=True)
            result = subprocess.run([str(executable)], check=True, capture_output=True, text=True)
            self.assertIn("PASS: production class scans", result.stdout)


class ScopedTTLMarkerTests(unittest.TestCase):
    def test_bridge_requires_exact_account_and_peer_without_wire_changes(self):
        bridge = swift_function("@objc static func isMessageSelfDestructing(")
        self.assertIn("peer: NSNumber?, accountId: Int64", bridge)
        self.assertIn("accountId > 0, accountId == confirmedActiveAccountId()", bridge)
        self.assertIn("let peer = peer, peer.int64Value != 0 else { return false }", bridge)
        self.assertIn("peer: peer.int64Value, owner: accountId", bridge)
        self.assertNotIn("currentAccountId()", bridge)
        self.assertIn("isMessageSelfDestructing:(NSNumber *)msgId peer:(NSNumber *)peer accountId:(int64_t)accountId", HEADER)
        self.assertNotRegex(HOOKS, r"isMessageSelfDestructing:\w+\s*\]")
        # Internal wire operations retain their explicit peer/response-owner paths.
        self.assertIn("isSelfDestructingMessageId(id, peer: peer, owner: ownerAccount)", SWIFT)

    def test_both_ui_paths_pass_peer_and_reject_stale_account_and_node(self):
        refresh = region(HOOKS, "- (void)handleMessagesChanged:(NSNotification *)note {", "\n@end")
        layout = region(HOOKS, "    int64_t markerAccount = [TLParser confirmedActiveAccountId];\n    uint64_t markerVersion", "\n%end")
        for path, call, render in (
            (refresh, "isMessageSelfDestructing:identifier peer:peerKey accountId:markerAccount", "mxRenderMessageStatus(n"),
            (layout, "isMessageSelfDestructing:msgId peer:nodePeerKey accountId:markerAccount", "mxRenderMessageStatus(node")):
            with self.subTest(call=call):
                self.assertIn(call, path)
                self.assertIn("markerAccount <= 0 || markerAccount != [TLParser confirmedActiveAccountId]", path)
                self.assertLess(path.index("markerVersion != [TLParser accountStateVersion]"), path.index(render))
                self.assertIn("getMessageIdFromNode:", path)
                self.assertIn("getMessagePeerKeyFromNode:", path)
                self.assertIn("isEqual:", path)
        self.assertIn(": [TLParser getMessagePeerKeyFromNode:node] != nil", layout)

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "requires macOS Swift/ObjC interop")
    def test_production_swift_lookup_identity_and_lifecycle(self):
        with tempfile.TemporaryDirectory() as work:
            source = Path(work) / "ttl.swift"
            source.write_text(ttl_harness(), encoding="utf-8")
            result = subprocess.run(["swift", str(source)], check=True, capture_output=True, text=True)
            self.assertIn("PASS: production TTL bridge", result.stdout)

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("clang++"), "requires macOS Foundation and clang++")
    def test_production_ui_guards_reject_node_reuse_and_account_switches(self):
        with tempfile.TemporaryDirectory() as work:
            source, executable = Path(work) / "guards.mm", Path(work) / "guards"
            source.write_text(ui_guard_harness(), encoding="utf-8")
            subprocess.run(["clang++", "-fobjc-arc", "-framework", "Foundation", str(source), "-o", str(executable)],
                           check=True, capture_output=True, text=True)
            result = subprocess.run([str(executable)], check=True, capture_output=True, text=True)
            self.assertIn("PASS: production UI guards", result.stdout)


if __name__ == "__main__":
    unittest.main()
