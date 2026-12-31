#!/usr/bin/env python3
"""Stage 5a regression tests for P0-1a (lightweight _deletedIds cache under dedicated lock).

Host-side static/logic checks only; they do NOT compile Swift or verify TSan/runtime.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"


def fn_body(src: str, marker: str, end_marker: str) -> str:
    start = src.index(marker)
    end = src.index(end_marker, start)
    return src[start:end]


class DeletedIdsLockInvariants(unittest.TestCase):
    def setUp(self):
        self.src = TLPARSER.read_text(encoding="utf-8")

    def test_dedicated_lock_and_persist_queue_declared(self):
        self.assertIn("private static let deletedIdsLock = NSLock()", self.src)
        self.assertIn("private static let deletedIdsPersistQueue = DispatchQueue(label: \"com.mx.deletedIds.persist\"", self.src)

    def test_is_deleted_does_not_touch_deleted_queue(self):
        body = fn_body(self.src, "private static func isDeletedMessage(", "/// Load persisted deleted IDs")
        self.assertIn("deletedIdsLock.lock()", body)
        self.assertIn("deletedIdsLock.unlock()", body)
        self.assertNotIn("deletedQueue", body)

    def test_remember_deletion_is_off_deleted_queue_and_coalesced(self):
        body = fn_body(self.src, "private static func rememberDeletion(", "private static func scheduleDeletedIdsPersist(")
        self.assertIn("deletedIdsLock.lock()", body)
        self.assertNotIn("deletedQueue", body)
        self.assertNotIn("UserDefaults.standard.set", body)
        self.assertIn("_deletedIdsGeneration &+= 1", body)
        self.assertIn("scheduleDeletedIdsPersist(snapshot, generation: generation)", body)
        sched = fn_body(self.src, "private static func scheduleDeletedIdsPersist(", "private static var isRu: Bool")
        self.assertIn("deletedIdsPersistQueue.async", sched)
        self.assertIn("while let pending = _deletedIdsPersistPending", sched)
        self.assertIn("_deletedIdsPersistInFlight", sched)
        self.assertIn("pending.generation > generation", sched)
        self.assertIn("_deletedIdsPersistWrittenGeneration", sched)

    def test_load_uses_dedicated_queue_and_unions(self):
        body = fn_body(self.src, "@objc static func loadPersistedIds()", "// MARK: - Background Notification Cache Import")
        self.assertIn("deletedIdsPersistQueue.async", body)
        self.assertNotIn("deletedQueue.async", body)
        self.assertIn("formUnion", body)


class PersistCoalescingModel(unittest.TestCase):
    """Mirrors scheduleDeletedIdsPersist: serial queue, latest snapshot wins."""

    def test_latest_snapshot_wins_during_inflight_write(self):
        pending = None
        in_flight = False
        writes = []

        def enqueue(snap):
            nonlocal pending, in_flight
            pending = snap
            if in_flight:
                return
            in_flight = True
            while pending is not None:
                cur = pending
                pending = None
                writes.append(cur)
            in_flight = False

        enqueue({"k": {1}})
        # simulate in-flight write started, new snapshots arrive
        in_flight = True
        enqueue({"k": {1, 2}})
        enqueue({"k": {1, 2, 3}})
        pending_before = pending
        in_flight = False
        # finish loop
        while pending is not None:
            cur = pending
            pending = None
            writes.append(cur)
        self.assertEqual(writes[-1], {"k": {1, 2, 3}})
        self.assertEqual(pending_before, {"k": {1, 2, 3}})


if __name__ == "__main__":
    unittest.main()
