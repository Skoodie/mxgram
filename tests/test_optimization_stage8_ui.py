#!/usr/bin/env python3
"""Stage 8 regression tests for UI/observer optimizations (P1-8, P1-9, P1-16, P1-12, P1-14).

Host-side static checks only; they do NOT compile ObjC/Swift or verify device behavior.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
UIHOOKS = ROOT / "Sources" / "tgapi" / "UI" / "UIHooks.xm"
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"


class UiHooksInvariants(unittest.TestCase):
    def setUp(self):
        self.ui = UIHOOKS.read_text(encoding="utf-8")

    def test_node_flags_thread_local_fast_path(self):
        self.assertIn("static _Thread_local uintptr_t sMxTLLastNodeClass", self.ui)
        self.assertIn("static _Thread_local uint32_t sMxTLLastNodeFlags", self.ui)
        fn = self.ui[self.ui.index("static uint32_t mxNodeFlagsForClass(Class cls)"):]
        fn = fn[:fn.index("static const void *kMxNodeHasOverlayKey")]
        self.assertIn("if (sMxTLLastNodeClass == clsBits)", fn)
        self.assertNotIn("atomic_load_explicit(&sMxLastNodeClass", fn)
        self.assertNotIn("atomic_store_explicit(&sMxLastNodeClass", fn)
        self.assertIn("sMxTLLastNodeClass = clsBits", fn)
        self.assertIn("sMxTLLastNodeFlags = flags", fn)

    def test_pill_cache_skips_journal_on_layout(self):
        fn = self.ui[self.ui.index("static void mxUpdateChatDeletedPill("):]
        fn = fn[:fn.index("%hook _TtC10TelegramUI18ChatControllerImpl")]
        self.assertIn("kMxPillCacheKey", fn)
        self.assertIn("if (!refresh)", fn)
        self.assertIn("objc_getAssociatedObject(vc, &kMxPillCacheKey)", fn)
        self.assertGreaterEqual(fn.count("objc_setAssociatedObject(vc, &kMxPillCacheKey"), 5)

    def test_node_update_scans_all_live_nodes(self):
        self.assertNotIn("static NSMapTable *activeMessageNodesById", self.ui)
        fn = self.ui[self.ui.index("- (void)handleMessagesChanged:"):]
        fn = fn[:fn.index("\n@end")]
        self.assertIn("for (ASDisplayNode *n in activeMessageNodes) [nodesCopy addObject:n]", fn)
        self.assertIn("isDeleted:identifier peer:peerKey", fn)

    def test_chat_controller_observer_lifecycle(self):
        fn = self.ui[self.ui.index("%hook _TtC10TelegramUI18ChatControllerImpl"):]
        fn = fn[:fn.index("%hook _TtC10TelegramUI22TelegramRootController")]
        self.assertIn("- (void)mxEnsureChatObservers", fn)
        self.assertIn("- (void)mxRemoveChatObservers", fn)
        self.assertIn("- (void)viewWillAppear:(BOOL)animated", fn)
        self.assertIn("- (void)viewWillDisappear:(BOOL)animated", fn)
        self.assertIn("[self mxRemoveChatObservers];", fn)
        self.assertIn("[self mxEnsureChatObservers];", fn)


class TlParserUiInvariants(unittest.TestCase):
    def test_peer_cache_preload_off_main(self):
        src = TLPARSER.read_text(encoding="utf-8")
        fn = src[src.index("@objc static func loadPersistedIds()"):]
        fn = fn[:fn.index("// MARK: - Background Notification Cache Import")]
        self.assertIn("peerNameQueue.async", fn)
        self.assertIn("_ = _peerNames", fn)
        self.assertIn("_ = peerAvatars", fn)


if __name__ == "__main__":
    unittest.main()
