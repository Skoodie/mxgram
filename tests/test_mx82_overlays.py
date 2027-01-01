"""MX82 overlay settings and avatar alignment source contracts (host only)."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / "Sources/tgapi/UI"
HOOKS = (UI / "UIHooks.xm").read_text(encoding="utf-8")
SETTINGS = (UI / "MxOverlaySettingsViewController.m").read_text(encoding="utf-8")
MENU = (UI / "Mx.m").read_text(encoding="utf-8")


def region(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class OverlayPolishTests(unittest.TestCase):
    def test_avatar_uses_live_image_bounds_and_repeated_layouts(self):
        cache = region(HOOKS, "static void mxCacheChatAvatar(", "static void mxLayoutChatControls(")
        self.assertIn('findNodeByClassNamePrefix(node, @"AvatarNode")', cache)
        self.assertIn('findNodeByClassNamePrefix(innerAvatar, @"ContentNode")', cache)
        self.assertIn('findNodeByClassNamePrefix(contentNode, @"ImageNode")', cache)
        self.assertIn("!CGRectIsEmpty(imageView.bounds)", cache)
        self.assertIn("? imageView : (contentNode.view ?: avatarView)", cache)
        self.assertIn("visibleView = avatarView.superview", cache)
        self.assertNotIn("box.object = node.view", cache)
        update = region(HOOKS, "static void mxUpdateChatAvatar(", "static void mxUpdatePinnedPanel(")
        self.assertIn("[cachedAvatar isDescendantOfView:node.view]", update)
        self.assertIn("mxCacheChatAvatar(node, root)", update)
        self.assertIn("mxLayoutChatControls(root)", update)
        layout = region(HOOKS, "static void mxLayoutChatControls(", "static void mxUpdateChatAvatar(")
        self.assertIn("[avatarView convertRect:avatarView.bounds toView:root]", layout)
        self.assertIn("shieldCenterX = CGRectGetMidX(avatarRect)", layout)
        self.assertIn("shieldCenterX = safeLeft + safeRight - shieldCenterX", layout)
        node = region(HOOKS, "- (void)layout {", "BOOL disableAds")
        self.assertIn("kMxNodeFlagChatAvatar) mxUpdateChatAvatar(self, YES)", node)
        controller = region(HOOKS, "- (void)viewDidLayoutSubviews {", "- (void)dealloc {")
        self.assertIn("mxUpdateChatDeletedPill((UIViewController *)self, NO)", controller)
        self.assertNotIn("CGRectGetMidX(avatarRect) + 16.0", layout)

    def test_avatar_refresh_is_owned_by_controller_and_accepts_navigation_hosting(self):
        parser = (ROOT / "Sources/tgapi/TLParser.swift").read_text(encoding="utf-8")
        bridge = region(parser, "@objc(getChatAvatarNavigationNodeFromController:)",
                        "private static func findChatPeerKeyDeep(")
        self.assertIn("guard Thread.isMainThread else { return nil }", bridge)
        self.assertIn('mirror.children.first(where: { $0.label == "avatarNode" })', bridge)
        self.assertIn('hasSuffix(".ChatAvatarNavigationNode")', bridge)
        self.assertIn("depth < 4", bridge)
        self.assertNotIn("sharedContext", bridge)
        self.assertNotIn("print(", bridge)
        refresh = region(HOOKS, "static void mxUpdateChatDeletedPill(", "@interface UIViewController (MxChatObserversPrivate)")
        self.assertIn("[TLParser getChatAvatarNavigationNodeFromController:vc]", refresh)
        self.assertLess(refresh.index("mxCacheChatAvatar(avatarNode, vc.view)"), refresh.index("if (!refresh)"))
        visible = region(HOOKS, "static BOOL mxChatAvatarIsVisible(", "static void mxCacheChatAvatar(")
        self.assertIn("view.window != root.window", visible)
        self.assertIn("current.hidden || current.alpha <= 0.01", visible)
        self.assertNotIn("isDescendantOfView:root", visible)

    def test_actual_circle_center_survives_size_mirroring_and_pill_clamping(self):
        layout = region(HOOKS, "static void mxLayoutChatControls(", "static void mxUpdateChatAvatar(")
        self.assertIn("CGRectMake(shieldCenterX - buttonHeight * 0.5, top, buttonHeight, buttonHeight)", layout)
        self.assertIn("pillX = MIN(MAX(pillX, safeLeft), MAX(safeLeft, safeRight - pillWidth))", layout)
        # Only the default, measured center, and left-side reflection may assign
        # the center. In particular, a pair-wide clamp must not shift the shield.
        assignments = re.findall(r"shieldCenterX\s*=\s*([^;]+);", layout)
        self.assertEqual(assignments, ["safeRight - 28.0", "CGRectGetMidX(avatarRect)",
                                      "safeLeft + safeRight - shieldCenterX"])
        self.assertNotRegex(layout, r"shieldFrame\s*=\s*(?:CGRectOffset|CGRectIntegral)")
        # Pinned upstream's source is 44pt and the visible avatar is inset 3pt.
        # Include nonzero bounds origins, landscape safe insets and a narrow
        # safe area that forces pill clamping, using both Mx control sizes.
        for bounds_x, width, left, right, source_x in (
                (0.0, 393.0, 0.0, 0.0, 331.0),
                (12.0, 844.0, 59.0, 34.0, 758.0),
                (0.0, 110.0, 4.0, 5.0, 59.0)):
            safe_left = bounds_x + left
            safe_right = bounds_x + width - right
            circle_x, circle_width = source_x + 3.0, 38.0
            circle_center = circle_x + circle_width * 0.5
            self.assertEqual(circle_center, source_x + 22.0)
            for compact in (False, True):
                height, pill_width = (28.0, 56.0) if compact else (32.0, 64.0)
                for on_left in (False, True):
                    expected = safe_left + safe_right - circle_center if on_left else circle_center
                    shield_x = expected - height * 0.5
                    pill_x = shield_x + height + 8.0 if on_left else shield_x - 8.0 - pill_width
                    pill_x = min(max(pill_x, safe_left), max(safe_left, safe_right - pill_width))
                    with self.subTest(width=width, compact=compact, on_left=on_left):
                        self.assertEqual(shield_x + height * 0.5, expected)
                        self.assertGreaterEqual(pill_x, safe_left)
                        self.assertLessEqual(pill_x + pill_width, safe_right)

    def test_floating_deleted_card_is_absent_and_controls_keep_video_layering(self):
        for obsolete in ("kMxChatDeletedCardTag", "mxUpdateChatDeletedCard", "mxLayoutChatDeletedCardContent",
                         "didTapCard", "mxChatCardDismissedKey", "cardEntryKey"):
            self.assertNotIn(obsolete, HOOKS)
        self.assertIn("kMxChatDeletedPillTag = 998811", HOOKS)
        self.assertIn("kMxChatProtectionTag = 998812", HOOKS)
        self.assertIn("mxRaiseChatControl(vc, pill)", HOOKS)
        self.assertIn("mxRaiseChatControl(vc, shield)", HOOKS)
        self.assertIn("[root insertSubview:shield belowSubview:gallery]", HOOKS)
        self.assertIn("[root insertSubview:pill belowSubview:gallery]", HOOKS)

    def test_settings_are_grouped_with_icons_switches_and_explicit_choices(self):
        self.assertIn("initWithStyle:UITableViewStyleInsetGrouped", SETTINGS)
        self.assertIn("return section == 0 ? 5 : 4", SETTINGS)
        self.assertIn("[cell showToggleAccessory]", SETTINGS)
        self.assertIn("[cell showCheckmarkAccessory:selected]", SETTINGS)
        self.assertIn("configureIconSymbol:symbols[path.row]", SETTINGS)
        self.assertIn("MXSettingsStyle pageBackgroundColor", SETTINGS)
        self.assertIn("MXSettingsStyle separatorInset", SETTINGS)
        menu = region(MENU, "- (void)showOverlayButtonsMenu", "- (void)showSafeModePrompt")
        self.assertIn("MxOverlaySettingsViewController", menu)
        self.assertNotIn("UIAlertController", menu)
        self.assertNotIn("UIAlertController", SETTINGS)

    def test_visibility_keeps_hide_all_priority_without_overwriting_choices(self):
        change = region(SETTINGS, "- (void)mxVisibilityChanged:", "- (void)tableView:")
        guard = "if (sender.tag != 0 && [defaults boolForKey:kHideAllOverlays]) return"
        self.assertIn(guard, change)
        self.assertLess(change.index(guard), change.index("switch (sender.tag)"))
        for key, value in (("kHideAllOverlays", "sender.on"), ("kShowDeletedPill", "sender.on"),
                           ("kHideChatShieldButton", "!sender.on"), ("kHideProfileIdBadge", "!sender.on"),
                           ("kHideProfileGhostButton", "!sender.on")):
            self.assertIn(f"setBool:{value} forKey:{key}", change)
            self.assertEqual(change.count(f"forKey:{key}"), 1)
        self.assertIn("path.row == 0 || ![defaults boolForKey:kHideAllOverlays]", SETTINGS)
        self.assertIn("[defaults objectForKey:kShowDeletedPill] == nil ||", SETTINGS)

    def test_live_changes_use_existing_hooks_without_retaining_profile_nodes(self):
        publish = region(SETTINGS, "- (void)mxPublishChanges", "@end")
        self.assertIn("postNotificationName:NSUserDefaultsDidChangeNotification", publish)
        self.assertIn("object:NSUserDefaults.standardUserDefaults", publish)
        observers = region(HOOKS, "- (void)mxEnsureChatObservers {", "- (void)mxRemoveChatObservers {")
        self.assertIn("mxUpdateChatDeletedPill(controller, YES)", observers)
        track = region(HOOKS, "static void mxTrackProfileHeader(", "static BOOL mxHideAllOverlaysEnabled")
        self.assertIn("[NSHashTable weakObjectsHashTable]", track)
        self.assertIn("[mxVisibleProfileHeaders removeObject:node]", track)
        self.assertIn("if (header.view.window) [header setNeedsLayout]", track)
        self.assertIn("mxRelayoutProfileOverlays();", HOOKS)
        self.assertIn("removeObserver:self", SETTINGS)
        self.assertIn("dispatch_get_main_queue()", SETTINGS)
        self.assertNotIn("synchronize", SETTINGS)

    def test_every_settings_label_has_a_localization_lookup(self):
        keys = set(re.findall(r'@"((?:MX_OVERLAYS|CHAT_BUTTON)_[A-Z_]+)"', SETTINGS))
        self.assertGreaterEqual(len(keys), 16)
        for language in ("en", "ru"):
            strings = (ROOT / "Mx.bundle" / f"{language}.lproj/Localizable.strings").read_text(encoding="utf-8")
            embedded = (UI / "EmbeddedLangs.h").read_text(encoding="utf-8")
            branch = region(embedded, f'if ([code isEqualToString:@"{language}"])', "};")
            for key in keys:
                self.assertRegex(strings, rf'"{key}"\s*=\s*"[^"\n]+";')
                self.assertIn(f'@"{key}": @"', branch)


if __name__ == "__main__":
    unittest.main()
