#!/usr/bin/env python3
"""Regression test: neutralized deletion ids are removed from the update vector (not replaced by 0)."""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
HOOKS = ROOT / "Sources" / "tgapi" / "Hooks.xm"


class DeletionVectorInvariants(unittest.TestCase):
    def test_neutralized_ids_are_dropped(self):
        src = TLPARSER.read_text(encoding="utf-8")
        fn = src[src.index("private static func neutralizeDeletions("):]
        fn = fn[:fn.index("private static func stripAntiSelfDestruct(")]
        self.assertIn("keptIds.append(id)", fn)
        self.assertIn("continue", fn)
        self.assertNotIn("return 0", fn)
        self.assertIn("guard kept != ids else { return nil }", fn)

    def test_diagnostics_present(self):
        src = TLPARSER.read_text(encoding="utf-8")
        self.assertIn('"Deletion update rewritten", reason: "cloud"', src)
        self.assertIn('"Deletion update rewritten", reason: "channel"', src)
        self.assertIn('"Stripped wrapper", reason: "updateShort"', src)
        hooks = HOOKS.read_text(encoding="utf-8")
        self.assertIn("parseMessage stripped payload", hooks)


if __name__ == "__main__":
    unittest.main()
