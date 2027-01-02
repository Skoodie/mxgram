"""Exercise the production Swift owner resolver with isolated test data on macOS."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

source = (Path(__file__).resolve().parents[1] / "Sources/tgapi/TLParser.swift").read_text(encoding="utf-8")


def declaration(signature):
    start = source.index("    private " + signature)
    return source[start:source.index("\n    }", start) + 6]


def harness():
    parts = [declaration(x) for x in (
        "enum BatchOwner:", "static func deletionOwner(in", "struct PendingDeletionItem",
        "static func networkAccountRecordId(", "static func deletionOwner(_ batch:",
        "static func cloudSnapshotLocked(", "static func resolveConfirmedOwnerLocked(")]
    lifecycle = (Path(__file__).resolve().parents[1] / "Sources/tgapi/MxSavedMediaLifecycle.swift").read_text(encoding="utf-8")
    return lifecycle + """
enum Api {
    struct Info { let flags: Int32; let id: Int64 }
    enum User { case user(Info), empty }
}
enum Test {
    static var _msgTextById: [String: [String: Any]] = [:]
    static var _msgTextSnapshots: [String: String] = [:]
""" + "\n".join(parts) + """
    static func run() {
        let a = Api.User.user(Api.Info(flags: 1024, id: 100))
        let b = Api.User.user(Api.Info(flags: 1024, id: 200))
        let contact = Api.User.user(Api.Info(flags: 2048, id: 300))
        precondition(deletionOwner(in: [.empty, contact]) == .missing)
        precondition(deletionOwner(in: [a, b]) == .conflicting)
        precondition(deletionOwner(in: [a, a]) == .identified(100))
        precondition(deletionOwner(in: [.user(.init(flags: 1024, id: 0))]) == .conflicting)
        precondition(deletionOwner(.missing, contextOwner: 100) == .identified(100))
        precondition(deletionOwner(.missing, contextOwner: 0) == .missing)
        precondition(deletionOwner(.identified(100), contextOwner: 0) == .identified(100))
        precondition(deletionOwner(.identified(100), contextOwner: 200) == .conflicting)
        precondition(deletionOwner(.identified(100), contextOwner: -1) == .conflicting)
        precondition(deletionOwner(.conflicting, contextOwner: 100) == .conflicting)
        let root = "/data/telegram-data/"
        precondition(networkAccountRecordId(root + "account-18446744073709551615/network-stats") == -1)
        precondition(networkAccountRecordId(root + "account-123/network-stats") == 123)
        precondition(networkAccountRecordId(root + "account-0/network-stats") == nil)
        precondition(networkAccountRecordId(root + "account-123/other") == nil)
        precondition(networkAccountRecordId("/data/account-123/network-stats") == nil)
        func resolve(_ uid: Int64, _ peer: Int64 = 0) -> (owner: Int64, peer: Int64)? {
            let item = PendingDeletionItem(seq: 1, id: 42, peer: peer, accountId: uid,
                receivedAt: 0, source: "test", corrId: "test", mediaOperation: nil)
            return resolveConfirmedOwnerLocked(for: item, activeAcc: 200, knownAccountCount: 2)
        }
        // Preview imported before the deletion. UI later confirms account B.
        _msgTextById["100:42"] = ["accountId": NSNumber(value: 100), "peer": NSNumber(value: 501)]
        precondition(resolve(0)?.owner == -1)
        precondition(resolve(200) == nil)
        _msgTextById["200:42"] = ["accountId": NSNumber(value: 200), "peer": NSNumber(value: 502)]
        guard case let .identified(uid) = deletionOwner(in: [contact, a]) else { fatalError() }
        precondition(resolve(uid)?.owner == 100 && resolve(uid)?.peer == 501)
        precondition(resolve(200)?.peer == 502)
        precondition(resolve(0)?.owner == -1)
        precondition(resolve(uid, -1000000000123) == nil)
        _msgTextSnapshots["100:-1000000000123:42"] = "sample"
        precondition(resolve(uid, -1000000000123)?.owner == 100)
        precondition(resolve(200, -1000000000123) == nil)
        precondition(deletionOwner(in: []) == .missing)
        print("PASS: scoped deletion identity")
    }
}
Test.run()
"""


class OwnerTests(unittest.TestCase):
    def test_batch_wiring(self):
        self.assertEqual(source.count("stripTTLUpdates(data.updates, users: data.users, source: source)"), 2)
        self.assertEqual(source.count("stripTTLUpdates(data.otherUpdates, users: data.users, source: source)"), 3)
        self.assertIn("let resolvedOwner = deletionOwner(owner, contextOwner: contextOwner)", source)
        self.assertIn("protectDeletion(id: id, peer: peer, owner: ownerAccount)", source)
        self.assertIn('reason: "no_self_in_batch"', source)

    def test_no_owner_guess(self):
        resolver = declaration("static func resolveConfirmedOwnerLocked(")
        self.assertLess(resolver.index("if knownAccountCount > 1"), resolver.index("guard activeAcc > 0"))
        self.assertNotIn("MxLastKnownUserId", harness())

    @unittest.skipUnless(shutil.which("swift"), "Swift required")
    def test_swift_resolver(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "owners.swift"
            path.write_text(harness(), encoding="utf-8")
            subprocess.run(["swift", str(path)], check=True)


if __name__ == "__main__":
    unittest.main()
