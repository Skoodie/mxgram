"""Regression checks for wiring, scoping and access in the new settings screens."""
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "Sources/tgapi"


class JournalStorageTests(unittest.TestCase):
    def test_only_message_journals_are_pruned_on_their_queue(self):
        swift = (root / "TLParser.swift").read_text(encoding="utf-8")
        storage = swift.split("private static let journalRetentionKey", 1)[1].split(
            "@objc static func clearDeletedMessagesLog(forPeer", 1)[0]
        self.assertIn('values?[String(accountId)]', storage)
        self.assertIn('deletedQueue.async(flags: .barrier)', storage)
        self.assertIn('scopedJournalRecord($0, accountId: accountId, peer: peer)', storage)
        self.assertIn('scopedJournalRecord(entry, accountId: accountId) && journalRecordExpired', storage)
        self.assertIn('_deletedLogCache.removeAll(where: matches)', storage)
        self.assertIn('_editedLogCache.removeAll(where: matches)', storage)
        self.assertNotIn('_profileChangesCache', storage)
        self.assertNotIn('_editHistory', storage)

    def test_settings_are_linked_and_confirmation_is_account_scoped(self):
        host = (root / "UI/Mx.m").read_text(encoding="utf-8")
        storage = (root / "UI/MxJournalStorage.inc").read_text(encoding="utf-8")
        self.assertIn('@selector(openJournalStorage)', host)
        self.assertIn('storage.accountId = self.scopedAccountId', host)
        self.assertIn('self.accountId == [TLParser confirmedActiveAccountId]', storage)
        self.assertIn('if ([weakSelf isActiveAccount]) action();', storage)
        self.assertIn('clearMessageJournalForPeer:peer accountId:account', storage)

    def test_chat_has_one_summary_row_and_stable_feature_switches(self):
        protection = (root / "UI/MxMessageProtectionViewController.m").read_text(encoding="utf-8")
        self.assertIn('return 1 + (NSInteger)self.peerEntries.count;', protection)
        self.assertIn('detail.editingPeer = [entry[@"peerId"] longLongValue]', protection)
        self.assertIn('return mxProtGlobalFlag(edit) && mxProtAccountFlag', protection)
        self.assertIn('cell.toggleSwitch.on = available &&', protection)
        self.assertIn('stringByReplacingOccurrencesOfString:@"&ndsp;"', protection)

    def test_profile_button_presents_details_and_preserves_history(self):
        hooks = (root / "UI/UIHooks.xm").read_text(encoding="utf-8")
        profile = (root / "UI/MxPeerDetails.inc").read_text(encoding="utf-8")
        self.assertIn('MXPeerDetailsController alloc', hooks)
        self.assertIn('profileChangesForPeerId:peerId', hooks)
        self.assertIn('UIPasteboard.generalPasteboard.string = self.peerIdText;', profile)
        self.assertIn('registration year is an estimate based on the ID', profile)
