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


if __name__ == "__main__":
    unittest.main()
