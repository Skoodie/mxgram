#!/usr/bin/env python3
"""Stage 3 regression tests for P0-3 (thread-safe selfDestructingMessageIds lifecycle).

Host-side static/logic checks. They do NOT compile or run Swift; native TSan and
device checks remain required.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"


def read_src() -> str:
    return TLPARSER.read_text(encoding="utf-8")


class SelfDestructSourceInvariants(unittest.TestCase):
    def setUp(self):
        self.src = read_src()

    def test_no_direct_unlocked_set_access_remains(self):
        self.assertNotIn("selfDestructingMessageIds", self.src)
        # ObjC entry point must delegate to the locked helper.
        m = re.search(r"@objc static func isMessageSelfDestructing\(_ msgId: NSNumber, peer: NSNumber\?, accountId: Int64\) -> Bool \{(.*?)\n    \}", self.src, re.S)
        self.assertIsNotNone(m)
        self.assertIn("isSelfDestructingMessageId(msgId.int32Value, peer: peer.int64Value, owner: accountId)", m.group(1))

    def test_locked_helpers_guard_all_mutations(self):
        self.assertIn("private static let selfDestructLock = NSLock()", self.src)
        for fn in ("rememberSelfDestructingMessage", "isSelfDestructingMessageId",
                   "adoptUnscopedSelfDestructIds", "clearSelfDestructIds"):
            m = re.search(r"private static func %s\(.*?\n    \}" % fn, self.src, re.S)
            self.assertIsNotNone(m, fn)
            self.assertIn("selfDestructLock.lock()", m.group(0), fn)
            self.assertIn("selfDestructLock.unlock()", m.group(0), fn)

    def test_lifecycle_hooks_exist(self):
        # Adopt unknown-account ids on confirmation; clear on logout/removal.
        self.assertIn("adoptUnscopedSelfDestructIds(for: userId)", self.src)
        self.assertIn('clearSelfDestructIds(forAccountId: prev)', self.src)
        self.assertIn("clearSelfDestructIds(forAccountId: userId)", self.src)
        # No artificial size cap was introduced.
        idx = self.src.find("selfDestructIdsByAccount")
        block = self.src[idx:idx + 3500]
        for bad in (".count > ", "removeFirst", "maxSelfDestruct"):
            self.assertNotIn(bad, block)


class SelfDestructLifecycleModel(unittest.TestCase):
    """Mirrors the per-account lifecycle (insert / contains / adopt / clear)."""

    def __init__(self, *a, **kw):
        super().__init__(*a, **kw)
        self.by_acc = {}

    def insert(self, acc, mid):
        self.by_acc.setdefault(acc, set()).add(mid)

    def contains(self, mid):
        return any(mid in s for s in self.by_acc.values())

    def adopt(self, acc):
        pending = self.by_acc.pop(0, set())
        if pending:
            self.by_acc.setdefault(acc, set()).update(pending)

    def clear(self, acc):
        self.by_acc.pop(acc, None)

    def test_unknown_ids_adopted_on_confirm(self):
        self.insert(0, 10)
        self.assertTrue(self.contains(10))
        self.adopt(42)
        self.assertNotIn(0, self.by_acc)
        self.assertTrue(self.contains(10))
        self.assertEqual(self.by_acc[42], {10})

    def test_clear_only_removes_target_account(self):
        self.insert(42, 10)
        self.insert(43, 10)
        self.insert(43, 11)
        self.clear(42)
        self.assertTrue(self.contains(10))   # still present in account 43
        self.assertTrue(self.contains(11))
        self.assertNotIn(42, self.by_acc)
        self.assertEqual(self.by_acc[43], {10, 11})

    def test_clear_target_account_when_unique(self):
        self.insert(42, 7)
        self.insert(43, 8)
        self.clear(42)
        self.assertFalse(self.contains(7))
        self.assertTrue(self.contains(8))


if __name__ == "__main__":
    unittest.main()
