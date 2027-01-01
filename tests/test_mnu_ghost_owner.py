"""MNU-01 source contracts: stale Ghost UI actions keep their snapshot owner.

Host checks only; account switching in a live UIKit alert needs an iPhone.
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "Sources/tgapi/GhostExceptions.m").read_text(encoding="utf-8")
HEADER = (ROOT / "Sources/tgapi/GhostExceptions.h").read_text(encoding="utf-8")


def method_body(signature):
    tail = SOURCE.split(signature + " {", 1)[1]
    depth = 1
    for index, char in enumerate(tail):
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if not depth:
                return tail[:index]
    raise AssertionError("Unclosed method: " + signature)


class GhostSnapshotOwnerTests(unittest.TestCase):
    def test_explicit_mutations_reject_stale_or_off_main_owner_before_lookup(self):
        resolver = SOURCE.split("static int64_t mxGhostUIAccountId(void) {", 1)[1].split("}", 1)[0]
        self.assertIn("NSThread.isMainThread ? [TLParser confirmedActiveAccountId] : 0", resolver)
        gate = SOURCE.split("static BOOL mxGhostCanMutateUIAccount(int64_t accountId) {", 1)[1].split("}", 1)[0]
        self.assertIn("accountId > 0 && accountId == mxGhostUIAccountId()", gate)
        for signature in (
            "+ (void)removePeerId:(int64_t)peerId accountId:(int64_t)accountId",
            "+ (void)setCustomName:(NSString *)customName forPeerId:(int64_t)peerId accountId:(int64_t)accountId",
        ):
            with self.subTest(signature=signature):
                body = method_body(signature)
                guard = "if (peerId <= 0 || !mxGhostCanMutateUIAccount(accountId)) return;"
                self.assertLess(body.index(guard), body.index("@synchronized(sLock)"))
                self.assertIn("indexOfPeerId(accountId, peerId)", body)
                self.assertNotIn("accountId =", body)
                self.assertIn(signature + ";", HEADER)

    def test_equal_peer_ids_cannot_alias_across_snapshot_owners(self):
        # Every mutation finds the full tuple, never a peer-only index. This
        # distinguishes A[peer=7] from B[peer=7] after an account switch.
        lookup = SOURCE.split("static NSUInteger indexOfPeerId(int64_t accountId, int64_t peerId) {", 1)[1].split("+ (BOOL)containsPeerId:", 1)[0]
        self.assertIn('[sEntries[i][@"accountId"] longLongValue] == accountId', lookup)
        self.assertIn('[sEntries[i][kMxGhostExceptionId] longLongValue] == peerId', lookup)
        self.assertIn("&&", lookup)

    def test_explicit_snapshot_filters_requested_owner_without_rebinding(self):
        body = method_body("+ (NSArray<NSDictionary *> *)allForAccountId:(int64_t)accountId")
        self.assertIn("if (accountId <= 0) return @[];", body)
        self.assertIn('[entry[@"accountId"] longLongValue] == accountId', body)
        self.assertIn("[sEntries filteredArrayUsingPredicate:scope]", body)
        self.assertNotIn("mxGhostUIAccountId", body)
        self.assertNotIn("confirmedActiveAccountId", body)

    def test_compatibility_wrappers_forward_explicit_owner(self):
        self.assertIn("[self removePeerId:peerId accountId:mxGhostUIAccountId()]", method_body("+ (void)removePeerId:(int64_t)peerId"))
        self.assertIn("[self setCustomName:customName forPeerId:peerId accountId:mxGhostUIAccountId()]", method_body("+ (void)setCustomName:(NSString *)customName forPeerId:(int64_t)peerId"))
        self.assertIn("[self allForAccountId:mxGhostUIAccountId()]", method_body("+ (NSArray<NSDictionary *> *)all"))
        network = method_body("+ (BOOL)containsPeerId:(int64_t)peerId accountId:(int64_t)accountId")
        self.assertNotIn("mxGhostUIAccountId", network)
        self.assertIn("mxGhostKey(accountId, peerId)", network)


if __name__ == "__main__":
    unittest.main()
