"""Focused host source contracts for MNU-02/MNU-03.

These checks exercise ownership/ordering invariants; UIKit and Swift execution
still require a native build and account-switch checks on an iPhone.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1] / "Sources/tgapi"
PARSER = (ROOT / "TLParser.swift").read_text(encoding="utf-8")
HEADER = (ROOT / "Headers.h").read_text(encoding="utf-8")
PROFILE = (ROOT / "UI/MxProfileTrackingViewController.m").read_text(encoding="utf-8")
PROTECTION = (ROOT / "UI/MxMessageProtectionViewController.m").read_text(encoding="utf-8")


def between(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class AccountPickerRegressions(unittest.TestCase):
    def test_established_profile_map_never_falls_back_to_global_gate(self):
        getter = between(PARSER, "@objc static func profileTrackingMode(forAccountId", "@objc static func setProfileTrackingMode")
        self.assertIn('map["\\(accountId)"]', getter)
        self.assertIn("else { return 3 }", getter)
        self.assertNotIn('"MxProfileChangesLog"', getter)
        self.assertIn("profileSettingsLock.lock()", getter)
        self.assertIn("defer { profileSettingsLock.unlock() }", getter)

    def test_legacy_migration_has_one_confirmed_owner_and_a_persisted_checkpoint(self):
        migration = between(PARSER, "private static func profileModeMapLocked", "private static func updateProfileTrackingGateLocked")
        checkpoint = "if defaults.object(forKey: kProfileModeByAccountKey) != nil"
        self.assertLess(migration.index(checkpoint), migration.index('"MxProfileChangesLog"'))
        self.assertIn("let owner = confirmedActiveAccountId()", migration)
        self.assertIn("guard owner > 0 else { return [:] }", migration)
        self.assertIn('map["\\(owner)"] = NSNumber(value: legacy)', migration)
        self.assertIn("defaults.set(map, forKey: kProfileModeByAccountKey)", migration)
        self.assertNotIn("knownAccount", migration)
        self.assertNotIn("for account", migration)

    def test_compatibility_gate_is_derived_for_on_and_off_and_can_be_reconciled(self):
        derive = between(PARSER, "private static func updateProfileTrackingGateLocked", "/// Per-account profile tracking mode:")
        self.assertIn("map.values.contains { (0...2).contains($0.intValue) }", derive)
        self.assertIn('defaults.set(enabled, forKey: "MxProfileChangesLog")', derive)
        setter = between(PARSER, "@objc static func setProfileTrackingMode", "@objc static func reconcileProfileTrackingSettings")
        self.assertIn("updateProfileTrackingGateLocked(map, defaults: defaults)", setter)
        self.assertNotIn("if mode != 3", setter)
        self.assertLess(setter.index("profileSettingsLock.unlock()"), setter.index("DispatchQueue.main.async"))
        self.assertIn("+ (void)reconcileProfileTrackingSettings;", HEADER)

    def test_explicit_peer_sources_have_no_active_account_fallback(self):
        info = between(PARSER, "@objc static func cachedPeerInfo(forId id: NSNumber, accountId:", "@objc static func cachedPeersList()")
        peers = between(PARSER, "@objc static func cachedPeersList(forAccountId accountId:", "/// Finds account.peerId inside")
        for source in (info, peers):
            self.assertNotIn("currentAccountId()", source)
            self.assertNotIn("confirmedActiveAccountId()", source)
            self.assertIn("guard accountId > 0", source)
        self.assertIn('"\\(accountId):\\(id.int64Value)"', info)
        self.assertIn('let prefix = "\\(accountId):"', peers)
        self.assertIn("key.hasPrefix(prefix)", peers)
        self.assertIn("cachedPeersListForAccountId:(int64_t)accountId", HEADER)
        self.assertIn("cachedPeerInfoForId:(NSNumber *)peerId accountId:(int64_t)accountId", HEADER)

    def test_both_pickers_use_configured_owner_and_discard_account_switch_state(self):
        for source, callback, all_rows, filtered in (
            (PROFILE, "onPickUser", "allUsers", "filteredUsers"),
            (PROTECTION, "onPickPeer", "allPeers", "filteredPeers"),
        ):
            picker = source.split("@implementation ", 1)[1].split("@end", 1)[0]
            self.assertIn("[TLParser cachedPeersListForAccountId:self.accountId]", picker)
            self.assertNotIn("[TLParser cachedPeersList]", picker)
            self.assertIn('name:@"MxAccountDidChange"', picker)
            invalidation = between(picker, "- (void)mxAccountDidChange:", "- (void)mxCancel")
            for action in (f"self.{callback} = nil", f"self.{all_rows} = @[]", f"self.{filtered} = @[]", 'self.searchController.searchBar.text = @""'):
                self.assertIn(action, invalidation)
            self.assertIn("dismissViewControllerAnimated:NO", invalidation)
            selection = picker.split("didSelectRowAtIndexPath:", 1)[1]
            self.assertIn("self.accountInvalidated", selection)
            self.assertIn("self.accountStateVersion != [TLParser accountStateVersion]", selection)
            self.assertIn("removeObserver:self", picker)

    def test_picker_callbacks_and_draft_cannot_commit_after_identity_replacement(self):
        self.assertIn("owner.activeAccountId != acc", PROFILE)
        self.assertIn("version != [TLParser accountStateVersion]", PROFILE)
        self.assertIn("owner.accountId != source.accountId", PROTECTION)
        self.assertIn("source.accountInvalidated", PROTECTION)
        self.assertIn("detail.draftAccountStateVersion = source.accountStateVersion", PROTECTION)
        save = between(PROTECTION, "- (void)saveDraftRule", "- (void)peerSwitchChanged")
        self.assertLess(save.index("self.draftAccountStateVersion != [TLParser accountStateVersion]"), save.index("MxProtectionSetPeerRule"))

    def test_metadata_lookups_in_account_screens_always_pass_owner(self):
        for source in (PROFILE, PROTECTION):
            calls = re.findall(r"\[TLParser cachedPeerInfoForId:[^\n]+", source)
            self.assertTrue(calls)
            self.assertTrue(all("accountId:" in call for call in calls))
        self.assertIn("cachedAvatarForId:peer accountId:self.accountId", PROTECTION)


if __name__ == "__main__":
    unittest.main()
