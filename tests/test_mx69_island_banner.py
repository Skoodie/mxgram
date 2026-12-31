import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class TestMx69IslandBanner(unittest.TestCase):
    def test_island_banner_and_duration_in_uihooks(self):
        hooks = read("Sources/tgapi/UI/UIHooks.xm")
        for tok in (
            "MxDeleteBannerStyle",
            "MxDeleteBannerDuration",
            "mxDeleteBannerDuration",
            "islandStyle",
            "collapsedFrame",
            "expandedFrame",
            "hasDynamicIsland",
            "UIAccessibilityIsReduceMotionEnabled()",
            "if (duration > 0.0)",
        ):
            self.assertIn(tok, hooks)

    def test_banner_uses_one_pan_and_keeps_close_separate_from_chat(self):
        hooks = read("Sources/tgapi/UI/UIHooks.xm")
        banner = hooks.split("@implementation MxDeleteBannerView", 1)[1].split(
            "static void updateGhostExceptionButtonAppearance", 1)[0]
        self.assertNotIn("UISwipeGestureRecognizer", banner)
        self.assertIn("shouldReceiveTouch:", banner)
        self.assertIn("isKindOfClass:UIControl.class", banner)
        self.assertIn("BOOL showCloseBtn = duration <= 0.0;", banner)
        self.assertIn("overlay.banner = banner", banner)
        self.assertNotIn("makeKeyAndVisible", banner)
        self.assertIn("mxBannerWindow.hidden = YES", banner)
        self.assertIn("banner.accessibilityCustomActions", banner)
        self.assertIn("selector:@selector(mxAccessibilityDismiss:)", banner)
        self.assertIn('mxDismissWithReason:@"accessibility"', banner)
        self.assertIn("44.0, 44.0", banner)
        self.assertIn("UIViewAnimationOptionAllowUserInteraction", banner)
        self.assertIn('mxDismissWithReason:@"close_button"', banner)
        self.assertIn('mxDismissWithReason:@"swipe"', banner)
        self.assertIn('mxDismissWithReason:@"timeout"', banner)
        self.assertLess(banner.index("[self removeFromSuperview]"), banner.index('"banner_dismissed"'))

    def test_banner_uses_client_theme_for_each_presentation(self):
        hooks = read("Sources/tgapi/UI/UIHooks.xm")
        banner = hooks.split("static void MxShowDeleteBannerFromInfo", 1)[1].split(
            "static void updateGhostExceptionButtonAppearance", 1)[0]
        self.assertIn("mxResolveClientInterfaceStyle(mxTopViewController())", banner)
        self.assertIn("banner.overrideUserInterfaceStyle = style", banner)
        self.assertIn("light ? UIColor.systemBackgroundColor : UIColor.blackColor", banner)
        self.assertIn("light ? UIColor.labelColor : UIColor.whiteColor", banner)
        self.assertIn("light ? UIColor.secondaryLabelColor", banner)

    def test_settings_rows_in_mx_m(self):
        mx = read("Sources/tgapi/UI/Mx.m")
        self.assertIn("return 1 + (self.isMessagesExpanded ? 17 : 0);", mx)
        self.assertIn("MxDeleteBannerStyle", mx)
        self.assertIn("MxDeleteBannerDuration", mx)
        self.assertIn("Стиль баннера", mx)
        self.assertIn("Длительность баннера", mx)
        self.assertIn("Остров (внутри приложения)", mx)
        self.assertIn("До смахивания", mx)


if __name__ == "__main__":
    unittest.main()
