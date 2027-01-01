import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class TestMx67SwitchAndTheme(unittest.TestCase):
    def test_switch_reuse_stops_animations(self):
        design = read("Sources/tgapi/UI/MxDesignSystem.m")
        self.assertIn("[self.toggleSwitch.layer removeAllAnimations];", design)
        self.assertIn("[self.toggleSwitch setOn:NO animated:NO];", design)
        self.assertIn("if (!self.toggleSwitch.hidden)", design)

    def test_protection_vc_updates_in_place_without_reload_data(self):
        prot = read("Sources/tgapi/UI/MxMessageProtectionViewController.m")
        self.assertIn("refreshVisibleRowsInPlace", prot)
        self.assertIn("sameStructure", prot)
        self.assertIn("lastRenderedChatMode", prot)
        self.assertIn("setOn:targetOn animated:NO", prot)
        # Preserve mx66 single-row chat rule + green dot
        self.assertIn("detail.editingPeer =", prot)
        self.assertIn("currentAccountDot", read("Sources/tgapi/UI/MxDesignSystem.m"))

    def test_theme_sync_helper_and_all_entry_points(self):
        hdr = read("Sources/tgapi/UI/MxDesignSystem.h")
        impl = read("Sources/tgapi/UI/MxDesignSystem.m")
        hooks = read("Sources/tgapi/UI/UIHooks.xm")
        self.assertIn("mxResolveClientInterfaceStyle", hdr)
        self.assertIn("mxApplyClientThemeToViewController", hdr)
        self.assertIn('extern "C"', hdr)
        self.assertIn("mxColorLuminance", impl)
        self.assertIn("overrideUserInterfaceStyle", impl)
        self.assertIn("preferredStatusBarStyle", impl)
        # Follow each real presentation route. Trash now shares Mx.m's journal
        # rather than creating a third navigation controller in UIHooks.
        home = hooks.split("void showUI() {", 1)[1].split("\n}", 1)[0]
        self.assertLess(home.index("mxApplyClientThemeToViewController(navVC, topVC)"),
                        home.index("[topVC presentViewController:navVC"))
        peer = hooks.split("@implementation MxPeerInfoButtonTarget", 1)[1].split("\n@end", 1)[0]
        self.assertLess(peer.index("mxApplyClientThemeToViewController(navigation, presenter)"),
                        peer.index("[presenter presentViewController:navigation"))
        route = hooks.split("- (void)mxPresentDeletedSheet", 1)[1].split("- (void)didTapPill:", 1)[0]
        self.assertIn("MxPresentJournalForChat(account, self.peerId, title)", route)
        main = read("Sources/tgapi/UI/Mx.m")
        journal = main.split("void MxPresentJournalForChat(", 1)[1]
        self.assertLess(journal.index("mxApplyClientThemeToViewController(nav, presenter)"),
                        journal.index("[presenter presentViewController:nav"))
        self.assertIn("journal.journalPeer = peerId", journal)


if __name__ == "__main__":
    unittest.main()
