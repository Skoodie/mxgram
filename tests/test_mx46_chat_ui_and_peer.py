#!/usr/bin/env python3
"""mx46 regression tests for CHAT_UI diagnostics, Swift ChatControllerImpl
peer key extraction, compact chat trash button,
early-exit reasons, settings toggles, and NSE preservation.

NOTE: Python simulation + static source invariant checks. Does NOT replace
macOS/Theos compilation or physical iPhone verification.
"""
import pathlib
import unittest
from source_helpers import read_with_local_includes

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
UIHOOKS_XM = ROOT / "Sources" / "tgapi" / "UI" / "UIHooks.xm"
LOGGER_H = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.h"
LOGGER_M = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.m"
HEADERS_H = ROOT / "Sources" / "tgapi" / "Headers.h"
CONST_H = ROOT / "Sources" / "tgapi" / "Constants.h"
TWEAK_H = ROOT / "Sources" / "tgapiC" / "include" / "Tweak.h"


class TestMx46(unittest.TestCase):
    def test_chat_ui_category_and_stats_wiring(self):
        lh = LOGGER_H.read_text(encoding="utf-8")
        lm = LOGGER_M.read_text(encoding="utf-8")
        th = TWEAK_H.read_text(encoding="utf-8")
        self.assertIn("MxLogCatChatUI", lh)
        self.assertIn("0x3FFFFu", lh)
        self.assertIn("0x1FFFFu", lm)
        self.assertIn('return @"CHAT_UI";', lm)
        self.assertIn("--- Chat UI Statistics ---", lm)
        self.assertIn("ControllersAttached:", lm)
        self.assertIn("PeerResolutionSuccess:", lm)
        self.assertIn("PeerResolutionFailures:", lm)
        self.assertIn("LocalEntriesRendered:", lm)
        self.assertIn("LastRenderFailureReason:", lm)
        self.assertIn("MxDebugLogRecordChatUIStat", th)
        self.assertIn("MxDebugLogSetChatUIStringStat", th)

    def test_controller_peer_key_bridge_and_settings(self):
        hh = HEADERS_H.read_text(encoding="utf-8")
        tl = TLPARSER.read_text(encoding="utf-8")
        ui = read_with_local_includes(UIHOOKS_XM)
        ch = CONST_H.read_text(encoding="utf-8")
        self.assertIn("+ (NSNumber *)getChatPeerKeyFromController:(id)controller;", hh)
        self.assertIn("@objc static func getChatPeerKey(fromController controller: Any) -> NSNumber?", tl)
        self.assertIn("deletionTimestamp", tl)
        self.assertIn("timestampSource", tl)
        self.assertIn("[TLParser getChatPeerKeyFromController:vc]", ui)
        self.assertIn("mxCachedChatPeerKey", ui)
        self.assertIn("mxLogChatUIReasonOnce", ui)
        self.assertIn("kShowDeletedPill", ch)

    def test_pill_opens_scoped_log_without_drawer(self):
        ui = read_with_local_includes(UIHOOKS_XM)
        self.assertNotIn("mxUpdateChatInlineDeletedStrip", ui)
        self.assertIn("deletedMessagesLogForPeer:peerId", ui)
        route = ui.split("- (void)mxPresentDeletedSheet", 1)[1].split("- (void)didTapPill:", 1)[0]
        self.assertIn("int64_t account = self.accountId", route)
        self.assertIn("account <= 0 || account != [TLParser confirmedActiveAccountId]", route)
        self.assertIn("MxPresentJournalForChat(account, self.peerId, title)", route)
        menu = UIHOOKS_XM.with_name("Mx.m").read_text(encoding="utf-8")
        presentation = menu.split("void MxPresentJournalForChat(", 1)[1]
        self.assertIn("journal.journalPeer = peerId", presentation)
        self.assertIn("accountId != [TLParser confirmedActiveAccountId]", presentation)
        self.assertIn("version != [TLParser accountStateVersion]", presentation)
        self.assertIn('[item[@"peer"] longLongValue] != self.journalPeer', menu)
        self.assertIn("deletedMessagesLogForAccountId:accId", menu)
        self.assertNotIn("MxChatDeletedSheetController", ui)
        self.assertIn("action:@selector(didTapPill:)", ui)
        self.assertIn("(unsigned long)items.count", ui)

    def test_pill_preference_and_timeout(self):
        ui = read_with_local_includes(UIHOOKS_XM)
        menu = UIHOOKS_XM.with_name("Mx.m").read_text(encoding="utf-8")
        self.assertIn("kShowDeletedPill: @YES", ui)
        self.assertIn("BOOL showPill = mxBoolDefaultTrue(kShowDeletedPill)", ui)
        self.assertIn("if (!enabled || !showPill)", ui)
        self.assertIn("self.isMessagesExpanded ? 23", menu)
        self.assertIn("case 12: return kShowDeletedPill;", menu)
        self.assertIn('@"key": kShowDeletedPill', menu)
        self.assertIn("remaining * NSEC_PER_SEC", ui)
        self.assertIn("t0 + duration - CACurrentMediaTime()", ui)

    def test_early_exit_reasons_present(self):
        ui = read_with_local_includes(UIHOOKS_XM)
        for rsn in (
            "controller_nil",
            "view_not_loaded",
            "feature_disabled",
            "account_unresolved",
            "peer_unresolved",
            "empty_history",
        ):
            self.assertIn(rsn, ui)


if __name__ == "__main__":
    unittest.main(verbosity=2)
