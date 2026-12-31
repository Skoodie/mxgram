#!/usr/bin/env python3
"""Stage 5b regression tests for P0-1b (async JSON persistence with generation counters).

Host-side static/logic checks only; they do NOT compile Swift or verify crash behavior.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
HOOKS = ROOT / "Sources" / "tgapi" / "Hooks.xm"
HEADERS = ROOT / "Sources" / "tgapi" / "Headers.h"

FORBIDDEN_IN_BARRIER = (
    "mxSaveJSON(",
    "UserDefaults.standard.set(",
    "FileManager.default.",
    "Data(contentsOf",
)


def extract_blocks_with(src: str, needle: str):
    """Very small brace matcher: yields bodies of closures opened after needle."""
    out = []
    idx = 0
    while True:
        i = src.find(needle, idx)
        if i < 0:
            break
        j = src.find("{", i)
        if j < 0:
            break
        depth = 0
        k = j
        while k < len(src):
            c = src[k]
            if c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
                if depth == 0:
                    out.append(src[j:k + 1])
                    break
            k += 1
        idx = k + 1
    return out


def strip_nested_io(body: str) -> str:
    """Remove blocks that execute on mxIOQueue (they are intentionally off-barrier)."""
    for needle in ("mxScheduleIOBlock", "mxIOQueue.async"):
        while True:
            i = body.find(needle)
            if i < 0:
                break
            j = body.find("{", i)
            if j < 0:
                break
            depth = 0
            k = j
            while k < len(body):
                if body[k] == "{":
                    depth += 1
                elif body[k] == "}":
                    depth -= 1
                    if depth == 0:
                        break
                k += 1
            body = body[:i] + body[k + 1:]
    return body


class IoQueueInvariants(unittest.TestCase):
    def setUp(self):
        self.src = TLPARSER.read_text(encoding="utf-8")

    def test_generation_and_flush_infrastructure_present(self):
        self.assertIn("private static let mxIOQueue = DispatchQueue(label: \"com.mx.io.persist\"", self.src)
        self.assertIn("private static var mxIOGeneration: [String: UInt64]", self.src)
        self.assertIn("private static var mxIOWrittenGeneration: [String: UInt64]", self.src)
        self.assertIn("private static func mxScheduleJSONSave", self.src)
        self.assertIn("private static func mxDrainIOWrites", self.src)
        self.assertIn("guard write.generation > written else { continue }", self.src)
        self.assertIn("@objc static func flushPendingWrites()", self.src)
        headers = HEADERS.read_text(encoding="utf-8")
        self.assertIn("+ (void)flushPendingWrites;", headers)
        hooks = HOOKS.read_text(encoding="utf-8")
        self.assertIn("UIApplicationDidEnterBackgroundNotification", hooks)
        self.assertIn("[TLParser flushPendingWrites]", hooks)

    def test_no_synchronous_io_inside_barrier_blocks(self):
        violations = []
        for queue in ("deletedQueue", "editQueue", "peerNameQueue"):
            for kind in (".async(flags: .barrier)", ".sync(flags: .barrier)"):
                needle = queue + kind
                for body in extract_blocks_with(self.src, needle):
                    body = strip_nested_io(body)
                    for bad in FORBIDDEN_IN_BARRIER:
                        if bad in body:
                            violations.append((needle, bad))
        self.assertEqual(violations, [], f"synchronous I/O still inside barriers: {violations}")

    def test_edit_history_uses_coalesced_io_queue(self):
        self.assertIn("_editHistoryPersistPending", self.src)
        self.assertIn("_editHistoryPersistInFlight", self.src)
        body = self.src[self.src.index("private static func writeEditHistoryLocked()"):]
        body = body[:body.index("private static func scheduleEditPersistLocked()")]
        self.assertIn("mxIOQueue.async", body)
        self.assertNotIn("UserDefaults.standard.set", body.split("mxIOQueue.async")[0])


class GenerationCoalescingModel(unittest.TestCase):
    """Mirrors mxScheduleJSONSave/mxDrainIOWrites generation semantics."""

    def test_newer_generation_wins_and_stale_is_skipped(self):
        pending = {}
        generation = {}
        written = {}

        def schedule(name, payload):
            generation[name] = generation.get(name, 0) + 1
            pending[name] = (payload, generation[name])

        def drain_batch():
            batch = dict(pending)
            pending.clear()
            for name, (payload, gen) in batch.items():
                if gen <= written.get(name, 0):
                    continue
                written[name] = gen
                yield name, payload

        schedule("deleted_log.json", "v1")
        schedule("deleted_log.json", "v2")
        schedule("pending_photo_refs.json", "p1")
        first = list(drain_batch())
        # Coalesced: only latest deleted_log snapshot in this batch.
        self.assertIn(("deleted_log.json", "v2"), first)
        self.assertNotIn(("deleted_log.json", "v1"), first)
        # A stale snapshot scheduled after the newer write must be skipped.
        pending["deleted_log.json"] = ("v1", 1)
        second = list(drain_batch())
        self.assertEqual(second, [])


if __name__ == "__main__":
    unittest.main()
