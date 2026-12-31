#!/usr/bin/env python3
"""Stage 6 regression tests for P1-17 (feature flag snapshot) and P1-1 (parsed-path gating / single gzip).

Host-side static/logic checks only; they do NOT compile Swift/ObjC or verify runtime behavior.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
HOOKS = ROOT / "Sources" / "tgapi" / "Hooks.xm"
HEADERS = ROOT / "Sources" / "tgapi" / "Headers.h"


class FeatureFlagSnapshotInvariants(unittest.TestCase):
    def setUp(self):
        self.src = TLPARSER.read_text(encoding="utf-8")

    def test_snapshot_and_refresh_wired(self):
        self.assertIn("private struct MxFeatureFlags", self.src)
        self.assertIn("@objc static func refreshFeatureFlags()", self.src)
        self.assertIn("private static func featureFlags() -> MxFeatureFlags", self.src)
        hooks = HOOKS.read_text(encoding="utf-8")
        self.assertIn("[TLParser refreshFeatureFlags];", hooks)
        self.assertGreaterEqual(hooks.count("[TLParser refreshFeatureFlags];"), 2)
        self.assertIn("+ (void)refreshFeatureFlags;", HEADERS.read_text(encoding="utf-8"))

    def test_hot_path_accessors_use_snapshot(self):
        self.assertIn("return featureFlags().antiEdit", self.src)
        self.assertIn("return featureFlags().showSensitiveContent", self.src)
        self.assertIn("return featureFlags().showBlockedChats", self.src)
        # Profile tracking is gated per account (off for unconfigured accounts);
        # the snapshot still carries the legacy flag for parse-path selection.
        self.assertIn("f.profileChangesLog = d.bool(forKey: \"MxProfileChangesLog\")", self.src)
        self.assertIn("@objc static func profileTrackingMode(forAccountId accountId: Int64) -> Int", self.src)
        self.assertIn("return featureFlags().ownIdKnown", self.src)
        # stripTTLMessage / stripNoForwards / neutralizeDeletions use the snapshot.
        for marker in ("private static func stripTTLMessage(",
                       "private static func stripNoForwards(",
                       "private static func neutralizeDeletions("):
            start = self.src.index(marker)
            block = self.src[start:start + 900]
            self.assertIn("featureFlags()", block, marker)
            self.assertNotIn('UserDefaults.standard.bool(forKey: "MxAntiSelfDestruct")', block, marker)


class ParsedPathGatingInvariants(unittest.TestCase):
    def setUp(self):
        self.src = TLPARSER.read_text(encoding="utf-8")
        self.hooks = HOOKS.read_text(encoding="utf-8")

    def test_parse_status_is_reported(self):
        self.assertIn("parsedFlag: UnsafeMutablePointer<Bool>? = nil", self.src)
        self.assertIn("parsedFlag?.pointee = true", self.src)
        self.assertIn("@objc static func handleResponse(_ data: NSData, functionID: NSNumber, didParse: UnsafeMutablePointer<ObjCBool>?)", self.src)
        self.assertIn("@objc static func stripAntiSelfDestruct(_ data: NSData, didParse: UnsafeMutablePointer<ObjCBool>?)", self.src)
        headers = HEADERS.read_text(encoding="utf-8")
        self.assertIn("didParse:(BOOL *)didParse", headers)

    def test_raw_scan_only_when_not_parsed(self):
        self.assertIn("[TLParser handleResponse:uncompressed functionID:functionIDNumber didParse:&didParse networkContext:networkContext]", self.hooks)
        self.assertIn("if (!didParse && !parsed && (antiRev || antiSD))", self.hooks)
        # parseMessage: single decompression and raw fallback only when parser did not handle it.
        start = self.hooks.index("- (id)parseMessage : (NSData *)data")
        end = self.hooks.index("%end", start)
        body = self.hooks[start:end]
        self.assertEqual(body.count("mxDecompressIfGzip("), 1)
        self.assertIn("[TLParser stripAntiSelfDestruct:uncompressed didParse:&didParse networkContext:networkContext]", body)
        self.assertIn("if (!parsed && (antiRevoke || antiSelfDestruct))", body)
        self.assertLess(body.index("stripAntiSelfDestruct:uncompressed didParse"), body.index("neutralizePayload("))


class ParsedGatingModel(unittest.TestCase):
    def test_scan_skipped_for_parsed_response(self):
        def should_scan(parsed_data, did_parse):
            return (not did_parse) and (parsed_data is None)

        self.assertFalse(should_scan(None, True))    # parsed, unchanged
        self.assertFalse(should_scan(b"patched", True))  # parsed, changed
        self.assertTrue(should_scan(None, False))    # unparsed fallback


if __name__ == "__main__":
    unittest.main()
