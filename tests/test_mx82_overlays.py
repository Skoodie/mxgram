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
        update = region(HOOKS, "static void mxUpdateChatAvatar(", "static void mxUpdatePinnedPanel(")
        self.assertIn('findNodeByClassNamePrefix(node, @"AvatarNode")', update)
        self.assertIn("imageView && !imageView.hidden ? imageView : avatarView", update)
        self.assertIn("[cachedAvatar isDescendantOfView:node.view]", update)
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
