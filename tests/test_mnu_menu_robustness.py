"""MNU-05/07/08/16 source regressions; native UIKit validation remains required."""
from pathlib import Path
import unittest
from source_helpers import read_with_local_includes
ROOT = Path(__file__).resolve().parents[1] / "Sources/tgapi/UI"
MENU = (ROOT / "Mx.m").read_text(encoding="utf-8")
HOOKS = read_with_local_includes(ROOT / "UIHooks.xm")
class MenuRobustness(unittest.TestCase):
    def test_tools_mapping_no_longer_hides_a_real_map_row(self):
        hidden = MENU.split("- (BOOL)isHiddenDetailsRowAtIndexPath:",1)[1].split("- (CGFloat)tableView:",1)[0]
        self.assertNotIn("route == TOOLS", hidden)
        self.assertIn("@[@4, @5, @6]", MENU)
        self.assertIn("tRow == 3", MENU)
    def test_import_off_uses_same_media_cleanup_with_boolean_validation(self):
        imp = MENU.split("NSUInteger imported = mxImportSettingsDictionary",1)[1].split('if (rejected > 0)',1)[0]
        self.assertIn("CFBooleanGetTypeID()", imp)
        self.assertIn("dict[kSaveProtectedMedia]", imp)
        self.assertIn("![defaults boolForKey:kSaveProtectedMedia]) [TLParser clearSavedMedia]", imp)
        self.assertIn("kSaveProtectedMedia] && !sender.isOn) [TLParser clearSavedMedia]", MENU)
    def test_preview_has_bounded_timeout_and_page_owned_cancellation(self):
        self.assertIn("isPreview ? 3.0 : mxDeleteBannerDuration()", HOOKS)
        cancel = HOOKS.split("void MxDismissDeleteBannerPreview",1)[1].split("static BOOL mxBannerEventAllowed",1)[0]
        self.assertIn("[banner.previewToken isEqualToString:token]", cancel)
        self.assertIn("if (banner.isPreview &&", cancel)
        self.assertIn('mxDismissWithReason:@"preview_closed"', cancel)
        dismiss = HOOKS.split("- (void)mxDismissWithReason:(NSString *)reason {", 1)[1].split("@end", 1)[0]
        self.assertIn("if (mxBannerWindow.banner == self)", dismiss)
        self.assertIn("self.expiryGeneration++", dismiss)
        self.assertIn("[self cancelAnimations]", dismiss)
        self.assertIn("MxDismissDeleteBannerPreview(self.bannerPreviewToken)", MENU)
        self.assertIn("MxDismissDeleteBannerPreview(_bannerPreviewToken)", MENU)
        self.assertIn("else if (!startup) mxShownCount++", HOOKS)
    def test_announcements_validate_elements_and_fields_before_ui(self):
        val = MENU.split("- (NSArray<NSDictionary *> *)validatedAnnouncements:",1)[1].split("- (void)rebuildAnnouncementCards",1)[0]
        self.assertLess(val.index("isKindOfClass:NSDictionary.class"),val.index("raw[key]"))
        self.assertIn("field != NSNull.null", val)
        self.assertIn("![field isKindOfClass:NSString.class]", val)
        self.assertIn("if (malformed) continue", val)
        self.assertIn("[self validatedAnnouncements:self.announcementsData]", MENU)
        self.assertIn("[strongSelf validatedAnnouncements:parsed]", MENU)
if __name__ == "__main__":
    unittest.main()
