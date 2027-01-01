#!/usr/bin/env python3
"""mx73 live-account/logout/trace regression checks.

Static checks assert source invariants; model tests mirror the account-state
and pending-owner decision rules. Windows has no Swift/ObjC toolchain.
"""
from __future__ import annotations

import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


def fn(src: str, start: str, end: str) -> str:
    i = src.index(start)
    return src[i:src.index(end, i)]


class LogoutContextChecks(unittest.TestCase):
    def setUp(self):
        self.tl = read("Sources/tgapi/TLParser.swift")
        self.hooks = read("Sources/tgapi/Hooks.xm")
        self.logger = read("Sources/tgapi/Logger/Logger.m")
        self.headers = read("Sources/tgapi/Headers.h")

    def test_network_context_to_user_mapping_and_logout(self):
        self.assertIn("networkContextToUserId = NSMapTable<AnyObject, NSNumber>.weakToStrongObjects()", self.tl)
        self.assertIn("registerNetworkContext(netCtx, userId: data.id)", self.tl)
        self.assertIn("registerNetworkContext(netCtx, userId: userId)", self.tl)
        self.assertIn("@objc static func accountIdForNetworkContext", self.tl)
        self.assertIn("@objc static func handleLogoutForNetworkContext", self.tl)
        self.assertIn("scheduleLiveAccountReconcile()", self.tl)
        logout = fn(self.tl, "@objc static func handleLogoutForNetworkContext", "private static func scheduleLiveAccountReconcile")
        self.assertIn("let uid = accountIdForNetworkContext(networkContext)", logout)
        self.assertNotIn("MxLastKnownUserId", logout)
        self.assertIn("clearAccountMapping(forUserId: uid)", logout)
        self.assertIn("unknown_network_context", logout)

    def test_early_transport_binding_and_raw_fallback(self):
        self.assertEqual(self.hooks.count("owner != [TLParser confirmedActiveAccountId]"), 2)
        self.assertIn("bindNetworkContext:context usagePath:path", self.hooks)
        self.assertIn("mappedUserId(forAccountRecordId: recordId)", self.tl)
        self.assertIn("invalidateNetworkContexts(for: userId)", self.tl)
        self.assertIn("neutralizePayload(toUse, antiRev, antiSD, networkContext)", self.hooks)
        self.assertIn("uncompressed, antiRevoke, antiSelfDestruct, networkContext", self.hooks)
        raw = fn(self.tl, "@objc static func processRawDeletion", "private static func rememberDeletion")
        self.assertIn("guard owner > 0 else { return false }", raw)
        self.assertNotIn("currentAccountId()", raw)

    def test_device_model_is_set_before_request_decoration(self):
        env = fn(self.hooks, "%hook MTApiEnvironment", "%hook MTRequest")
        self.assertIn("initWithDeviceModelName:", env)
        self.assertIn("atomic_load(&sMxFakeDeviceEnabled)", env)
        self.assertIn("stringForKey:kFakeDeviceName", env)
        self.assertIn("return %orig(name);", env)
        self.assertIn("return %orig;", env)
        self.assertNotIn("kFakeDeviceName", fn(self.hooks, "%hook MTRequest", "static id mxContextForService"))

    def test_hooks_logout_uses_request_service_context(self):
        add_req = fn(self.hooks, "- (void)addRequest : (MTRequest *)request", "mxRecordRequestOutcome(request)")
        self.assertIn("case 1047706137:", add_req)
        self.assertIn("[TLParser handleLogoutForNetworkContext:mxContextForService(self)]", add_req)
        set_payload = fn(self.hooks, "- (void)setPayload:", "static id mxContextForService")
        logout_case = fn(set_payload, "case 1047706137:", "break;")
        self.assertNotIn("confirmedActiveAccountId", logout_case)
        self.assertNotIn("clearAccountMappingForUserId", logout_case)
        self.assertIn("handleLogoutForNetworkContext", self.headers)
        self.assertIn("reconcileLiveAccountsFromDisk", self.headers)
        ctor = fn(self.hooks, "%ctor {", "\n}\n")
        self.assertIn("loadPersistedIds", ctor)
        self.assertIn("[TLParser reconcileLiveAccountsFromDisk]", ctor)

    def test_live_accounts_on_disk_and_pending_count(self):
        self.assertIn("private static func existingAccountRecordIdsOnDisk", self.tl)
        self.assertIn("private static func liveAccountIdsOnDisk", self.tl)
        self.assertIn('appendingPathComponent("telegram-data", isDirectory: true)', self.tl)
        self.assertIn('name.hasPrefix("account-")', self.tl)
        self.assertIn('guard let existing = existingAccountRecordIdsOnDisk(), !existing.isEmpty else { return }', self.tl)
        flush = fn(self.tl, "private static func flushPendingDeletions", "@objc static func shouldKeepDeletedId")
        self.assertIn("let liveCount = liveAccountIdsOnDisk()?.count", flush)
        self.assertIn("let knownCount = liveCount ?? max(MxProtectionKnownAccountIds().count, mappedDistinctCount)", flush)
        reconcile = fn(self.tl, "@objc static func reconcileLiveAccountsFromDisk", "@objc static func handleLogoutForNetworkContext")
        self.assertIn("MxProtectionRemoveKnownAccountId(uid)", reconcile)
        self.assertIn("clearSelfDestructIds(forAccountId: uid)", reconcile)
        self.assertIn("persistAccountMappingLocked()", reconcile)

    def test_diagnostics_and_trace_gaps_fixed(self):
        report = fn(self.logger, "NSString *MxTestRecorderBuildReport", "NSBundle *mb")
        self.assertIn("MxProtectionRefreshDiagStats()", report)
        setter = fn(self.logger, "void MxDebugLogSetProtectionStatValue", "void MxDebugLogSetProtectionStringStat")
        self.assertNotIn("MxDebugLogIsEnabled", setter)
        delete_trace = fn(self.logger, "void MxTestRecorderTraceDelete", "void MxTestRecorderTraceJournal")
        self.assertIn("if (!MxTestRecorderIsActive()) return;", delete_trace)
        self.assertNotIn("!opId", delete_trace)
        resolve = fn(self.tl, "private static func mxTraceResolvePeer", "private static func mxTraceOp")
        self.assertIn("for (key, _) in _msgTextSnapshots", resolve)
        self.assertIn("for entry in _deletedLogCache", resolve)


class LiveOwnerModel(unittest.TestCase):
    def test_logout_prunes_stale_account_and_mapping(self):
        mapping = {10: 100, 20: 200}
        known = {100, 200}
        existing_dirs = {10}  # account-20 removed after logout B
        stale = {rec: uid for rec, uid in mapping.items() if rec not in existing_dirs}
        for rec in stale:
            mapping.pop(rec)
        for uid in stale.values():
            known.discard(uid)
        live = {uid for rec, uid in mapping.items() if rec in existing_dirs}
        self.assertEqual(live, {100})
        self.assertEqual(known, {100})
        self.assertEqual(mapping, {10: 100})

    def test_known_count_uses_live_accounts_not_historical(self):
        # Historical registry still mentions two; only one live directory exists.
        historical = {100, 200}
        live_dirs = {100}
        known_count = len(live_dirs) if live_dirs else len(historical)
        self.assertEqual(known_count, 1)
        # With two live accounts it stays ambiguous.
        live_dirs_two = {100, 200}
        self.assertGreater(len(live_dirs_two), 1)

    def test_sole_live_account_can_resolve_snapshot(self):
        active_acc = 100
        snapshots = {(100, 7): {"peer": 55}}
        live_accounts = {100}
        item_account = 0
        if item_account > 0:
            owner = item_account
        elif len(live_accounts) > 1:
            owner = -1
        else:
            owner = active_acc if (active_acc, 7) in snapshots else None
        self.assertEqual(owner, 100)
        # With two live accounts the same unscoped delete remains ambiguous.
        live_accounts = {100, 200}
        owner = -1 if len(live_accounts) > 1 else active_acc
        self.assertEqual(owner, -1)


if __name__ == "__main__":
    unittest.main()
