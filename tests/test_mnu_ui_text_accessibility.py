"""MNU-12/13/14/17/18 host UI contracts; not an iPhone runtime test."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / "Sources/tgapi/UI"
DEBUG = (UI / "MxDebugLogViewController.m").read_text(encoding="utf-8")
CARD = (UI / "MxJournalCard.inc").read_text(encoding="utf-8")
PANEL = (UI / "MxGhostPanel.inc").read_text(encoding="utf-8")
LOCATION = (UI / "LocationSelector.m").read_text(encoding="utf-8")
MENU = (UI / "MxMenu.inc").read_text(encoding="utf-8")


class MenuTextAndAccessibilityTests(unittest.TestCase):
    def test_mnu12_module_picker_covers_every_declared_category(self):
        header = (ROOT / "Sources/tgapi/Logger/Logger.h").read_text(encoding="utf-8")
        declared = dict((name, 1 << int(shift)) for name, shift in
                        re.findall(r"(MxLogCat\w+)\s*=\s*\(1u << (\d+)\)", header))
        rows = DEBUG.split("static NSArray<NSNumber *> *mxAllCategoryBits(void) {", 1)[1].split("}", 1)[0]
        listed = re.findall(r"@\((MxLogCat\w+)\)", rows)
        self.assertCountEqual(listed, declared)
        self.assertEqual(len(listed), len(set(listed)))
        mask = sum(declared[name] for name in listed)
        all_mask = int(re.search(r"MxLogCatAll\s*=\s*(0x[0-9A-Fa-f]+)u", header).group(1), 16)
        self.assertEqual(mask, all_mask)
        for name in listed:
            mask ^= declared[name]
        self.assertEqual(mask, 0, "Turning every visible module off must leave no hidden category")
        toggle = DEBUG.split("- (void)toggleAllTapped {", 1)[1].split("}", 1)[0]
        self.assertIn("uint32_t all = mxAllCategoryMask();", toggle)
        self.assertIn("(cur & all) == all ? 0u : all", toggle)

    def test_mnu13_expanded_edit_exposes_old_and_new_text_and_clears_reuse(self):
        configure = CARD.split("- (void)configure:(NSDictionary *)entry tab:", 2)[2].split("- (void)prepareForReuse", 1)[0]
        expanded = configure.split("if (edits && expanded) {", 1)[1].split("}", 1)[0]
        self.assertIn("Было: %@. Стало: %@", expanded)
        self.assertIn("Before: %@. After: %@", expanded)
        self.assertIn('self.beforeText.text ?: @"", bodyText', expanded)
        self.assertLess(configure.index("self.accessibilityValue = nil;"), configure.index("if (edits && expanded)"))
        reuse = CARD.split("- (void)prepareForReuse", 1)[1].split("- (void)setHighlighted", 1)[0]
        self.assertIn("self.accessibilityValue = nil;", reuse)
        self.assertIn("self.accessibilityHint = nil;", reuse)

    def test_mnu14_ghost_panel_uses_owned_count_and_explains_legacy_list(self):
        self.assertIn("[MxGhostExceptions allForAccountId:self.ghostAccountId].count", PANEL)
        self.assertIn("[TLParser cachedPeerInfoForId:@(account) accountId:account]", PANEL)
        self.assertIn("cell.subtitleLabel.text = [self ghostAccountDescription];", PANEL)
        self.assertIn("Прежний общий список неактивен", PANEL)
        self.assertIn("The old shared list is inactive", PANEL)
        self.assertIn("отдельно для каждого аккаунта", PANEL)
        self.assertIn("separate for each account", PANEL)
        self.assertIn('name:@"MxAccountDidChange" object:nil', PANEL)
        self.assertIn("name:kMxGhostExceptionsChangedNotification object:nil", PANEL)
        handler = PANEL.split("- (void)ghostScopeDidChange:(NSNotification *)note {", 1)[1].split("- (NSString *)ghostAccountDescription", 1)[0]
        self.assertIn("if (!NSThread.isMainThread)", handler)
        self.assertIn("dispatch_get_main_queue()", handler)
        self.assertIn("self.ghostAccountId = account;", handler)
        self.assertIn("[self rebuild];", handler)
        dealloc = PANEL.split("- (void)dealloc {", 1)[1].split("}", 1)[0]
        self.assertIn("removeObserver:self", dealloc)

    def test_mnu14_list_labels_owner_and_mnu15_reset_explains_retained_data(self):
        source = (UI / "Mx.m").read_text(encoding="utf-8")
        self.assertIn('MxTxt(@"Исключения · %@", @"Exceptions · %@")', source)
        self.assertIn("The old shared list is inactive", source)
        self.assertIn("Account/chat protection rules, journal retention periods and your language will be kept", source)
        self.assertIn("locally saved media and photo previews will be deleted", source)
        self.assertNotIn("All Mx toggles, exceptions, and options will be restored", source)

    def test_mnu17_map_labels_use_shared_effective_language(self):
        self.assertIn('[MxEffectiveLanguageCode() isEqualToString:@"ru"]', LOCATION)
        for ru, en in (("Карта", "Map"), ("Спутник", "Satellite"), ("Гибрид", "Hybrid"),
                       ("Последняя выбранная точка", "Last Selected Location"),
                       ("Выбранная точка", "Selected Location")):
            self.assertIn(f'mxLocationText(@"{ru}", @"{en}")', LOCATION)
        self.assertNotIn('withTitle:@"Selected Location"', LOCATION)
        self.assertNotIn('withTitle:@"Last Selected Location"', LOCATION)

    def test_mnu18_safe_mode_caption_matches_retained_processes(self):
        row = MENU.split("@[@(MXSafeMode)", 1)[1].split("\n", 1)[0]
        self.assertIn("Безопасный режим на один запуск", row)
        self.assertIn("Safe mode for one launch", row)
        self.assertIn("App Group и NSE останутся", row)
        self.assertIn("keep App Group and NSE", row)
        self.assertNotIn("clean Swiftgram", row)


if __name__ == "__main__":
    unittest.main()
