#!/usr/bin/env python3
"""Stage 4 regression tests for P0-2 (msgId/peerKey node cache, no regex/dump in hot path).

Host-side static checks only; they do NOT compile Swift or verify runtime behavior.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"


def fn_body(src: str, marker: str, end_marker: str) -> str:
    start = src.index(marker)
    end = src.index(end_marker, start)
    return src[start:end]


class MsgIdHotPathInvariants(unittest.TestCase):
    def setUp(self):
        self.src = TLPARSER.read_text(encoding="utf-8")

    def test_mirror_runs_before_description_and_regex(self):
        body = fn_body(self.src, "@objc static func getMessageId(from item: Any)", "private static func extractId(fromMessage")
        self.assertIn("Mirror(reflecting: item)", body)
        self.assertLess(body.index("Mirror(reflecting: item)"), body.index("String(describing: item)"))
        # No per-call regex construction inside the function body.
        self.assertNotIn("NSRegularExpression(pattern:", body)
        self.assertIn("firstInt32Group(msgIdDescRegex", body)

    def test_static_regexes_declared_once(self):
        self.assertIn("private static let msgIdDescRegex", self.src)
        self.assertIn("private static let rawValueIdRegex", self.src)
        self.assertIn("private static let messageIdFallbackRegex", self.src)
        self.assertIn("private static let dumpMessageIdRegex", self.src)
        self.assertIn("import ObjectiveC", self.src)

    def test_node_cache_uses_weak_item_identity(self):
        self.assertIn("private final class MxNodeCacheEntry: NSObject", self.src)
        self.assertIn("weak var item: AnyObject?", self.src)
        self.assertIn("private static func referenceObject", self.src)
        self.assertIn("private static func cachedNodeNumber", self.src)
        self.assertIn("private static func storeNodeNumber", self.src)
        self.assertIn("entry.item === item", self.src)
        id_body = fn_body(self.src, "@objc static func getMessageIdFromNode", "@objc static func getDebugDumpFromNode")
        self.assertIn("cachedNodeNumber(node, key: msgIdNodeCacheKey", id_body)
        self.assertIn("storeNodeNumber(node, key: msgIdNodeCacheKey", id_body)
        self.assertNotIn("NSRegularExpression(pattern:", id_body)
        self.assertNotIn("dump(", id_body)
        peer_body = fn_body(self.src, "@objc static func getMessagePeerKeyFromNode", "private static var peerShapeProbed")
        self.assertIn("cachedNodeNumber(node, key: peerKeyNodeCacheKey", peer_body)
        self.assertIn("storeNodeNumber(node, key: peerKeyNodeCacheKey", peer_body)


if __name__ == "__main__":
    unittest.main()
