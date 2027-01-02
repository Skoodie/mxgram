import os
import unittest
from source_helpers import read_with_local_includes

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    if rel.endswith("UI/UIHooks.xm"):
        return read_with_local_includes(os.path.join(ROOT, rel))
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
            "startTimelineAtTime:t0 duration:duration",
            "t0 + duration - CACurrentMediaTime()",
            "if (duration > 0.0)",
        ):
            self.assertIn(tok, hooks)

        renderer = read("Sources/tgapi/UI/MxIslandBannerView.m")
        self.assertIn("UIAccessibilityIsReduceMotionEnabled()", renderer)
        self.assertIn('animationWithKeyPath:@"strokeEnd"', renderer)

    def test_banner_uses_one_pan_and_accessible_dismiss_without_close_button(self):
        hooks = read("Sources/tgapi/UI/UIHooks.xm")
        banner = hooks.split("@implementation MxDeleteBannerView", 1)[1].split(
            "static void updateGhostExceptionButtonAppearance", 1)[0]
        self.assertNotIn("UISwipeGestureRecognizer", banner)
        renderer = read("Sources/tgapi/UI/MxIslandBannerView.m")
        self.assertEqual(renderer.count("UIPanGestureRecognizer *pan ="), 1)
        self.assertIn("requireGestureRecognizerToFail:pan", renderer)
        self.assertNotIn("UIButton", banner + renderer)
        self.assertNotIn("showCloseBtn", banner)
        self.assertIn("overlay.banner = banner", banner)
        self.assertNotIn("makeKeyAndVisible", banner)
        self.assertIn("mxBannerWindow.hidden = YES", banner)
        self.assertIn("self.accessibilityCustomActions", renderer)
        self.assertIn("selector:@selector(mxAccessibilityDismiss:)", renderer)
        self.assertIn("- (BOOL)accessibilityPerformEscape", renderer)
        self.assertIn("self.dismissHandler()", renderer)
        self.assertIn("banner.dismissHandler = ^", banner)
        self.assertIn("self.layer.opacity = 1.0", renderer)
        self.assertNotIn('mxDismissWithReason:@"close_button"', banner)
        self.assertIn('mxDismissWithReason:@"swipe"', banner)
        self.assertIn('mxDismissWithReason:@"timeout"', banner)
        self.assertLess(banner.index("[self removeFromSuperview]"), banner.index('"banner_dismissed"'))

    def test_banner_is_black_in_both_themes_and_uses_client_interface_style(self):
        hooks = read("Sources/tgapi/UI/UIHooks.xm")
        banner = hooks.split("static void MxShowDeleteBannerFromInfo", 1)[1].split(
            "static void updateGhostExceptionButtonAppearance", 1)[0]
        self.assertIn("mxResolveClientInterfaceStyle(mxTopViewController())", banner)
        self.assertIn("banner.overrideUserInterfaceStyle = style", banner)
        renderer = read("Sources/tgapi/UI/MxIslandBannerView.m")
        self.assertIn("_capsuleContentView.backgroundColor = UIColor.blackColor", renderer)
        self.assertIn("_titleLabel.textColor = UIColor.whiteColor", renderer)
        self.assertIn("_bodyLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.86]", renderer)
        self.assertIn("banner.showsContour = banner.islandStyle", banner)

    def test_settings_rows_in_mx_m(self):
        mx = read("Sources/tgapi/UI/Mx.m")
        self.assertIn("return 1 + (self.isMessagesExpanded ? 23 : 0);", mx)
        self.assertIn("MxDeleteBannerStyle", mx)
        self.assertIn("MxDeleteBannerDuration", mx)
        self.assertIn("Стиль баннера", mx)
        self.assertIn("Длительность баннера", mx)
        self.assertIn("Остров (внутри приложения)", mx)
        self.assertIn("До смахивания", mx)


if __name__ == "__main__":
    unittest.main()
