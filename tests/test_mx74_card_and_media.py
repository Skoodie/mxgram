#!/usr/bin/env python3
"""mx74 regression checks: local deleted-message card in chat and opt-in
local saving of protected media (photo/video/voice/document/TTL).

Static source invariants + small model checks only. These do NOT replace a
Theos/macOS build or physical iPhone testing.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "Sources" / "tgapi"
TLPARSER = SRC / "TLParser.swift"
UIHOOKS = SRC / "UI" / "UIHooks.xm"
MXM = SRC / "UI" / "Mx.m"
DESIGN_M = SRC / "UI" / "MxDesignSystem.m"
DESIGN_H = SRC / "UI" / "MxDesignSystem.h"
CARD = SRC / "UI" / "MxJournalCard.inc"
CONST_H = SRC / "Constants.h"
HEADERS_H = SRC / "Headers.h"
SETTINGS_M = SRC / "MxSettingsHelpers.m"


def read(path):
    return path.read_text(encoding="utf-8")


class DeletedCardInvariants(unittest.TestCase):
    def test_card_is_local_scoped_and_dismissible(self):
        ui = read(UIHOOKS)
        self.assertIn("kMxChatDeletedCardTag = 998813", ui)
        self.assertIn("mxLayoutChatDeletedCardContent", ui)
        self.assertIn("mxUpdateChatDeletedCard(vc, helper, activeAcc, peerId, items)", ui)
        self.assertIn("mxDeletedMediaKindLabel", ui)
        self.assertIn("mxDeletedMediaBadge", ui)
        self.assertIn("mxChatCardDismissedKey", ui)
        self.assertIn("didTapCardClose:", ui)
        self.assertIn("didTapCardOpenLog:", ui)
        self.assertIn("didTapCard:", ui)
        self.assertIn("mxPresentDeletedSheet", ui)
        self.assertIn("deletedMessagesLogForPeer:peerId", ui)
        self.assertIn("[[s.view viewWithTag:kMxChatDeletedCardTag] removeFromSuperview]", ui)
        # Card is removed in every empty/disabled/unresolved path.
        pill_fn = ui[ui.index("static void mxUpdateChatDeletedPill("):]
        pill_fn = pill_fn[:pill_fn.index("%hook _TtC10TelegramUI18ChatControllerImpl")]
        self.assertGreaterEqual(pill_fn.count("[existingCard removeFromSuperview]"), 4)
        self.assertIn("cardEntryKey", ui)
        # The sheet exposes saved media and falls back to text copy.
        self.assertIn('mxPresentSavedMedia(self, mediaFile, item[@"mediaKind"])', ui)
        self.assertIn("cell.imageView.image = nil", ui)
        self.assertIn("mxJournalSavedMediaThumbnail(item[@\"mediaFile\"])", ui)


class SavedMediaInvariants(unittest.TestCase):
    def test_opt_in_key_and_parser_storage(self):
        const = read(CONST_H)
        headers = read(HEADERS_H)
        settings = read(SETTINGS_M)
        parser = read(TLPARSER)
        self.assertIn('kSaveProtectedMedia @"MxSaveProtectedMedia"', const)
        self.assertIn("+ (void)clearSavedMedia;", headers)
        self.assertIn("+ (NSString *)savedMediaPathForFileRef:(NSString *)fileRef;", headers)
        self.assertIn("kSaveProtectedMedia: @(MxSettingTypeBool)", settings)

        self.assertIn('private static let savedMediaKey = "MxSaveProtectedMedia"', parser)
        self.assertIn('private static let savedMediaDirName = "media"', parser)
        self.assertIn("pending_media_refs.json", parser)
        self.assertIn("pendingMediaRefs", parser)
        self.assertIn("private static let maxSavedMediaBytes = 50 * 1024 * 1024", parser)
        self.assertIn("private static func protectedMediaRef(", parser)
        self.assertIn("documentMediaRef", parser)
        self.assertIn("Int(audio.flags) & Int(1 << 10)", parser)
        self.assertIn('case .documentAttributeVideo(_):', parser)
        self.assertIn('"ttl": NSNumber(value: item.ttlSeconds != nil)', parser)
        self.assertIn('telegram-cloud-document-\\(dcId)-\\(docId)', parser)
        self.assertIn('telegram-cloud-photo-size-\\(dcId)-\\(photoId)-\\(spec)', parser)
        self.assertIn('@objc static func savedMediaPath(forFileRef fileRef: String) -> String?', parser)
        self.assertIn("savedMediaPathForFileRef:fileRef", read(DESIGN_M))
        self.assertIn('!name.contains("/"), !name.contains("\\\\"), !name.contains("..")', parser)

    def test_media_is_copied_before_deletion_and_scoped_to_account_chat(self):
        parser = read(TLPARSER)
        self.assertIn("persistProtectedMediaFromPostbox(ref: ref, accountId: ownId, peer: resolvedPeer, id: id)", parser)
        self.assertIn("let peekMediaRef = deletedQueue.sync { pendingMediaRefs[photoKey] }", parser)
        self.assertIn("let savedMediaRef = pendingMediaRefs.removeValue(forKey: photoKey)", parser)
        self.assertIn('"mediaFile": "file:\\(dest.lastPathComponent)"', parser)
        self.assertIn('"mediaKind": kind', parser)
        self.assertIn("let baseName = \"\\(accountId)_\\(peer)_\\(id)_\\(photoId)\"", parser)
        self.assertIn("let baseName = \"\\(accountId)_\\(peer)_\\(id)_\\(docId)\"", parser)
        # Cache only for protected chats/accounts and require the opt-in key.
        cache_fn = parser[parser.index("private static func cacheSnapshotIfNeeded("):]
        cache_fn = cache_fn[:cache_fn.index("private static func recordIncomingOriginal(")]
        self.assertIn("let mediaEnabled = UserDefaults.standard.bool(forKey: savedMediaKey)", cache_fn)
        self.assertIn("MxProtectionShouldProtectDelete(account, peer)", cache_fn)
        self.assertIn("pendingMediaRefs[key] = mediaRef", cache_fn)
        # No upload path for saved media.
        self.assertNotIn("URLSession", parser[parser.index("private static func protectedMediaRef("):parser.index("private static func rememberGroupAuthor(")])

    def test_media_files_are_cleaned_on_clear_retention_and_logout(self):
        parser = read(TLPARSER)
        self.assertIn("private static func removeMediaFiles(forEntries entries: [[String: Any]])", parser)
        self.assertIn("private static func removeMediaFiles(accountId: Int64, peer: Int64? = nil)", parser)
        self.assertIn("private static func dropPendingMediaRefs(accountId: Int64, peer: Int64? = nil)", parser)
        self.assertIn("removeMediaFiles(forEntries: removedDeleted)", parser)
        removal = parser.split("private static func removeMessageJournalRecords", 1)[1].split("private static func notifyMessageJournalChanged", 1)[0]
        self.assertIn("cleanupPhotoPreviewsLocked()", removal)
        self.assertIn("if _deletedLogCache.count > 200 {", parser)
        self.assertIn("removeMediaFiles(forEntries: dropped)", parser)
        self.assertIn("dropPendingMediaRefs(accountId: accountId)", parser)
        self.assertIn("removeMediaFiles(accountId: accountId)", parser)
        self.assertIn("removeMediaFiles(accountId: accountId, peer: peer)", parser)
        self.assertIn("removeMediaFiles(accountId: userId)", parser)
        self.assertIn("@objc static func clearSavedMedia()", parser)
        self.assertIn("for key in [\"mediaFile\", \"mediaKind\", \"mediaMime\", \"mediaSize\", \"mediaTTL\"]", parser)

    def test_media_extension_model_and_filename_isolation(self):
        parser = read(TLPARSER)
        for magic in ('"jpg"', '"png"', '"webp"', '"gif"', '"ogg"', '"flac"', '"mp4"', '"m4a"', '"webm"', '"wav"', '"mp3"'):
            self.assertIn(magic, parser)
        # Model the filename prefix isolation used for cleanup.
        def name(account, peer, msg_id, asset, ext):
            return f"{account}_{peer}_{msg_id}_{asset}.{ext}"

        def belongs(filename, account, peer=None):
            prefix = f"{account}_{peer}_" if peer is not None else f"{account}_"
            return filename.startswith(prefix)

        a = name(10, -100, 7, 55, "mp4")
        b = name(100, -100, 7, 55, "mp4")
        self.assertTrue(belongs(a, 10, -100))
        self.assertFalse(belongs(a, 100))
        self.assertFalse(belongs(a, 10, -101))
        self.assertTrue(belongs(b, 100, -100))
        # Path traversal-style file refs are rejected by the same rules as thumbnails.
        for bad in ("", "file:", "file:../x", "file:a/b", "file:a\\\\b", "file:x" * 80):
            name_part = bad[5:] if bad.startswith("file:") else bad
            ok = bool(name_part) and len(name_part) <= 160 and "/" not in name_part and "\\" not in name_part and ".." not in name_part
            self.assertFalse(ok, bad)


class SettingsAndJournalSurface(unittest.TestCase):
    def test_toggle_row_mapping_and_cleanup_on_disable(self):
        mx = read(MXM)
        self.assertIn('@"key": kSaveProtectedMedia', mx)
        self.assertIn("case 17: return kSaveProtectedMedia;", mx)
        self.assertIn("return 1 + (self.isMessagesExpanded ? 20 : 0);", mx)
        self.assertIn("mIdx == 17", mx)
        self.assertIn("if ([switchKey isEqualToString:kSaveProtectedMedia] && !sender.isOn) [TLParser clearSavedMedia];", mx)
        self.assertIn('@"mediaFile": savedMediaFile', mx)
        self.assertIn('@"mediaKind": savedMediaFile.length ? (entry[@"mediaKind"] ?: @"") : @""', mx)
        self.assertIn('boolForKey:kSaveProtectedMedia', mx)
        self.assertIn('mxPresentSavedMediaForAccount(self, entry[@"mediaFile"], entry[@"mediaKind"], self.scopedAccountId)', mx)

    def test_journal_card_and_design_system_expose_saved_media(self):
        card = read(CARD)
        design_m = read(DESIGN_M)
        design_h = read(DESIGN_H)
        self.assertIn("mxJournalSavedMediaThumbnail", design_h)
        self.assertIn("mxPresentSavedMedia", design_h)
        self.assertIn("UIImage *mxJournalSavedMediaThumbnail(NSString *fileRef)", design_m)
        self.assertIn("BOOL mxPresentSavedMedia(UIViewController *presenter, NSString *fileRef, NSString *kind)", design_m)
        self.assertIn("UIActivityViewController", design_m)
        self.assertIn("mxJournalSavedMediaThumbnail(entry[@\"mediaFile\"])", card)
        self.assertIn("Медиа сохранено", card)


if __name__ == "__main__":
    unittest.main(verbosity=2)
