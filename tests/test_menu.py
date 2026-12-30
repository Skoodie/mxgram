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

    def test_native_navigation_and_stable_rows(self):
        button = source.split("- (UIBarButtonItem *)menuButton:", 1)[1].split("- (void)setupHome", 1)[0]
        self.assertIn("initWithImage:", button)
        self.assertNotIn("initWithCustomView:", button)
        self.assertNotIn("[self.tableView beginUpdates]", source)
        cache = source.split('TGLoc(@"CLEAR_FILE_PICKER_CACHE_TITLE");', 1)[1].split("} else if (tRow == 3)", 1)[0]
        self.assertIn("showValueAccessoryWithText:(self.cacheSize ?: @\"…\") minWidth:74.0", cache)
        self.assertNotIn("sizeToFit", cache)
        self.assertNotIn("UIActivityIndicatorView", cache)

    def test_journal_reuse_and_filters(self):
        card = (ui / "MxJournalCard.inc").read_text(encoding="utf-8")
        self.assertIn("self.beforeText.hidden = !edits || !expanded", card)
        self.assertIn('self.beforeText.text = entry[@"oldText"]', card)
        self.assertIn("self.typeControl.hidden = isProfiles", source)
        self.assertEqual(source.count("[self journalEntryAtIndexPath:indexPath]"), 3)
        self.assertEqual(source.count('@"journalDate": dt'), 3)
        self.assertIn("[calendar startOfDayForDate:date]", source)
        self.assertIn("selector:@selector(didChangeAccount:)", source)
        self.assertIn("account == [TLParser confirmedActiveAccountId]", source)
        self.assertIn("self.journalSections = @[]", source)
        self.assertIn("self.expandedEdit = nil", source)
        self.assertIn("@selector(resetJournalFilters)", source)
        self.assertIn("self.metadata.hidden = !info.count", card)
