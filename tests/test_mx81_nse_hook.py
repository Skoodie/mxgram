"""MX-81 diagnostic fallback contracts and explicitly labelled host models.

These tests do not execute the iOS probe, prove Swift ABI/ARC compatibility,
compile Logos, or demonstrate pre-Postbox capture on a physical iPhone.
"""
from itertools import product
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def section(text, start, end):
    offset = text.index(start)
    return text[offset:text.index(end, offset + len(start))]


def resolve_owner_model(raw_account, namespace, mapping):
    """HOST MODEL of existing namespace resolution, with no foreground input."""
    if raw_account == 0:
        return 0
    if namespace == "tg_user_id" and raw_account > 0:
        return raw_account
    candidate = mapping.get(str(raw_account), 0)
    return candidate if candidate > 0 else 0


class MX81NSEHookTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.nse = read("Sources/tgapi/NSENotificationCache.xm")
        cls.tl = read("Sources/tgapi/TLParser.swift")
        cls.policy = read("Sources/tgapi/MxProtectionPolicy.m")

    def guard(self):
        return section(self.nse, "static NSString *mxNSEPreDeleteDisabledReason(",
                       "static void mxNSERecordDiagEx(")

    def test_probe_rejects_other_processes_before_symbol_lookup(self):
        guard = self.guard()
        for exact_name in ("app.swiftgram.ios.NotificationService",
                           "NotificationServiceExtensionv1.appex", "PlugIns",
                           "NotificationServiceExtensionv1", "app.swiftgram.ios"):
            self.assertIn('@"' + exact_name + '"', guard)
        self.assertIn('return @"unsupported_process"', guard)
        self.assertLess(guard.index('return @"unsupported_process"'),
                        guard.index("mxNSELoadedSymbolMatchesImage("))

    def test_version_and_build_are_exact_for_host_and_extension(self):
        guard = self.guard()
        versions = section(guard, "for (NSBundle *bundle in @[extension, host])", "#if")
        self.assertIn('[bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] isEqual:@"13.5.1"', versions)
        self.assertIn('[bundle objectForInfoDictionaryKey:@"CFBundleVersion"] isEqual:@"374"', versions)
        self.assertIn('return @"unsupported_version"', guard)
        self.assertLess(guard.index('return @"unsupported_version"'),
                        guard.index("mxNSELoadedSymbolMatchesImage("))

    def test_unsupported_architecture_stays_disabled(self):
        guard = self.guard()
        self.assertIn("__arm64__", guard)
        self.assertIn("__arm64e__", guard)
        self.assertIn('@"unsupported_arch"', guard)

    def test_symbol_probe_uses_only_already_loaded_exact_image(self):
        lookup = section(self.nse, "static BOOL mxNSELoadedSymbolMatchesImage(",
                         "static NSString *mxNSEPreDeleteDisabledReason(")
        self.assertIn("RTLD_NOLOAD", lookup)
        self.assertIn("RTLD_LAZY", lookup)
        self.assertIn("dlopen(", lookup)
        self.assertIn("dlsym(", lookup)
        self.assertIn("dladdr(", lookup)
        self.assertIn("dlclose(", lookup)
        self.assertIn("dli_fname", lookup)
        self.assertNotIn("RTLD_DEFAULT", lookup)
        self.assertNotIn("RTLD_NEXT", lookup)
        self.assertNotIn("MSFindSymbol(NULL", lookup)
        self.assertIn("isEqualToString:", lookup)

    def test_missing_delete_or_read_symbol_fails_closed(self):
        guard = self.guard()
        self.assertIn('@"delete_symbol_unavailable"', guard)
        self.assertIn('@"read_symbol_unavailable"', guard)
        self.assertIn("dispatch_once(", guard)
        self.assertEqual(guard.count("mxNSELoadedSymbolMatchesImage("), 2)
        self.assertLess(guard.index('@"delete_symbol_unavailable"'),
                        guard.index('@"abi_owner_unverified"'))
        self.assertLess(guard.index('@"read_symbol_unavailable"'),
                        guard.index('@"abi_owner_unverified"'))

    def test_symbol_presence_cannot_enable_or_invoke_swift_hook(self):
        guard = self.guard()
        self.assertIn('reason = @"abi_owner_unverified"', guard)
        self.assertIn("return reason;", guard)
        self.assertNotIn("return nil", guard)
        self.assertNotIn("%init", guard)
        for unsafe_install in ("%hookf(", "MSHookFunction(", "LHHookFunctions(",
                               "mach_vm_write(", "vm_protect("):
            self.assertNotIn(unsafe_install, self.nse)
        # The diagnostic gate neither resolves an owner nor touches pending data.
        for forbidden in ("currentAccountId(", "MxLastKnownUserId", "pending_cache.json",
                          "mxNSEPersistCachedMessage(", "unsafeBitCast("):
            self.assertNotIn(forbidden, guard)

    def test_status_reuses_existing_coordinated_diagnostic_write(self):
        diag = section(self.nse, "static void mxNSERecordDiagEx(",
                       "static void mxNSERecordDiag(")
        self.assertLess(diag.index("if (!mxNSEDiagAllowed()) return"),
                        diag.index("mxNSEPreDeleteDisabledReason("))
        self.assertEqual(diag.count("coordinateWritingItemAtURL:"), 1)
        self.assertEqual(diag.count("writeToURL:"), 1)
        self.assertIn("NSDataWritingAtomic", diag)
        self.assertIn("kMxNSEMaxDiagEntries", diag)
        self.assertIn("kMxNSEMaxDiagBytes", diag)
        added_record = section(diag, "if (!hasPreDeleteStatus)", "NSMutableDictionary *rec")
        self.assertIn('@"event": @"NSE pre-delete disabled"', added_record)
        self.assertIn('@"reason": preDeleteReason', added_record)
        for private_key in ('@"op"', '@"text"', '@"accountId"', '@"peer"',
                            '@"msgId"', "corrId", "userInfo"):
            self.assertNotIn(private_key, added_record)
        diag_gate = section(self.nse, "static BOOL mxNSEDiagAllowed(",
                            "static NSString *mxNSEProbeValueType(")
        self.assertIn('@"MxDiagSessionEnabled"', diag_gate)
        self.assertIn("mask & MxLogCatNSE", diag_gate)

    def test_existing_completion_remains_once_with_independent_deadline(self):
        self.assertIn("atomic_flag_test_and_set(&_delivered)", self.nse)
        self.assertIn("kMxNSEWriteTimeoutMs = 1500", self.nse)
        deadline = section(self.nse,
                           "dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kMxNSEWriteTimeoutMs",
                           "// Perform persistence BEFORE")
        self.assertIn("dispatch_get_global_queue", deadline)
        self.assertNotIn("mxNSECacheQueue()", deadline)
        expiry = section(self.nse, "- (void)serviceExtensionTimeWillExpire", "%end")
        self.assertIn("mxNSEDrainActiveCalls()", expiry)
        self.assertIn("[call tryDeliver:call.bestContent]", expiry)
        self.assertIn("%orig;", expiry)

    def test_feature_gate_requires_cache_opt_in_and_delete_feature(self):
        guard = self.guard()
        self.assertIn('@"MxBackgroundNotificationCache"', guard)
        self.assertIn('@"MxAntiRevoke"', guard)
        self.assertIn('@"MxAntiAutoDelete"', guard)
        self.assertNotIn('@"MxAntiEdit"', guard)
        self.assertIn('@"feature_disabled"', guard)
        deletion = section(self.nse, "static BOOL mxNSEHandleDeletion(",
                           "static void mxNSEProcessDeliveredContent(")
        self.assertRegex(deletion, r'if \(!\[shared boolForKey:@"MxAntiRevoke"\] &&\s*'
                         r'!\[shared boolForKey:@"MxAntiAutoDelete"\]\) return YES;')
        # HOST MODEL: AntiAutoDelete-only is eligible; AntiEdit-only is not.
        for cache, revoke, auto, edit in product((False, True), repeat=4):
            eligible = cache and (revoke or auto)
            self.assertEqual(eligible, cache and not (not revoke and not auto))
            if not revoke and not auto:
                self.assertFalse(eligible, (cache, edit))

    def test_owner_guard_uses_signed_record_mapping_without_foreground(self):
        resolver = section(self.policy, "int64_t MxProtectionResolveMappedUserId(",
                           "MxAccountProtectionMode MxProtectionGetMode(")
        self.assertIn("if (rawAccountId == 0) return 0", resolver)
        self.assertIn('@"MxAccountMappingTable"', resolver)
        self.assertIn('@"tg_user_id"', resolver)
        self.assertNotIn("MxLastKnownUserId", resolver)
        self.assertNotIn("currentAccountId", resolver)
        # HOST MODEL: same peer/message ID provides no owner evidence.
        mapping = {"-9": 100, "44": 200}
        self.assertEqual(resolve_owner_model(-9, "account_id", mapping), 100)
        self.assertEqual(resolve_owner_model(44, "account_id", mapping), 200)
        self.assertEqual(resolve_owner_model(999, "account_id", mapping), 0)
        self.assertEqual(resolve_owner_model(0, "tg_user_id", mapping), 0)
        self.assertEqual(resolve_owner_model(300, "tg_user_id", mapping), 300)
        storage = {(100, 55, 7): "account A fixture", (200, 55, 7): "account B fixture"}
        unknown = resolve_owner_model(999, "account_id", mapping)
        self.assertNotIn((unknown, 55, 7), storage)

    def test_preview_and_marker_remain_distinct_pending_entries(self):
        writer = section(self.nse, "static void mxNSEPersistCachedMessage(",
                         "static BOOL mxNSEHandleDeletion(")
        self.assertIn('@"%@:%lld:%lld:%d"', writer)
        self.assertIn('@"delete:%@:%@"', writer)
        self.assertIn('entry[@"deletedIds"] = deletedIds', writer)
        self.assertIn("NSFileCoordinatorWritingForReplacing", writer)
        self.assertIn("NSDataWritingAtomic", writer)
        importer = section(self.tl, "@objc static func importBackgroundNotificationCache()",
                           "// MARK: - Hot-path feature")
        self.assertLess(importer.index("cacheMessageSnapshotIfMissing("),
                        importer.index("for marker in markers"))
        self.assertLess(importer.index("for marker in markers"),
                        importer.index("if persistNSEImportCheckpoint()"))

    def test_mx10_ack_still_requires_confirmed_checkpoint(self):
        checkpoint = section(self.tl, "private static func persistNSEImportCheckpoint()",
                             "@objc static func importBackgroundNotificationCache()")
        self.assertIn("mxIOWrittenGeneration[name]", checkpoint)
        self.assertIn(">= generation", checkpoint)
        self.assertIn("saved && editSaved && markersSaved", checkpoint)
        importer = section(self.tl, "@objc static func importBackgroundNotificationCache()",
                           "// MARK: - Hot-path feature")
        self.assertLess(importer.index("if persistNSEImportCheckpoint()"),
                        importer.index("keysToRemove.formUnion(keysAwaitingCommit)"))
        self.assertIn("remainingKeys.formUnion(keysAwaitingCommit)", importer)
        ack = importer[importer.index("// Phase 3:"):]
        self.assertIn("let latest", ack)
        self.assertIn("!keysToRemove.contains(k)", ack)

    def test_checkpoint_failure_replay_and_concurrent_append_model(self):
        # HOST MODEL of durable checkpoint/ACK; no iOS implementation is executed.
        preview = {"key": "tg_user_id:100:55:7", "text": "fixture"}
        marker = {"key": "delete:tg_user_id:100:55:7:fixture", "deletedIds": [7]}
        concurrent = {"key": "tg_user_id:200:55:7", "text": "other account fixture"}
        inbox = [preview, marker]
        awaiting = {row["key"] for row in inbox}
        latest = inbox + [concurrent]
        for checkpoint_saved in (False, True):
            removals = awaiting if checkpoint_saved else set()
            kept = [row for row in latest if row["key"] not in removals]
            self.assertIn(concurrent, kept)
            self.assertEqual(kept, [concurrent] if checkpoint_saved else latest)


if __name__ == "__main__":
    unittest.main()
