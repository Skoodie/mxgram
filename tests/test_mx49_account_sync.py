import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class AccountStateSim:
    """Models TLParser confirmed active account + scoped logs + open UI views."""

    def __init__(self):
        self.confirmed_account = 0
        self.saved_user_id = 0
        self.deleted_log = []
        self.edited_log = []
        self.profile_changes = []
        self.events = []
        self.open_log_vc = None
        self.open_sheet_vc = None

    def register_account_context(self, user_id):
        if user_id <= 0:
            return
        prev = self.confirmed_account
        if prev != user_id:
            self.confirmed_account = user_id
            self.saved_user_id = user_id
            self.events.append("Active account confirmed")
            if prev > 0:
                self.events.append("Account switch detected")
                self.events.append("Log cache invalidated")
            self._post_account_did_change(user_id)

    def note_own_user_from_wire(self, user_id):
        if self.confirmed_account > 0:
            if user_id != self.confirmed_account:
                self.events.append("Stale account rejected")
                self.events.append("Cross-account entry blocked")
            return
        if self.saved_user_id == 0:
            self.saved_user_id = user_id
        elif user_id != self.saved_user_id:
            self.events.append("Stale account rejected")

    def deleted_for_account(self, acc_id):
        if acc_id <= 0:
            return []
        scoped = [e for e in self.deleted_log if e.get("accountId", 0) == acc_id]
        if len(scoped) < len(self.deleted_log):
            self.events.append("Cross-account entry blocked")
        return scoped

    def edited_for_account(self, acc_id):
        if acc_id <= 0:
            return []
        scoped = [e for e in self.edited_log if e.get("accountId", 0) == acc_id]
        if len(scoped) < len(self.edited_log):
            self.events.append("Cross-account entry blocked")
        return scoped

    def profiles_for_account(self, acc_id):
        if acc_id <= 0:
            return []
        return [e for e in self.profile_changes if e.get("accountId", 0) == acc_id]

    def clear_deleted(self, expected_acc):
        if expected_acc <= 0 or self.confirmed_account <= 0 or self.confirmed_account != expected_acc:
            return False
        self.deleted_log = [e for e in self.deleted_log if e.get("accountId", 0) != expected_acc]
        return True

    def clear_edited(self, expected_acc):
        if expected_acc <= 0 or self.confirmed_account <= 0 or self.confirmed_account != expected_acc:
            return False
        self.edited_log = [e for e in self.edited_log if e.get("accountId", 0) != expected_acc]
        return True

    def open_log(self):
        acc = self.confirmed_account
        self.open_log_vc = {
            "scoped_account": acc,
            "search": "",
            "deleted": self.deleted_for_account(acc),
            "edited": self.edited_for_account(acc),
            "profiles": self.profiles_for_account(acc),
        }

    def open_sheet(self, peer_id):
        acc = self.confirmed_account
        self.open_sheet_vc = {
            "account": acc,
            "peer": peer_id,
            "entries": [e for e in self.deleted_for_account(acc) if e.get("peer") == peer_id],
        }

    def _post_account_did_change(self, new_acc):
        if self.open_log_vc is not None:
            # Invalidate immediately before reloading.
            self.open_log_vc["deleted"] = []
            self.open_log_vc["edited"] = []
            self.open_log_vc["profiles"] = []
            self.open_log_vc["search"] = ""
            self.open_log_vc["scoped_account"] = new_acc
            self.open_log_vc["deleted"] = self.deleted_for_account(new_acc)
            self.open_log_vc["edited"] = self.edited_for_account(new_acc)
            self.open_log_vc["profiles"] = self.profiles_for_account(new_acc)
            self.events.append("Account UI refreshed")
        if self.open_sheet_vc is not None:
            self.open_sheet_vc["entries"] = []
            if self.open_sheet_vc["account"] == new_acc:
                self.open_sheet_vc["entries"] = [
                    e for e in self.deleted_for_account(new_acc)
                    if e.get("peer") == self.open_sheet_vc["peer"]
                ]
            self.events.append("Account UI refreshed")


class TestMx49AccountSync(unittest.TestCase):
    def test_source_wiring_observers_and_dealloc(self):
        tl = read("Sources/tgapi/TLParser.swift")
        hdr = read("Sources/tgapi/Headers.h")
        mx = read("Sources/tgapi/UI/Mx.m")
        ui = read("Sources/tgapi/UI/UIHooks.xm")

        # TLParser authority + scoped profile changes + anonymized events
        self.assertIn("confirmedActiveAccountId", tl)
        self.assertIn("setConfirmedActiveAccountId", tl)
        self.assertIn("accountStateLock", tl)
        self.assertIn("Active account confirmed", tl)
        self.assertIn("Account switch detected", tl)
        self.assertIn("Log cache invalidated", tl)
        self.assertIn("Stale account rejected", tl)
        self.assertIn("Cross-account entry blocked", tl)
        self.assertIn("func profileChanges(forAccountId accountId: Int64)", tl)
        self.assertIn("func clearProfileChanges(forAccountId accountId: Int64)", tl)

        # Headers
        self.assertIn("+ (int64_t)confirmedActiveAccountId;", hdr)
        self.assertIn("+ (NSArray<NSDictionary *> *)profileChangesForAccountId:(int64_t)accountId;", hdr)
        self.assertIn("+ (void)clearProfileChangesForAccountId:(int64_t)accountId;", hdr)

        # Mx.m observers & cleanup
        self.assertGreaterEqual(mx.count('name:@"MxAccountDidChange"'), 2)
        self.assertGreaterEqual(mx.count("- (void)dealloc"), 2)
        self.assertIn("accountReloadHandler", mx)
        self.assertIn("expectedAccountId", mx)
        self.assertIn("Account UI refreshed", mx)
        self.assertIn("Log cache invalidated", mx)
        self.assertNotIn('integerForKey:@"MxLastKnownUserId"', mx)

        # UIHooks.xm observers & cleanup & mx47 pill preservation
        self.assertGreaterEqual(ui.count('MxAccountDidChange'), 2)
        self.assertIn("mxAccountChangeObs", ui)
        self.assertIn("mxUpdateChatDeletedPill", ui)
        self.assertIn("kShowDeletedPill", ui)
        self.assertIn("Chat history available via pill", ui)
        self.assertNotIn("postbox_closed_swift_enum", ui)
        self.assertNotIn("mxUpdateChatInlineDeletedStrip", ui)
        self.assertNotIn("kMxChatInlineDeletedStripTag", ui)
        self.assertNotIn("kShowDeletedInChat", ui)

    def test_a_b_a_switching_and_open_log_refresh(self):
        sim = AccountStateSim()
        sim.deleted_log = [
            {"accountId": 100, "peer": 500, "id": 1, "text": "A-msg"},
            {"accountId": 200, "peer": 500, "id": 1, "text": "B-msg"},
        ]
        sim.edited_log = [
            {"accountId": 100, "peer": 500, "id": 2, "oldText": "a1", "newText": "a2"},
            {"accountId": 200, "peer": 500, "id": 2, "oldText": "b1", "newText": "b2"},
        ]
        sim.profile_changes = [
            {"accountId": 100, "id": 500, "detail": "nameA"},
            {"accountId": 200, "id": 500, "detail": "nameB"},
        ]

        sim.register_account_context(100)
        sim.open_log()
        sim.open_log_vc["search"] = "A-msg"
        self.assertEqual([e["text"] for e in sim.open_log_vc["deleted"]], ["A-msg"])
        self.assertEqual([e["oldText"] for e in sim.open_log_vc["edited"]], ["a1"])
        self.assertEqual([e["detail"] for e in sim.open_log_vc["profiles"]], ["nameA"])

        # Switch A -> B: search cleared, only B visible
        sim.register_account_context(200)
        self.assertEqual(sim.open_log_vc["search"], "")
        self.assertEqual([e["text"] for e in sim.open_log_vc["deleted"]], ["B-msg"])
        self.assertEqual([e["oldText"] for e in sim.open_log_vc["edited"]], ["b1"])
        self.assertEqual([e["detail"] for e in sim.open_log_vc["profiles"]], ["nameB"])

        # Switch B -> A: only A visible
        sim.register_account_context(100)
        self.assertEqual([e["text"] for e in sim.open_log_vc["deleted"]], ["A-msg"])
        self.assertIn("Account switch detected", sim.events)
        self.assertIn("Log cache invalidated", sim.events)
        self.assertIn("Account UI refreshed", sim.events)

    def test_rapid_switching(self):
        sim = AccountStateSim()
        sim.deleted_log = [
            {"accountId": 1, "peer": 10, "id": 1, "text": "u1"},
            {"accountId": 2, "peer": 10, "id": 1, "text": "u2"},
            {"accountId": 3, "peer": 10, "id": 1, "text": "u3"},
        ]
        sim.register_account_context(1)
        sim.open_log()
        for acc in [2, 3, 1, 3, 2, 1, 2]:
            sim.register_account_context(acc)
            self.assertEqual([e["text"] for e in sim.open_log_vc["deleted"]], [f"u{acc}"])

    def test_background_response_does_not_overwrite_active_account(self):
        sim = AccountStateSim()
        sim.register_account_context(100)
        sim.note_own_user_from_wire(200)
        self.assertEqual(sim.confirmed_account, 100)
        self.assertEqual(sim.saved_user_id, 100)
        self.assertIn("Stale account rejected", sim.events)
        self.assertIn("Cross-account entry blocked", sim.events)

    def test_clear_b_preserves_a_and_mid_confirm_switch_cancels(self):
        sim = AccountStateSim()
        sim.deleted_log = [
            {"accountId": 100, "peer": 500, "id": 1, "text": "A-msg"},
            {"accountId": 200, "peer": 500, "id": 1, "text": "B-msg"},
        ]
        sim.register_account_context(200)
        self.assertTrue(sim.clear_deleted(200))
        self.assertEqual([e["text"] for e in sim.deleted_for_account(100)], ["A-msg"])
        self.assertEqual(sim.deleted_for_account(200), [])

        # User opens clear confirmation on B (200), app switches to A (100) before tap
        sim.register_account_context(100)
        self.assertFalse(sim.clear_deleted(200))
        self.assertEqual([e["text"] for e in sim.deleted_for_account(100)], ["A-msg"])

    def test_cold_start_unknown_account_stays_empty(self):
        sim = AccountStateSim()
        sim.deleted_log = [{"accountId": 100, "peer": 500, "id": 1, "text": "A-msg"}]
        sim.edited_log = [{"accountId": 100, "peer": 500, "id": 2, "oldText": "x", "newText": "y"}]
        sim.open_log()
        self.assertEqual(sim.open_log_vc["deleted"], [])
        self.assertEqual(sim.open_log_vc["edited"], [])
        self.assertFalse(sim.clear_deleted(100))

    def test_open_chat_sheet_empties_on_account_switch(self):
        sim = AccountStateSim()
        sim.deleted_log = [
            {"accountId": 100, "peer": 777, "id": 5, "text": "A-secret"},
            {"accountId": 200, "peer": 777, "id": 5, "text": "B-secret"},
        ]
        sim.register_account_context(100)
        sim.open_sheet(777)
        self.assertEqual([e["text"] for e in sim.open_sheet_vc["entries"]], ["A-secret"])
        sim.register_account_context(200)
        self.assertEqual(sim.open_sheet_vc["entries"], [])


if __name__ == "__main__":
    unittest.main()
