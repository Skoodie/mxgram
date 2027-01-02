"""Source-level checks for the chat snapshot and capture visibility paths."""
from pathlib import Path
import unittest
from source_helpers import read_with_local_includes


SRC = Path(__file__).resolve().parents[1] / "Sources/tgapi"
HOOKS = read_with_local_includes(SRC / "UI/UIHooks.xm")
MENU = (SRC / "UI/Mx.m").read_text(encoding="utf-8")


class CaptureChecks(unittest.TestCase):
    def test_menu_capture_is_opt_in_and_scoped_to_mx_navigation(self):
        self.assertIn("kProtectMxMenuCapture: @NO", HOOKS)
        self.assertIn("case 19: return kProtectMxMenuCapture;", MENU)
        self.assertIn('@"key": kProtectMxMenuCapture', MENU)
        self.assertIn("kProtectMxMenuCapture: @(MxSettingTypeBool)",
                      (SRC / "MxSettingsHelpers.m").read_text(encoding="utf-8"))
        nav = HOOKS.split("@implementation MxMenuNavigationController", 1)[1].split("@end", 1)[0]
        self.assertIn("mxSetMenuCaptureProtection(self.view.layer, enabled)", nav)
        self.assertNotIn("window.layer", nav)
        self.assertIn("removeObserver:_captureSettingsObserver", nav)
        self.assertIn("[[MxMenuNavigationController alloc] initWithRootViewController:ui]", HOOKS)
        self.assertIn("setBool:self.menuProtectionApplied forKey:kProtectMxMenuCapture", nav)

    def test_secure_canvas_is_restored_and_bypass_is_scoped(self):
        network = (SRC / "Hooks.xm").read_text(encoding="utf-8")
        helper = network.split("BOOL mxSetMenuCaptureProtection(", 1)[1].split("%group MainAppHooks", 1)[0]
        self.assertIn("NSThread.isMainThread", helper)
        self.assertIn("if (!canvas) return NO;", helper)
        self.assertIn("field.secureTextEntry = !enabled;", helper)
        self.assertIn("field.secureTextEntry = enabled;", helper)
        cleanup = helper.split("@finally", 1)[1]
        self.assertIn('[canvas setValue:original forKey:@"layer"]', cleanup)
        self.assertIn("sMxApplyingMenuProtection = NO;", cleanup)
        self.assertIn("static __thread BOOL sMxApplyingMenuProtection", network)
        bypass = network.split("%hook UITextField", 1)[1].split("%hook NSNotificationCenter", 1)[0]
        self.assertEqual(bypass.count("!sMxApplyingMenuProtection && atomic_load(&sMxDisableScreenshot)"), 2)
        self.assertNotIn("atomic_store(&sMxDisableScreenshot", helper)

    def test_recording_is_opt_in_and_independent_of_screenshot_notifications(self):
        self.assertIn("kHideMxDuringCapture: @NO", HOOKS)
        self.assertIn("case 18: return kHideMxDuringCapture;", MENU)
        self.assertIn('@"key": kHideMxDuringCapture', MENU)
        self.assertIn("kHideMxDuringCapture: @(MxSettingTypeBool)",
                      (SRC / "MxSettingsHelpers.m").read_text(encoding="utf-8"))
        self.assertIn("UIScreenCapturedDidChangeNotification", HOOKS)
        self.assertIn("screen.isCaptured", HOOKS)
        self.assertNotIn("UIApplicationUserDidTakeScreenshotNotification", HOOKS)

    def test_overlay_states_survive_capture_and_new_views_are_registered(self):
        self.assertIn("weakToStrongObjectsMapTable", HOOKS)
        self.assertIn("hidden || mxTakingChatSnapshot || mxRecordingHidesOverlays(view)", HOOKS)
        for view in ("shield", "pill", "badge", "statusIcon", "infoBtn", "button", "banner"):
            self.assertIn(f"mxSetOverlayHidden({view}, NO)", HOOKS)
        self.assertNotIn("mxSetOverlayHidden(card, NO)", HOOKS)
        self.assertNotIn("kMxChatDeletedCardTag", HOOKS)
        self.assertIn("mxSetOverlayHidden(badge, YES)", HOOKS)
        self.assertIn("mxApplyOverlayVisibility(view, [[mxCaptureOverlays objectForKey:view] boolValue])", HOOKS)
        self.assertNotIn("view.hidden = NO", HOOKS.split("static void mxRefreshCaptureVisibility", 1)[1].split("static void mxRefreshUIPrefs", 1)[0])
        self.assertIn("banner && !banner.hidden", HOOKS)
        self.assertIn('mxRecordingHidesOverlays(window)) skipReason = @"screen_capture"', HOOKS)
        self.assertIn('MxTestRecorderRecordEvent("banner_skipped", "skipped"', HOOKS)
        self.assertIn('@"reason": skipReason', HOOKS)
        context = HOOKS.split("- (void)mxBannerContextChanged:", 1)[1].split("- (void)mxAccountSwitched:", 1)[0]
        self.assertIn('mxCancelEventBanners(@"screen_capture")', context)

    def test_snapshot_restores_visibility_and_only_shares_a_masked_render(self):
        shot = HOOKS.split("static UIImage *mxCleanChatSnapshot", 1)[1].split("@interface MxChat", 1)[0]
        self.assertLess(shot.index("mxTakingChatSnapshot = YES"), shot.index("drawViewHierarchyInRect:"))
        self.assertLess(shot.index("drawViewHierarchyInRect:"), shot.index("UIRectFill(region.CGRectValue)"))
        self.assertIn("@finally", shot)
        self.assertIn("mxTakingChatSnapshot = NO;", shot.split("@finally", 1)[1])
        self.assertIn("return drawn ? image : nil;", shot)
        self.assertIn("if (!image)", HOOKS)
        self.assertIn("initWithActivityItems:@[image]", HOOKS)
        self.assertIn("self.snapshotRequested = NO;", HOOKS)
        self.assertIn("if (!helper.snapshotRequested) return;", HOOKS)
        self.assertLess(HOOKS.index("if (!helper.snapshotRequested) return;"), HOOKS.index("mxCleanChatSnapshot(vc.view"))
        self.assertIn("if (animator) [animator addCompletion:finish]", HOOKS)
        self.assertIn("helper.peerId != helper.snapshotPeer", HOOKS)
        self.assertIn("confirmedActiveAccountId] != helper.snapshotAccount", HOOKS)
        self.assertIn("action:@selector(didTapShield:)", HOOKS)
        self.assertIn("UIContextMenuInteraction alloc", HOOKS)

    def test_redaction_checks_every_album_id_and_scopes_journal_to_chat(self):
        parser = (SRC / "TLParser.swift").read_text(encoding="utf-8")
        self.assertIn("func messageIdsForSnapshot", parser)
        self.assertIn(' $0.label == "group"', parser)
        self.assertIn("ids.append(id)", parser)
        self.assertIn("deletedMessagesLogForPeer:peer", HOOKS)
        self.assertIn("for (NSNumber *messageId in ids)", HOOKS)
        self.assertIn("isDeleted:messageId peer:nodePeer", HOOKS)
        self.assertIn("BOOL redact = !ids.count", HOOKS)
        self.assertIn("nodePeer.longLongValue == peer && [journalIds containsObject:messageId]", HOOKS)


if __name__ == "__main__":
    unittest.main()
