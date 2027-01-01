"""MNU-01/04/10 menu ownership contracts; host checks, not UIKit runtime."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / "Sources/tgapi/UI"
MENU = (ROOT / "Mx.m").read_text(encoding="utf-8")
DESIGN = (ROOT / "MxDesignSystem.m").read_text(encoding="utf-8")
class MenuOwnerTests(unittest.TestCase):
    def test_ghost_display_and_actions_share_snapshot(self):
        self.assertNotIn("NSArray<NSDictionary *> *exceptions = [MxGhostExceptions all]", MENU)
        self.assertIn("self.ghostExceptionsSnapshot.count", MENU)
        self.assertIn("NSArray<NSDictionary *> *exceptions = self.ghostExceptionsSnapshot", MENU)
        self.assertIn("[entry[@\"accountId\"] longLongValue] == self.ghostExceptionsAccountId", MENU)
        self.assertIn("accountId:self.ghostExceptionsAccountId", MENU)
    def test_switch_closes_rename_and_replaces_rows(self):
        section = MENU.split("@implementation Mx\n", 1)[1]
        handler = section.split("- (void)didChangeAccount:", 1)[1].split("- (void)viewWillAppear:", 1)[0]
        self.assertIn("[self.ghostRenameAlert dismissViewControllerAnimated:NO", handler)
        self.assertLess(handler.index("self.ghostExceptionsSnapshot ="), handler.index("[self.tableView reloadData]"))
        self.assertIn("accountId:ownerAccount", section.split("- (void)showRenamePromptForException:", 1)[1])
    def test_profiles_have_one_setting_model(self):
        self.assertIn('@"action": @"profileTracking"', MENU)
        self.assertNotIn('@"key": kProfileChangesLog', MENU)
        self.assertNotIn("return kProfileChangesLog", MENU)
        self.assertIn("[TLParser reconcileProfileTrackingSettings]", MENU)
    def test_saved_media_is_owned_and_dismissed_after_account_change(self):
        self.assertIn("mxPresentSavedMediaForAccount(self,", MENU)
        self.assertIn("self.scopedAccountId)", MENU)
        self.assertIn("owner.ownerAccountId != [TLParser confirmedActiveAccountId]", DESIGN)
        self.assertIn("MxJournalSavedMediaShare", MENU)
        self.assertIn("removeObserver:_accountObserver", DESIGN)
        self.assertIn("activity.ownerAccountId = accountId", DESIGN)
if __name__ == "__main__":
    unittest.main()
