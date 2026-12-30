import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class TestMx55NseDiagnostics(unittest.TestCase):
    def test_nse_remove_delivered_hook_is_diagnostic_only(self):
        nse = read("Sources/tgapi/NSENotificationCache.xm")
        self.assertIn("%hook UNUserNotificationCenter", nse)
        self.assertIn("removeDeliveredNotificationsWithIdentifiers:", nse)
        self.assertIn("nse_delivered_removed", nse)
        self.assertIn("center_api_ambiguous", nse)
        # Must NEVER treat removeDeliveredNotifications as a confirmed deletion marker
        start = nse.index("%hook UNUserNotificationCenter")
        end = nse.index("%end // MxNSECacheHooks", start)
        block = nse[start:end]
        self.assertNotIn("mxNSEPersistCachedMessage", block)
        self.assertNotIn("deletedIds", block)
        self.assertNotIn("delete:", block)
        self.assertIn("%orig(identifiers);", block)

    def test_existing_mx54_invariants_preserved(self):
        tl = read("Sources/tgapi/TLParser.swift")
        self.assertIn('DispatchQueue(label: "com.mx.pendingDeletions")', tl)
        self.assertIn("if knownAccountCount > 1 {", tl)
        self.assertIn("enum DeleteRecordResult", tl)
        self.assertIn("opaque_payload", read("Sources/tgapi/NSENotificationCache.xm"))


if __name__ == "__main__":
    unittest.main()
