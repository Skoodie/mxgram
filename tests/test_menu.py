"""Source invariants for the compact UIKit settings index."""
from pathlib import Path
import unittest

ui = Path(__file__).resolve().parents[1] / "Sources/tgapi/UI"
source = (ui / "Mx.m").read_text(encoding="utf-8")
menu = (ui / "MxMenu.inc").read_text(encoding="utf-8")


class MenuTests(unittest.TestCase):
    def test_home_clear_does_not_reload_detail_sections(self):
        clear = source.split("vc.clearTabHandler = ^", 1)[1].split("  };", 1)[0]
        self.assertLess(clear.index("clearDeletedMessagesLogForAccountId"),
                        clear.index("if (weakSelf.menuSource) return;"))
        self.assertLess(clear.index("if (weakSelf.menuSource) return;"),
                        clear.index("reloadSections:"))

    def test_routes_and_fallback(self):
        for route in ("MXJournal", "MXProtection", "MXDebug", "LANGUAGE"):
            self.assertIn("@(" + route + ")", menu)
            self.assertIn("case " + route + ":", source)
        self.assertIn("@(MXAll)", menu)
        self.assertIn("section == GHOST_EXCEPTIONS", source.split("showsMenuSection:", 1)[1].split("}", 1)[0])
        self.assertIn("[self.menuParent markPendingChanges]", source)

    def test_dynamic_size(self):
        self.assertIn("constraintGreaterThanOrEqualToConstant:58", menu)
        self.assertIn("_caption.numberOfLines = 0", menu)
        self.assertIn("adjustsFontForContentSizeCategory", menu)
