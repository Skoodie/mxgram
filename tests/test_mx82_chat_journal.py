"""MX82 chat trash uses the shared journal and keeps its account boundary.

Host source contracts only; UIKit rendering and real navigation require an iPhone.
"""
from pathlib import Path
import json
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / "Sources/tgapi/UI"
MAIN = (UI / "Mx.m").read_text(encoding="utf-8")
HOOKS = (UI / "UIHooks.xm").read_text(encoding="utf-8")
CARD = (UI / "MxJournalCard.inc").read_text(encoding="utf-8")
ACTIONS = (UI / "MxJournalActions.inc").read_text(encoding="utf-8")
STYLE = (UI / "MxDesignSystem.m").read_text(encoding="utf-8")
PARSER = (ROOT / "Sources/tgapi/TLParser.swift").read_text(encoding="utf-8")


def section(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]


class ChatJournalTests(unittest.TestCase):
    def test_trash_opens_shared_cards_for_confirmed_account_and_exact_peer(self):
        route = section(HOOKS, "- (void)mxPresentDeletedSheet", "- (void)didTapPill:")
        self.assertIn("[TLParser confirmedActiveAccountId]", route)
        self.assertIn("self.peerId", route)
        self.assertIn("MxPresentJournalForChat(", route)
        self.assertNotIn("MxChatDeletedSheetController", HOOKS)
        self.assertNotIn('@"MxDeletedCell"', HOOKS)
        tap = section(HOOKS, "- (void)didTapPill:(id)sender {", "@end")
        self.assertIn("[self mxPresentDeletedSheet]", tap)
        present = MAIN.split("void MxPresentJournalForChat(", 1)[1]
        for token in ("accountId <= 0", "peerId == 0", "accountId != [TLParser confirmedActiveAccountId]",
                      "version != [TLParser accountStateVersion]", "journal.journalPeer = peerId",
                      "mxProtectMenuController(nav)"):
            self.assertIn(token, present)
        filtered = section(MAIN, "- (void)applyLogFilter", "- (void)searchBar:")
        self.assertIn('[item[@"peer"] longLongValue] != self.journalPeer', filtered)

    def test_host_display_node_class_is_resolved_at_runtime(self):
        refresh = section(HOOKS, "static void mxUpdateChatDeletedPill(", "@interface UIViewController (MxChatObserversPrivate)")
        self.assertIn('Class displayNodeClass = objc_getClass("ASDisplayNode")', refresh)
        self.assertIn("displayNodeClass && [avatarNode isKindOfClass:displayNodeClass]", refresh)
        self.assertIn("mxCacheChatAvatar(avatarNode, vc.view)", refresh)
        self.assertIn("avatarBox.object = nil", refresh)
        # A direct class message/property emits _OBJC_CLASS_$_ASDisplayNode,
        # which this injected dylib cannot link from the host's framework.
        self.assertNotRegex(HOOKS, r"\bASDisplayNode\s*\.\s*class\b")
        self.assertNotRegex(HOOKS, r"\[\s*ASDisplayNode\s+class\s*\]")

    def test_shared_grouped_surface_keeps_round_cards_and_clear_selection(self):
        view = section(MAIN, "@implementation MxSearchableLogViewController", "- (void)dealloc")
        self.assertIn("style:UITableViewStyleInsetGrouped", view)
        self.assertIn("self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor]", view)
        self.assertIn("self.tableView.backgroundColor = [MXSettingsStyle pageBackgroundColor]", view)
        for token in ("_panel.layer.cornerRadius = 22", "kCACornerCurveContinuous",
                      "_panel.backgroundColor = [MXSettingsStyle cardBackgroundColor]",
                      "self.contentView.backgroundColor = UIColor.clearColor",
                      "[UIBackgroundConfiguration clearConfiguration]",
                      "[super setSelected:selected animated:NO]", "[super setHighlighted:highlighted animated:NO]"):
            self.assertIn(token, CARD)
        self.assertIn("colorWithDynamicProvider:", section(STYLE, "+ (UIColor *)pageBackgroundColor", "+ (UIColor *)cardBackgroundColor"))
        self.assertIn("UIUserInterfaceStyleDark", section(STYLE, "+ (UIColor *)cardBackgroundColor", "+ (UIColor *)accentCardBackgroundColor"))
        # Grouped tables supply the outside inset. Each card only adds its body padding.
        self.assertIn("[_panel.leadingAnchor constraintEqualToAnchor:v.leadingAnchor]", CARD)
        self.assertIn("[body.leadingAnchor constraintEqualToAnchor:_panel.leadingAnchor constant:16]", CARD)

    def test_author_date_and_native_scale_avatars_share_existing_mapping(self):
        mapping = section(MAIN, "for (NSDictionary *entry in rawDeleted)", "NSArray<NSDictionary *> *rawProfiles")
        self.assertEqual(mapping.count('cachedAvatarForId:avatarPeer accountId:accId'), 2)
        self.assertEqual(mapping.count('@"displayName": displayName'), 2)
        self.assertEqual(mapping.count('@"journalDate": dt'), 2)
        self.assertIn('entry[@"authorName"]', mapping)
        self.assertIn("mxJournalAvatar(", CARD)
        self.assertIn("mxDecodeThumbnail(encoded, 128)", STYLE)
        self.assertIn("initWithSize:CGSizeMake(34, 34)", STYLE)
        self.assertIn("self.metadata.text = [info componentsJoinedByString:", CARD)
        self.assertIn("adjustsFontForContentSizeCategory = YES", CARD)

    def test_empty_chat_has_no_false_search_failure_or_remove_chat_prompt(self):
        empty = section(MAIN, "if (self.filteredItems.count == 0)", "- (void)openChatForEntry:")
        self.assertIn('TGLoc(@"MX82_JOURNAL_EMPTY_CHAT_DELETED")', empty)
        self.assertIn('TGLoc(@"MX82_JOURNAL_EMPTY_CHAT_EDITED")', empty)
        self.assertIn("BOOL filtered = self.searchBar.text.length > 0 || visibleFilter;", empty)
        self.assertNotIn("visibleFilter || [self hasJournalPeerFilter]", empty)
        self.assertIn("self.scopedAccountId <= 0", empty)
        self.assertIn('TGLoc(@"MX82_JOURNAL_EMPTY_TITLE")', CARD)

    def test_clear_chat_waits_for_confirmation_and_rechecks_owner_and_generation(self):
        clear = section(MAIN, "- (void)mxClearTapped", "- (void)applyLogFilter")
        scoped = section(clear, "if ([self hasJournalPeerFilter])", "  if (self.unifiedMode")
        for token in ("int64_t account = self.scopedAccountId", "int64_t peer = self.journalPeer",
                      "uint64_t version = [TLParser accountStateVersion]", "UIAlertControllerStyleAlert",):
            self.assertIn(token, scoped)
        self.assertIn('actionWithTitle:TGLoc(@"MX82_JOURNAL_CLEAR_CONFIRM")', scoped)
        callback = scoped.split("handler:^(__unused UIAlertAction *action)", 1)[1]
        for guard in ("canUseJournalMenuForAccount:account", "owner.journalPeer != peer", "version != [TLParser accountStateVersion]"):
            self.assertLess(callback.index(guard), callback.index("clearMessageJournalForPeer:peer accountId:account"))
        self.assertNotIn("clearDeletedMessagesLogForAccountId:", scoped)
        parser = section(PARSER, "@objc static func clearMessageJournal(forPeer", "private static func notifyMessageJournalChanged")
        self.assertIn("scopedJournalRecord($0, accountId: accountId, peer: peer)", parser)
        self.assertIn("_deletedLogCache.removeAll(where: matches)", parser)
        self.assertIn("_editedLogCache.removeAll(where: matches)", parser)

    def test_copy_jump_delete_export_and_diff_paths_remain_shared(self):
        context = section(MAIN, "contextMenuConfigurationForRowAtIndexPath:", "\n@end")
        for token in ("UIPasteboard.generalPasteboard.string = text", "MxLogChatActionTitle(entry)",
                      "MxVisibleJournalMessage(account, peer, messageId, deleted)", "tg://privatepost?channel=",
                      "canMutateJournalEntry:entry account:account version:version", 'TGLoc(@"JOURNAL_EXPORT_CHAT")'):
            self.assertIn(token, context)
        self.assertIn("config.performsFirstActionWithFullSwipe = NO", ACTIONS)
        self.assertIn("messageJournalEntriesForPeer:peer accountId:account", ACTIONS)
        self.assertIn("NSDataWritingFileProtectionComplete", ACTIONS)
        switch = section(MAIN, "- (void)didChangeAccount:", "- (void)viewDidLayoutSubviews")
        self.assertIn("[self clearJournalExport]", switch)
        self.assertIn("[self.journalExportPresentation dismissViewControllerAnimated:NO", switch)
        for token in ("self.deletedItems = @[]", "self.editedItems = @[]", "self.journalPeer = 0"):
            self.assertIn(token, switch)
        edits = section(MAIN, 'if (entry[@"oldText"] && entry[@"newText"])', "UIImage *preview =")
        self.assertIn("performWithoutAnimation", edits)
        self.assertIn("performBatchUpdates:nil completion:nil", edits)
        self.assertNotIn("reloadRowsAtIndexPaths", edits)
        self.assertIn("self.beforeText.attributedText = diff[0]", CARD)
        self.assertIn("self.message.attributedText = diff[1]", CARD)

    def test_new_chat_texts_have_equal_bundle_and_embedded_values(self):
        embedded = (UI / "EmbeddedLangs.h").read_text(encoding="utf-8")
        keys = set(re.findall(r'@"(MX82_JOURNAL_[A-Z_]+)"', MAIN + CARD))
        self.assertGreaterEqual(len(keys), 6)
        for language in ("en", "ru"):
            bundle = (ROOT / f"Mx.bundle/{language}.lproj/Localizable.strings").read_text(encoding="utf-8")
            pairs = dict(re.findall(r'^"([A-Z0-9_]+)"\s*=\s*("(?:\\.|[^"\\])*");', bundle, re.M))
            branch = section(embedded, f'if ([code isEqualToString:@"{language}"])', "};")
            for key in keys:
                self.assertIn(key, pairs)
                self.assertTrue(json.loads(pairs[key]))
                self.assertIn(f'@"{key}": @{pairs[key]}', branch)


if __name__ == "__main__":
    unittest.main()
