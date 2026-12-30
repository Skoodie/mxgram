import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class TestMx62UnifiedUI(unittest.TestCase):
    def test_design_system_exports_shared_components(self):
        hdr = read("Sources/tgapi/UI/MxDesignSystem.h")
        impl = read("Sources/tgapi/UI/MxDesignSystem.m")
        for sym in ("MXSettingsStyle", "MXSettingsRowCell", "MXSettingsApplyBar",
                    "mxBadgedIconStyled", "mxBadgedIcon", "mxBadgedIconWithTraits",
                    "mxSymbolFallbackName"):
            self.assertIn(sym, hdr)
            self.assertIn(sym, impl)
        self.assertIn("cache.countLimit = 128", impl)
        self.assertIn("UIBlurEffectStyleSystemChromeMaterial", impl)
        self.assertIn("UIAccessibilityIsReduceMotionEnabled()", impl)

    def test_no_duplicate_icon_renderer_in_mx_m(self):
        mx = read("Sources/tgapi/UI/Mx.m")
        self.assertIn('#import "MxDesignSystem.h"', mx)
        self.assertNotIn("static UIImage *mxBadgedIcon(", mx)
        self.assertNotIn("static UIImage *mxBadgedIconStyled(", mx)

    def test_all_ui_screens_use_unified_style(self):
        for path in (
            "Sources/tgapi/UI/Mx.m",
            "Sources/tgapi/UI/LanguageSelector.m",
            "Sources/tgapi/UI/MxProfileTrackingViewController.m",
            "Sources/tgapi/UI/MxMessageProtectionViewController.m",
            "Sources/tgapi/UI/MxDebugLogViewController.m",
        ):
            src = read(path)
            self.assertIn('#import "MxDesignSystem.h"', src, path)
            self.assertIn("MXSettingsStyle", src, path)

        menu = read("Sources/tgapi/UI/MxMenu.inc")
        self.assertIn("MXSettingsStyle", menu)
        self.assertIn("statusLabel", menu)
        self.assertIn("MxDebugLogIsEnabled()", menu)

        card = read("Sources/tgapi/UI/MxJournalCard.inc")
        self.assertIn("MXSettingsStyle", card)
        self.assertIn("mxBadgedIconStyled", card)

    def test_section_header_top_padding_ios15_guarded(self):
        for path in (
            "Sources/tgapi/UI/Mx.m",
            "Sources/tgapi/UI/MxGhostPanel.inc",
            "Sources/tgapi/UI/MxMessageProtectionViewController.m",
            "Sources/tgapi/UI/MxDebugLogViewController.m",
        ):
            src = read(path)
            if "sectionHeaderTopPadding" in src:
                self.assertIn("@available(iOS 15.0, *)", src, path)

    def test_real_component_wiring_across_controllers(self):
        # prepareForReuse must reset state cleanly
        design = read("Sources/tgapi/UI/MxDesignSystem.m")
        self.assertIn("- (void)prepareForReuse", design)
        self.assertIn("removeTarget:nil action:NULL forControlEvents:UIControlEventValueChanged", design)

        # MXSettingsApplyBar must be wired into Mx.m (no duplicate nav checkmark)
        mx = read("Sources/tgapi/UI/Mx.m")
        self.assertIn("self.applyBar = [[MXSettingsApplyBar alloc]", mx)
        self.assertIn("[self.applyBar setVisible:YES animated:YES]", mx)
        self.assertNotIn("switchCellFromTableView", mx)
        self.assertNotIn("normalCellFromTableView", mx)

        # Real MXSettingsRowCell registration & dequeue across all screens
        for path, reuse_id in (
            ("Sources/tgapi/UI/Mx.m", '"mxRow"'),
            ("Sources/tgapi/UI/LanguageSelector.m", '"langRow"'),
            ("Sources/tgapi/UI/MxProfileTrackingViewController.m", '"profRow"'),
            ("Sources/tgapi/UI/MxProfileTrackingViewController.m", '"profPickRow"'),
            ("Sources/tgapi/UI/MxMessageProtectionViewController.m", '"protRow"'),
            ("Sources/tgapi/UI/MxMessageProtectionViewController.m", '"protMainRow"'),
            ("Sources/tgapi/UI/MxDebugLogViewController.m", '"dbgRow"'),
        ):
            src = read(path)
            self.assertIn(f"registerClass:MXSettingsRowCell.class forCellReuseIdentifier:@{reuse_id}", src, f"{path} {reuse_id}")
            self.assertIn(f"dequeueReusableCellWithIdentifier:@{reuse_id}", src, f"{path} {reuse_id}")

    def test_only_visible_accessory_controls_row_width(self):
        design = read("Sources/tgapi/UI/MxDesignSystem.m")
        self.assertIn("deactivateConstraints:self.activeAccessoryConstraints", design)
        self.assertIn("activateAccessoryConstraints:self.emptyAccessoryConstraints", design)
        self.assertIn("activateAccessoryConstraints:self.toggleConstraints", design)
        self.assertIn("activateAccessoryConstraints:self.linkConstraints", design)
        self.assertIn("activateAccessoryConstraints:self.checkmarkConstraints", design)
        self.assertIn("self.contentView.trailingAnchor constant:-16.0", design)
        self.assertIn("_trailingContainer.leadingAnchor constant:-10.0", design)

    def test_account_marker_uses_confirmed_account_and_resets_on_reuse(self):
        protection = read("Sources/tgapi/UI/MxMessageProtectionViewController.m")
        design = read("Sources/tgapi/UI/MxDesignSystem.m")
        self.assertIn("BOOL current = aid > 0 && aid == [TLParser confirmedActiveAccountId]", protection)
        self.assertIn("[cell setCurrentAccountIndicatorVisible:current]", protection)
        self.assertIn('name:@"MxAccountDidChange"', protection)
        reuse = design.split("- (void)prepareForReuse", 1)[1].split("- (void)configureIconSymbol:", 1)[0]
        self.assertIn("[self setCurrentAccountIndicatorVisible:NO]", reuse)
        self.assertIn("self.accessibilityValue = nil", reuse)


if __name__ == "__main__":
    unittest.main()
