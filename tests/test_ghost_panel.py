from pathlib import Path
import re
import unittest

root = Path(__file__).resolve().parents[1] / "Sources/tgapi"
host = (root / "UI/Mx.m").read_text(encoding="utf-8")
panel = (root / "UI/MxGhostPanel.inc").read_text(encoding="utf-8")


class GhostPanelTests(unittest.TestCase):
    def test_action_diagnostics_use_the_same_keys_as_the_panel(self):
        handler = (root / "FunctionHandler.m").read_text(encoding="utf-8")
        action_handler = handler.split("void handleSetTyping(", 1)[1].split("@interface MxPendingRead", 1)[0]
        groups = panel.split("+ (NSArray *)actionGroups {", 1)[1].split("- (void)prepareOptions", 1)[0]
        keys = set(re.findall(r"@\[(k\w+),", groups)) | {"kDisableTypingStatus"}
        self.assertEqual(keys, set(re.findall(r"actionKey = (k\w+);", action_handler)))
        self.assertLess(action_handler.index("request.fakeData = boolTrue()"), action_handler.index("sGhostActions[actionKey]"))

    def test_activity_is_scoped_to_the_actual_request_or_media(self):
        hooks = (root / "Hooks.xm").read_text(encoding="utf-8")
        parser = (root / "TLParser.swift").read_text(encoding="utf-8")
        outcome = hooks.split("static void mxRecordRequestOutcome(", 1)[1].split("// Fixed-size", 1)[0]
        self.assertIn("offline != 0xBC799737", outcome)
        self.assertIn("case kStoriesReadStories: feature = MxRequestStory", outcome)
        self.assertIn("request.fakeData ? &sBlocked[feature] : &sForwarded[feature]", outcome)
        self.assertIn("mxRecordRequestOutcome(request);", hooks)
        self.assertIn("!mxReadReceiptExplicitlyAllowed(request)", outcome)
        self.assertIn("if (expectedBlock) atomic_fetch_add_explicit(&sUnexpected", outcome)
        self.assertLess(outcome.index("if (request.fakeData) return;"), outcome.index("if (expectedBlock)"))
        media = parser.split("private static func stripTTLMedia(", 1)[1].split("default:", 1)[0]
        for kind in ("photo", "document"):
            branch = media.split(f'diagTTLMedia("{kind}"', 1)[1].split("return .messageMedia", 1)[0]
            guard = "guard data.ttlSeconds != nil || (Int(data.flags) & Int(1 << 2)) != 0 else { return (media, false) }"
            self.assertIn(guard, branch)
            self.assertLess(branch.index(guard), branch.index(f'recordActivity("{kind}")'))
        self.assertIn("mxScreenshotNotificationsSuppressed()", host)
        self.assertIn("mxReadExceptionsAllowed()", host)

    def test_exact_key_coverage(self):
        old = host.split("+ (NSArray<NSString *> *)ghostSubFeatureKeys {")[1].split("return keys;")[0]
        expected = set(re.findall(r"\bkDisable\w+", old)) | {"kKeepVoiceUnplayed", "kReadOnReply"}
        rows = panel.split("self.keys =")[0]
        actual = re.findall(r"@\[(k\w+),", rows)
        self.assertEqual(len(expected), 21)
        self.assertCountEqual(expected, actual)
        self.assertEqual(len(re.findall(r"@\[(k\w+),", rows.split("- (void)prepareOptions {")[1])), 6)

    def test_read_only_open_and_reset(self):
        self.assertNotIn("setBool:", panel.split("- (void)changed {")[0])
        self.assertIn('removeObject:kReadOnReply', panel)
        self.assertIn('@"MxGhostCustomSelection"', (root / "MxSettingsHelpers.m").read_text(encoding="utf-8"))

    def test_hooks_and_search(self):
        self.assertIn("panel.host = self;", host)
        self.assertIn("[self.host presentApplyFrom:self]", panel)
        self.assertIn("page.menuRoute = @(GHOST_EXCEPTIONS)", panel)
        self.assertIn("child[1] localizedCaseInsensitiveContainsString:q", panel)
        self.assertIn("mxSyncSettingsToSharedGroup()", panel)

    def test_all_nested_and_category_items_have_icons(self):
        groups_block = panel.split("+ (NSArray *)actionGroups {")[1].split("- (void)prepareOptions")[0]
        # 4 category headers with symbol + color
        headers = re.findall(r"@\[@\d+,\s*MxTxt\([^)]+\),\s*@\"([^\"]+)\",\s*UIColor\.", groups_block)
        self.assertEqual(len(headers), 4)
        # 15 nested options, each with SF Symbol + UIColor
        nested = re.findall(r"@\[(kDisable\w+),\s*MxTxt\([^)]+\),\s*@\"([^\"]+)\",\s*UIColor\.", groups_block)
        self.assertEqual(len(nested), 15)
        keys = [k for k, _ in nested]
        self.assertEqual(len(keys), len(set(keys)), "Duplicate nested keys found")
        expected_symbols = {
            "kDisableRecordingVoiceStatus": "mic.fill",
            "kDisableRecordingVideoStatus": "video.fill",
            "kDisableRecordingRoundVideoStatus": "record.circle.fill",
            "kDisableSpeakingInGroupCallStatus": "phone.fill",
            "kDisableUploadingPhotoStatus": "photo.fill",
            "kDisableUploadingVideoStatus": "film",
            "kDisableUploadingVoiceStatus": "music.note",
            "kDisableUploadingRoundVideoStatus": "play.circle.fill",
            "kDisableUploadingFileStatus": "doc.fill",
            "kDisableChoosingStickerStatus": "face.smiling",
            "kDisableEmojiInteractionStatus": "sparkles",
            "kDisableEmojiAcknowledgementStatus": "hand.thumbsup.fill",
            "kDisableChoosingLocationStatus": "location.fill",
            "kDisableChoosingContactStatus": "person.crop.circle.fill",
            "kDisablePlayingGameStatus": "gamecontroller.fill",
        }
        self.assertIn('@"Recording and calls"), @"headphones"', panel)
        self.assertIn('@"Stickers and emoji"), @"square.on.square"', panel)
        self.assertEqual(len(nested), len({symbol for _, symbol in nested}))
        for k, sym in expected_symbols.items():
            self.assertIn((k, sym), nested)

    def test_icon_cache_fallback_and_mx61_layout_invariants(self):
        design = (root / "UI/MxDesignSystem.m").read_text(encoding="utf-8")
        self.assertIn('#import "MxDesignSystem.h"', host)
        self.assertIn("mxBadgedIconStyled", design)
        self.assertIn("mxSharedIconCache", design)
        self.assertIn("cache.countLimit = 128", design)
        self.assertIn("mxSymbolFallbackName", design)
        self.assertIn("mxResolveSharedSymbol", design)
        self.assertIn("CGGradientCreateWithColors", design)
        self.assertIn("kMonochromeIcons", design)

        # No legacy double-padding hack
        self.assertNotIn("row.count == 2 ? 52 : 14", panel)
        self.assertIn("MXGhostRowCell", panel)
        self.assertIn("separatorInset = UIEdgeInsetsMake(0, 56.0, 0, 0)", panel)
        self.assertIn("insertRowsAtIndexPaths:", panel)
        self.assertIn("deleteRowsAtIndexPaths:", panel)
        self.assertIn("isUpdatingCategories", panel)
        self.assertIn("UIAccessibilityIsReduceMotionEnabled()", panel)
        self.assertIn("allTargets].count", panel)
        self.assertIn("UIBlurEffectStyleSystemChromeMaterial", panel)
        self.assertIn("updateBottomBarVisible:self.host.hasPendingChanges", panel)
        self.assertIn("traitCollectionDidChange:", panel)
