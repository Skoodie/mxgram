#!/usr/bin/env python3
"""Stage 7 regression tests for P1-18, P1-15, P1-5 (shared defaults) and P1-7 (edit history file + dual-write).

Host-side static/logic checks only; they do NOT compile Swift/ObjC or verify device behavior.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
SIDELOAD = ROOT / "Sources" / "tgapi" / "SideloadAppGroupFix.xm"


class Stage7Invariants(unittest.TestCase):
    def setUp(self):
        self.src = TLPARSER.read_text(encoding="utf-8")

    def test_nse_marker_guard_accepts_auto_delete(self):
        idx = self.src.index('if itemKey.hasPrefix("delete:")')
        block = self.src[idx:idx + 500]
        self.assertIn('defaults.bool(forKey: "MxAntiRevoke")', block)
        self.assertIn('defaults.bool(forKey: "MxAntiAutoDelete")', block)

    def test_remember_deletion_parses_id_without_split(self):
        self.assertIn("private static func deletedIdsKeyMessageId(_ key: String) -> Int32", self.src)
        body = self.src[self.src.index("private static func rememberDeletion("):]
        body = body[:body.index("private static func scheduleDeletedIdsPersist(")]
        self.assertNotIn("split(separator:", body)
        self.assertIn("deletedIdsKeyMessageId($0) < deletedIdsKeyMessageId($1)", body)

    def test_shared_defaults_cached(self):
        s = SIDELOAD.read_text(encoding="utf-8")
        fn = s[s.index("NSUserDefaults *mxSharedAppGroupDefaults(void)"):]
        fn = fn[:fn.index("static void mxSyncBoolIfChanged")]
        self.assertIn("static NSUserDefaults *cached", fn)
        self.assertIn("@synchronized(cacheLock)", fn)
        self.assertIn("isEqualToString:group", fn)

    def test_edit_history_file_with_legacy_fallback_and_dual_write(self):
        self.assertIn('private static let editHistoryFileName = "edit_history.json"', self.src)
        load = self.src[self.src.index("private static func loadEditHistory()"):]
        load = load[:load.index("private static var _editHistoryPersistPending")]
        # file first, then legacy UserDefaults, then 1.4.3 legacy migration
        self.assertIn('mxLoadJSON(editHistoryFileName', load)
        self.assertLess(load.index("mxLoadJSON(editHistoryFileName"), load.index("dictionary(forKey: editUdKey)"))
        self.assertIn("applyLoadedEditHistory", load)
        write = self.src[self.src.index("private static func writeEditHistoryLocked()"):]
        write = write[:write.index("private static func scheduleEditPersistLocked()")]
        self.assertIn("mxWriteJSONNow(payload, name: editHistoryFileName)", write)
        self.assertIn("UserDefaults.standard.set(pending.0, forKey: editUdKey)", write)
        self.assertIn("UserDefaults.standard.set(pending.1, forKey: editDateUdKey)", write)


class RollbackDualWriteModel(unittest.TestCase):
    def test_rollback_sees_new_records(self):
        legacy = {}
        file = {}

        def persist(versions, dates):
            file["versions"] = versions
            file["dates"] = dates
            legacy["versions"] = versions
            legacy["dates"] = dates

        persist({"acc:peer:1": ["A", "B"]}, {"acc:peer:1": 10})
        # old build reads legacy keys only -> sees the latest edit
        self.assertEqual(legacy["versions"], {"acc:peer:1": ["A", "B"]})
        self.assertEqual(file["versions"], legacy["versions"])


if __name__ == "__main__":
    unittest.main()
