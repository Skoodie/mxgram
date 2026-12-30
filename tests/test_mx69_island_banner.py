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

    def test_settings_rows_in_mx_m(self):
        mx = read("Sources/tgapi/UI/Mx.m")
        self.assertIn("return 1 + (self.isMessagesExpanded ? 16 : 0);", mx)
        self.assertIn("MxDeleteBannerStyle", mx)
        self.assertIn("MxDeleteBannerDuration", mx)
        self.assertIn("Стиль баннера", mx)
        self.assertIn("Длительность баннера", mx)
        self.assertIn("Остров (внутри приложения)", mx)
        self.assertIn("До смахивания", mx)


if __name__ == "__main__":
    unittest.main()
