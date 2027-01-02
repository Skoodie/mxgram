import os
import unittest
from source_helpers import read_with_local_includes

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    if rel.endswith("UI/UIHooks.xm"):
        return read_with_local_includes(os.path.join(ROOT, rel))
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class PendingDeletionHardenedSim:
    """Models hardened mx54 PendingDeletionQueue (serial queue, seq, epoch, strict multi-acc isolation)."""

    TTL = 60.0
    MAX_SIZE = 128

    def __init__(self, known_accounts=1, mapped_accounts=1):
        self.confirmed_acc = 0
        self.known_accounts = known_accounts
        self.mapped_accounts = mapped_accounts
        self.pending = []
        self.seq = 0
        self.epoch = 0
        self.snapshots = {}
        self.cloud_by_id = {}
        self.deleted_log = []
        self.banners = []
        self.events = []
        self.prot_enabled = True
        self.banner_enabled = True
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
            self.seq += 1
            self.pending.append({"seq": self.seq, "id": msg_id, "peer": peer, "accountId": account_id, "ts": ts, "source": source})
            if len(self.pending) > self.MAX_SIZE:
                self.pending = self.pending[-self.MAX_SIZE:]
            self.events.append("PendingDeletionQueued")
            return False
        owner = account_id if account_id > 0 else self.confirmed_acc
        return self._record(owner, peer, msg_id, ts, is_deferred=False)

    def clear_pending(self, acc_id=0):
        self.epoch += 1
        if acc_id > 0:
            self.pending = [p for p in self.pending if p["accountId"] not in (acc_id, 0)]
        else:
            self.pending = []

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

    def _effective_known_count(self):
        return max(self.known_accounts, self.mapped_accounts)

    def _resolve_owner(self, item):
        if item["accountId"] > 0:
            if item["peer"] != 0:
                return (item["accountId"], item["peer"])
            hit = self.cloud_by_id.get((item["accountId"], item["id"]))
            return (item["accountId"], hit[0]) if hit else None
        if self._effective_known_count() > 1:
            return (-1, item["peer"])
        if item["peer"] < -1_000_000_000_000:
            return (self.confirmed_acc, item["peer"]) if (self.confirmed_acc, item["peer"], item["id"]) in self.snapshots else None
        hit = self.cloud_by_id.get((self.confirmed_acc, item["id"]))
        if hit and (item["peer"] == 0 or hit[0] == item["peer"]):
            return (self.confirmed_acc, hit[0])
        return None

    def _record(self, owner, peer, msg_id, ts, is_deferred):
        if not self.prot_enabled or owner in self.disabled_accs or (owner, peer) in self.disabled_peers:
            return "rejectedPolicy"
        if any(r["acc"] == owner and r["peer"] == peer and r["id"] == msg_id for r in self.deleted_log):
            return "duplicate"
        text = self.snapshots.get((owner, peer, msg_id))
        if not text:
            return "pendingText"
        self.deleted_log.append({"acc": owner, "peer": peer, "id": msg_id, "text": text})
        if owner == self.confirmed_acc and self.banner_enabled:
            self.banners.append((owner, peer, msg_id))
            if is_deferred:
                self.events.append("DeferredBannerQueued")
        elif is_deferred:
            self.events.append("DeferredBannerSuppressed")
        return "inserted"

    def flush(self, now, reason):
        if self.confirmed_acc <= 0 or not self.pending:
            return
        epoch_start = self.epoch
        snap = list(self.pending)
        done = set()
        to_rec = []
        for item in snap:
            if (now - item["ts"]) > self.TTL:
                done.add(item["seq"])
                self.events.append("PendingDeletionExpired")
                continue
            res = self._resolve_owner(item)
            if res is None:
                continue
            done.add(item["seq"])
            if res[0] == -1:
                self.events.append("AccountOwnershipAmbiguous")
                self.events.append("PendingDeletionRejected")
                continue
            self.events.append("AccountOwnershipConfirmed")
            self.events.append("NotificationSnapshotMatched")
            to_rec.append((item, res[0], res[1]))
        self.pending = [p for p in self.pending if p["seq"] not in done]
        if self.epoch != epoch_start:
            return
        for item, owner, peer in to_rec:
            out = self._record(owner, peer, item["id"], item["ts"], is_deferred=True)
            if out == "inserted":
                self.events.append("DeferredDeletionMatched")
                self.events.append("DeferredJournalEntryCreated")
                self.events.append("PendingDeletionProcessed")
            elif out == "duplicate":
                self.events.append("DeferredJournalDuplicatePrevented")
            elif out == "pendingText":
                self.events.append("NotificationSnapshotMissing")
            elif out == "rejectedPolicy":
                self.events.append("DeferredJournalEntryRejected")


class TestMx54ColdLaunchQueue(unittest.TestCase):
    def test_source_wiring_hardened_mx54(self):
        tl = read("Sources/tgapi/TLParser.swift")
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        nse = read("Sources/tgapi/NSENotificationCache.xm")

        self.assertIn('DispatchQueue(label: "com.mx.pendingDeletions")', tl)
        self.assertIn("pendingDeletionQueue.async {", tl)
        self.assertIn("_pendingDeletionSeq", tl)
        self.assertIn("_pendingDeletionEpoch", tl)
        self.assertIn("doneSeqs.contains($0.seq)", tl)
        self.assertIn("if knownAccountCount > 1 {", tl)
        self.assertIn("mappedDistinctCount", tl)
        self.assertIn("enum DeleteRecordResult", tl)
        self.assertNotIn('"DeferredBannerDisplayed"', tl)
        self.assertIn("opaque_payload", nse)

        start = tl.index("private static func flushPendingDeletions")
        end = tl.index("@objc static func shouldKeepDeletedId", start)
        self.assertNotIn("enqueueLaunchBanner(", tl[start:end])

        # The included coordinator reports attachment only after adding the view.
        add_idx = ui.index("[host.view addSubview:banner];")
        disp_idx = ui.index('"DeferredBannerDisplayed"')
        self.assertGreater(disp_idx, add_idx)
        for ev in ["BannerRequested", "BannerAttached", "BannerDisplayed", "BannerSuppressed", "BannerFailed"]:
            self.assertIn(f'"{ev}"', ui)

    def test_report_14_two_accounts_unscoped_delete_rejected_honestly(self):
        sim = PendingDeletionHardenedSim(known_accounts=2, mapped_accounts=2)
        sim.import_preview(100, 500, 42, "hello", now=100.0)
        for off in (0.226, 0.226, 0.227, 0.227):
            sim.receive_delete(42, 0, ts=100.0 + off, account_id=0)
        self.assertEqual(len(sim.pending), 1)
        sim.confirm_account(100, now=105.762)
        self.assertEqual(len(sim.deleted_log), 0)
        self.assertIn("AccountOwnershipAmbiguous", sim.events)
        self.assertIn("PendingDeletionRejected", sim.events)

    def test_single_account_report_14_timeline_one_entry_one_banner(self):
        sim = PendingDeletionHardenedSim(known_accounts=1, mapped_accounts=1)
        sim.import_preview(100, 500, 42, "hello", now=100.0)
        for off in (0.226, 0.226, 0.227, 0.227):
            sim.receive_delete(42, 0, ts=100.0 + off)
        self.assertEqual(len(sim.pending), 1)
        self.assertEqual(sim.events.count("PendingDeletionDuplicate"), 3)
        sim.confirm_account(100, now=105.762)
        self.assertEqual(len(sim.deleted_log), 1)
        self.assertEqual(len(sim.banners), 1)
        self.assertIn("DeferredJournalEntryCreated", sim.events)
        self.assertIn("DeferredBannerQueued", sim.events)

    def test_delete_before_preview_and_confirm_after_15s(self):
        sim = PendingDeletionHardenedSim(known_accounts=1, mapped_accounts=1)
        sim.receive_delete(99, 0, ts=100.0)
        sim.confirm_account(100, now=115.0)
        self.assertEqual(len(sim.deleted_log), 0)
        self.assertEqual(len(sim.pending), 1)
        sim.import_preview(100, 777, 99, "delayed", now=116.0)
        self.assertEqual(len(sim.deleted_log), 1)
        self.assertEqual(len(sim.banners), 1)

    def test_multi_account_explicit_owner_a_and_b_and_same_msgid(self):
        sim = PendingDeletionHardenedSim(known_accounts=2, mapped_accounts=2)
        sim.import_preview(100, 500, 55, "forA", now=100.0)
        sim.import_preview(200, 600, 55, "forB", now=100.0)
        sim.confirm_account(100, now=101.0)
        self.assertEqual(sim._record(100, 500, 55, 102.0, True), "inserted")
        self.assertEqual(sim._record(200, 600, 55, 102.0, True), "inserted")
        self.assertEqual(len(sim.deleted_log), 2)
        self.assertEqual(len(sim.banners), 1)  # only active A gets banner

    def test_multi_account_single_snapshot_a_does_not_claim_unscoped_delete_b(self):
        sim = PendingDeletionHardenedSim(known_accounts=2, mapped_accounts=2)
        sim.import_preview(100, 500, 123, "A-secret", now=100.0)
        sim.receive_delete(123, 0, ts=101.0, account_id=0)
        sim.confirm_account(100, now=105.0)
        self.assertEqual(len(sim.deleted_log), 0)
        self.assertEqual(len(sim.banners), 0)

    def test_stale_known_accounts_detected_via_mapping_table(self):
        sim = PendingDeletionHardenedSim(known_accounts=1, mapped_accounts=2)
        sim.import_preview(100, 500, 77, "A-only", now=100.0)
        sim.receive_delete(77, 0, ts=101.0, account_id=0)
        sim.confirm_account(100, now=102.0)
        self.assertEqual(len(sim.deleted_log), 0)
        self.assertIn("AccountOwnershipAmbiguous", sim.events)

    def test_disabled_peer_and_disabled_account_and_normal_message(self):
        sim = PendingDeletionHardenedSim(known_accounts=1, mapped_accounts=1)
        sim.import_preview(100, 500, 7, "secret", now=100.0)
        sim.receive_delete(7, 0, ts=101.0)
        sim.disabled_peers.add((100, 500))
        sim.confirm_account(100, now=105.0)
        self.assertEqual(len(sim.deleted_log), 0)
        sim.disabled_accs.add(100)
        self.assertEqual(sim._record(100, 501, 8, 106.0, True), "rejectedPolicy")
        # Normal message without deletion creates no log
        sim.import_preview(100, 500, 9, "normal", now=107.0)
        self.assertEqual(len(sim.deleted_log), 0)

    def test_clear_during_wait_and_ttl_expiry(self):
        sim = PendingDeletionHardenedSim(known_accounts=1, mapped_accounts=1)
        sim.import_preview(100, 500, 1, "m1", now=100.0)
        sim.receive_delete(1, 0, ts=101.0)
        sim.clear_pending(100)
        sim.confirm_account(100, now=102.0)
        self.assertEqual(len(sim.deleted_log), 0)

        sim2 = PendingDeletionHardenedSim(known_accounts=1, mapped_accounts=1)
        sim2.receive_delete(8, 0, ts=100.0)
        sim2.confirm_account(100, now=200.0)
        self.assertIn("PendingDeletionExpired", sim2.events)

    def test_two_flushes_and_100_events_and_banner_off(self):
        sim = PendingDeletionHardenedSim(known_accounts=1, mapped_accounts=1)
        sim.banner_enabled = False
        for i in range(1, 101):
            sim.import_preview(100, 500, i, f"t{i}", now=100.0)
            sim.receive_delete(i, 0, ts=101.0)
        sim.confirm_account(100, now=102.0)
        sim.flush(103.0, "preview_imported")
        self.assertEqual(len(sim.deleted_log), 100)
        self.assertEqual(len(sim.banners), 0)


if __name__ == "__main__":
    unittest.main()
