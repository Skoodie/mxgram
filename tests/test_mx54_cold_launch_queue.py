import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class PendingDeletionSim:
    """Models TLParser PendingDeletionQueue + strict snapshot ownership resolution."""

    TTL = 60.0
    MAX_SIZE = 128

    def __init__(self):
        self.confirmed_acc = 0
        self.pending = []
        self.snapshots = {}      # (acc, peer, id) -> text
        self.cloud_by_id = {}    # (acc, id) -> (peer, text)
        self.deleted_log = []    # list of {acc, peer, id, text}
        self.banners = []
        self.events = []
        self.prot_enabled = True
        self.disabled_peers = set()
        self.disabled_accs = set()
        self.first_del_ts = 0.0

    def receive_delete(self, msg_id, peer, ts, account_id=0, source="sync_or_update"):
        if self.confirmed_acc <= 0 and account_id <= 0:
            self.pending = [p for p in self.pending if (ts - p["ts"]) <= self.TTL]
            if any(p["id"] == msg_id and p["peer"] == peer and p["accountId"] == account_id for p in self.pending):
                self.events.append("PendingDeletionDuplicate")
                return False
            if self.first_del_ts == 0.0:
                self.first_del_ts = ts
            self.pending.append({"id": msg_id, "peer": peer, "accountId": account_id, "ts": ts, "source": source})
            if len(self.pending) > self.MAX_SIZE:
                self.pending = self.pending[-self.MAX_SIZE:]
            self.events.append("PendingDeletionQueued")
            return False
        owner = account_id if account_id > 0 else self.confirmed_acc
        return self._record(owner, peer, msg_id, ts)

    def import_preview(self, acc, peer, msg_id, text, now):
        self.snapshots[(acc, peer, msg_id)] = text
        if peer > -1_000_000_000_000:
            self.cloud_by_id[(acc, msg_id)] = (peer, text)
        self.flush(now, "preview_imported")

    def confirm_account(self, acc, now):
        if acc <= 0:
            return
        self.confirmed_acc = acc
        if self.first_del_ts > 0.0:
            self.events.append("AccountConfirmationDelayMs")
            self.first_del_ts = 0.0
        self.flush(now, "account_confirmed")

    def _resolve_owner(self, item):
        if item["accountId"] > 0:
            if item["peer"] != 0:
                return (item["accountId"], item["peer"])
            hit = self.cloud_by_id.get((item["accountId"], item["id"]))
            return (item["accountId"], hit[0]) if hit else None
        is_ch = item["peer"] < -1_000_000_000_000
        matches = []
        seen = set()
        if is_ch:
            for (acc, pid, mid) in self.snapshots:
                if pid == item["peer"] and mid == item["id"] and acc not in seen:
                    seen.add(acc)
                    matches.append((acc, pid))
        else:
            for (acc, mid), (ep, _) in self.cloud_by_id.items():
                if mid == item["id"] and (item["peer"] == 0 or ep == item["peer"]) and acc not in seen:
                    seen.add(acc)
                    matches.append((acc, ep))
        if len(matches) == 1:
            return matches[0]
        if len(matches) > 1:
            return (-1, item["peer"])
        return None

    def _record(self, owner, peer, msg_id, ts):
        if not self.prot_enabled or owner in self.disabled_accs or (owner, peer) in self.disabled_peers:
            self.events.append("PendingDeletionRejected")
            self.events.append("DeferredBannerSuppressed")
            return False
        if any(r["acc"] == owner and r["peer"] == peer and r["id"] == msg_id for r in self.deleted_log):
            return False
        text = self.snapshots.get((owner, peer, msg_id))
        if not text:
            return False
        self.deleted_log.append({"acc": owner, "peer": peer, "id": msg_id, "text": text})
        if owner == self.confirmed_acc:
            self.banners.append((owner, peer, msg_id))
            self.events.append("DeferredBannerDisplayed")
        else:
            self.events.append("DeferredBannerSuppressed")
        return True

    def flush(self, now, reason):
        if self.confirmed_acc <= 0 or not self.pending:
            return
        keep = []
        for item in self.pending:
            if (now - item["ts"]) > self.TTL:
                self.events.append("PendingDeletionExpired")
                continue
            res = self._resolve_owner(item)
            if res is None:
                keep.append(item)
                continue
            if res[0] == -1:
                self.events.append("AccountOwnershipAmbiguous")
                self.events.append("PendingDeletionRejected")
                continue
            self.events.append("AccountOwnershipConfirmed")
            self.events.append("NotificationSnapshotMatched")
            if self._record(res[0], res[1], item["id"], item["ts"]):
                self.events.append("DeferredDeletionReconciled")
                self.events.append("DeferredJournalEntryCreated")
                self.events.append("PendingDeletionProcessed")
        self.pending = keep


class TestMx54ColdLaunchQueue(unittest.TestCase):
    def test_source_wiring_mx54(self):
        tl = read("Sources/tgapi/TLParser.swift")
        nse = read("Sources/tgapi/NSENotificationCache.xm")
        for sym in [
            "PendingDeletionItem",
            "enqueuePendingDeletion",
            "flushPendingDeletions",
            "clearPendingDeletions",
            "resolveConfirmedOwnerLocked",
            "ColdLaunchDeletionReceived",
            "DeletionBeforeAccountConfirmed",
            "PendingDeletionQueued",
            "PendingDeletionQueueSize",
            "PendingDeletionProcessed",
            "PendingDeletionExpired",
            "PendingDeletionRejected",
            "PendingDeletionDuplicate",
            "NotificationSnapshotMatched",
            "NotificationSnapshotMissing",
            "AccountOwnershipConfirmed",
            "AccountOwnershipAmbiguous",
            "DeferredDeletionReconciled",
            "DeferredJournalEntryCreated",
            "DeferredBannerDisplayed",
            "DeferredBannerSuppressed",
            "AccountConfirmationDelayMs",
        ]:
            self.assertIn(sym, tl)
        # opaque_payload is never treated as deletion confirmation
        self.assertIn("opaque_payload", nse)
        self.assertIn("flushPendingDeletions(reason: \"account_confirmed\")", tl)
        self.assertIn("flushPendingDeletions(reason: \"preview_imported\")", tl)

    def test_exact_report_14_timeline_preview_then_delete_then_confirm_5_5s(self):
        sim = PendingDeletionSim()
        # 02:46:49.419: preview imported before account confirmation
        sim.import_preview(100, 500, 42, "hello", now=100.0)
        # 02:46:49.645: 4 deletion events arrive while account unconfirmed
        for offset in (0.226, 0.226, 0.227, 0.227):
            sim.receive_delete(42, 0, ts=100.0 + offset)
        self.assertEqual(len(sim.pending), 1)  # 4 identical events deduped to 1
        self.assertEqual(sim.events.count("PendingDeletionDuplicate"), 3)
        # 02:46:55.181: account confirmed 5.536s later
        sim.confirm_account(100, now=105.762)
        self.assertEqual(len(sim.deleted_log), 1)
        self.assertEqual(sim.deleted_log[0]["text"], "hello")
        self.assertEqual(len(sim.banners), 1)
        self.assertIn("AccountConfirmationDelayMs", sim.events)
        self.assertIn("DeferredDeletionReconciled", sim.events)

    def test_delete_before_preview_and_confirm_after_15s(self):
        sim = PendingDeletionSim()
        sim.receive_delete(99, 0, ts=100.0)
        sim.confirm_account(100, now=115.0)
        self.assertEqual(len(sim.deleted_log), 0)
        self.assertEqual(len(sim.pending), 1)  # waits for snapshot within TTL
        sim.import_preview(100, 777, 99, "delayed", now=116.0)
        self.assertEqual(len(sim.deleted_log), 1)
        self.assertEqual(len(sim.banners), 1)

    def test_ambiguous_same_msgid_across_two_accounts_rejected(self):
        sim = PendingDeletionSim()
        sim.import_preview(100, 500, 10, "A", now=100.0)
        sim.import_preview(200, 600, 10, "B", now=100.0)
        sim.receive_delete(10, 0, ts=101.0)
        sim.confirm_account(100, now=105.0)
        self.assertEqual(len(sim.deleted_log), 0)
        self.assertIn("AccountOwnershipAmbiguous", sim.events)
        self.assertIn("PendingDeletionRejected", sim.events)

    def test_other_account_open_saves_journal_but_suppresses_banner(self):
        sim = PendingDeletionSim()
        sim.import_preview(200, 600, 55, "forB", now=100.0)
        sim.receive_delete(55, 0, ts=101.0)
        sim.confirm_account(100, now=105.0)
        self.assertEqual(len(sim.deleted_log), 1)
        self.assertEqual(sim.deleted_log[0]["acc"], 200)
        self.assertEqual(len(sim.banners), 0)
        self.assertIn("DeferredBannerSuppressed", sim.events)

    def test_disabled_peer_and_ttl_expiry_and_normal_message(self):
        sim = PendingDeletionSim()
        # Disabled peer during wait
        sim.import_preview(100, 500, 7, "secret", now=100.0)
        sim.receive_delete(7, 0, ts=101.0)
        sim.disabled_peers.add((100, 500))
        sim.confirm_account(100, now=105.0)
        self.assertEqual(len(sim.deleted_log), 0)
        # TTL expired
        sim2 = PendingDeletionSim()
        sim2.receive_delete(8, 0, ts=100.0)
        sim2.confirm_account(100, now=200.0)
        self.assertIn("PendingDeletionExpired", sim2.events)
        # Normal message without deletion creates no log
        sim2.import_preview(100, 500, 9, "normal", now=201.0)
        self.assertEqual(len(sim2.deleted_log), 0)


if __name__ == "__main__":
    unittest.main()
