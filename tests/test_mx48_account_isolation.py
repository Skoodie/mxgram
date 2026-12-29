#!/usr/bin/env python3
"""mx48 regression tests for full account isolation of deleted & edited logs,
EditKey v2 (accountId:peer:id), scoped counters, scoped clear with mid-action
account-switch guard, legacy unscoped preservation, mx47 UI preservation
(compact trash pill kept, wide strip remains removed), and Account Isolation stats.

NOTE: Python simulation + static source invariant checks. Does NOT replace
macOS/Theos compilation or physical iPhone verification.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
MX_M = ROOT / "Sources" / "tgapi" / "UI" / "Mx.m"
UIHOOKS_XM = ROOT / "Sources" / "tgapi" / "UI" / "UIHooks.xm"
CONST_H = ROOT / "Sources" / "tgapi" / "Constants.h"
HEADERS_H = ROOT / "Sources" / "tgapi" / "Headers.h"
LOGGER_H = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.h"
LOGGER_M = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.m"
TWEAK_H = ROOT / "Sources" / "tgapiC" / "include" / "Tweak.h"


class ScopedJournalModel:
    def __init__(self):
        self.deleted = []
        self.edited = []
        self.edit_history = {}  # (acc, peer, id) -> [versions]

    def add_deleted(self, acc, peer, msg_id, text):
        self.deleted.append({"accountId": acc, "peer": peer, "id": msg_id, "text": text})

    def add_edited(self, acc, peer, msg_id, old_t, new_t):
        self.edited.append({"accountId": acc, "peer": peer, "id": msg_id, "oldText": old_t, "newText": new_t})
        k = (acc, peer, msg_id)
        if k not in self.edit_history:
            self.edit_history[k] = [old_t]
        self.edit_history[k].append(new_t)

    def deleted_for(self, acc):
        return [] if acc <= 0 else [e for e in self.deleted if e["accountId"] == acc]

    def edited_for(self, acc):
        return [] if acc <= 0 else [e for e in self.edited if e["accountId"] == acc]

    def clear_deleted_for(self, acc):
        if acc > 0:
            self.deleted = [e for e in self.deleted if e["accountId"] != acc]

    def clear_edited_for(self, acc):
        if acc > 0:
            self.edited = [e for e in self.edited if e["accountId"] != acc]
            self.edit_history = {k: v for k, v in self.edit_history.items() if k[0] != acc}


class TestMx48AccountIsolation(unittest.TestCase):
    def test_two_accounts_deleted_and_edited_isolated(self):
        m = ScopedJournalModel()
        m.add_deleted(100, 55, 1, "A1")
        m.add_deleted(100, 55, 2, "A2")
        m.add_deleted(200, 55, 1, "B1")
        m.add_edited(100, 55, 10, "a-old", "a-new")
        m.add_edited(200, 55, 10, "b-old", "b-new")
        self.assertEqual([e["text"] for e in m.deleted_for(100)], ["A1", "A2"])
        self.assertEqual([e["text"] for e in m.deleted_for(200)], ["B1"])
        self.assertEqual([e["newText"] for e in m.edited_for(100)], ["a-new"])
        self.assertEqual([e["newText"] for e in m.edited_for(200)], ["b-new"])
        self.assertEqual(m.deleted_for(0), [])
        self.assertEqual(m.edited_for(0), [])

    def test_scoped_clear_preserves_other_account_and_legacy(self):
        m = ScopedJournalModel()
        m.add_deleted(0, 55, 9, "legacy")
        m.add_deleted(100, 55, 1, "A1")
        m.add_deleted(200, 55, 1, "B1")
        m.add_edited(100, 55, 2, "a1", "a2")
        m.add_edited(200, 55, 2, "b1", "b2")
        m.clear_deleted_for(100)
        m.clear_edited_for(200)
        self.assertEqual(m.deleted_for(100), [])
        self.assertEqual([e["text"] for e in m.deleted_for(200)], ["B1"])
        self.assertEqual(len([e for e in m.deleted if e["accountId"] == 0]), 1)
        self.assertEqual(m.edited_for(200), [])
        self.assertEqual([e["newText"] for e in m.edited_for(100)], ["a2"])

    def test_edit_key_v2_and_legacy_parsing(self):
        tl = TLPARSER.read_text(encoding="utf-8")
        self.assertIn("let accountId: Int64", tl)
        self.assertIn('accountId > 0 ? "\\(accountId):\\(peer):\\(id)" : "\\(peer):\\(id)"', tl)
        self.assertIn("parts.count == 3", tl)
        self.assertIn("parts.count == 2", tl)
        self.assertIn("self.accountId = 0", tl)

    def test_source_wiring_mx48(self):
        tl = TLPARSER.read_text(encoding="utf-8")
        mx = MX_M.read_text(encoding="utf-8")
        hh = HEADERS_H.read_text(encoding="utf-8")
        lh = LOGGER_H.read_text(encoding="utf-8")
        lm = LOGGER_M.read_text(encoding="utf-8")
        th = TWEAK_H.read_text(encoding="utf-8")
        ui = UIHOOKS_XM.read_text(encoding="utf-8")
        ch = CONST_H.read_text(encoding="utf-8")

        # Account-scoped APIs & headers
        for decl in (
            "+ (NSArray<NSDictionary *> *)deletedMessagesLogForAccountId:(int64_t)accountId;",
            "+ (void)clearDeletedMessagesLogForPeer:(int64_t)peer accountId:(int64_t)accountId;",
            "+ (NSArray<NSDictionary *> *)editedMessagesLogForAccountId:(int64_t)accountId;",
            "+ (void)clearEditedMessagesLogForAccountId:(int64_t)accountId;",
        ):
            self.assertIn(decl, hh)

        self.assertIn("deletedMessagesLogForAccountId:", mx)
        self.assertIn("editedMessagesLogForAccountId:", mx)
        self.assertIn("clearDeletedMessagesLogForAccountId:", mx)
        self.assertIn("clearEditedMessagesLogForAccountId:", mx)
        self.assertIn("currentAcc != expectedAccountId", mx)
        self.assertNotIn("[TLParser allDeletedMessagesLog]", mx)
        self.assertNotIn("[TLParser allEditedMessagesLog]", mx)
        self.assertNotIn("[TLParser clearDeletedMessagesLog];", mx)
        self.assertNotIn("[TLParser clearEditedMessagesLog];", mx)

        # Account Isolation stats
        self.assertIn("MxDebugLogRecordAccountStat", lh)
        self.assertIn("MxDebugLogRecordAccountStat", th)
        self.assertIn("--- Account Isolation Statistics ---", lm)
        self.assertIn("CrossAccountEntriesExcluded:", lm)
        self.assertIn("ScopedClearOperations:", lm)
        self.assertIn("MxAccountDidChange", tl)

        # mx47 UI strictly preserved (NO wide strip restored!)
        self.assertIn("kShowDeletedPill", ch)
        self.assertIn("mxUpdateChatDeletedPill", ui)
        self.assertNotIn("mxUpdateChatInlineDeletedStrip", ui)
        self.assertNotIn("kMxChatInlineDeletedStripTag", ui)
        self.assertNotIn("kShowDeletedInChat", ch)
        self.assertNotIn("kShowDeletedBadge", ch)
        self.assertNotIn("kShowDeletedSource", ch)


if __name__ == "__main__":
    unittest.main(verbosity=2)
