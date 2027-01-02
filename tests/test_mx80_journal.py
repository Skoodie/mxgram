"""MX80 features 1-3: source contracts and deterministic host boundary models.

These checks do not compile UIKit/Swift or replace physical iPhone verification.
"""
from pathlib import Path
import json
import re
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PARSER = (ROOT / "Sources/tgapi/TLParser.swift").read_text(encoding="utf-8")
MX = (ROOT / "Sources/tgapi/UI/Mx.m").read_text(encoding="utf-8")
ACTIONS = (ROOT / "Sources/tgapi/UI/MxJournalActions.inc").read_text(encoding="utf-8")
CARD = (ROOT / "Sources/tgapi/UI/MxJournalCard.inc").read_text(encoding="utf-8")


def section(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class JournalEntryDeletionTests(unittest.TestCase):
    def test_swipe_and_context_menu_share_scoped_generation_checked_mutation(self):
        self.assertIn("trailingSwipeActionsConfigurationForRowAtIndexPath", ACTIONS)
        self.assertIn("config.performsFirstActionWithFullSwipe = NO", ACTIONS)
        self.assertIn("remove.attributes = UIMenuElementAttributesDestructive", MX)
        self.assertIn("removeJournalEntry:entry account:account version:version", MX)
        self.assertIn("removeJournalEntry:entry account:account version:version", ACTIONS)
        gate = section(ACTIONS, "- (BOOL)canMutateJournalEntry:", "- (void)removeJournalEntry:")
        for contract in ("account > 0", "account == self.scopedAccountId", "confirmedActiveAccountId",
                         "version == [TLParser accountStateVersion]", 'record[@"accountId"]'):
            self.assertIn(contract, gate)
        self.assertIn('[@[@"deleted", @"edited", @"profile"] containsObject:kind]', gate)

    def test_one_record_removed_after_queue_revalidation(self):
        remove = section(PARSER, "@objc static func removeJournalEntry", "/// A local export")
        self.assertEqual(remove.count("version == accountStateVersion()"), 2)
        self.assertIn("deletedQueue.async(flags: .barrier)", remove)
        self.assertIn("profileLogQueue.async", remove)
        self.assertEqual(remove.count("firstIndex(where:"), 3)
        self.assertNotIn("removeAll", remove)
        for kind in ("deleted", "edited", "profile"):
            self.assertIn(f'@"journalKind": @"{kind}"', MX)
        # Same message edited repeatedly, same peer/id in another account.
        selected = dict(accountId=11, peer=-9, id=7, ts=3, oldText="A", newText="B")
        rows = [dict(selected), dict(selected, ts=4, oldText="B", newText="A"),
                dict(selected, accountId=22)]
        identity = {"accountId", "peer", "id", "ts", "oldText", "newText", "detail"}
        target = {k: v for k, v in selected.items() if k in identity}
        for i, row in enumerate(rows):
            if {k: v for k, v in row.items() if k in identity} == target:
                rows.pop(i)
                break
        self.assertEqual([(r["accountId"], r["ts"]) for r in rows], [(11, 4), (22, 3)])
        stable = section(PARSER, "private static func sameJournalRecord", "/// Foreground-only")
        self.assertIn('"oldText", "newText", "detail"', stable)
        self.assertNotIn('"photoPreview"', stable)

    def test_shared_media_survives_and_late_attachment_cleans_orphan(self):
        cleanup = section(PARSER, "private static func removeMediaFiles(forEntries", "private static func removeMediaFiles(accountId")
        self.assertIn('_deletedLogCache.compactMap { photoPreviewFileName($0["mediaFile"]) }', cleanup)
        self.assertIn("!retained.contains(name)", cleanup)
        remove = section(PARSER, "@objc static func removeJournalEntry", "/// A local export")
        self.assertIn("removeMediaFiles(forEntries: [removed])", remove)
        self.assertIn("cleanupPhotoPreviewsLocked()", remove)
        deferred = section(PARSER, "if let mediaTicket = mediaTicket, savedMediaTicketIsCurrent(mediaTicket),", 'if inserted || dupReason == "upgraded_pending" {')
        self.assertIn("sameJournalRecord($0, expected)", deferred)
        self.assertIn("else {", deferred)
        self.assertIn("removeMediaFiles(forEntries: [saved])", deferred)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ("removed.mov", "shared.jpg", "late.ogg"):
                (root / name).write_bytes(b"fixture")
            retained = {"shared.jpg"}
            for name in ("removed.mov", "shared.jpg", "late.ogg"):
                if name not in retained:
                    (root / name).unlink()
            self.assertEqual({p.name for p in root.iterdir()}, retained)

    def test_account_generation_blocks_a_b_a_action(self):
        account, generation = 11, 4
        expected_account, expected_generation = account, generation
        account, generation = 22, generation + 1
        account, generation = 11, generation + 1
        self.assertEqual(account, expected_account)
        self.assertNotEqual(generation, expected_generation)
        self.assertIn("uint64_t contextVersion = [TLParser accountStateVersion]", MX)
        self.assertIn("uint64_t version = contextVersion", MX)


class ChatJournalExportTests(unittest.TestCase):
    def test_export_source_is_confirmed_account_chat_and_both_message_kinds(self):
        export = section(PARSER, "@objc static func messageJournalEntries", "private static let journalRetentionKey")
        self.assertIn("accountId == confirmedActiveAccountId()", export)
        self.assertIn("version == accountStateVersion()", export)
        self.assertIn("scopedJournalRecord(entry, accountId: accountId, peer: peer)", export)
        self.assertIn('[("deleted", _deletedLogCache), ("edited", _editedLogCache)]', export)
        self.assertIn("journalRecordExpired(entry, cutoff: cutoff)", export)
        fields = re.search(r"let fields = \[(.*?)\]", export).group(1)
        for secret_field in ("mediaFile", "photoPreview", "avatar", "mediaMime"):
            self.assertNotIn(secret_field, fields)
        rows = [dict(accountId=11, peer=7, text="one"), dict(accountId=22, peer=7, text="other account"),
                dict(accountId=11, peer=8, text="other chat"), dict(peer=7, text="legacy")]
        scoped = [r for r in rows if r.get("accountId") == 11 and r.get("peer") == 7]
        self.assertEqual(json.loads(json.dumps(scoped)), [rows[0]])

    def test_format_picker_and_real_file_share_have_protection_and_cleanup(self):
        for contract in ('@[@"txt", @"json"]', "UIActivityViewController", "initWithActivityItems:@[file]",
                         "NSJSONWritingPrettyPrinted", "NSDataWritingFileProtectionComplete",
                         "NSFileProtectionComplete", "completionWithItemsHandler", "NSUUID.UUID.UUIDString",
                         "mxProtectMenuController(activity)"):
            self.assertIn(contract, ACTIONS)
        self.assertIn('[@"journal." stringByAppendingString:format]', ACTIONS)
        self.assertIn("[NSFileManager.defaultManager removeItemAtURL:directory error:nil]", ACTIONS)
        self.assertIn("popoverPresentationController.sourceRect", ACTIONS)
        for i in ("JOURNAL_EXPORT_CHAT", "JOURNAL_EXPORT_FORMAT", "JOURNAL_EXPORT_TEXT"):
            self.assertIn(f'TGLoc(@"{i}")', ACTIONS)

    def test_account_change_dismisses_picker_share_and_revokes_temporary_file(self):
        changed = section(MX, "- (void)didChangeAccount:(NSNotification *)note {", "- (void)viewDidLayoutSubviews")
        self.assertIn("[self.journalExportPresentation dismissViewControllerAnimated:NO completion:nil]", changed)
        self.assertIn("self.journalExportPresentation = nil", changed)
        self.assertIn("[self clearJournalExport]", changed)
        self.assertIn("version != [TLParser accountStateVersion]", ACTIONS)
        self.assertIn("contextVersion == [TLParser accountStateVersion]", MX)

    def test_new_text_is_present_in_both_localizations_and_embedded_maps(self):
        embedded = (ROOT / "Sources/tgapi/UI/EmbeddedLangs.h").read_text(encoding="utf-8")
        keys = set(re.findall(r'TGLoc\(@"(JOURNAL_\w+)"\)', ACTIONS + CARD + MX))
        self.assertGreaterEqual(len(keys), 10)
        for lang in ("ru", "en"):
            strings = (ROOT / f"Mx.bundle/{lang}.lproj/Localizable.strings").read_text(encoding="utf-8")
            for key in keys:
                self.assertIn(f'"{key}" = "', strings)
                self.assertEqual(embedded.count(f'@"{key}":'), 2)


class EditWordDiffTests(unittest.TestCase):
    def test_word_ranges_use_foundation_utf16_and_bound_quadratic_work(self):
        self.assertIn("NSStringEnumerationByWords", CARD)
        self.assertIn("NSMakeRange(0, text.length)", CARD)
        self.assertIn("NSMaxRange(range)", CARD)
        self.assertIn("n <= 256 && m <= 256", CARD)
        self.assertIn("calloc((n + 1) * width, sizeof(uint16_t))", CARD)
        self.assertIn("free(lcs)", CARD)
        self.assertIn("self.beforeText.attributedText = diff[0]", CARD)
        self.assertIn("self.message.attributedText = diff[1]", CARD)
        # UTF-16 distinguishes glyphs and attributed-string offsets.
        text = "До 👩‍💻 после"
        self.assertGreater(len(text.encode("utf-16-le")) // 2, len(text))

    def test_diff_uses_dynamic_colors_noncolor_cues_and_preserves_voiceover(self):
        for contract in ("colorWithDynamicProvider", "resolvedColorWithTraitCollection:traits",
                         "UIUserInterfaceStyleDark", "NSBackgroundColorAttributeName",
                         "NSStrikethroughStyleAttributeName", "NSUnderlineStyleAttributeName"):
            self.assertIn(contract, CARD)
        self.assertIn('TGLoc(@"JOURNAL_DIFF_HINT")', CARD)
        expanded = section(CARD, "if (edits && expanded) {", "} else {")
        self.assertIn("Before: %@. After: %@", expanded)
        self.assertIn("self.accessibilityValue", expanded)
        reuse = section(CARD, "- (void)prepareForReuse", "- (void)setHighlighted")
        for prop in ("beforeText.attributedText", "message.attributedText", "accessibilityValue", "accessibilityHint"):
            self.assertIn(f"self.{prop} = nil", reuse)

    def test_banner_journal_api_rechecks_generation_and_uses_foreground_scene(self):
        nav = MX.split("void MxPresentJournalForChat(", 1)[1]
        self.assertIn("UISceneActivationStateForegroundActive", nav)
        self.assertIn("candidate.isKeyWindow", nav)
        self.assertIn("journal.journalPeer = peerId", nav)
        self.assertIn("accountId != [TLParser confirmedActiveAccountId]", nav)
        self.assertIn("version != [TLParser accountStateVersion]", nav)
        self.assertIn("mxProtectMenuController(nav)", nav)


if __name__ == "__main__":
    unittest.main()
