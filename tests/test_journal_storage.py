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

    def test_photo_previews_follow_the_journal_record(self):
        parser = (root / "TLParser.swift").read_text(encoding="utf-8")
        card = (root / "UI/MxJournalCard.inc").read_text(encoding="utf-8")
        mx = (root / "UI/Mx.m").read_text(encoding="utf-8")
        self.assertIn("item.ttlSeconds == nil, item.video == nil", parser)
        self.assertIn("pendingPhotoPreviews.removeValue(forKey: photoKey)", parser)
        self.assertIn('entry["photoPreview"] = preview', parser)
        self.assertIn('removeValue(forKey: "photoPreview")', parser)
        self.assertIn("case 16: return kSavePhotoPreviews;", mx)
        self.assertIn("if (!avatarPeer) avatarPeer", mx)
        self.assertIn("cachedAvatarForId:avatarPeer accountId:accId", mx)
        self.assertIn('self.photoPreview.image = mxJournalThumbnail(entry[@"photoPreview"])', card)
        self.assertIn("self.photoPreview.image = nil", card)
        self.assertIn('self.photoPreview.hidden = self.photoPreview.image == nil', card)

    def test_postbox_photo_preview_lookup_is_account_scoped_and_safe(self):
        parser = (root / "TLParser.swift").read_text(encoding="utf-8")
        design = (root / "UI/MxDesignSystem.m").read_text(encoding="utf-8")
        self.assertIn("pending_photo_refs.json", parser)
        self.assertIn("telegram-cloud-photo-size-\\(dcId)-\\(photoId)-\\(spec)", parser)
        self.assertIn("_accountRecordToUserId.first(where: { $0.value == accountId })?.key", parser)
        self.assertIn("isSupportedImageData(data)", parser)
        self.assertIn("persistPhotoPreviewFromPostbox(ref: ref, accountId: ownId, peer: resolvedPeer, id: id)", parser)
        self.assertIn("FileManager.default.removeItem(at: dir)", parser)
        self.assertIn('BOOL isFileRef = [encoded hasPrefix:@"file:"];', design)
        self.assertIn('[name containsString:@".."]', design)
        self.assertIn("mxDecodeThumbnail(encoded, 512)", design)
        self.assertIn("mxDecodeThumbnail(encoded, 128)", design)
        self.assertIn("telegram-peer-photo-size-", parser)
        self.assertIn("postbox:", parser)

    def test_chat_has_one_summary_row_and_stable_feature_switches(self):
        protection = (root / "UI/MxMessageProtectionViewController.m").read_text(encoding="utf-8")
        self.assertIn('return 1 + (NSInteger)self.peerEntries.count;', protection)
        self.assertIn('detail.editingPeer = [entry[@"peerId"] longLongValue]', protection)
        self.assertIn('return mxProtGlobalFlag(edit) && mxProtAccountFlag', protection)
        self.assertIn('BOOL enabled = !reason && mxProtChatFlag(rule, self.chatMode, edit)', protection)
        self.assertIn('cell.toggleSwitch.enabled = !reason', protection)
        self.assertIn('mxProtChatFlag(rule, self.chatMode, NO)', protection)
        self.assertIn('mxProtChatFlag(rule, self.chatMode, YES)', protection)
        self.assertIn('!edit && !mxProtScopeEnabled(peer)', protection)
        self.assertIn('MxChatProtectionModeSelected', protection)
        hooks = (root / "UI/UIHooks.xm").read_text(encoding="utf-8")
        chat = hooks.split("static void mxUpdateChatDeletedPill(", 1)[1]
        self.assertLess(chat.index("mxUpdateChatShield("), chat.index("if (!enabled || !mxBoolDefaultTrue(kShowDeletedPill))"))
        self.assertIn("presentForPeer:self.peerId fromController:self.hostVC", hooks)
        self.assertIn('addObserverForName:@"MxProtectionPolicyDidChange"', hooks)
        self.assertIn('stringByReplacingOccurrencesOfString:@"&ndsp;"', protection)

    def test_profile_button_presents_details_and_preserves_history(self):
        hooks = (root / "UI/UIHooks.xm").read_text(encoding="utf-8")
        profile = (root / "UI/MxPeerDetails.inc").read_text(encoding="utf-8")
        self.assertIn('MXPeerDetailsController alloc', hooks)
        self.assertIn('profileChangesForPeerId:peerId', hooks)
        self.assertIn('UIPasteboard.generalPasteboard.string = self.peerIdText;', profile)
        self.assertIn('registration year is an estimate based on the ID', profile)
