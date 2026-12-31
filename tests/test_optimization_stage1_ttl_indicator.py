#!/usr/bin/env python3
"""Stage 1 regression tests for P1-2 (applyTTLIndicator / stripTTLMessage).

These are host-side static/logic checks. They do NOT replace Swift compilation
or physical iPhone verification.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"


def read_tlparser() -> str:
    return TLPARSER.read_text(encoding="utf-8")


class ApplyTtlIndicatorSourceInvariants(unittest.TestCase):
    def test_early_return_preserves_entities_when_not_applying(self):
        src = read_tlparser()
        start = src.index("private static func applyTTLIndicator(")
        end = src.index("private static func stripTTLMessage(", start)
        fn = src[start:end]
        self.assertIn("guard shouldApply else { return (message, entities) }", fn)
        # The early return must come before the HideDisappearingLabel branch
        # and before `var newEntities = entities ?? []`.
        self.assertLess(fn.index("guard shouldApply else"), fn.index("MxHideDisappearingLabel"))
        self.assertLess(fn.index("guard shouldApply else"), fn.index("entities ?? []"))

    def test_modified_compares_effective_entity_counts(self):
        src = read_tlparser()
        start = src.index("private static func stripTTLMessage(")
        end = src.index("// Only the users vector attached to THIS batch", start)
        fn = src[start:end]
        self.assertIn("data.entities?.count ?? 0", fn)
        self.assertIn("newEntities?.count ?? 0", fn)
        self.assertNotIn("newEntities?.count != data.entities?.count", fn)


class ApplyTtlIndicatorLogicModel(unittest.TestCase):
    """Mirrors the fixed Swift logic for entity-count comparison."""

    @staticmethod
    def effective_count(entities):
        return 0 if entities is None else len(entities)

    def test_nil_entities_not_modified(self):
        # Before the fix: newEntities became [] -> 0 != nil -> modified True.
        # After the fix: both sides normalize to 0 -> modified False.
        self.assertEqual(self.effective_count(None), self.effective_count(None))
        self.assertEqual(self.effective_count(None), self.effective_count([]))

    def test_nonempty_entities_still_detected(self):
        self.assertNotEqual(self.effective_count(None), self.effective_count(["bold"]))


if __name__ == "__main__":
    unittest.main()
