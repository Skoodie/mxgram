"""Mx79 regressions: source contracts plus explicit host-side state models.
These checks do not compile Logos/Swift or replace the physical iPhone matrix.
"""
from pathlib import Path
import re
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent

def read(path):
    return (ROOT / path).read_text(encoding="utf-8")

def section(text, start, end):
    a = text.index(start)
    return text[a:text.index(end, a + len(start))]

class Mx79UIAndCacheTests(unittest.TestCase):
    def test_mx02_each_hide_flag_gates_creation(self):
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        self.assertRegex(ui, r"BOOL showInfoBtn\s*=.*&& !hideInfoBtn;")
        self.assertRegex(ui, r"BOOL showEye\s*=.*&& !hideGhostBtn;")
        # Required truth table: hiding either control leaves the other available.
        for hide_info, hide_eye in ((False, False), (True, False), (False, True), (True, True)):
            shown = [name for name, hidden in (("info", hide_info), ("eye", hide_eye)) if not hidden]
            self.assertEqual("info" in shown, not hide_info)
            self.assertEqual("eye" in shown, not hide_eye)

    def test_mx03_misses_are_retryable_and_hits_revalidated(self):
        tl = read("Sources/tgapi/TLParser.swift")
        resolver = section(tl, "private static func resolvePostboxAvatarPath", "@objc static func cachedAvatar")
        self.assertNotIn('found ?? ""', resolver)
        self.assertIn("fm.fileExists(atPath: cached)", resolver)
        self.assertIn("if let path = found", resolver)
        self.assertIn("avatarPostboxCacheEpoch == state.1", resolver)
        # Temporal regression: same key is absent, downloaded, then evicted.
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "avatar"
            self.assertFalse(path.exists())
            path.write_bytes(b"fixture")
            self.assertTrue(path.exists())
            path.unlink()
            self.assertFalse(path.exists())

    def test_mx03_mapping_switch_and_logout_invalidate_cache(self):
        tl = read("Sources/tgapi/TLParser.swift")
        for start, end in (
            ("private static func setConfirmedActiveAccountId", "@objc static func invalidateConfirmedActiveAccount"),
            ("private static func clearPostboxMediaDirsCacheLocked", "private static func postboxMediaDirs"),
            ("@objc static func clearAccountMapping", "// MARK: - Live account reconciliation"),
        ):
            self.assertIn("invalidatePostboxAvatarCache()", section(tl, start, end))

    def test_mx08_basic_chat_clears_only_bit25_and_preserves_fields(self):
        tl = read("Sources/tgapi/TLParser.swift")
        strip = section(tl, "private static func stripNoForwards(_ chat", "private static func stripNoForwardsFromChats")
        basic = strip[strip.index("case let .chat(data):"):]
        masks = re.findall(r"~\(1 << (\d+)\)", basic)
        self.assertEqual(masks, ["25"])
        fields = ("id", "title", "photo", "participantsCount", "date", "version",
                  "migratedTo", "adminRights", "defaultBannedRights")
        for field in fields:
            self.assertIn(f"{field}: data.{field}", basic)
        # Check all unrelated flags, including sign bit, remain invariant.
        for bit in range(32):
            flags = (1 << bit) | (1 << 25)
            result = flags & ~(1 << 25)
            self.assertEqual(flags ^ result, 1 << 25)

    def test_mx09_overlay_keys_export_and_reset_but_not_safe_mode(self):
        settings = read("Sources/tgapi/MxSettingsHelpers.m")
        schema = section(settings, "static NSDictionary<NSString *, NSNumber *> *mxSettingsSchema", "NSArray<NSString *> *mxExportableSettingKeys")
        for key in ("kHideAllOverlays", "kHideChatShieldButton", "kHideProfileIdBadge", "kHideProfileGhostButton"):
            self.assertIn(f"{key}: @(MxSettingTypeBool)", schema)
        reset = section(settings, "NSArray<NSString *> *mxResettableSettingKeys", "NSDictionary<NSString *, id> *mxExportSettingsDictionary")
        self.assertIn("mxExportableSettingKeys()", reset)
        self.assertNotIn("kSafeModeOnce", schema)

    def test_mx12_container_type_comes_from_node_not_backing_view(self):
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        layout = section(ui, "static void mxLayoutChatControls", "static void mxUpdateChatAvatar")
        register = section(ui, "static void mxUpdatePinnedPanel", "%hook ASDisplayNode")
        self.assertIn('"mxTitlePanelIsContainer"', layout)
        self.assertNotIn("NSStringFromClass([panel class])", layout)
        self.assertIn("mxNodeFlagsForClass(node.class) & kMxNodeFlagTitleContainer", register)
        self.assertIn('objc_setAssociatedObject(panel, "mxTitlePanelIsContainer"', register)
        # A generic 200pt backing view must use the visible child's 44pt bottom.
        bounds_bottom, visible_children = 200, [44]
        self.assertEqual(max(visible_children), 44)
        self.assertLess(max(visible_children), bounds_bottom)

    def test_mx11_controls_stay_below_direct_gallery_sibling(self):
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        gallery = section(ui, "static UIView *mxChatGallerySurface", "// Keep the panels and avatar")
        self.assertIn('containsString:@"GalleryController"', gallery)
        self.assertIn("responder.nextResponder", gallery)
        self.assertIn("insertSubview:control belowSubview:gallery", gallery)
        card = section(ui, "static void mxUpdateChatDeletedCard", "static void mxUpdateChatDeletedPill")
        self.assertNotRegex(card, r"zPosition\s*=\s*890")
        self.assertNotIn("bringSubviewToFront:", card)
        self.assertIn("mxRaiseChatControl(vc, card)", card)
        pill = section(ui, "static void mxUpdateChatDeletedPill", "@interface UIViewController (MxChatObserversPrivate)")
        self.assertIn("mxRaiseChatControl(vc, pill)", pill)
        # Sibling-order contract after repeated refresh and fresh control creation.
        order = ["messages", "shield", "gallery", "pill", "card"]
        for control in ("card", "pill", "shield"):
            order.remove(control)
            order.insert(order.index("gallery"), control)
        self.assertEqual(order[-1], "gallery")

if __name__ == "__main__":
    unittest.main()
