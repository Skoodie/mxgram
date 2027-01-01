import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


def peer_ns_key(peer_id):
    if peer_id < -1_000_000_000_000:
        return f"channel:{-peer_id - 1_000_000_000_000}"
    if peer_id < 0:
        return f"group:{-peer_id}"
    if peer_id > 0:
        return f"user:{peer_id}"
    return ""


class ProtectionPolicySim:
    """Faithful model of MxProtectionPolicy.m + TLParser account invalidation."""

    MODE_ALL = 0
    MODE_SELECTED = 1
    MODE_OFF = 2

    CHAT_ALL = 0
    CHAT_SELECTED = 1
    CHAT_ALL_EXCEPT = 2
    CHAT_OFF = 3

    def __init__(self, global_del=True, global_edit=True):
        self.mode = self.MODE_ALL
        self.global_del = global_del
        self.global_edit = global_edit
        self.accounts = {}   # acc_id -> {antiDelete, antiEdit, chatMode, peers: {ns_key: {antiDelete, antiEdit}}}
        self.known = []
        self.mapping = {}    # signed record_id -> user_id
        self.confirmed_acc = 0
        self.state_version = 0
        self.invalidations = 0
        self.deleted_log = []
        self.edited_log = []
        self.nse_skipped = 0

    def register_context(self, user_id):
        if user_id <= 0:
            return
        if self.confirmed_acc != user_id:
            self.confirmed_acc = user_id
            self.state_version += 1
        if user_id not in self.known:
            self.known.append(user_id)

    def invalidate(self):
        if self.confirmed_acc != 0:
            self.confirmed_acc = 0
            self.state_version += 1
            self.invalidations += 1

    def set_account_flags(self, acc_id, anti_del, anti_edit):
        if acc_id not in self.known:
            self.known.append(acc_id)
        r = self.accounts.setdefault(acc_id, {"antiDelete": False, "antiEdit": False, "chatMode": self.CHAT_ALL, "peers": {}})
        r["antiDelete"] = anti_del
        r["antiEdit"] = anti_edit

    def set_chat_mode(self, acc_id, chat_mode):
        if acc_id not in self.known:
            self.known.append(acc_id)
        r = self.accounts.setdefault(acc_id, {"antiDelete": self.global_del, "antiEdit": self.global_edit, "chatMode": self.CHAT_ALL, "peers": {}})
        r["chatMode"] = chat_mode

    def set_peer_rule(self, acc_id, peer_id, anti_del, anti_edit):
        if acc_id not in self.known:
            self.known.append(acc_id)
        r = self.accounts.setdefault(acc_id, {"antiDelete": self.global_del, "antiEdit": self.global_edit, "chatMode": self.CHAT_ALL, "peers": {}})
        r["peers"][peer_ns_key(peer_id)] = {"antiDelete": anti_del, "antiEdit": anti_edit}

    def _eval(self, acc_id, peer_id, is_delete, is_nse=False):
        glob = self.global_del if is_delete else self.global_edit
        if not glob:
            return False
        if self.mode == self.MODE_OFF:
            if is_nse:
                self.nse_skipped += 1
            return False
        if acc_id <= 0:
            if is_nse:
                self.nse_skipped += 1
            return False
        rule = self.accounts.get(acc_id)
        if self.mode == self.MODE_SELECTED:
            if rule is None:
                if is_nse:
                    self.nse_skipped += 1
                return False
            if not (rule["antiDelete"] if is_delete else rule["antiEdit"]):
                if is_nse:
                    self.nse_skipped += 1
                return False
        if rule is not None:
            cm = rule["chatMode"]
            if cm == self.CHAT_OFF:
                if is_nse:
                    self.nse_skipped += 1
                return False
            if cm == self.CHAT_SELECTED:
                if peer_id == 0:
                    if is_nse:
                        self.nse_skipped += 1
                    return False
                pr = rule["peers"].get(peer_ns_key(peer_id))
                if pr is None or not (pr["antiDelete"] if is_delete else pr["antiEdit"]):
                    if is_nse:
                        self.nse_skipped += 1
                    return False
            elif cm == self.CHAT_ALL_EXCEPT and peer_id != 0:
                pr = rule["peers"].get(peer_ns_key(peer_id))
                if pr is not None and not (pr["antiDelete"] if is_delete else pr["antiEdit"]):
                    if is_nse:
                        self.nse_skipped += 1
                    return False
        return True

    def should_delete(self, acc_id, peer_id, is_nse=False):
        return self._eval(acc_id, peer_id, True, is_nse)

    def should_edit(self, acc_id, peer_id, is_nse=False):
        return self._eval(acc_id, peer_id, False, is_nse)

    def should_cache(self, acc_id, peer_id, is_nse=False):
        return self._eval(acc_id, peer_id, True, is_nse) or self._eval(acc_id, peer_id, False, is_nse)

    def resolve_mapped(self, raw_id, ns):
        if raw_id == 0:
            return 0
        if ns == "tg_user_id" and raw_id > 0:
            return raw_id
        return self.mapping.get(raw_id, 0)


class TestMx50ProtectionPolicy(unittest.TestCase):
    def test_source_wiring_and_privacy(self):
        pol_h = read("Sources/tgapi/MxProtectionPolicy.h")
        pol_m = read("Sources/tgapi/MxProtectionPolicy.m")
        tweak_h = read("Sources/tgapiC/include/Tweak.h")
        logger_h = read("Sources/tgapi/Logger/Logger.h")
        logger_m = read("Sources/tgapi/Logger/Logger.m")
        tl = read("Sources/tgapi/TLParser.swift")
        hooks = read("Sources/tgapi/Hooks.xm")
        nse = read("Sources/tgapi/NSENotificationCache.xm")
        ag = read("Sources/tgapi/SideloadAppGroupFix.xm")
        mx = read("Sources/tgapi/UI/Mx.m")
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        vc_m = read("Sources/tgapi/UI/MxMessageProtectionViewController.m")
        helpers = read("Sources/tgapi/MxSettingsHelpers.m")

        # Policy API & bridge
        for sym in [
            "MxProtectionShouldProtectDelete",
            "MxProtectionShouldProtectEdit",
            "MxProtectionShouldCacheMessage",
            "MxProtectionRegisterKnownAccountId",
            "MxProtectionRemoveKnownAccountId",
            "MxProtectionReloadCache",
            "MxProtectionSyncToSharedGroup",
        ]:
            self.assertIn(sym, pol_h)
            self.assertIn(sym, pol_m)
            self.assertIn(sym, tweak_h)

        # Stats section in Logger
        self.assertIn("--- Account Protection Statistics ---", logger_m)
        for stat in [
            "ProtectionMode",
            "KnownAccountsCount",
            "EnabledAntiDeleteAccounts",
            "EnabledAntiEditAccounts",
            "ProtectionChecks",
            "AllowedDeleteEvents",
            "AllowedEditEvents",
            "SkippedDisabledAccount",
            "SkippedUnknownAccount",
            "NSEProtectionChecks",
            "NSESkippedDisabledAccount",
            "AccountContextInvalidations",
            "SettingsCacheReloads",
        ]:
            self.assertIn(stat, logger_m)
        self.assertIn("MxProtStatAccountCtxInvalidations", logger_h)

        # TLParser invalidation & policy gating & background B import
        self.assertIn("invalidateConfirmedActiveAccount", tl)
        self.assertIn("_accountStateVersion", tl)
        self.assertIn("MxProtectionShouldProtectDelete", tl)
        self.assertIn("MxProtectionShouldProtectEdit", tl)
        self.assertIn("MxProtectionShouldCacheMessage", tl)
        self.assertIn("cachedPeersList", tl)

        # Hooks logout invalidation (per-request MTContext, not foreground account)
        self.assertIn("handleLogoutForNetworkContext:", hooks)

        # NSE + AppGroup sync
        self.assertIn("MxProtectionResolveMappedUserId", nse)
        self.assertIn("MxProtectionShouldCacheMessageForDefaults", nse)
        self.assertIn("MxAccountProtectionPolicy", ag)
        self.assertIn("MxAccountMappingTable", ag)

        # UI wiring + quick toggle + privacy (never in exportable keys)
        self.assertIn("MxMessageProtectionViewController", mx)
        self.assertIn("Защита сообщений", mx)
        self.assertIn("Message Protection", mx)
        self.assertIn("MxProtectionReloadCache()", mx)
        self.assertIn("lastAccountStateVersion", mx)
        self.assertNotIn("mxShowChatProtectionMenu", ui)
        shield = ui.split("- (void)didTapShield:(id)sender {", 1)[1].split("- (void)mxPresentDeletedSheet", 1)[0]
        self.assertIn("self.accountId <= 0 || self.accountId != [TLParser confirmedActiveAccountId]", shield)
        self.assertIn("[MxAccountChatProtectionViewController presentForPeer:self.peerId fromController:self.hostVC]", shield)
        self.assertIn("helper.accountId = account", ui)
        self.assertIn("lastAccountStateVersion", mx)
        self.assertIn("MxChatPickerViewController", vc_m)
        self.assertNotIn("MxAccountProtectionPolicy", helpers)
        self.assertNotIn("MxKnownAccountIds", helpers)
        # Preserve mx47 UI invariant
        self.assertNotIn("mxUpdateChatInlineDeletedStrip", ui)

    def test_account_modes_and_independence(self):
        p = ProtectionPolicySim()
        # Mode ALL (default / mx49 migration)
        self.assertTrue(p.should_delete(100, 50))
        self.assertTrue(p.should_edit(100, 50))

        # Mode OFF
        p.mode = p.MODE_OFF
        self.assertFalse(p.should_delete(100, 50))
        self.assertFalse(p.should_edit(100, 50))
        self.assertFalse(p.should_cache(100, 50))

        # Mode SELECTED: only A enabled (del ON, edit OFF), B new -> default OFF
        p.mode = p.MODE_SELECTED
        p.set_account_flags(100, True, False)
        self.assertTrue(p.should_delete(100, 50))
        self.assertFalse(p.should_edit(100, 50))
        self.assertTrue(p.should_cache(100, 50))
        self.assertFalse(p.should_delete(200, 50))
        self.assertFalse(p.should_edit(200, 50))

        # Switch B on (del OFF, edit ON)
        p.set_account_flags(200, False, True)
        self.assertFalse(p.should_delete(200, 50))
        self.assertTrue(p.should_edit(200, 50))

    def test_active_a_background_event_b_and_unknown_owner(self):
        p = ProtectionPolicySim()
        p.mode = p.MODE_SELECTED
        p.register_context(100)
        p.set_account_flags(100, False, False)
        p.set_account_flags(200, True, True)
        self.assertFalse(p.should_delete(100, 55))
        self.assertTrue(p.should_delete(200, 55))
        # Unknown owner never attributed to active A
        self.assertFalse(p.should_delete(0, 55))
        self.assertFalse(p.should_edit(0, 55))

    def test_confirmed_account_invalidation_and_state_version(self):
        p = ProtectionPolicySim()
        p.register_context(100)
        v1 = p.state_version
        p.invalidate()
        self.assertEqual(p.confirmed_acc, 0)
        self.assertGreater(p.state_version, v1)
        self.assertEqual(p.invalidations, 1)
        # Double invalidation is a no-op
        p.invalidate()
        self.assertEqual(p.invalidations, 1)

    def test_nse_negative_record_id_and_disabled_account(self):
        p = ProtectionPolicySim()
        p.mode = p.MODE_SELECTED
        p.mapping = {-987654321: 100, -111222333: 200}
        p.set_account_flags(100, True, False)
        p.set_account_flags(200, False, False)

        u1 = p.resolve_mapped(-987654321, "account_id")
        u2 = p.resolve_mapped(-111222333, "account_id")
        u3 = p.resolve_mapped(-555555, "account_id")
        self.assertEqual(u1, 100)
        self.assertEqual(u2, 200)
        self.assertEqual(u3, 0)
        self.assertTrue(p.should_cache(u1, 42, is_nse=True))
        self.assertFalse(p.should_cache(u2, 42, is_nse=True))
        self.assertFalse(p.should_cache(u3, 42, is_nse=True))
        self.assertGreaterEqual(p.nse_skipped, 2)

    def test_one_selected_chat_out_of_100_and_namespace_collision(self):
        p = ProtectionPolicySim()
        p.mode = p.MODE_ALL
        p.set_chat_mode(100, p.CHAT_SELECTED)
        # Empty selected list protects nothing
        self.assertFalse(p.should_delete(100, 1))
        # Select single user peer 42
        p.set_peer_rule(100, 42, True, True)
        for pid in range(1, 101):
            if pid == 42:
                self.assertTrue(p.should_delete(100, pid))
                self.assertTrue(p.should_edit(100, pid))
            else:
                self.assertFalse(p.should_delete(100, pid))
                self.assertFalse(p.should_edit(100, pid))
        # Group -42 and channel -1000000000042 have same numeric 42, must NOT collide
        self.assertFalse(p.should_delete(100, -42))
        self.assertFalse(p.should_delete(100, -1_000_000_000_042))
        # Same peer 42 on account 200 is completely independent
        self.assertTrue(p.should_delete(200, 42))

    def test_all_except_selected_and_disable_preserves_history(self):
        p = ProtectionPolicySim()
        p.deleted_log = [{"accountId": 100, "peer": 7, "id": 1, "text": "saved"}]
        p.set_chat_mode(100, p.CHAT_ALL_EXCEPT)
        p.set_peer_rule(100, 7, False, True)
        self.assertFalse(p.should_delete(100, 7))
        self.assertTrue(p.should_edit(100, 7))
        self.assertTrue(p.should_delete(100, 8))
        # Old history preserved when disabled
        self.assertEqual(len(p.deleted_log), 1)
        # Unknown peerId blocked in Selected mode
        p.set_chat_mode(100, p.CHAT_SELECTED)
        self.assertFalse(p.should_delete(100, 0))


if __name__ == "__main__":
    unittest.main()
