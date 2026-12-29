import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


def peer_ns(peer_id):
    if peer_id < -1_000_000_000_000:
        return f"channel:{-peer_id - 1_000_000_000_000}"
    if peer_id < 0:
        return f"group:{-peer_id}"
    return f"user:{peer_id}" if peer_id > 0 else ""


class Mx51PolicyAndDedupSim:
    MODE_ALL, MODE_SELECTED, MODE_OFF = 0, 1, 2
    CHAT_ALL, CHAT_SELECTED, CHAT_ALL_EXCEPT, CHAT_OFF = 0, 1, 2, 3

    def __init__(self):
        self.mode = self.MODE_ALL
        self.global_del = True
        self.global_edit = True
        self.accounts = {}
        self.deleted_log = []
        self.cache_reloads = 0
        self.events = []

    def set_account_flags(self, acc, del_on, edit_on):
        r = self.accounts.setdefault(acc, {"hasExplicitFlags": False, "antiDelete": False, "antiEdit": False, "chatMode": self.CHAT_ALL, "peers": {}})
        r["hasExplicitFlags"] = True
        r["antiDelete"] = del_on
        r["antiEdit"] = edit_on
        self.cache_reloads += 1

    def set_peer_rule(self, acc, peer, del_on, edit_on):
        r = self.accounts.setdefault(acc, {"hasExplicitFlags": False, "antiDelete": self.global_del, "antiEdit": self.global_edit, "chatMode": self.CHAT_ALL, "peers": {}})
        r["peers"][peer_ns(peer)] = {"antiDelete": del_on, "antiEdit": edit_on}
        self.cache_reloads += 1

    def remove_peer_rule(self, acc, peer):
        r = self.accounts.get(acc)
        if r and peer_ns(peer) in r["peers"]:
            del r["peers"][peer_ns(peer)]
            self.cache_reloads += 1

    def set_chat_mode(self, acc, cm):
        r = self.accounts.setdefault(acc, {"hasExplicitFlags": False, "antiDelete": self.global_del, "antiEdit": self.global_edit, "chatMode": self.CHAT_ALL, "peers": {}})
        r["chatMode"] = cm
        self.cache_reloads += 1

    def allow(self, acc, peer, is_delete):
        if not (self.global_del if is_delete else self.global_edit):
            return False
        if self.mode == self.MODE_OFF or acc <= 0:
            return False
        r = self.accounts.get(acc)
        if self.mode == self.MODE_SELECTED:
            if not r or not (r["antiDelete"] if is_delete else r["antiEdit"]):
                return False
        elif r and r["hasExplicitFlags"] and not (r["antiDelete"] if is_delete else r["antiEdit"]):
            return False

        if r:
            if r["chatMode"] == self.CHAT_OFF:
                return False
            if r["chatMode"] == self.CHAT_SELECTED:
                if peer == 0:
                    return False
                pr = r["peers"].get(peer_ns(peer))
                if not pr or not (pr["antiDelete"] if is_delete else pr["antiEdit"]):
                    return False
            else:
                # BOTH All and AllExcept respect explicit per-peer overrides!
                if peer == 0:
                    feature = "antiDelete" if is_delete else "antiEdit"
                    return all(p.get(feature, True) for p in r["peers"].values())
                else:
                    pr = r["peers"].get(peer_ns(peer))
                    if pr and not (pr["antiDelete"] if is_delete else pr["antiEdit"]):
                        return False
        return True

    def record_deleted(self, acc, msg_id, peer, status, ts):
        if not self.allow(acc, peer, True):
            self.events.append("Banner suppressed by chat policy")
            return False
        is_cloud = peer > -1_000_000_000_000
        for idx, ex in enumerate(self.deleted_log[:40]):
            if ex["acc"] == acc and ex["id"] == msg_id and (ts - ex["ts"]) < 30.0:
                if ex["peer"] == peer:
                    self.events.append("Duplicate deletion prevented")
                    return False
                if is_cloud and ex["peer"] > -1_000_000_000_000:
                    if peer == 0 and ex["status"] == "resolved":
                        self.events.append("Pending duplicate prevented")
                        self.events.append("Resolved entry preserved")
                        return False
                    if ex["peer"] == 0 and status == "resolved" and ex["status"] != "resolved":
                        self.deleted_log[idx] = {"acc": acc, "id": msg_id, "peer": peer, "status": status, "ts": ts}
                        return False
        self.deleted_log.insert(0, {"acc": acc, "id": msg_id, "peer": peer, "status": status, "ts": ts})
        return True


class TestMx51Bugfixes(unittest.TestCase):
    def test_source_wiring_mx51(self):
        pol_m = read("Sources/tgapi/MxProtectionPolicy.m")
        tl = read("Sources/tgapi/TLParser.swift")

        # Bug #1: explicit flags & peer overrides respected in All mode + cache reload stats
        self.assertIn("hasExplicitFlags", pol_m)
        self.assertIn("MxChatProtectionModeAllExcept || rule.chatMode == MxChatProtectionModeAll", pol_m)
        self.assertIn("Protection rule updated", pol_m)
        self.assertIn("Protection cache reloaded", pol_m)
        self.assertIn("Chat protection disabled", pol_m)
        self.assertIn("Delete skipped by chat policy", pol_m)
        self.assertIn("Edit skipped by chat policy", pol_m)
        self.assertIn("Unknown peer rejected", pol_m)

        # Bug #2: ALL write paths gated
        self.assertIn("let allowCache = MxProtectionShouldCacheMessage(acc, peer)", tl)
        self.assertIn("Snapshot skipped by chat policy", tl)
        self.assertIn("Banner suppressed by chat policy", tl)
        self.assertIn("short_form_original", tl)
        self.assertIn("record_original", tl)
        self.assertIn("record_edit_log", tl)

        # Bug #3: dedup & resolved preservation
        self.assertIn("pending_over_resolved", tl)
        self.assertIn("upgraded_pending", tl)
        self.assertIn("Pending duplicate prevented", tl)
        self.assertIn("Resolved entry preserved", tl)
        self.assertIn("Duplicate deletion prevented", tl)

        # Bug #4 telemetry
        self.assertIn("Edited message deletion received", tl)
        self.assertIn("Edited message snapshot found", tl)

    def test_unknown_peer_respects_exclusions_per_feature(self):
        for mode in (0, 2):
            s = Mx51PolicyAndDedupSim()
            s.set_chat_mode(100, mode)
            for delete, edit in ((False, True), (True, False), (False, False), (True, True)):
                s.set_peer_rule(100, 42, delete, edit)
                self.assertEqual(s.allow(100, 0, True), delete)
                self.assertEqual(s.allow(100, 0, False), edit)
                self.assertTrue(s.allow(100, 43, True))
                self.assertTrue(s.allow(200, 0, False))
            s.set_peer_rule(100, 43, False, False)
            self.assertFalse(s.record_deleted(100, 777, 0, "pending", 100.0))
            self.assertEqual(s.deleted_log, [])
            s.remove_peer_rule(100, 43)
            self.assertTrue(s.allow(100, 0, True))
            s.set_chat_mode(100, s.CHAT_SELECTED)
            self.assertFalse(s.allow(100, 0, True))

    def test_unknown_peer_guard_in_shared_policy(self):
        policy = read("Sources/tgapi/MxProtectionPolicy.m")
        self.assertIn("isDelete ? blocked.antiDelete : blocked.antiEdit", policy)
        for key in ("antiDelete", "antiEdit"):
            self.assertIn(f'![entry[@"{key}"] boolValue]) blocked.{key} = YES', policy)

    def test_original_alone_is_not_an_edit_in_deletion_telemetry(self):
        source = read("Sources/tgapi/TLParser.swift")
        check = source.split("let hadEditHistory: Bool =", 1)[1].split("if hadEditHistory", 1)[0]
        self.assertIn("EditKey(accountId: ownId, peer: resolvedPeer, id: id)", check)
        self.assertIn("(_editHistory[key]?.count ?? 0) > 1", check)

    def test_all_chats_with_individual_disable_via_shield(self):
        s = Mx51PolicyAndDedupSim()
        s.mode = s.MODE_ALL
        s.set_peer_rule(100, 42, False, False)
        self.assertFalse(s.allow(100, 42, True))
        self.assertFalse(s.allow(100, 42, False))
        self.assertTrue(s.allow(100, 43, True))
        self.assertTrue(s.allow(100, 43, False))
        self.assertFalse(s.record_deleted(100, 1, 42, "resolved", 100.0))
        self.assertIn("Banner suppressed by chat policy", s.events)

        # Removing override ("Use account default") re-enables protection
        s.remove_peer_rule(100, 42)
        self.assertTrue(s.allow(100, 42, True))
        self.assertTrue(s.allow(100, 42, False))
        self.assertGreaterEqual(s.cache_reloads, 2)

    def test_all_chats_independent_delete_vs_edit(self):
        s = Mx51PolicyAndDedupSim()
        s.set_peer_rule(100, 10, False, True)
        self.assertFalse(s.allow(100, 10, True))
        self.assertTrue(s.allow(100, 10, False))
        s.set_peer_rule(100, 11, True, False)
        self.assertTrue(s.allow(100, 11, True))
        self.assertFalse(s.allow(100, 11, False))

    def test_all_accounts_respects_explicit_account_off(self):
        s = Mx51PolicyAndDedupSim()
        s.mode = s.MODE_ALL
        s.set_account_flags(200, False, False)
        self.assertTrue(s.allow(100, 1, True))
        self.assertFalse(s.allow(200, 1, True))
        self.assertFalse(s.allow(200, 1, False))

    def test_dedup_resolved_then_pending_peer0_and_upgrade(self):
        s = Mx51PolicyAndDedupSim()
        # First arrives with resolved peerId, then duplicate with peer=0
        self.assertTrue(s.record_deleted(100, 777, 50, "resolved", 100.0))
        self.assertFalse(s.record_deleted(100, 777, 0, "pending", 100.002))
        self.assertEqual(len(s.deleted_log), 1)
        self.assertEqual(s.deleted_log[0]["status"], "resolved")
        self.assertIn("Pending duplicate prevented", s.events)
        self.assertIn("Resolved entry preserved", s.events)

        # Reverse order: pending peer=0 arrives first, then resolved peerId upgrades it
        self.assertTrue(s.record_deleted(100, 888, 0, "pending", 200.0))
        self.assertFalse(s.record_deleted(100, 888, 60, "resolved", 200.005))
        self.assertEqual(len([e for e in s.deleted_log if e["id"] == 888]), 1)
        self.assertEqual([e for e in s.deleted_log if e["id"] == 888][0]["status"], "resolved")

        # Channel IDs must NEVER merge with private peer=0
        self.assertTrue(s.record_deleted(100, 5, -1_000_000_000_001, "resolved", 300.0))
        self.assertTrue(s.record_deleted(100, 5, -1_000_000_000_002, "resolved", 300.005))
        self.assertEqual(len([e for e in s.deleted_log if e["id"] == 5]), 2)

        # Same msgId on different account is distinct
        self.assertTrue(s.record_deleted(200, 777, 50, "resolved", 100.01))
        self.assertEqual(len([e for e in s.deleted_log if e["id"] == 777]), 2)


if __name__ == "__main__":
    unittest.main()
