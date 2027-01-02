"""MX84 compact-sheet and retained dependent-switch contracts (host checks).

UIKit detent/layout behavior still requires iOS device validation. These checks
protect integration, availability, ownership and settings writes on all hosts.
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / "Sources/tgapi/UI"
SHEET = (UI / "MxContentSheet.m").read_text(encoding="utf-8")
HEADER = (UI / "MxContentSheet.h").read_text(encoding="utf-8")
MENU = (UI / "Mx.m").read_text(encoding="utf-8")
PROTECTION = (UI / "MxMessageProtectionViewController.m").read_text(encoding="utf-8")
OVERLAYS = (UI / "MxOverlaySettingsViewController.m").read_text(encoding="utf-8")
DESIGN = (UI / "MxDesignSystem.m").read_text(encoding="utf-8")


def region(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class CompactSheetTests(unittest.TestCase):
    def test_custom_detent_is_content_measured_clamped_and_availability_guarded(self):
        setup = region(SHEET, "- (void)viewDidLoad", "- (void)dealloc")
        self.assertLess(setup.index("@available(iOS 16.0, *)"),
                        setup.index("customDetentWithIdentifier:"))
        self.assertIn("context.maximumDetentValue", setup)
        self.assertIn("weakSelf.measuredHeight", setup)
        self.assertIn("@available(iOS 15.0, *)", setup)
        self.assertIn("UISheetPresentationControllerDetent.mediumDetent", setup)
        self.assertIn("UISheetPresentationControllerDetent.largeDetent", setup)
        measurement = region(SHEET, "- (void)viewDidLayoutSubviews", "- (void)viewWillTransitionToSize:")
        for text in ("scroll.contentSize.height", "scroll.adjustedContentInset", "inset.top + inset.bottom + chrome",
                     "self.view.safeAreaInsets.top + self.view.safeAreaInsets.bottom",
                     "self.preferredContentSize", "invalidateDetents", "fabs(height - self.measuredHeight) < 1.0"):
            self.assertIn(text, measurement)
        self.assertNotIn("maximumDetentValue /", SHEET)

    def test_content_changes_rotation_type_and_keyboard_remeasure_without_polling(self):
        for text in ("UIContentSizeCategoryDidChangeNotification", "UIKeyboardWillChangeFrameNotification",
                     "UIKeyboardWillHideNotification", 'forKeyPath:@"contentSize"',
                     "NSKeyValueChangeOldKey", "NSKeyValueChangeNewKey", "self.updateScheduled",
                     "viewWillTransitionToSize:", "dispatch_get_main_queue()", "__weak typeof(self)"):
            self.assertIn(text, SHEET)
        self.assertIn("removeObserver:self", SHEET)
        self.assertNotIn("NSTimer", SHEET)
        self.assertNotIn("CADisplayLink", SHEET)
        self.assertIn('extern "C"', HEADER)

    def test_shield_and_short_selectors_opt_in_without_shrinking_main_settings(self):
        shield = region(PROTECTION, "+ (void)presentForPeer:", "- (void)closeChatProtection")
        self.assertIn("MxContentSheetNavigationController", shield)
        self.assertIn("mxProtectMenuController(nav)", shield)
        self.assertIn("mxApplyClientThemeToViewController(nav, controller)", shield)
        selectors = region(MENU, "} else if (indexPath.row == 15)", "if (indexPath.section == CONTENT)")
        self.assertEqual(selectors.count("MxPresentChoiceSheet("), 2)
        self.assertNotIn("UIAlertController", selectors)
        language = region(MENU, "- (void)showLanguageSelector {", "- (void)showLocationSelector {")
        self.assertIn("MxContentSheetNavigationController", language)
        self.assertIn("MxInvalidateContentSheet(self)", PROTECTION)
        presentation = region(SHEET, "void MxPresentChoiceSheet(", "\n}")
        self.assertIn("UIModalPresentationPopover", presentation)
        self.assertIn("sourceView = sourceView", presentation)
        self.assertIn("sourceRect = sourceRect", presentation)
        self.assertIn("mxProtectMenuController(nav)", presentation)
        self.assertNotIn("UIAlertController", SHEET)
        # Existing full-size journal, location and settings roots remain opt-out.
        self.assertGreater(MENU.count("[[UINavigationController alloc] initWithRootViewController:"), 4)


class DependentSwitchTests(unittest.TestCase):
    def test_hide_all_is_visual_override_and_never_overwrites_children(self):
        visibility = region(OVERLAYS, "- (void)mxVisibilityChanged:", "- (void)tableView:")
        master = region(visibility, "case 0:", "case 1:")
        self.assertEqual(master.count("setBool:"), 1)
        self.assertIn("forKey:kHideAllOverlays", master)
        self.assertIn("sender.tag != 0 && [defaults boolForKey:kHideAllOverlays]", visibility)
        self.assertIn("[cell.toggleSwitch setOn:visible animated:NO]", OVERLAYS)
        self.assertIn("path.row == 0 || ![defaults boolForKey:kHideAllOverlays]", OVERLAYS)

    def test_capture_toggle_is_disabled_gray_and_restores_stored_state(self):
        capture = region(OVERLAYS, "if (path.section == 2) {", "if (path.section == 0) {")
        self.assertIn("setOn:[defaults boolForKey:kProtectMxButtonsCapture]", capture)
        self.assertIn("enabled = ![defaults boolForKey:kHideAllOverlays]", capture)
        style = region(OVERLAYS, "- (void)mxApplyEnabledAppearanceToCell:", "- (void)mxCaptureChanged:")
        for text in ("UIColor.systemGrayColor", "UIColor.systemGray3Color", "enabled ? 1.0 : 0.45",
                     "enabled ? 1.0 : 0.55", "enabled ? nil"):
            self.assertIn(text, style)
        handler = region(OVERLAYS, "- (void)mxCaptureChanged:", "- (void)mxVisibilityChanged:")
        self.assertLess(handler.index("boolForKey:kHideAllOverlays"), handler.index("setBool:sender.on"))
        self.assertIn("[sender setOn:[NSUserDefaults.standardUserDefaults boolForKey:kProtectMxButtonsCapture]", handler)

    def test_search_and_general_settings_share_capture_dependency_and_reuse_reset(self):
        self.assertIn("mxStyleButtonCaptureToggle(cell, key)", MENU)
        self.assertIn("mxStyleButtonCaptureToggle(cell, switchKey)", MENU)
        style = region(MENU, "static void mxStyleButtonCaptureToggle(", "// Declared up here")
        self.assertIn("kHideAllOverlays", style)
        self.assertIn("kProtectMxButtonsCapture", style)
        for independent in ("kProtectMxMenuCapture", "kHideMxDuringCapture", "kDisableScreenshotNotification"):
            self.assertNotIn(independent, style)
        handler = region(MENU, "- (void)switchChanged:", "- (NSString *)switchKeyForIndexPath:")
        self.assertLess(handler.index("boolForKey:kHideAllOverlays"), handler.index("setBool:sender.isOn"))
        reuse = region(DESIGN, "- (void)prepareForReuse", "- (void)configureIconSymbol:")
        for text in ("self.toggleSwitch.alpha = 1.0", "self.toggleSwitch.thumbTintColor = nil",
                     "self.titleLabel.alpha = self.subtitleLabel.alpha = 1.0"):
            self.assertIn(text, reuse)


if __name__ == "__main__":
    unittest.main()
