"""MX84 coordinator wiring. UIKit deadlines/geometry require native/device checks."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / "Sources/tgapi/UI"
COORDINATOR = (UI / "MxBannerCoordinator.inc").read_text(encoding="utf-8")
HOOKS = (UI / "UIHooks.xm").read_text(encoding="utf-8")
MENU = (UI / "Mx.m").read_text(encoding="utf-8")
SCHEMA = (ROOT / "Sources/tgapi/MxSettingsHelpers.m").read_text(encoding="utf-8")


class BannerIntegrationTests(unittest.TestCase):
    def test_new_preferences_export_reset_and_reject_invalid_position(self):
        for key, kind in (("kStartupBanner", "Bool"), ("kEditBanner", "Bool"),
                          ("kBannerPosition", "BannerPosition")):
            self.assertIn(f"{key}: @(MxSettingType{kind})", SCHEMA)
            self.assertIn(key, MENU)
        reset = SCHEMA.split("NSArray<NSString *> *mxResettableSettingKeys", 1)[1]
        self.assertIn("for (NSString *key in mxExportableSettingKeys())", reset)
        self.assertEqual(SCHEMA.count("case MxSettingTypeBannerPosition:"), 2)
        for segment in SCHEMA.split("case MxSettingTypeBannerPosition:")[1:]:
            self.assertIn("case MxSettingTypeBannerStyle:", segment[:100])
            self.assertRegex(segment.split("case MxSettingTypeBannerDuration:", 1)[0],
                             r"(?:== 0.*== 1|>= 0.*<= 1|mxValidateExactInt64\(raw(?:Val)?, 0, 1, &style\))")
        for default in ("kStartupBanner: @YES", "kEditBanner: @NO", "kBannerPosition: @0"):
            self.assertIn(default, HOOKS)

    def test_new_preferences_are_reachable_and_localized(self):
        for key in ("kStartupBanner", "kEditBanner"):
            self.assertIn(f'@"key": {key}', MENU)
        self.assertIn('@"action": @"bannerPosition"', MENU)
        self.assertIn("indexPath.row == 23", MENU)
        keys = set(re.findall(r'@"(MX84_[A-Z_]+)"', COORDINATOR + MENU +
                    (UI / "MxDeletedMessageDetails.m").read_text(encoding="utf-8")))
        self.assertGreater(len(keys), 20)
        embedded = (UI / "EmbeddedLangs.h").read_text(encoding="utf-8")
        for lang in ("en", "ru"):
            strings = (ROOT / f"Mx.bundle/{lang}.lproj/Localizable.strings").read_text(encoding="utf-8")
            branch = embedded.split(f'if ([code isEqualToString:@"{lang}"])', 1)[1].split("};", 1)[0]
            for key in keys:
                self.assertIn(f'"{key}" = ', strings)
                self.assertIn(f'@"{key}": @"', branch)

    def test_deadline_and_generation_are_shared_with_renderer(self):
        schedule = COORDINATOR.split("- (void)mxScheduleTimeout:(NSTimeInterval)duration {", 1)[1].split(
            "- (void)mxDismissWithReason:", 1)[0]
        for token in ("++self.expiryGeneration", "t0 = CACurrentMediaTime()",
                      "startTimelineAtTime:t0 duration:duration", "t0 + duration - CACurrentMediaTime()",
                      "banner.expiryGeneration == generation", "if (duration > 0.0)"):
            self.assertIn(token, schedule)
        dismiss = COORDINATOR.split("- (void)mxDismissWithReason:(NSString *)reason {", 1)[1].split("@end", 1)[0]
        self.assertIn("[self cancelAnimations]", dismiss)
        self.assertNotIn("animateWithDuration", dismiss)
        self.assertIn("self.expiryGeneration++", dismiss)

    def test_batch_duplicate_never_restarts_and_other_events_are_bounded(self):
        show = COORDINATOR.split("static void mxShowEventBanner(NSDictionary *rawInfo", 1)[1]
        duplicate = show.index("[current.messageIds containsObject:messageId]) return")
        self.assertLess(duplicate, show.index("now - current.lastEventUptime <= mxDeleteBatchWindow"))
        batch = show.split("now - current.lastEventUptime <= mxDeleteBatchWindow", 1)[1].split("if (current.superview)", 1)[0]
        for token in ("addObject:messageId", "mxDeletionBannerTitle(current.messageIds.count",
                      "mxLoadThumbnailForMessage:messageId", "mxScheduleTimeout:duration"):
            self.assertIn(token, batch)
        self.assertIn("mxBannerQueueLimit = 6", COORDINATOR)
        self.assertIn("mxQueuedBanners.count == mxBannerQueueLimit", show)
        self.assertIn("mxBannerEventAllowed(info, kind)", COORDINATOR)

    def test_keyboard_survives_when_no_banner_exists_and_sceneless_window(self):
        self.assertIn("mxBannerKeyboardScreenFrame", HOOKS)
        self.assertIn("UIKeyboardFrameEndUserInfoKey", HOOKS)
        self.assertIn("fromCoordinateSpace:window.screen.coordinateSpace", COORDINATOR)
        self.assertIn("CGRectIntersectsRect(span, keyboard)", COORDINATOR)
        self.assertIn("window.windowScene ?", COORDINATOR)
        self.assertIn("initWithFrame:window.frame", COORDINATOR)
        self.assertNotIn("makeKeyAndVisible", COORDINATOR)
        self.assertIn("viewDidLayoutSubviews", COORDINATOR)

    def test_recurring_edits_keep_event_identity_and_open_edit_focus(self):
        for token in ('[queued[@"ts"] isEqual:info[@"ts"]]',
                      '[mxBannerText(queued[@"oldText"]) isEqualToString:mxBannerText(info[@"oldText"])]'):
            self.assertIn(token, COORDINATOR)
        tap = COORDINATOR.split("- (void)mxTapped:(id)sender {", 1)[1].split("- (void)mxLayoutInWindow", 1)[0]
        self.assertLess(tap.index("self.messageIds.anyObject.intValue"), tap.index('mxDismissWithReason:@"tap"];\n    if (edited)'))
        self.assertIn("MxPresentJournalForMessage(account, peer, title, messageId, YES)", tap)
        self.assertIn("makeUnifiedMessageLogWithInitialTab:edited ? 1 : 0", MENU)
        focus = MENU.split("- (void)mxApplyRequestedMessageFocus {", 1)[1].split("- (void)searchBar:", 1)[0]
        for token in ("self.journalFocusVersion != [TLParser accountStateVersion]",
                      '[entry[@"accountId"] longLongValue] != self.scopedAccountId',
                      '[entry[@"peer"] longLongValue] != self.journalPeer',
                      '[entry[@"msgId"] intValue] != self.journalFocusMessageId', "scrollToRowAtIndexPath:path"):
            self.assertIn(token, focus)

    def test_thumbnail_is_last_available_in_scoped_batch_and_ui_on_main(self):
        load = COORDINATOR.split("- (void)mxLoadThumbnailForMessage:(NSNumber *)messageId {", 1)[1].split(
            "- (void)mxScheduleTimeout:", 1)[0]
        for token in ("[self.messageIds copy]", "deletedMessagesLogForAccountId:account",
                      '[row[@"accountId"] longLongValue] == account', '[row[@"peer"] longLongValue] == peer',
                      '[batchIds containsObject:row[@"id"]]', "candidate.length", "detected >= newest",
                      "banner.thumbnailGeneration != generation", "account != [TLParser confirmedActiveAccountId]"):
            self.assertIn(token, load)
        self.assertLess(load.index("dispatch_async(dispatch_get_main_queue()"), load.index("[UIImage imageWithCGImage:"))
        self.assertIn("CGImageRelease(decoded)", load)
        self.assertIn("banner.thumbnailGeneration++", HOOKS)
        self.assertIn("banner.thumbnail = nil", HOOKS)

    def test_lifecycle_cancels_old_context_and_queued_work(self):
        for token in ("UIApplicationWillResignActiveNotification", "UISceneWillDeactivateNotification",
                      "UIScreenCapturedDidChangeNotification", 'mxCancelEventBanners(@"account_changed")',
                      'mxCancelEventBanners(@"inactive")', 'mxCancelEventBanners(@"screen_capture")'):
            self.assertIn(token, HOOKS)
        cancel = COORDINATOR.split("static void mxCancelEventBanners", 1)[1].split("static void mxTryStartupBanner", 1)[0]
        self.assertIn("[mxQueuedBanners removeAllObjects]", cancel)
        self.assertIn("mxIsSafeModeThisLaunch()", COORDINATOR)
        self.assertIn("mxStartupBannerConsumed", COORDINATOR)
        self.assertIn("MxBuildDisplayVersion()", COORDINATOR)
        self.assertIn("startup ? 2.5", COORDINATOR)
        self.assertNotIn("NSURLSession", COORDINATOR)


if __name__ == "__main__":
    unittest.main()
