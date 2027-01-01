#!/usr/bin/env python3
"""mx44 regression tests covering all 20 required scenarios:
  1. Distinct AccountRecordId vs Telegram User ID
  2. Confirmed account mapping import
  3. Missing mapping at startup
  4. Retry import after account mapping resolves
  5. Legacy mx43 records (accountNamespace == "unknown")
  6. Two accounts with the exact same peer
  7. Same msgId across different accounts
  8. Same msgId across different channels
  9. Unknown peer on delete (no bare-msgId match)
 10. Ambiguous reconciliation stays pending
 11. Account switch during import
 12. Restart during reconciliation
 13. Logout clears account mapping
 14. Legacy deleted log without accountId preserved but hidden per-chat
 15. No foreign-account entries in local chat panel
 16. Manual clear prevents resurrection
 17. Duplicate prevention in chat log
 18. Deleted count badge updates accurately
 19. Swift / Objective-C bridge selector verification
 20. Diagnostic privacy & required event/flag wiring

NOTE: Python simulation + static source invariant checks. Does NOT replace
macOS/Theos compilation or physical iPhone verification with real APNs pushes.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
NSE_XM = ROOT / "Sources" / "tgapi" / "NSENotificationCache.xm"
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
HOOKS_XM = ROOT / "Sources" / "tgapi" / "Hooks.xm"
UIHOOKS_XM = ROOT / "Sources" / "tgapi" / "UI" / "UIHooks.xm"
LOGGER_H = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.h"
LOGGER_M = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.m"
HEADERS_H = ROOT / "Sources" / "tgapi" / "Headers.h"
TWEAK_H = ROOT / "Sources" / "tgapiC" / "include" / "Tweak.h"


class AccountIsolatedStore:
    """Mirrors TLParser's confirmed AccountRecordId->UserId map, 3-phase import,
    strict composite reconciliation, and per-account deleted log filtering."""
    TTL = 48 * 3600

    def __init__(self):
        self.pending = []
        self.mapping = {}         # record_id -> tg_user_id
        self.snapshots = {}       # (acc_id, peer, msg_id) -> (text, source)
        self.deleted_log = []     # dicts with accountId, id, peer, text, textSource, pendingText, ts
        self.stats = {
            "imported": 0, "deferred": 0, "namespace_mismatch": 0,
            "account_mismatch": 0, "own_unknown": 0, "rejected": 0,
            "expired": 0, "reconciled": 0, "ambiguous": 0, "dup": 0,
        }
        self.diag_events = []

    def register_account(self, record_id, user_id):
        if record_id > 0 and user_id > 0:
            self.mapping[record_id] = user_id

    def logout(self, user_id):
        for k in [k for k, v in self.mapping.items() if v == user_id]:
            del self.mapping[k]

    def add_pending(self, acc_id, ns, peer, msg_id, text, ts=1000.0):
        key = f"{ns}:{acc_id}:{peer}:{msg_id}"
        self.pending.append({
            "key": key, "accountId": acc_id, "accountNamespace": ns,
            "peer": peer, "msgId": msg_id, "text": text, "ts": ts,
        })

    def record_delete(self, own_id, peer, msg_id, ts=1010.0):
        snap = self.snapshots.get((own_id, peer, msg_id))
        if snap:
            text, src = snap
            pending_flag = False
        else:
            text, src = "(waiting for notification cache…)", "unavailable"
            pending_flag = True
        for ex in self.deleted_log[:20]:
            if ex["accountId"] == own_id and ex["peer"] == peer and ex["id"] == msg_id and (ts - ex["ts"]) < 30.0:
                self.stats["dup"] += 1
                return False
        self.deleted_log.insert(0, {
            "accountId": own_id, "id": msg_id, "peer": peer,
            "text": text, "textSource": src, "pendingText": pending_flag, "ts": ts,
        })
        return True

    def deleted_for_peer(self, own_id, peer):
        if own_id <= 0 or peer == 0:
            return []
        return [e for e in self.deleted_log if e["accountId"] == own_id and e["peer"] == peer]

    def clear_all(self):
        self.deleted_log.clear()

    def clear_account(self, account_id):
        self.deleted_log = [e for e in self.deleted_log if e["accountId"] != account_id]

    def import_cache(self, own_id, now=1020.0, concurrent_new=None):
        cutoff = now - self.TTL
        to_import = []
        keys_to_remove = set()
        for el in list(self.pending):
            if el["ts"] < cutoff:
                self.stats["expired"] += 1
                keys_to_remove.add(el["key"])
                continue
            acc_id = el["accountId"]
            ns = el["accountNamespace"]
            if acc_id <= 0:
                self.stats["rejected"] += 1
                keys_to_remove.add(el["key"])
                continue
            if own_id == 0:
                self.stats["own_unknown"] += 1
                self.stats["deferred"] += 1
                continue
            if ns == "tg_user_id":
                if acc_id != own_id:
                    self.stats["account_mismatch"] += 1
                    self.stats["deferred"] += 1
                    continue
            else:
                mapped = self.mapping.get(acc_id)
                if mapped is None:
                    self.stats["namespace_mismatch"] += 1
                    self.stats["deferred"] += 1
                    self.diag_events.append("Account mapping unavailable")
                    continue
                if mapped != own_id:
                    self.stats["account_mismatch"] += 1
                    self.stats["deferred"] += 1
                    continue
                self.diag_events.append("Account mapping resolved")
            to_import.append(el)

        if concurrent_new:
            self.pending.append(concurrent_new)

        for el in to_import:
            k = (own_id, el["peer"], el["msgId"])
            if k not in self.snapshots:
                self.snapshots[k] = (el["text"], "notification")
            self._reconcile(own_id, el["peer"], el["msgId"], el["text"], "notification")
            self.stats["imported"] += 1
            keys_to_remove.add(el["key"])

        self.pending = [x for x in self.pending if x["key"] not in keys_to_remove]

    def _reconcile(self, account_id, peer, msg_id, text, source):
        if account_id <= 0 or peer == 0 or msg_id <= 0:
            self.stats["ambiguous"] += 1
            return False
        ambiguous = False
        for item in self.deleted_log:
            if item["id"] != msg_id:
                continue
            if item["accountId"] <= 0 or item["peer"] == 0:
                ambiguous = True
                continue
            if item["accountId"] != account_id or item["peer"] != peer:
                continue
            if item["textSource"] == "network" and source != "network":
                return False
            if not item["pendingText"] and item["textSource"] != "unavailable":
                return False
            item["text"] = text
            item["textSource"] = source
            item["pendingText"] = False
            self.stats["reconciled"] += 1
            return True
        if ambiguous:
            self.stats["ambiguous"] += 1
        return False


class TestMx44All20(unittest.TestCase):
    def test_01_distinct_record_id_and_user_id(self):
        s = AccountIsolatedStore()
        s.add_pending(acc_id=420001, ns="account_id", peer=55, msg_id=1, text="secret", ts=1000.0)
        s.import_cache(own_id=6958327594, now=1005.0)
        self.assertEqual(s.stats["namespace_mismatch"], 1)
        self.assertEqual(s.stats["imported"], 0)
        self.assertEqual(len(s.pending), 1)

    def test_02_confirmed_mapping_imports_entry(self):
        s = AccountIsolatedStore()
        s.register_account(record_id=420001, user_id=6958327594)
        s.add_pending(acc_id=420001, ns="account_id", peer=55, msg_id=1, text="matched", ts=1000.0)
        s.import_cache(own_id=6958327594, now=1005.0)
        self.assertEqual(s.stats["imported"], 1)
        self.assertEqual(s.snapshots[(6958327594, 55, 1)][0], "matched")
        self.assertEqual(len(s.pending), 0)

    def test_03_missing_mapping_at_startup(self):
        s = AccountIsolatedStore()
        s.add_pending(acc_id=777, ns="account_id", peer=55, msg_id=2, text="wait", ts=1000.0)
        s.import_cache(own_id=0, now=1002.0)
        self.assertEqual(s.stats["own_unknown"], 1)
        s.import_cache(own_id=100, now=1003.0)
        self.assertEqual(s.stats["namespace_mismatch"], 1)
        self.assertEqual(len(s.pending), 1)

    def test_04_retry_import_after_account_resolved(self):
        s = AccountIsolatedStore()
        s.add_pending(acc_id=777, ns="account_id", peer=55, msg_id=2, text="later", ts=1000.0)
        s.import_cache(own_id=100, now=1003.0)
        self.assertEqual(s.stats["imported"], 0)
        s.register_account(777, 100)
        s.import_cache(own_id=100, now=1004.0)
        self.assertEqual(s.stats["imported"], 1)

    def test_05_legacy_mx43_entries_resolved_only_with_mapping(self):
        s = AccountIsolatedStore()
        s.add_pending(acc_id=888, ns="unknown", peer=55, msg_id=9, text="mx43-msg", ts=1000.0)
        s.import_cache(own_id=100, now=1005.0)
        self.assertEqual(s.stats["imported"], 0)
        s.register_account(888, 100)
        s.import_cache(own_id=100, now=1006.0)
        self.assertEqual(s.stats["imported"], 1)

    def test_06_two_accounts_same_peer_isolated(self):
        s = AccountIsolatedStore()
        s.record_delete(own_id=100, peer=55, msg_id=1, ts=1000.0)
        s.record_delete(own_id=200, peer=55, msg_id=1, ts=1001.0)
        self.assertEqual(len(s.deleted_for_peer(100, 55)), 1)
        self.assertEqual(len(s.deleted_for_peer(200, 55)), 1)
        self.assertEqual(s.deleted_for_peer(100, 55)[0]["accountId"], 100)
        self.assertEqual(s.deleted_for_peer(200, 55)[0]["accountId"], 200)

    def test_07_same_msg_id_across_accounts(self):
        s = AccountIsolatedStore()
        s.register_account(1, 100)
        s.register_account(2, 200)
        s.add_pending(1, "account_id", 55, 7, "acc1-text")
        s.add_pending(2, "account_id", 55, 7, "acc2-text")
        s.import_cache(own_id=100)
        self.assertEqual(s.snapshots[(100, 55, 7)][0], "acc1-text")
        self.assertNotIn((200, 55, 7), s.snapshots)
        s.import_cache(own_id=200)
        self.assertEqual(s.snapshots[(200, 55, 7)][0], "acc2-text")

    def test_08_same_msg_id_across_channels(self):
        s = AccountIsolatedStore()
        s.add_pending(100, "tg_user_id", -1000000000011, 5, "ch1")
        s.add_pending(100, "tg_user_id", -1000000000022, 5, "ch2")
        s.import_cache(own_id=100)
        self.assertEqual(s.snapshots[(100, -1000000000011, 5)][0], "ch1")
        self.assertEqual(s.snapshots[(100, -1000000000022, 5)][0], "ch2")

    def test_09_unknown_peer_on_delete_not_matched_by_bare_msgid(self):
        s = AccountIsolatedStore()
        s.record_delete(own_id=100, peer=0, msg_id=15, ts=1000.0)
        s.add_pending(100, "tg_user_id", 55, 15, "wrong-if-matched")
        s.import_cache(own_id=100)
        self.assertEqual(s.stats["reconciled"], 0)
        self.assertEqual(s.stats["ambiguous"], 1)
        self.assertTrue(s.deleted_log[0]["pendingText"])

    def test_10_ambiguous_entry_stays_pending(self):
        s = AccountIsolatedStore()
        s.deleted_log.append({"accountId": 0, "id": 15, "peer": 55, "text": "pending", "textSource": "unavailable", "pendingText": True, "ts": 1000.0})
        s.add_pending(100, "tg_user_id", 55, 15, "candidate")
        s.import_cache(own_id=100)
        self.assertEqual(s.stats["ambiguous"], 1)
        self.assertTrue(s.deleted_log[0]["pendingText"])

    def test_11_account_switch_during_import_preserves_other_account(self):
        s = AccountIsolatedStore()
        s.add_pending(100, "tg_user_id", 55, 1, "a1")
        new_push = {"key": "tg_user_id:200:55:2", "accountId": 200, "accountNamespace": "tg_user_id", "peer": 55, "msgId": 2, "text": "a2", "ts": 1001.0}
        s.import_cache(own_id=100, concurrent_new=new_push)
        self.assertEqual(len(s.pending), 1)
        self.assertEqual(s.pending[0]["accountId"], 200)

    def test_12_restart_during_reconciliation_no_duplicate(self):
        s = AccountIsolatedStore()
        s.record_delete(100, 55, 30, ts=1000.0)
        s.add_pending(100, "tg_user_id", 55, 30, "recovered", ts=999.0)
        s.import_cache(own_id=100)
        s.import_cache(own_id=100)
        self.assertEqual(len(s.deleted_for_peer(100, 55)), 1)
        self.assertEqual(s.deleted_for_peer(100, 55)[0]["text"], "recovered")

    def test_13_logout_clears_account_mapping(self):
        s = AccountIsolatedStore()
        s.register_account(42, 100)
        s.logout(100)
        s.add_pending(42, "account_id", 55, 1, "after-logout")
        s.import_cache(own_id=100)
        self.assertEqual(s.stats["imported"], 0)
        self.assertEqual(s.stats["namespace_mismatch"], 1)

    def test_14_legacy_history_without_account_id_preserved_but_hidden(self):
        s = AccountIsolatedStore()
        s.deleted_log.append({"accountId": 0, "id": 1, "peer": 55, "text": "old", "textSource": "network", "pendingText": False, "ts": 500.0})
        self.assertEqual(len(s.deleted_log), 1)
        self.assertEqual(s.deleted_for_peer(100, 55), [])

    def test_15_no_foreign_account_entries_in_local_panel(self):
        s = AccountIsolatedStore()
        s.record_delete(100, 55, 1)
        s.record_delete(200, 55, 2)
        panel = s.deleted_for_peer(100, 55)
        self.assertEqual([e["id"] for e in panel], [1])

    def test_16_manual_clear_without_resurrection(self):
        s = AccountIsolatedStore()
        s.record_delete(100, 55, 20)
        s.clear_account(100)
        s.add_pending(100, "tg_user_id", 55, 20, "late")
        s.import_cache(own_id=100)
        self.assertEqual(s.deleted_for_peer(100, 55), [])

    def test_17_no_duplicates_in_chat(self):
        s = AccountIsolatedStore()
        self.assertTrue(s.record_delete(100, 55, 8, ts=1000.0))
        self.assertFalse(s.record_delete(100, 55, 8, ts=1002.0))
        self.assertEqual(len(s.deleted_for_peer(100, 55)), 1)

    def test_18_deleted_count_badge_updates(self):
        s = AccountIsolatedStore()
        self.assertEqual(len(s.deleted_for_peer(100, 55)), 0)
        s.record_delete(100, 55, 1, ts=1000.0)
        s.record_delete(100, 55, 2, ts=1001.0)
        self.assertEqual(len(s.deleted_for_peer(100, 55)), 2)

    def test_19_swift_objc_bridge_declarations(self):
        hh = HEADERS_H.read_text(encoding="utf-8")
        ui = UIHOOKS_XM.read_text(encoding="utf-8")
        tl = TLPARSER.read_text(encoding="utf-8")
        lh = LOGGER_H.read_text(encoding="utf-8")
        th = TWEAK_H.read_text(encoding="utf-8")

        required_headers = [
            "+ (void)registerAccountContext:(id)context;",
            "+ (void)clearAccountMappingForUserId:(int64_t)userId;",
            "+ (NSNumber *)getPeerIdFromNode:(id)node;",
            "+ (NSArray<NSDictionary *> *)deletedMessagesLogForPeer:(int64_t)peer;",
            "+ (void)clearDeletedMessagesLogForAccountId:(int64_t)accountId;",
            "+ (void)importBackgroundNotificationCache;",
        ]
        for decl in required_headers:
            self.assertIn(decl, hh)

        self.assertNotIn("[tlParser getPeerIdFromNode:", ui)
        self.assertIn("[TLParser getChatPeerKeyFromController:vc]", ui)
        self.assertIn("[TLParser getPeerIdFromNode:vc]", ui)
        self.assertIn("[TLParser registerAccountContext:context]", ui)
        self.assertIn("@objc static func registerAccountContext", tl)
        self.assertIn("@objc static func clearAccountMapping", tl)
        self.assertIn("@objc static func deletedMessagesLog(forPeer", tl)
        self.assertIn("MxDebugLogNSECorrelationEvent", lh)
        self.assertIn("MxDebugLogNSECorrelationEvent", th)

    def test_20_diagnostic_privacy_and_correlation_events(self):
        tl = TLPARSER.read_text(encoding="utf-8")
        lm = LOGGER_M.read_text(encoding="utf-8")
        ui = UIHOOKS_XM.read_text(encoding="utf-8")

        for evt in (
            "Account mapping created",
            "Account mapping updated",
            "Account mapping unavailable",
            "Account mapping resolved",
            "Pending entry reconciled",
            "Pending entry ambiguous",
            "Network snapshot available",
            "Native history entry missing",
            "Local history entry created",
            "Local history entry restored",
            "Duplicate prevented",
            "Account isolation rejected",
            "Account context received",
            "Account object resolved",
            "Record ID extraction started",
            "Record ID extraction succeeded",
            "User ID extraction succeeded",
            "Mapping created",
            "Mapping restored",
            "Mapping updated",
            "Mapping lookup failed",
            "Mapping lookup succeeded",
            "Import started",
            "Import completed",
            "Reconciliation completed",
        ):
            self.assertIn(evt, tl)
        menu = (ROOT / "Sources/tgapi/UI/Mx.m").read_text(encoding="utf-8")
        journal = menu.split("@implementation MxSearchableLogViewController", 1)[1].split("@end", 1)[0]
        preview = journal.split("- (void)viewDidAppear:", 1)[1].split("- (void)dealloc", 1)[0]
        self.assertIn("Local preview displayed", preview)
        self.assertNotIn("Local preview displayed", ui)
        self.assertIn("scoped_journal_visible", preview)
        self.assertIn("self.tableView.indexPathsForVisibleRows", preview)
        self.assertIn("self.journalPeer == 0", preview)
        self.assertIn("self.sourceControl.selectedSegmentIndex != 0", preview)
        self.assertIn('[entry[@"accountId"] longLongValue] != account', preview)
        self.assertIn('[record[@"accountId"] longLongValue] != account', preview)
        self.assertIn('[record[@"peer"] longLongValue] != self.journalPeer', preview)
        self.assertIn("version != [TLParser accountStateVersion]", preview)
        self.assertIn("!cell.window || cell.hidden", preview)
        event = preview.split("MxDebugLogNSECorrelationEvent(", 1)[1].split(");", 1)[0]
        self.assertNotIn("entry[", event)
        self.assertNotIn("record[", event)
        self.assertNotIn("UTF8String", event)
        self.assertIn("snapshotAvailable, notificationPreviewAvailable, NO, NO, YES", event)
        self.assertNotIn("Local message rendered", ui)
        self.assertNotIn("Local message render failed", ui)
        self.assertNotIn("kMxChatInlineDeletedStripTag", ui)
        self.assertNotIn("mxUpdateChatInlineDeletedStrip", ui)
        self.assertIn("inspectAndRegisterAccountContext", ui)
        self.assertIn("handleLogoutForNetworkContext:", (HOOKS_XM).read_text(encoding="utf-8"))
        self.assertIn("AccountRecordIdResolved:", lm)
        self.assertIn("UniqueDeferredEntries:", lm)
        self.assertIn("LocalMessagesRendered:", lm)
        self.assertIn("LastImportFailureReason:", lm)
        for flag in (
            "accountResolved=%d", "namespaceResolved=%d", "accountMatches=%d",
            "peerResolved=%d", "peerMatches=%d", "messageMatches=%d",
            "snapshotAvailable=%d", "notificationPreviewAvailable=%d",
            "reconciliationSucceeded=%d", "chatHistoryEntryAvailable=%d",
            "localPreviewDisplayed=%d",
        ):
            self.assertIn(flag, lm)


if __name__ == "__main__":
    unittest.main(verbosity=2)
