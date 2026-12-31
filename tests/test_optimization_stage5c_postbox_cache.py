#!/usr/bin/env python3
"""Stage 5c regression tests for P1-4 / P1-3(partial) (Postbox dir cache + preview I/O outside barrier).

Host-side static/logic checks only; they do NOT compile Swift or verify runtime/device behavior.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"


def fn_body(src: str, marker: str, end_marker: str) -> str:
    start = src.index(marker)
    end = src.index(end_marker, start)
    return src[start:end]


def extract_blocks_with(src: str, needle: str):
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
            if src[k] == "{":
                depth += 1
            elif src[k] == "}":
                depth -= 1
                if depth == 0:
                    out.append(src[j:k + 1])
                    break
            k += 1
        idx = k + 1
    return out


class PostboxCacheInvariants(unittest.TestCase):
    def setUp(self):
        self.src = TLPARSER.read_text(encoding="utf-8")

    def test_cache_declared_and_invalidated(self):
        self.assertIn("private static var _postboxMediaDirsCache: [Int64: [URL]] = [:]", self.src)
        self.assertIn("private static func clearPostboxMediaDirsCacheLocked()", self.src)
        self.assertIn("forceRefresh: Bool = false", self.src)
        # Invalidation must be inside the accountMapQueue blocks of both lifecycle points.
        reg = fn_body(self.src, "@objc static func registerAccountContext(", "@objc static func clearAccountMapping(")
        self.assertGreaterEqual(reg.count("clearPostboxMediaDirsCacheLocked()"), 2)
        clear = fn_body(self.src, "@objc static func clearAccountMapping(", "private static func mxCorrLog")
        self.assertIn("clearPostboxMediaDirsCacheLocked()", clear)

    def test_preview_persist_not_called_inside_deleted_queue_barrier(self):
        barrier_bodies = extract_blocks_with(self.src, "deletedQueue.sync(flags: .barrier)")
        self.assertTrue(barrier_bodies)
        for body in barrier_bodies:
            self.assertNotIn("persistPhotoPreviewFromPostbox", body)
            self.assertNotIn("postboxMediaDirs", body)
            self.assertNotIn("Data(contentsOf", body)

    def test_preview_persist_runs_before_barrier(self):
        fn = fn_body(self.src, "private static func recordDeletedLogEntry(", "if inserted || dupReason == \"upgraded_pending\" {")
        self.assertIn("precomputedPreview", fn)
        self.assertIn("persistPhotoPreviewFromPostbox(ref: ref", fn)
        self.assertIn("deletedQueue.sync { pendingPhotoRefs[photoKey] }", fn)
        # lazy revalidation retry exists
        persist = fn_body(self.src, "private static func persistPhotoPreviewFromPostbox(", "private static func copyPhotoPreviewFromPostbox(")
        self.assertIn("forceRefresh: true", persist)
        self.assertIn("copyPhotoPreviewFromPostbox", persist)

    def test_cache_updated_under_account_map_queue(self):
        fn = fn_body(self.src, "private static func postboxMediaDirs(", "private static func persistPhotoPreviewFromPostbox(")
        self.assertIn("accountMapQueue.sync", fn)
        self.assertIn("_postboxMediaDirsCache[accountId] = out", fn)


class PostboxCacheModel(unittest.TestCase):
    def test_invalidation_and_miss_rescan(self):
        cache = {}
        mapping = {42: 1001}

        def resolve(acc, force=False):
            if not force and acc in cache and cache[acc]:
                return cache[acc], False
            if acc not in mapping:
                return [], False
            dirs = [f"dir-{mapping[acc]}"]
            cache[acc] = dirs
            return dirs, True

        d1, scanned1 = resolve(42)
        self.assertTrue(scanned1)
        d2, scanned2 = resolve(42)
        self.assertFalse(scanned2)
        self.assertEqual(d1, d2)
        # mapping change invalidates
        mapping[42] = 2002
        cache.clear()
        d3, scanned3 = resolve(42)
        self.assertTrue(scanned3)
        self.assertEqual(d3, ["dir-2002"])


if __name__ == "__main__":
    unittest.main()
