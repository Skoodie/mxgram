"""New-since-baseline edits only; the IDs-only parser bridge has no live/history provenance."""
from collections import OrderedDict
import hashlib
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "Sources/tgapi/UI/MxEditBannerObserver.m").read_text(encoding="utf-8")
HEADER = (ROOT / "Sources/tgapi/UI/MxEditBannerObserver.h").read_text(encoding="utf-8")


def row(owner=1, peer=10, message=7, ts=1, old="A", new="B"):
    return dict(accountId=owner, peer=peer, id=message, ts=ts, oldText=old, newText=new)


class ObserverModel:
    """Small fixture model tied to production owner, baseline and digest source contracts."""
    def __init__(self):
        self.seen = {}

    def discover(self, accounts, rows, ids, baseline=False, visible=1, show=True):
        self.seen = {owner: seen for owner, seen in self.seen.items() if owner in accounts}
        emitted = []
        for owner in accounts:
            seed = baseline or owner not in self.seen
            seen = OrderedDict() if baseline else self.seen.get(owner, OrderedDict())
            self.seen[owner] = seen
            for entry in reversed(rows.get(owner, [])[:200]):
                if entry.get("accountId") != owner or not entry.get("peer") or not entry.get("id"):
                    continue
                fields = [entry.get(key) for key in ("accountId", "peer", "id", "ts", "oldText", "newText")]
                fingerprint = hashlib.sha256(json.dumps(fields).encode()).digest()
                if fingerprint in seen:
                    continue
                seen[fingerprint] = None
                while len(seen) > 200:
                    seen.popitem(last=False)
                if not seed and entry["id"] in ids and owner == visible and show:
                    emitted.append(entry)
        return emitted


class EditObserverBehaviorTests(unittest.TestCase):
    def test_initial_and_new_account_baselines_suppress_history(self):
        observer = ObserverModel()
        self.assertEqual(observer.discover([1], {1: [row()]}, {7}), [])
        rows = {1: [row(ts=2, old="B", new="C"), row()], 2: [row(owner=2)]}
        emitted = observer.discover([1, 2], rows, {7})
        self.assertEqual([(r["accountId"], r["ts"]) for r in emitted], [(1, 2)])
        self.assertEqual(observer.discover([1, 2], rows, {7}, baseline=True), [])

    def test_explicit_row_owner_never_inherits_visible_account(self):
        observer = ObserverModel()
        observer.discover([1, 2], {}, set(), baseline=True)
        rows = {1: [row(owner=2)], 2: [row(owner=2, peer=20)]}
        self.assertEqual(observer.discover([1, 2], rows, {7}, visible=1), [])
        # A suppressed other-account event was marked and cannot replay after a switch.
        self.assertEqual(observer.discover([1, 2], rows, {7}, visible=2), [])
        rows[2].insert(0, row(owner=2, peer=20, ts=2, old="B", new="C"))
        self.assertEqual(len(observer.discover([1, 2], rows, {7}, visible=2)), 1)

    def test_aba_and_duplicate_wakeups_have_different_outcomes(self):
        observer = ObserverModel()
        observer.discover([1], {}, set(), baseline=True)
        first, second = row(ts=1), row(ts=2, old="B", new="A")
        rows = {1: [second, first]}
        self.assertEqual([r["newText"] for r in observer.discover([1], rows, {7})], ["B", "A"])
        self.assertEqual(observer.discover([1], rows, {7}), [])

    def test_background_disabled_and_other_ids_are_marked_before_suppression(self):
        for arguments in (dict(show=False), dict(ids={99})):
            observer = ObserverModel()
            observer.discover([1], {}, set(), baseline=True)
            options = dict(ids={7})
            options.update(arguments)
            self.assertEqual(observer.discover([1], {1: [row()]}, **options), [])
            self.assertEqual(observer.discover([1], {1: [row()]}, {7}), [])

    def test_fingerprints_are_bounded_and_removed_accounts_drop_state(self):
        observer = ObserverModel()
        observer.discover([1], {}, set(), baseline=True)
        for timestamp in range(1, 451):
            observer.discover([1], {1: [row(ts=timestamp)]}, {7})
        self.assertEqual(len(observer.seen[1]), 200)
        observer.discover([], {}, set())
        self.assertEqual(observer.seen, {})


class EditObserverSourceTests(unittest.TestCase):
    def test_account_discovery_and_fingerprint_use_explicit_scoped_rows(self):
        self.assertIn("MxProtectionKnownAccountIds()", SOURCE)
        self.assertIn("editedMessagesLogForAccountId:owner.longLongValue", SOURCE)
        self.assertIn('[row[@"accountId"] longLongValue] != owner', SOURCE)
        self.assertIn("mxEditIsInteger", SOURCE)
        for key in ("accountId", "peer", "id", "ts", "oldText", "newText"):
            self.assertIn(f'row[@"{key}"]', SOURCE.split("static NSData *mxEditRowFingerprint", 1)[1].split("static BOOL", 1)[0])
        self.assertIn("CC_SHA256", SOURCE)
        self.assertIn("mxEditFingerprintLimit = 200", SOURCE)
        self.assertNotIn("allEditedMessagesLog", SOURCE)
        self.assertNotIn("getCurrentUserId", SOURCE)
        discovery = SOURCE.split("- (NSArray<NSDictionary *> *)mxDiscoverForOwners:", 1)[1].split("- (void)resetBaseline", 1)[0]
        self.assertNotIn("confirmedActiveAccountId", discovery)
        self.assertLess(discovery.index("[seen addObject:fingerprint]"), discovery.index("[messageIds containsObject:"))

    def test_late_ui_commit_revalidates_account_generation_policy_and_setting(self):
        edited = SOURCE.split("- (void)mxEdited:", 1)[1].split("// Provenance limitation:", 1)[0]
        for token in ("dispatch_async(self.workQueue", "dispatch_async(dispatch_get_main_queue()",
                      "generation != self.generation", "stateVersion != [TLParser accountStateVersion]",
                      "visibleOwner != [TLParser confirmedActiveAccountId]", "owner != visibleOwner",
                      "MxProtectionShouldProtectEdit(owner, peer)", "MxProtectionIsChatSilent(owner, peer)",
                      "!self.foreground || !self.enabled", "UIApplicationStateActive"):
            self.assertIn(token, edited)
        self.assertLess(edited.index("owner != visibleOwner"), edited.index("self.handler(info)"))
        self.assertIn("boolForKey:kEditBanner", SOURCE)
        self.assertIn("resetBaseline", HEADER)
        self.assertIn("invalidate", HEADER)

    def test_lifecycle_baselines_cancel_stale_work_without_polling_or_message_logging(self):
        for name in ("MxAccountDidChange", "MxProtectionPolicyDidChange", "UIApplicationDidBecomeActiveNotification",
                     "UIApplicationWillResignActiveNotification", "NSUserDefaultsDidChangeNotification"):
            self.assertIn(name, SOURCE)
        self.assertIn("self.generation++", SOURCE)
        self.assertIn("self.handler = nil", SOURCE)
        self.assertIn("removeObserver:self", SOURCE)
        self.assertIn("DISPATCH_QUEUE_SERIAL", SOURCE)
        self.assertIn("[self resetBaseline]", SOURCE)
        for forbidden in ("NSTimer", "dispatch_after", "CADisplayLink", "NSLog", "MX_LOG", "setObject:forKey:"):
            self.assertNotIn(forbidden, SOURCE)

    def test_existing_bridge_cannot_promise_live_instead_of_historical_discovery(self):
        self.assertIn("Provenance limitation", SOURCE)
        self.assertIn("new-since-baseline persisted edits", SOURCE)
        self.assertIn("including a newer historical", SOURCE)
        self.assertNotIn("liveEvent", SOURCE)


if __name__ == "__main__":
    unittest.main()
