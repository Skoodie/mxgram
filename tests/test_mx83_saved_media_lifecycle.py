"""Production helper plus extracted response-gate/producer regression fixtures.

Native tests use real queues/files and deterministic gates. They skip explicitly
without swiftc; passing Python contracts alone do not validate concurrency/iOS.
Owner lookup, preferences and JSON persistence are stubbed. Journal attachment
is a validity model; the full TLParser and iOS application are not executed.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PARSER = (ROOT / "Sources/tgapi/TLParser.swift").read_text(encoding="utf-8")
HELPER = ROOT / "Sources/tgapi/MxSavedMediaLifecycle.swift"
SWIFTC = shutil.which("swiftc")


def section(start, end):
    return PARSER.split(start, 1)[1].split(end, 1)[0]


def declaration(marker):
    """Extract complete production declarations used by this Foundation fixture."""
    start = PARSER.index(marker)
    opening = PARSER.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (PARSER[end] == "{") - (PARSER[end] == "}")
        end += 1
    return PARSER[start:end]


NATIVE = r'''
import Foundation
import Dispatch

final class Box<T> {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ value: T) { lock.lock(); self.value = value; lock.unlock() }
}
func wait(_ gate: DispatchSemaphore) {
    precondition(gate.wait(timeout: .now() + 10) == .success)
}
// Replace only the UserDefaults dependency in extracted declarations. These
// tests never write the host process's standard or suite preferences.
final class TestDefaults {
    static let shared = TestDefaults()
    let enabled = Box(true)
    func bool(forKey key: String) -> Bool {
        precondition(key == "MxSaveProtectedMedia")
        return enabled.get()
    }
}
final class Fixture {
    let lifecycle = MxSavedMediaLifecycle()
    let io = DispatchQueue(label: "test.media.io")
    let storage = DispatchQueue(label: "test.media.storage", attributes: .concurrent)
    let worker = DispatchQueue(label: "test.media.worker")
    let enabled = TestDefaults.shared.enabled
    let transportOwner = Box(Int64(1))
    let root: URL
    let source: URL
    let directory: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        source = root.appendingPathComponent("source")
        directory = root.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(repeating: 0x61, count: 128).write(to: source)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    func ticket(_ account: Int64 = 1, _ peer: Int64 = -10, _ id: Int32 = 7) -> MxSavedMediaLifecycle.Ticket {
        return storage.sync { lifecycle.capture(account: account, peer: peer, id: id, enabled: enabled.get())! }
    }
    func copy(_ ticket: MxSavedMediaLifecycle.Ticket, read: (() -> Bool)? = nil) -> URL? {
        return lifecycle.copy(source: source, directory: directory,
            baseName: "\(ticket.account)_\(ticket.peer)_\(ticket.id)", ext: "bin",
            ticket: ticket, queue: io, enabled: read ?? { self.enabled.get() })
    }
    func clear() {
        storage.sync(flags: .barrier) {
            lifecycle.invalidateAll()
            io.async { try? FileManager.default.removeItem(at: self.directory) }
        }
    }
    func drain() { io.sync {} }
    func files() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] }
}

final class ParserFixture {
    typealias Gate = (gate: Any?, context: Any?, parsing: Any?, media: Any?, receipt: Any?)
    static var savedMediaLifecycle = MxSavedMediaLifecycle()
    static var deletedQueue = DispatchQueue(label: "test.parser.unconfigured")
    static let savedMediaKey = "MxSaveProtectedMedia"
    static let responseAccountGateKey = "test.parser.accountGate"
    static let currentNetworkContextKey = "test.parser.context"
    static let responseParsingKey = "test.parser.parsing"
    static let savedMediaOperationKey = "test.parser.mediaOperation"
    static let contentReceiptSourceKey = "test.parser.receiptSource"
    static var beforeOwner: (() -> Void)?
    // This storage represents producer metadata, not a full TLParser journal.
    // Accessed only under deletedQueue, as in the extracted producer block.
    static var pendingMediaRefs = [String: [String: Any]]()

    static func configure(_ fixture: Fixture) {
        savedMediaLifecycle = fixture.lifecycle
        deletedQueue = fixture.storage
    }
    static func accountIdForNetworkContext(_ context: Any?) -> Int64 {
        return (context as? Box<Int64>)?.get() ?? 0
    }
    static func currentParsingNetworkContext() -> Any? {
        return Thread.current.threadDictionary[currentNetworkContextKey]
    }
    static func isForeignResponseContext(_ context: Any?) -> Bool {
        if let pause = beforeOwner {
            beforeOwner = nil
            // This runs inside the ACTUAL extracted gate function, before
            // owner resolution. A correctly placed operation already exists.
            pause()
        }
        return accountIdForNetworkContext(context) != 1
    }
    static func mxScheduleJSONSave(_ value: Any, name: String) {
        // Persistence is outside this fixture; exercise the production producer
        // mutation without writing preferences or a real application journal.
        precondition(name == "pending_media_refs.json")
    }

    /* PRODUCTION_OPERATION_GETTER */
    /* PRODUCTION_GATE_PUSH */
    /* PRODUCTION_GATE_POP */
    /* PRODUCTION_TICKET_BINDER */
    /* PRODUCTION_TICKET_VALIDATOR */

    static func begin(_ context: Box<Int64>, normalReceiptSource: Bool = false) -> Gate {
        return pushResponseAccountGate(context, normalCloudReceiptSource: normalReceiptSource)
    }
    static func end(_ gate: Gate) { popResponseAccountGate(gate) }
    static func operation() -> MxSavedMediaLifecycle.Operation? { currentSavedMediaOperation() }
    static func hasNormalReceiptSource() -> Bool {
        return (Thread.current.threadDictionary[contentReceiptSourceKey] as? NSNumber)?.boolValue ?? false
    }
    static func producerTicket(account: Int64, peer: Int64 = -10, id: Int32 = 7) -> MxSavedMediaLifecycle.Ticket? {
        let mediaOperation = currentSavedMediaOperation()
        let mediaContext = currentParsingNetworkContext()
        let data = (id: id, unused: false)
        return deletedQueue.sync { () -> MxSavedMediaLifecycle.Ticket? in
            /* PRODUCTION_PRODUCER_CAPTURE */
        }
    }
    static func produceThenCopy(_ fixture: Fixture) -> Bool {
        let mediaTicket = producerTicket(account: 1)
        let inScope = true
        let mediaRef: [String: Any]? = ["fixture": true]
        let key = "1:-10:7"
        /* PRODUCTION_PRODUCER_COMMIT */
        let hasRef = deletedQueue.sync(flags: .barrier) {
            pendingMediaRefs.removeValue(forKey: key) != nil
        }
        guard hasRef, let ticket = mediaTicket, fixture.copy(ticket) != nil else { return false }
        // Attachment here is a model using the production validity predicate;
        // full sameJournalRecord/TLParser attachment requires an iOS fixture.
        return deletedQueue.sync(flags: .barrier) { savedMediaTicketIsCurrent(ticket) }
    }
    static func pendingCount() -> Int { deletedQueue.sync { pendingMediaRefs.count } }
}

let f = try Fixture()
ParserFixture.configure(f)
let scenario = CommandLine.arguments[1]
if scenario == "before-copy" || scenario == "before-attach" || scenario == "pending" {
    let old = f.ticket()
    if scenario == "before-attach" { precondition(f.copy(old) != nil) }
    let entered = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
    let accepted = Box(false)
    f.worker.async {
        entered.signal(); wait(proceed)
        if scenario == "before-copy" { accepted.set(f.copy(old) != nil) }
        else {
            // This is the production ticket validation used by both attach and
            // the pending producer; full TLParser execution needs iOS fixtures.
            f.storage.sync(flags: .barrier) { accepted.set(f.lifecycle.isCurrent(old, enabled: f.enabled.get())) }
        }
        done.signal()
    }
    wait(entered)
    f.enabled.set(false); f.clear(); f.drain(); f.enabled.set(true)
    proceed.signal(); wait(done)
    precondition(!accepted.get() && f.files().isEmpty)
    precondition(f.copy(f.ticket()) != nil)
} else if scenario == "temporary-copy" || scenario == "final-rename" {
    let old = f.ticket()
    let entered = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
    let accepted = Box(false)
    let pause = scenario == "temporary-copy" ? 2 : 3
    f.worker.async {
        var reads = 0 // Only accessed on the serial I/O queue.
        accepted.set(f.copy(old, read: {
            reads += 1
            if reads == pause { entered.signal(); wait(proceed) }
            return f.enabled.get()
        }) != nil)
        done.signal()
    }
    wait(entered)
    f.enabled.set(false); f.clear(); f.enabled.set(true)
    proceed.signal(); wait(done); f.drain()
    precondition(!accepted.get() && f.files().isEmpty)
} else if scenario == "scopes" {
    let a = f.ticket(), peer = f.ticket(1, -20), account = f.ticket(2, -10)
    let aFile = f.copy(a)!, peerFile = f.copy(peer)!, accountFile = f.copy(account)!
    f.storage.sync(flags: .barrier) {
        f.lifecycle.invalidate(account: 1, peer: -10)
        f.io.async { try? FileManager.default.removeItem(at: aFile) }
    }
    f.drain()
    precondition(f.copy(a) == nil)
    precondition(f.lifecycle.isCurrent(peer, enabled: true) && f.lifecycle.isCurrent(account, enabled: true))
    precondition(FileManager.default.fileExists(atPath: peerFile.path))
    precondition(FileManager.default.fileExists(atPath: accountFile.path))
    f.lifecycle.invalidate(account: 1)
    precondition(!f.lifecycle.isCurrent(peer, enabled: true) && f.lifecycle.isCurrent(account, enabled: true))
} else if scenario == "unique-cleanup" {
    let old = f.ticket(), sibling = f.ticket(1, -10, 8)
    let oldFile = f.copy(old)!
    f.lifecycle.invalidate(account: 1, peer: -10, id: 7)
    let freshFile = f.copy(f.ticket())!
    precondition(oldFile != freshFile)
    f.io.sync { try? FileManager.default.removeItem(at: oldFile) }
    precondition(FileManager.default.fileExists(atPath: freshFile.path))
    precondition(f.copy(old) == nil && f.copy(sibling) != nil)
} else if scenario.hasPrefix("before-capture-") {
    // These three other responses started before clear, on this main thread.
    // Their tokens must survive only when their exact scopes are unaffected.
    let bGate = ParserFixture.begin(Box(Int64(2)))
    let peerGate = ParserFixture.begin(f.transportOwner)
    let messageGate = ParserFixture.begin(f.transportOwner)
    let entered = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
    let attached = Box(false)
    ParserFixture.beforeOwner = { entered.signal(); wait(proceed) }
    f.worker.async {
        let gate = ParserFixture.begin(f.transportOwner)
        defer { ParserFixture.end(gate); done.signal() }
        attached.set(ParserFixture.produceThenCopy(f))
    }
    wait(entered)
    if scenario == "before-capture-global" || scenario == "before-capture-off-on" {
        if scenario == "before-capture-off-on" { f.enabled.set(false) }
        f.clear(); f.drain(); f.enabled.set(true)
    } else {
        f.storage.sync(flags: .barrier) {
            if scenario == "before-capture-account" || scenario == "before-capture-logout" {
                if scenario == "before-capture-logout" { f.transportOwner.set(-1) }
                f.lifecycle.invalidate(account: 1)
            } else if scenario == "before-capture-peer" {
                f.lifecycle.invalidate(account: 1, peer: -10)
            } else if scenario == "before-capture-record" {
                f.lifecycle.invalidate(account: 1, peer: -10, id: 7)
            } else { fatalError("unknown before-capture scenario") }
        }
        f.drain()
    }
    proceed.signal(); wait(done)
    precondition(!attached.get() && ParserFixture.pendingCount() == 0 && f.files().isEmpty)

    let global = scenario == "before-capture-global" || scenario == "before-capture-off-on"
    let accountClear = scenario == "before-capture-account" || scenario == "before-capture-logout"
    let peerClear = scenario == "before-capture-peer"
    precondition((ParserFixture.producerTicket(account: 1, id: 8) != nil) == !(global || accountClear || peerClear))
    ParserFixture.end(messageGate)
    precondition((ParserFixture.producerTicket(account: 1, peer: -20) != nil) == !(global || accountClear))
    ParserFixture.end(peerGate)
    precondition((ParserFixture.producerTicket(account: 2) != nil) == !global)
    ParserFixture.end(bGate)
    precondition(ParserFixture.operation() == nil)
    // Fresh work after clear is accepted, including a fresh transport at login.
    let fresh = ParserFixture.begin(Box(Int64(1)))
    precondition(ParserFixture.produceThenCopy(f))
    ParserFixture.end(fresh)
} else if scenario == "nested-restoration" {
    precondition(ParserFixture.operation() == nil)
    let outer = ParserFixture.begin(f.transportOwner, normalReceiptSource: true)
    let old = ParserFixture.operation()!
    f.lifecycle.invalidate(account: 1, peer: -10, id: 7)
    let inner = ParserFixture.begin(Box(Int64(2)))
    precondition(ParserFixture.operation() !== old && !ParserFixture.hasNormalReceiptSource())
    precondition(ParserFixture.producerTicket(account: 2) != nil)
    ParserFixture.end(inner)
    precondition(ParserFixture.operation() === old && ParserFixture.hasNormalReceiptSource())
    precondition(ParserFixture.producerTicket(account: 1) == nil)
    precondition(ParserFixture.producerTicket(account: 1, id: 8) != nil)
    ParserFixture.end(outer)
    precondition(ParserFixture.operation() == nil && !ParserFixture.hasNormalReceiptSource())
    precondition(ParserFixture.producerTicket(account: 1) == nil)
} else if scenario == "disabled-entry" {
    f.enabled.set(false)
    let old = ParserFixture.begin(f.transportOwner)
    precondition(ParserFixture.operation() == nil)
    f.enabled.set(true)
    precondition(ParserFixture.producerTicket(account: 1) == nil)
    precondition(!ParserFixture.produceThenCopy(f) && ParserFixture.pendingCount() == 0 && f.files().isEmpty)
    ParserFixture.end(old)
    let fresh = ParserFixture.begin(f.transportOwner)
    precondition(ParserFixture.produceThenCopy(f))
    ParserFixture.end(fresh)
} else if scenario == "operation-expiry" {
    let now = Box(TimeInterval(0))
    let lifecycle = MxSavedMediaLifecycle(operationLifetime: 10, uptime: { now.get() })
    ParserFixture.savedMediaLifecycle = lifecycle
    let old = ParserFixture.begin(f.transportOwner)
    precondition(ParserFixture.producerTicket(account: 1) != nil)
    now.set(11)
    let fresh = lifecycle.beginOperation(enabled: true)!
    precondition(ParserFixture.producerTicket(account: 1) == nil)
    precondition(lifecycle.capture(account: 2, peer: -10, id: 7, enabled: true, operation: fresh) != nil)
    ParserFixture.end(old)
    let operations = Mirror(reflecting: lifecycle).children.first { $0.label == "operations" }!.value
    precondition(Mirror(reflecting: operations).children.count == 1)
} else if scenario == "released-generations" {
    let stale = f.ticket()
    f.lifecycle.invalidate(account: 1, peer: -10, id: 7)
    for id: Int32 in 100..<4196 {
        _ = f.lifecycle.capture(account: 1, peer: -10, id: id, enabled: true)
        // Removing records that never had tickets must not create tombstones.
        f.lifecycle.invalidate(account: 1, peer: -20, id: id)
    }
    let fields = Mirror(reflecting: f.lifecycle).children
    let messages = fields.first { $0.label == "messages" }!.value
    precondition(Mirror(reflecting: messages).children.count <= 256)
    precondition(!f.lifecycle.isCurrent(stale, enabled: true))
    precondition(f.lifecycle.isCurrent(f.ticket(), enabled: true))
    // Invalidation must survive another capture of the same account/peer/id.
    precondition(!f.lifecycle.isCurrent(stale, enabled: true))
} else if scenario == "failure-retry" {
    let ticket = f.ticket()
    try FileManager.default.removeItem(at: f.source)
    precondition(f.copy(ticket) == nil && f.files().isEmpty)
    try Data([1, 2, 3]).write(to: f.source)
    precondition(f.copy(ticket) != nil)
} else { fatalError("unknown scenario") }
precondition(!f.files().contains { $0.hasSuffix(".partial") })
print("PASS")
'''
for placeholder, marker in (
    ("PRODUCTION_OPERATION_GETTER", "private static func currentSavedMediaOperation()"),
    ("PRODUCTION_GATE_PUSH", "private static func pushResponseAccountGate("),
    ("PRODUCTION_GATE_POP", "private static func popResponseAccountGate("),
    ("PRODUCTION_TICKET_BINDER", "private static func savedMediaTicket(account:"),
    ("PRODUCTION_TICKET_VALIDATOR", "private static func savedMediaTicketIsCurrent("),
):
    # Isolate the preferences dependency; all operation/thread/queue logic is
    # extracted unchanged, rather than reconstructed as a Python/Swift model.
    production = declaration(marker).replace("UserDefaults.standard", "TestDefaults.shared")
    NATIVE = NATIVE.replace(f"/* {placeholder} */", production)
NATIVE = NATIVE.replace("/* PRODUCTION_PRODUCER_CAPTURE */", section(
    "let mediaTicket = deletedQueue.sync { () -> MxSavedMediaLifecycle.Ticket? in",
    "\n        }\n        let inScope"))
NATIVE = NATIVE.replace("/* PRODUCTION_PRODUCER_COMMIT */", declaration(
    "if inScope, let mediaTicket = mediaTicket, let mediaRef = protectedMediaRef(for: data.media)"
).replace("let mediaRef = protectedMediaRef(for: data.media)", "let mediaRef = mediaRef"))


@unittest.skipUnless(SWIFTC, "Swift compiler unavailable; native media lifecycle not executed")
class SavedMediaNativeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temp.cleanup)
        work = Path(cls.temp.name)
        main = work / "main.swift"
        main.write_text(NATIVE, encoding="utf-8")
        cls.binary = work / ("lifecycle.exe" if os.name == "nt" else "lifecycle")
        subprocess.run([SWIFTC, "-swift-version", "5", "-module-cache-path", str(work / "cache"),
                        str(HELPER), str(main), "-o", str(cls.binary)],
                       check=True, capture_output=True, text=True, timeout=90)

    def test_native_interleavings_and_scopes(self):
        for scenario in ("before-copy", "temporary-copy", "final-rename", "before-attach",
                         "pending", "scopes", "unique-cleanup", "before-capture-logout",
                         "before-capture-global", "before-capture-off-on", "before-capture-account",
                         "before-capture-peer", "before-capture-record", "nested-restoration",
                         "disabled-entry", "operation-expiry", "released-generations", "failure-retry"):
            with self.subTest(scenario=scenario):
                result = subprocess.run([str(self.binary), scenario], check=True,
                                        capture_output=True, text=True, timeout=30)
                self.assertIn("PASS", result.stdout)


class SavedMediaIntegrationTests(unittest.TestCase):
    def test_cleanup_paths_invalidate_before_scheduling_io(self):
        clear = section("@objc static func clearSavedMedia()", "private static func removeMediaFiles(forEntries")
        self.assertLess(clear.index("invalidateAll()"), clear.index("mxScheduleIOBlock"))
        pending = section("private static func dropPendingMediaRefs(", "private static func rememberGroupAuthor")
        self.assertIn("savedMediaLifecycle.invalidate(account: accountId, peer: peer)", pending)
        for start, end in (
            ("@objc static func clearDeletedMessagesLog(forAccountId", "private static func sameJournalRecord"),
            ("@objc static func clearDeletedMessagesLog(forPeer", "/// Account-scoped edited log"),
            ("@objc static func clearAccountMapping(forUserId", "// MARK: - Live account reconciliation"),
        ):
            self.assertIn("dropPendingMediaRefs(accountId:", section(start, end))
        chat = section("@objc static func clearMessageJournal(forPeer", "private static func removeMessageJournalRecords")
        self.assertLess(chat.index("dropPendingMediaRefs"), chat.index("removeMessageJournalRecords(where:"))
        remove = section("@objc static func removeJournalEntry(", "/// A local export")
        self.assertIn("invalidateSavedMediaRecordsLocked([removed])", remove)
        retention = section("private static func removeMessageJournalRecords", "private static func notifyMessageJournalChanged")
        self.assertIn("invalidateSavedMediaRecordsLocked(removedDeleted)", retention)
        self.assertIn("invalidateSavedMediaRecordsLocked(dropped)", PARSER)

    def test_producer_and_attach_use_preexisting_tickets(self):
        producer = section("private static func cacheSnapshotIfNeeded(", "private static func recordIncomingOriginal(")
        self.assertIn("savedMediaTicket(account: account, peer: peer, id: data.id, operation: mediaOperation)", producer)
        self.assertLess(producer.index("let mediaOperation = currentSavedMediaOperation()"),
                        producer.index("responseStorageAccountId()"))
        self.assertLess(producer.index("guard accountIdForNetworkContext(mediaContext) == account"),
                        producer.index("return savedMediaTicket(account: account"))
        self.assertLess(producer.index("guard savedMediaTicketIsCurrent(mediaTicket)"),
                        producer.index("pendingMediaRefs[key] = mediaRef"))
        record = section("private static func recordDeletedLogEntry(", "/// Strict composite-identity")
        self.assertNotIn("savedMediaEnabled", record)
        self.assertGreaterEqual(record.count("savedMediaTicketIsCurrent(mediaTicket)"), 5)
        self.assertIn("sameJournalRecord($0, expected)", record)
        self.assertIn("ticket: mediaTicket", record)
        self.assertIn("operation: mediaOperation", record)
        self.assertNotIn("beginOperation", record)
        self.assertNotIn("beginOperation", producer)
        binder = declaration("private static func savedMediaTicket(account:")
        self.assertIn("operation: operation", binder)
        self.assertNotIn("beginOperation", binder)

    def test_response_boundary_precedes_owner_resolution_and_restores_nested_state(self):
        push = declaration("private static func pushResponseAccountGate(")
        self.assertLess(push.index("savedMediaLifecycle.beginOperation("),
                        push.index("isForeignResponseContext(networkContext)"))
        self.assertIn("dict[savedMediaOperationKey] = mediaOperation", push)
        self.assertIn("dict.removeObject(forKey: savedMediaOperationKey)", push)
        pop = declaration("private static func popResponseAccountGate(")
        self.assertIn("previous.media", pop)
        self.assertIn("dict[savedMediaOperationKey] = media", pop)
        self.assertIn("dict.removeObject(forKey: savedMediaOperationKey)", pop)
        raw = declaration("@objc static func processRawDeletion(")
        self.assertLess(raw.index("pushResponseAccountGate(networkContext)"),
                        raw.index("accountIdForNetworkContext(networkContext)"))
        self.assertIn("defer { popResponseAccountGate(gate) }", raw)
        response = declaration("private static func handleResponseInternal(")
        self.assertLess(response.index("pushResponseAccountGate(networkContext"),
                        response.index("harvestPeerNames(data)"))
        self.assertIn("defer { popResponseAccountGate(gate) }", response)
        stripped = section("@objc static func stripAntiSelfDestruct(_ data: NSData) -> NSData?", 
                           "private static func stripAntiSelfDestruct(_ data: NSData, source:")
        self.assertIn("networkContext: nil", stripped)
        self.assertIn("let gate = pushResponseAccountGate(networkContext)", stripped)
        self.assertIn("defer { popResponseAccountGate(gate) }", stripped)

    def test_deferred_deletions_and_nse_keep_entry_operation(self):
        pending = section("private struct PendingDeletionItem", "// Dedicated SERIAL queue")
        self.assertIn("let mediaOperation: MxSavedMediaLifecycle.Operation?", pending)
        enqueue = declaration("private static func enqueuePendingDeletion(")
        self.assertLess(enqueue.index("let mediaOperation = currentSavedMediaOperation()"),
                        enqueue.index("confirmedActiveAccountId()"))
        self.assertIn("mediaOperation: mediaOperation", enqueue)
        flushed = declaration("private static func flushPendingDeletions(")
        self.assertIn("mediaOperation: rec.item.mediaOperation", flushed)
        self.assertNotIn("beginOperation", flushed)
        nse_entry = declaration("@objc static func importBackgroundNotificationCache()")
        self.assertLess(nse_entry.index("savedMediaLifecycle.beginOperation("),
                        nse_entry.index("importBackgroundNotificationCache(mediaOperation: mediaOperation)"))
        # A retry triggered by a parsing response inherits its token, including
        # nil when saving was disabled at response entry; it cannot mint anew.
        self.assertIn("responseParsingKey", nse_entry)
        self.assertIn("currentSavedMediaOperation()", nse_entry)
        nse = declaration("private static func importBackgroundNotificationCache(mediaOperation:")
        self.assertIn("nseImportQueue.async", nse)
        self.assertNotIn("beginOperation", nse)
        self.assertIn("deletedAt: marker.ts, mediaOperation: mediaOperation", nse)
        record = section("private static func recordDeletedLogEntry(", "/// Strict composite-identity")
        self.assertIn("importBackgroundNotificationCache(mediaOperation: mediaOperation)", record)
        protect = declaration("private static func protectDeletion(")
        self.assertIn("mediaOperation: currentSavedMediaOperation()", protect)


if __name__ == "__main__":
    unittest.main()
