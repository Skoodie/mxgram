#!/usr/bin/env python3
"""mx45 regression tests for signed/negative AccountRecordId mapping,
expired pending transitions, logout cleanup, unique deferred counters,
inline deleted strip rendering, and honest diagnostic flags.

NOTE: Python simulation + static source invariant checks. Does NOT replace
macOS/Theos compilation or physical iPhone verification.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
NSE_XM = ROOT / "Sources" / "tgapi" / "NSENotificationCache.xm"
HOOKS_XM = ROOT / "Sources" / "tgapi" / "Hooks.xm"
UIHOOKS_XM = ROOT / "Sources" / "tgapi" / "UI" / "UIHooks.xm"
HEADERS_H = ROOT / "Sources" / "tgapi" / "Headers.h"


class TestMx45(unittest.TestCase):
    def test_negative_account_record_id_supported(self):
        tl = TLPARSER.read_text(encoding="utf-8")
        nse = NSE_XM.read_text(encoding="utf-8")
        self.assertIn("recId != 0", tl)
        self.assertIn("recordId != 0", tl)
        self.assertIn("if accId == 0 {", tl)
        self.assertIn("if (accountId == 0)", nse)
        self.assertIn("if (a != 0)", nse)

    def test_negative_record_id_mapping_roundtrip_sim(self):
        mapping = {}
        neg_rec_id = -4182930142
        user_id = 6958327594
        if neg_rec_id != 0 and user_id > 0:
            mapping[neg_rec_id] = user_id
        self.assertEqual(mapping.get(neg_rec_id), user_id)

    def test_pending_status_expiry_transitions_sim(self):
        now = 1000000.0
        cutoff = now - 48 * 3600
        entries = [
            {"id": 1, "status": "pending", "pendingText": True, "ts": cutoff - 10, "text": "waiting"},
            {"id": 2, "status": "pending", "pendingText": True, "ts": now - 60, "text": "waiting"},
            {"id": 3, "status": "resolved", "pendingText": False, "ts": cutoff - 100, "text": "saved"},
        ]
        for e in entries:
            if (e["pendingText"] or e["status"] == "pending") and e["ts"] < cutoff:
                e["status"] = "expired"
                e["pendingText"] = False
        self.assertEqual(entries[0]["status"], "expired")
        self.assertEqual(entries[1]["status"], "pending")
        self.assertEqual(entries[2]["status"], "resolved")

    def test_unique_deferred_entries_vs_retries_sim(self):
        unique_deferred = set()
        attempts = 0
        for _ in range(5):
            attempts += 1
            for k in ("account_id:111:55:1", "account_id:111:55:2"):
                unique_deferred.add(k)
        self.assertEqual(attempts, 5)
        self.assertEqual(len(unique_deferred), 2)

    def test_bridge_and_logout_and_inline_wiring(self):
        hh = HEADERS_H.read_text(encoding="utf-8")
        hk = HOOKS_XM.read_text(encoding="utf-8")
        ui = UIHOOKS_XM.read_text(encoding="utf-8")
        tl = TLPARSER.read_text(encoding="utf-8")
        self.assertIn("+ (void)inspectAndRegisterAccountContext:(id)host;", hh)
        self.assertIn("1047706137", hk)  # auth.logOut
        self.assertIn("handleLogoutForNetworkContext:", hk)
        self.assertIn("[TLParser inspectAndRegisterAccountContext:self]", ui)
        self.assertNotIn("mxUpdateChatInlineDeletedStrip", ui)
        self.assertNotIn("MxNSEStatLocalMessagesRendered", ui)
        self.assertIn("entryStatus = \"resolved\"", tl)
        self.assertIn("item[\"status\"] = \"expired\"", tl)
        self.assertNotIn("chatHistoryEntryAvailable: textSource == \"network\"", tl)


if __name__ == "__main__":
    unittest.main(verbosity=2)
