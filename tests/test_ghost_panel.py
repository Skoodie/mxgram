from pathlib import Path
import re
import unittest

root = Path(__file__).resolve().parents[1] / "Sources/tgapi"
host = (root / "UI/Mx.m").read_text(encoding="utf-8")
panel = (root / "UI/MxGhostPanel.inc").read_text(encoding="utf-8")


class GhostPanelTests(unittest.TestCase):
    def test_exact_key_coverage(self):
        old = host.split("+ (NSArray<NSString *> *)ghostSubFeatureKeys {")[1].split("return keys;")[0]
        expected = set(re.findall(r"\bkDisable\w+", old)) | {"kKeepVoiceUnplayed", "kReadOnReply"}
        rows = panel.split("self.keys =")[0]
        actual = re.findall(r"@\[(k\w+),", rows)
        self.assertEqual(len(expected), 21)
        self.assertCountEqual(expected, actual)
        self.assertEqual(len(re.findall(r"@\[(k\w+),", rows.split("self.groups =")[0])), 6)

    def test_read_only_open_and_reset(self):
        self.assertNotIn("setBool:", panel.split("- (void)changed {")[0])
        self.assertIn('removeObject:kReadOnReply', panel)
        self.assertIn('@"MxGhostCustomSelection"', (root / "MxSettingsHelpers.m").read_text(encoding="utf-8"))

    def test_hooks_and_search(self):
        self.assertIn("panel.host = self;", host)
        self.assertIn("[self.host presentApplyFrom:self]", panel)
        self.assertIn("page.menuRoute = @(GHOST_EXCEPTIONS)", panel)
        self.assertIn("child[1] localizedCaseInsensitiveContainsString:q", panel)
        self.assertIn("mxSyncSettingsToSharedGroup()", panel)
