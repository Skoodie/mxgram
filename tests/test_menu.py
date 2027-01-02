import re
"""Source invariants for the compact UIKit settings index."""
from pathlib import Path
import unittest

ui = Path(__file__).resolve().parents[1] / "Sources/tgapi/UI"
source = (ui / "Mx.m").read_text(encoding="utf-8")
menu = (ui / "MxMenu.inc").read_text(encoding="utf-8")


class MenuTests(unittest.TestCase):
    def test_home_clear_does_not_reload_detail_sections(self):
        clear = source.split("vc.clearTabHandler = ^", 1)[1].split("  };", 1)[0]
        self.assertLess(clear.index("clearDeletedMessagesLogForAccountId"),
                        clear.index("if (weakSelf.menuSource) return;"))
        self.assertLess(clear.index("if (weakSelf.menuSource) return;"),
                        clear.index("reloadSections:"))

    def test_routes_and_fallback(self):
        for route in ("MXJournal", "MXProtection", "MXDebug", "LANGUAGE", "MXUpdates"):
            self.assertIn("@(" + route + ")", menu)
            self.assertIn("case " + route + ":", source)
        self.assertIn("@(MXAll)", menu)
        self.assertIn("section == GHOST_EXCEPTIONS", source.split("showsMenuSection:", 1)[1].split("}", 1)[0])
        self.assertIn("[self.menuParent markPendingChanges]", source)

    def test_dynamic_size(self):
        self.assertIn("constraintGreaterThanOrEqualToConstant:58", menu)
        self.assertIn("_caption.numberOfLines = 0", menu)
        self.assertIn("adjustsFontForContentSizeCategory", menu)

    def test_native_navigation_and_stable_rows(self):
        button = source.split("- (UIBarButtonItem *)menuButton:", 1)[1].split("- (void)setupHome", 1)[0]
        self.assertIn("initWithImage:", button)
        self.assertNotIn("initWithCustomView:", button)
        self.assertNotIn("[self.tableView beginUpdates]", source)
        cache = source.split('TGLoc(@"CLEAR_FILE_PICKER_CACHE_TITLE");', 1)[1].split("} else if (tRow == 3)", 1)[0]
        self.assertIn("showValueAccessoryWithText:(self.cacheSize ?: @\"…\") minWidth:74.0", cache)
        self.assertNotIn("sizeToFit", cache)
        self.assertNotIn("UIActivityIndicatorView", cache)

    def test_journal_context_menu_uses_profile_link_and_account_guard(self):
        menu = source.split("contextMenuConfigurationForRowAtIndexPath:", 1)[1].split("@end", 1)[0]
        self.assertIn("MxLogProfileURLForEntry(entry)", menu)
        self.assertIn("Open profile", menu)
        self.assertIn("tg://resolve?domain=%@&profile", source)
        self.assertIn("if (profileURL)", menu)
        self.assertEqual(menu.count("canUseJournalMenuForAccount:account"), 7)
        self.assertIn("UIMenuOptionsDisplayInline", menu)

    def test_deleted_jump_requires_a_live_chat_message(self):
        hooks = (ui / "UIHooks.xm").read_text(encoding="utf-8")
        jump = hooks.split("UIView *MxVisibleJournalMessage(", 1)[1].split("void MxHighlightJournalMessage", 1)[0]
        self.assertIn("account != [TLParser confirmedActiveAccountId]", jump)
        self.assertIn("isDeleted:@(messageId) peer:@(peer)", jump)
        self.assertIn("getMessageIdFromNode:node] intValue] == messageId", jump)
        self.assertIn("getMessagePeerKeyFromNode:node] longLongValue] == peer", jump)
        self.assertIn("!view.window", jump)
        self.assertIn("BOOL keptDeleted = deleted && account == [TLParser confirmedActiveAccountId]", source)
        self.assertIn("BOOL canOpenPost = (!deleted || keptDeleted) && peer < -1000000000000LL;", source)
        self.assertIn("if (!visible && !canOpenPost) jump.attributes = UIMenuElementAttributesDisabled", source)
        self.assertIn("MxHighlightJournalMessage(account, peer, messageId, YES)", source)
        route = hooks.split("- (void)mxPresentDeletedSheet", 1)[1].split("- (void)didTapPill:", 1)[0]
        self.assertIn("int64_t account = self.accountId", route)
        self.assertIn("account != [TLParser confirmedActiveAccountId]", route)
        self.assertIn("account <= 0", route)
        self.assertIn("MxPresentJournalForChat(account, self.peerId, title)", route)

    def test_chat_filter_is_scoped_and_resets_on_account_change(self):
        self.assertIn('[item[@"peer"] longLongValue] != self.journalPeer', source)
        self.assertIn('owner.journalPeer = peer', source)
        self.assertIn("self.sourceControl.selectedSegmentIndex != 2", source)
        switch = source.split("- (void)didChangeAccount:", 1)[1].split("- (void)viewDidLayoutSubviews", 1)[0]
        self.assertIn("self.journalPeer = 0", switch)

    def test_tools_cards_preserve_legacy_actions_and_switch_keys(self):
        groups = source.split("- (NSArray<NSArray<NSNumber *> *> *)toolsGroups {", 1)[1].split("}", 1)[0]
        rows = [int(value) for value in re.findall(r"@(\d+)", groups)]
        self.assertCountEqual(rows, [0, *range(2, 12)])
        self.assertEqual(source.count("indexPath = [self settingsPathForVisiblePath:indexPath]"), 2)
        self.assertIn("indexPathForRow:self.toolsGroups[group][path.row].integerValue inSection:TOOLS", source)
        self.assertIn("[sections addIndexesInRange:NSMakeRange(8, self.toolsGroups.count - 1)]", source)

    def test_journal_reuse_and_filters(self):
        card = (ui / "MxJournalCard.inc").read_text(encoding="utf-8")
        self.assertIn("self.beforeText.hidden = !edits || !expanded", card)
        self.assertIn('self.beforeText.text = entry[@"oldText"]', card)
        self.assertIn("self.typeControl.hidden = isProfiles", source)
        self.assertEqual(source.count("[self journalEntryAtIndexPath:indexPath]"), 3)
        self.assertEqual(source.count('@"journalDate": dt'), 3)
        self.assertIn("[calendar startOfDayForDate:date]", source)
        self.assertIn("selector:@selector(didChangeAccount:)", source)
        self.assertIn("account == [TLParser confirmedActiveAccountId]", source)
        self.assertIn("self.journalSections = @[]", source)
        self.assertIn("self.expandedEdit = nil", source)
        self.assertIn("@selector(resetJournalFilters)", source)
        self.assertIn("self.metadata.hidden = !info.count", card)
