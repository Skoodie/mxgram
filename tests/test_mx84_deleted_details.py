"""Exact-message deleted details contracts; UIKit interaction needs iOS."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / "Sources/tgapi/UI"
SOURCE = (UI / "MxDeletedMessageDetails.m").read_text(encoding="utf-8")
HEADER = (UI / "MxDeletedMessageDetails.h").read_text(encoding="utf-8")
HOOKS = (UI / "UIHooks.xm").read_text(encoding="utf-8")


def region(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class DeletedDetailsTests(unittest.TestCase):
    def test_api_requires_explicit_account_peer_and_positive_message_id(self):
        self.assertIn('extern "C"', HEADER)
        self.assertIn("int64_t accountId, int64_t peerId, NSNumber *messageId", HEADER)
        present = region(SOURCE, "void MxPresentDeletedMessageDetails(", "\n}")
        for guard in ("!NSThread.isMainThread", "isKindOfClass:NSNumber.class",
                      "CFBooleanGetTypeID()", "messageId.longLongValue <= 0",
                      "messageId.longLongValue > INT32_MAX", "accountId <= 0", "!peerId",
                      "accountId != [TLParser confirmedActiveAccountId]", "controller.messageId = messageId"):
            self.assertIn(guard, present)
        self.assertIn("presenter.viewIfLoaded.window != anchor.window", present)

    def test_load_is_account_scoped_and_matches_exact_peer_and_message(self):
        load = region(SOURCE, "- (void)mxLoadRecord", "- (NSInteger)tableView:")
        self.assertIn("deletedMessagesLogForAccountId:account", load)
        for match in ('[row[@"accountId"] longLongValue] != account',
                      '[row[@"peer"] longLongValue] != peer', '![row[@"id"] isEqual:messageId]'):
            self.assertIn(match, load)
        self.assertIn("NSDictionary *copy = [matched copy]", load)
        self.assertNotIn("latest", load)
        self.assertNotIn('row[@"deletionTimestamp"] doubleValue] >', load)
        self.assertIn("controller.version != version", load)
        self.assertIn("![controller.messageId isEqual:messageId]", load)

    def test_unknown_time_remains_unknown_without_source_and_explicit_timestamp(self):
        self.assertIn('self.detectedText = MxDetailText(@"MX84_TIME_UNKNOWN")', SOURCE)
        self.assertIn('self.sourceText = MxDetailText(@"MX84_SOURCE_UNKNOWN")', SOURCE)
        load = region(SOURCE, "- (void)mxLoadRecord", "- (NSInteger)tableView:")
        for item in ('copy[@"timestampSource"]', 'copy[@"deletionTimestamp"]',
                     '@"deletion"', '@"notification_delete"', 'isfinite(timestamp)', 'timestamp > 0'):
            self.assertIn(item, load)
        self.assertNotIn('copy[@"ts"]', load)
        self.assertNotIn('copy[@"date"]', load)

    def test_copy_and_journal_recheck_account_version_before_side_effects(self):
        action = region(SOURCE, "didSelectRowAtIndexPath:", "\n@end")
        self.assertLess(action.index("if (![self mxStillCurrent])"), action.index("UIPasteboard"))
        self.assertIn("path.row == 2 && self.entry", action)
        self.assertIn("account == [TLParser confirmedActiveAccountId]", action)
        self.assertIn("version == [TLParser accountStateVersion]", action)
        self.assertIn("MxPresentJournalForChat(account, peer, title)", action)
        self.assertIn('name:@"MxAccountDidChange"', SOURCE)
        self.assertIn("removeObserver:self", SOURCE)

    def test_compact_protected_popover_and_main_thread_result(self):
        present = region(SOURCE, "void MxPresentDeletedMessageDetails(", "\n}")
        for item in ("MxContentSheetNavigationController", "mxProtectMenuController(navigation)",
                     "mxApplyClientThemeToViewController(navigation, presenter)",
                     "UIModalPresentationPopover", "sourceView = anchor", "sourceRect = anchor.bounds"):
            self.assertIn(item, present)
        load = region(SOURCE, "- (void)mxLoadRecord", "- (NSInteger)tableView:")
        self.assertLess(load.index("dispatch_get_main_queue()"), load.index("controller.entry = copy"))


class MessageMarkerTests(unittest.TestCase):
    def test_marker_preserves_14_point_glyph_inside_44_point_accessible_control(self):
        marker = region(HOOKS, "@interface MxDeletedMessageMarker", "@interface MxAntiRevokeUpdater")
        self.assertIn("@interface MxDeletedMessageMarker : UIControl", HOOKS)
        self.assertIn("44.0, 44.0", marker)
        self.assertIn("14.0, 14.0", marker)
        self.assertIn("UIControlEventTouchUpInside", marker)
        self.assertIn("UIAccessibilityTraitButton", marker)
        self.assertIn("- (BOOL)accessibilityActivate", marker)
        self.assertIn("statusIcon.userInteractionEnabled = statusIcon.enabled", marker)
        self.assertIn("statusIcon.enabled = isDeletedMsg &&", marker)
        self.assertIn("statusIcon.symbolView.transform", marker)

    def test_reused_node_and_account_a_b_a_cannot_open_wrong_record(self):
        marker = region(HOOKS, "@interface MxDeletedMessageMarker", "static void mxRenderMessageStatus")
        self.assertIn("MxWeakBox *nodeBox", marker)
        self.assertIn("self.nodeBox = [MxWeakBox new]", marker)
        action = region(marker, "- (void)mxOpenDetails:", "- (BOOL)accessibilityActivate")
        for guard in ("self.accountId != [TLParser confirmedActiveAccountId]",
                      "self.accountVersion != [TLParser accountStateVersion]", "node.view != self.superview",
                      "getMessageIdFromNode:node] isEqual:self.messageId",
                      "getMessagePeerKeyFromNode:node].longLongValue != self.peerId",
                      "responder = responder.nextResponder", "presenter.viewIfLoaded.window != self.window"):
            self.assertIn(guard, action)
        self.assertIn("MxPresentDeletedMessageDetails(presenter, self, self.accountId, self.peerId, self.messageId)", action)
        self.assertNotIn("mxTopViewController", action)

    def test_top_count_pill_keeps_direct_journal_and_hidden_marker_drops_node(self):
        pill = region(HOOKS, "- (void)didTapPill:(id)sender {", "\n@end")
        self.assertIn("[self mxPresentDeletedSheet]", pill)
        self.assertNotIn("MxPresentDeletedMessageDetails", pill)
        render = region(HOOKS, "static void mxRenderMessageStatus", "@interface MxAntiRevokeUpdater")
        self.assertIn("statusIcon.nodeBox.object = node", render)
        self.assertIn("nodeBox.object = nil", render)
        self.assertIn("v.userInteractionEnabled = NO", render)
        self.assertIn("mxSetOverlayHidden(v, YES)", render)


if __name__ == "__main__":
    unittest.main()
