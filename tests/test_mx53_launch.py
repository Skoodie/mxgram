"""Source contracts for the cold-launch path. No simulated delivery claims."""
import unittest
from pathlib import Path

src = Path(__file__).resolve().parents[1] / "Sources/tgapi"
tl = (src / "TLParser.swift").read_text(encoding="utf-8")
nse = (src / "NSENotificationCache.xm").read_text(encoding="utf-8")
ui = (src / "UI/UIHooks.xm").read_text(encoding="utf-8")
log = (src / "UI/Mx.m").read_text(encoding="utf-8")


class ColdStart(unittest.TestCase):
    def test_parser_declared_before_launch_probe(self):
        self.assertLess(ui.index('#import "../Headers.h"'), ui.index("[TLParser "))
        self.assertIn("confirmVisibleAccountFromHost:", (src / "Headers.h").read_text(encoding="utf-8"))

    def test_owner_requires_real_account(self):
        block = tl.split("static func confirmVisibleAccount", 1)[1].split("@objc static func inspect", 1)[0]
        self.assertIn("findAccountObject(context", block)
        self.assertIn("findOwnPeerId(account", block)
        self.assertNotIn("MxLastKnownUserId", block)
        self.assertIn("account_unconfirmed", tl)

    def test_visible_controller_only_and_bounded_retry(self):
        probe = ui.split("static BOOL mxProbeVisibleAccount", 1)[1].split("void showUI() {", 1)[0]
        for s in ("selectedViewController", "topViewController", "viewIfLoaded.window",
                  "accountStateVersion] == version", "confirmedActiveAccountId] == 0"):
            self.assertIn(s, probe)
        self.assertNotIn("scheduledTimer", probe)
        self.assertIn("mxResolveLaunchAccount();", ui.split("void showUI() {", 1)[1].split("[Mx new]", 1)[0])

    def test_refresh_visible_log_scoped(self):
        self.assertIn("Определяем аккаунт", log)
        block = log.split("- (void)mxRefreshScopedLog:",1)[1].split("- (void)didChangeAccount:",1)[0]
        self.assertIn("owner != self.scopedAccountId", block)
        self.assertIn("self.scopedAccountId != [TLParser confirmedActiveAccountId]",block)
        self.assertIn("self.accountReloadHandler(self)",block)

    def test_empty_is_not_delete(self):
        empty = nse.split("if (!body.length) {",1)[1].split("if (mxNSEIsPrivacyPlaceholder",1)[0]
        for reason in ("other_notification_type", "ids_without_type", "opaque_payload", "no_action_metadata"):
            self.assertIn(reason, empty)
        self.assertNotIn("mxNSEPersistCachedMessage",empty)
        self.assertNotIn("NSLog",empty)
        self.assertIn("if (!explicitDelete) return NO",nse)

    def test_banner_only_after_confirmation(self):
        body = tl.split("private static func flushLaunchBanner()",1)[1].split("private static func recordDeletedLogEntry",1)[0]
        for token in ("key.owner == owner", "MxProtectionShouldProtectDelete", "currentAccountId() == owner",
                      "deletedMessagesLog(forPeer: key.peer)", "age <= 300", "resolved", "MxDeleteBanner"):
            self.assertLess(body.index(token), body.index("MxShowDeleteBanner"))
        self.assertIn("if accountStateVersion() == newVer { flushLaunchBanner() }",tl)

    def test_both_marker_orders(self):
        self.assertIn("let ts = deletedAt, !isPending",tl)
        self.assertIn('item["timestampSource"] as? String == "notification_delete"',tl)
        self.assertIn("if let ts = markerTime { enqueueLaunchBanner",tl)
        self.assertIn("no_pending_match",tl)
