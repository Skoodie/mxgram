"""MX80 banner behavior models and source ownership contracts.

UIKit animations and persistence bridging still need a native/iPhone check.
"""
from pathlib import Path
import unittest
from source_helpers import read_with_local_includes

ROOT = Path(__file__).resolve().parents[1]
HOOKS = read_with_local_includes(ROOT / "Sources/tgapi/UI/UIHooks.xm")
POLICY = (ROOT / "Sources/tgapi/MxProtectionPolicy.m").read_text(encoding="utf-8")
UI = (ROOT / "Sources/tgapi/UI/MxMessageProtectionViewController.m").read_text(encoding="utf-8")
PARSER = (ROOT / "Sources/tgapi/TLParser.swift").read_text(encoding="utf-8")


def between(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class BannerModel:
    """Identity, duplicate, inactivity, bounded queue and timeout contract."""
    def __init__(self):
        self.active = None
        self.generation = 0
        self.views = 0
        self.pending = []

    def present(self, account, peer, msg, now, version):
        self.views += 1
        self.active = (account, peer, version, now, {msg})
        self.generation += 1

    def event(self, account, peer, msg, now, version=1, confirmed=1, silent=False):
        if account <= 0 or not peer or account != confirmed or silent:
            return
        current = self.active
        # The coordinator cancels active and queued UI on an account/version change.
        if current and (current[0] != account or current[2] != version):
            self.dismiss(clear_queue=True)
            current = None
        if current and current[:3] == (account, peer, version) and now - current[3] <= 2.5:
            if msg in current[4]:
                return
            current[4].add(msg)
            self.active = (*current[:3], now, current[4])
            self.generation += 1
        elif current:
            event = (account, peer, msg, now, version)
            if any(item[:3] == event[:3] and item[4] == version for item in self.pending):
                return
            self.pending.append(event)
            self.pending = self.pending[-6:]
        else:
            self.present(account, peer, msg, now, version)

    def dismiss(self, clear_queue=False):
        self.generation += 1
        self.active = None
        if clear_queue:
            self.pending.clear()
        elif self.pending:
            self.present(*self.pending.pop(0))

    def timeout(self, generation):
        if generation == self.generation:
            self.dismiss()


class Mx80BannerBehavior(unittest.TestCase):
    def test_burst_updates_one_view_and_deduplicates(self):
        banner = BannerModel()
        banner.event(1, -22, 3, 0)
        banner.event(1, -22, 4, 2)
        banner.event(1, -22, 4, 3)
        self.assertEqual((banner.views, len(banner.active[4]), banner.active[3]), (1, 2, 2))

    def test_peer_account_and_inactivity_never_share_a_batch(self):
        banner = BannerModel()
        banner.event(1, 22, 3, 0)
        banner.event(1, 23, 3, 0.1)
        banner.event(2, 23, 3, 0.2, confirmed=2)
        banner.event(2, 23, 4, 3, confirmed=2)
        self.assertEqual((banner.views, banner.active[:2], len(banner.active[4])), (2, (2, 23), 1))
        self.assertEqual(len(banner.pending), 1)
        banner.timeout(banner.generation)
        self.assertEqual((banner.views, banner.active[:2], banner.active[4]), (3, (2, 23), {4}))

    def test_competing_chats_are_queued_once_and_queue_is_bounded(self):
        banner = BannerModel()
        banner.event(1, 22, 1, 0)
        for message in range(2, 20):
            banner.event(1, 23, message, message / 10)
            banner.event(1, 23, message, message / 10)
        self.assertEqual((banner.views, banner.active[1], len(banner.pending)), (1, 22, 6))
        banner.dismiss()
        self.assertEqual((banner.views, banner.active[1], banner.active[4]), (2, 23, {14}))

    def test_old_timeout_cannot_close_extended_batch(self):
        banner = BannerModel()
        banner.event(1, 22, 3, 0)
        old_timeout = banner.generation
        banner.event(1, 22, 4, 1)
        banner.timeout(old_timeout)
        self.assertIsNotNone(banner.active)
        banner.timeout(banner.generation)
        self.assertIsNone(banner.active)
        banner.event(1, 22, 5, 1.1)
        self.assertEqual(len(banner.active[4]), 1)

    def test_dismissal_and_account_generation_reset_count(self):
        banner = BannerModel()
        banner.event(1, 22, 3, 0)
        banner.event(1, 22, 4, 0.1, version=2)
        self.assertEqual(len(banner.active[4]), 1)
        banner.dismiss()
        banner.event(1, 22, 5, 0.2, version=2)
        self.assertEqual((banner.views, len(banner.active[4])), (3, 1))

    def test_silent_or_unconfirmed_events_do_not_show_ui(self):
        banner = BannerModel()
        banner.event(1, 22, 3, 0, silent=True)
        banner.event(1, 22, 4, 0, confirmed=0)
        banner.event(0, 22, 5, 0, confirmed=0)
        self.assertEqual(banner.views, 0)


class Mx80BannerSource(unittest.TestCase):
    def test_production_batch_is_identity_scoped_and_updates_existing_view(self):
        batch = between(HOOKS, "MxDeleteBannerView *current = mxActiveDeleteBanner;", "if (current.superview)")
        for token in ("current.accountId == expectedAccount", "current.peerId == peerId",
                      "current.accountStateVersion == stateVersion", "mxDeleteBatchWindow",
                      "containsObject:messageId", "addObject:messageId", "current.titleLabel.text",
                      "current.bodyLabel.text", "current.accessibilityValue", "mxScheduleTimeout:duration"):
            self.assertIn(token, batch)
        self.assertNotIn("alloc]", batch)
        self.assertIn("kind == MxIslandBannerKindDelete", batch)
        self.assertIn("current.kind == MxIslandBannerKindDelete", batch)
        self.assertIn("mxDeleteBatchWindow = 2.5", HOOKS)
        timeout = between(HOOKS, "- (void)mxScheduleTimeout:(NSTimeInterval)duration {", "- (void)mxDismissWithReason:")
        self.assertIn("banner.expiryGeneration == generation", timeout)
        dismiss = between(HOOKS, "- (void)mxDismissWithReason:(NSString *)reason {", "@end")
        self.assertIn("self.expiryGeneration++", dismiss)
        self.assertIn("[self.messageIds removeAllObjects]", dismiss)
        self.assertIn("mxActiveDeleteBanner = nil", dismiss)
        self.assertIn("[self cancelAnimations]", dismiss)
        self.assertIn("self.thumbnailGeneration++", dismiss)

    def test_tap_rechecks_account_and_version_before_presenting_scoped_journal(self):
        tap = between(HOOKS, "- (void)mxTapped:", "- (void)mxLayoutInWindow")
        for token in ("self.isPreview", "account <= 0", "account != [TLParser confirmedActiveAccountId]",
                      "self.accountStateVersion != [TLParser accountStateVersion]", "MxPresentJournalForChat(account, peer, title)"):
            self.assertIn(token, tap)
        self.assertLess(tap.index("account <= 0"), tap.index("MxPresentJournalForChat"))
        self.assertNotIn("MxOpenTelegramURL", tap)
        for reason in ("swipe", "tap", "timeout"):
            self.assertIn(f'mxDismissWithReason:@"{reason}"', HOOKS)
        renderer = (ROOT / "Sources/tgapi/UI/MxIslandBannerView.m").read_text(encoding="utf-8")
        self.assertNotIn("UIButton", renderer)
        self.assertIn("- (BOOL)accessibilityPerformEscape", renderer)
        self.assertIn("self.dismissHandler()", renderer)

    def test_live_and_deferred_events_carry_message_and_author_identity(self):
        deferred = between(PARSER, "private static func flushLaunchBanner()", "@discardableResult")
        live = between(PARSER, "let bName = bannerTitle", "if inserted {\n            let traceOutcome")
        for source in (deferred, live):
            for key in ('"id":', '"authorName":', '"chatTitle":', '"accountId":'):
                self.assertIn(key, source)
        self.assertIn("accountStateVersion() == bannerAccountVersion", live)
        switch = between(HOOKS, "- (void)mxAccountSwitched:", "- (void)mxAppBecameActive:")
        self.assertIn('mxCancelEventBanners(@"account_changed")', switch)
        cancel = between(HOOKS, "static void mxCancelEventBanners(NSString *reason) {", "static void mxTryStartupBanner")
        self.assertIn("[mxQueuedBanners removeAllObjects]", cancel)
        self.assertIn("[mxActiveDeleteBanner mxDismissWithReason:reason]", cancel)
        self.assertIn("self.pendingBannerAccountVersion != [TLParser accountStateVersion]", switch)

    def test_silent_rule_is_private_locked_scoped_and_does_not_change_saving(self):
        getter = between(POLICY, "BOOL MxProtectionIsChatSilent", "void MxProtectionSetChatSilent")
        setter = between(POLICY, "void MxProtectionSetChatSilent", "void MxProtectionRemovePeerRule")
        self.assertIn("accountId <= 0 || peerId == 0", getter)
        self.assertIn("sCachedAccounts[@(accountId)].silentPeers", getter)
        for token in ("MxProtectionPeerNamespaceKey(peerId)", "os_unfair_lock_lock", "os_unfair_lock_unlock", "mxPersistLocked()"):
            self.assertIn(token, setter)
        self.assertNotIn(".antiDelete =", setter)
        self.assertNotIn(".antiEdit =", setter)
        evaluate = between(POLICY, "static BOOL mxEvalRuleForFeature", "BOOL MxProtectionShouldProtectDelete")
        self.assertNotIn("silentPeers", evaluate)
        self.assertIn('@"silentPeers": r.silentPeers.allObjects ?: @[]', POLICY)
        schema = (ROOT / "Sources/tgapi/MxSettingsHelpers.m").read_text(encoding="utf-8")
        self.assertNotIn('@"silentPeers":', schema)
        show = between(HOOKS, "static BOOL mxBannerEventAllowed", "static void mxDrainBannerQueue(void) {")
        self.assertIn("MxProtectionIsChatSilent(account, peer)", show)
        self.assertIn("account != [TLParser confirmedActiveAccountId]", show)
        self.assertIn("[TLParser accountStateVersion]", show)
        self.assertNotIn("MxProtectionIsChatSilent", PARSER)

    def test_silent_chat_toggle_and_bilingual_bundle(self):
        change = between(UI, "- (void)silentBannerChanged:", "- (void)peerSwitchChanged:")
        self.assertIn("self.accountId != [TLParser confirmedActiveAccountId]", change)
        self.assertIn("self.draftAccountStateVersion != [TLParser accountStateVersion]", change)
        self.assertIn("MxProtectionSetChatSilent(self.accountId, self.editingPeer, sw.isOn)", change)
        self.assertIn('@"silentBanner": @(MxProtectionIsChatSilent(owner.accountId, peerId))', UI)
        for language in ("en", "ru"):
            bundle = (ROOT / f"Mx.bundle/{language}.lproj/Localizable.strings").read_text(encoding="utf-8")
            for key in ("CHAT_SILENT_BANNER_TITLE", "CHAT_SILENT_BANNER_SUBTITLE", "DELETE_BANNER_BATCH_BY",
                        "DELETE_BANNER_BATCH_IN", "DELETE_BANNER_OPEN_JOURNAL"):
                self.assertIn(f'"{key}" = ', bundle)
                self.assertIn(f'@"{key}":', (ROOT / "Sources/tgapi/UI/EmbeddedLangs.h").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
