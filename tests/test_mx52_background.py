"""Regression cases for mx52. Model tests and source checks, not an iOS runtime."""
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "Sources/tgapi"
swift = (root / "TLParser.swift").read_text(encoding="utf-8")
nse = (root / "NSENotificationCache.xm").read_text(encoding="utf-8")
ui = (root / "UI/UIHooks.xm").read_text(encoding="utf-8")


class BackgroundTests(unittest.TestCase):
    def run_events(self, events, disabled=()):
        cache, journal = {}, {}
        for kind, account, peer, mid, text in events:
            key = account, peer, mid
            if account <= 0 or not peer or mid <= 0 or (account, peer) in disabled:
                continue
            if kind == "preview" and text:
                cache.setdefault(key, text)
                if key in journal and journal[key] is None:
                    journal[key] = cache[key]
            if kind == "MESSAGE_DELETED":
                journal.setdefault(key, cache.get(key))
        return journal

    def test_orders_and_repeat(self):
        p = ("preview", 1, 21, 33, "hi")
        d = ("MESSAGE_DELETED", 1, 21, 33, "")
        for seq in ([p, d], [d, p], [p, d, d], [d, d, p]):
            self.assertEqual(self.run_events(seq), {(1, 21, 33): "hi"})

    def test_no_inferred_deletion(self):
        for kind in ("MESSAGE_READ", "unknown", ""):
            self.assertFalse(self.run_events([("preview", 1, 21, 33, "hi"),
                                              (kind, 1, 21, 33, "")]))

    def test_other_account_or_peer_cannot_supply_text(self):
        for account, peer in [(2, 21), (1, -1000000000021), (1, -21)]:
            seq = [("preview", account, peer, 33, "other"),
                   ("MESSAGE_DELETED", 1, 21, 33, "")]
            self.assertEqual(self.run_events(seq), {(1, 21, 33): None})

    def test_reject_incomplete_and_disabled(self):
        for account, peer, mid in [(0, 21, 33), (1, 0, 33), (1, 21, 0), (1, 21, 33)]:
            self.assertFalse(self.run_events([("MESSAGE_DELETED", account, peer, mid, "")],
                                             disabled={(1, 21)}))

    def test_marker_precedes_empty_check_after_privacy(self):
        handler = nse.split("static void mxNSEProcessDeliveredContent", 1)[1]
        self.assertLess(handler.index("mxNSEIsEncryptedOrPrivateDict"), handler.index("mxNSEHandleDeletion"))
        self.assertLess(handler.index("mxNSEHandleDeletion"), handler.index("if (!body.length)"))
        self.assertIn('@"MESSAGE_DELETED"', nse)
        self.assertIn('MxProtectionShouldProtectDeleteForDefaults(shared, uid, peer)', nse)
        self.assertIn('@"delete:%@:%@"', nse)
        self.assertIn("ids.count > 200", nse)

    def test_preview_before_marker_processing(self):
        block = swift.split("var markers:", 1)[1].split("// Phase 3:", 1)[0]
        self.assertLess(block.index("cacheMessageSnapshotIfMissing"), block.index("for marker in markers"))
        self.assertIn("owner: marker.uid", block)
        self.assertIn("MxProtectionShouldProtectDelete(targetAcc, entry.peer)", block)
        self.assertIn("deletedAt == nil && UserDefaults.standard.bool", swift)
        self.assertIn('entryKey.hasPrefix("delete:")', swift)

    def test_account_scoped_persistence(self):
        self.assertIn(r'_msgTextById["\(resolvedAcc):\(id)"]', swift)
        self.assertIn(r'_deletedIds["\(owner):\(id)"]', swift)
        self.assertIn('MxDeletedMsgIdsByAccount', swift)
        self.assertNotIn(r'if let direct = _msgTextSnapshots["\(peer):\(id)"]', swift)

    def test_foreground_refresh_and_banner(self):
        self.assertIn("mxAppBecameActive:", ui)
        self.assertIn("mxRenderMessageStatus(n, deleted, timed)", ui)
        self.assertIn("MxProtectionShouldProtectDelete(account, peer)", ui)
        self.assertIn("self.pendingBanner = nil", ui)
        self.assertIn("getMessagePeerKeyFromNode:n] isEqual:peerKey", ui)
