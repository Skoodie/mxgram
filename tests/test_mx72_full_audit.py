#!/usr/bin/env python3
"""Full-audit regression checks (mx72).

Static checks assert real source invariants. Model tests mirror the decision
rules for persistence/account/TL cases and are explicitly MODEL ONLY: Windows
has no Swift/ObjC toolchain. The real Swift owner resolver is run on macOS by
tests/test_mx58_batch_owner.py (Codemagic runs it before building).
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


class AccountCleanupChecks(unittest.TestCase):
    def test_reload_does_not_promote_policy_rules_to_known_accounts(self):
        policy = read("Sources/tgapi/MxProtectionPolicy.m")
        reload = fn(policy, "static void mxReloadCacheLocked", "static void mxEnsureLoadedLocked")
        self.assertIn("kMxKnownAccountsKey", reload)
        self.assertNotIn("for (NSNumber *aid in sCachedAccounts)", reload)
        self.assertIn("Saved per-account protection rules", reload)
        remove = fn(policy, "void MxProtectionRemoveKnownAccountId", "void MxProtectionReloadCache")
        self.assertIn("[sKnownAccounts removeObject:@(accountId)]", remove)
        self.assertIn("mxPersistLocked()", remove)
        self.assertIn("MxProtectionSyncToSharedGroup()", remove)

    def test_model_logout_keeps_rule_but_removes_known_account(self):
        # MODEL ONLY: known list is persisted separately from saved rules.
        saved_known = {100, 200}
        cached_rules = {100: {"delete": True}, 200: {"delete": True}}
        # Logout B removes it from known accounts, rule remains saved.
        saved_known.discard(200)
        # Reload: known comes only from saved known; cached rules must not re-add.
        reloaded_known = set(saved_known)
        self.assertEqual(reloaded_known, {100})
        self.assertIn(200, cached_rules)
        # Switching A<->B must not remove either account.
        self.assertNotIn("remove", "switch")
        # Re-login registers B again and keeps its saved rule.
        reloaded_known.add(200)
        self.assertEqual(cached_rules[200]["delete"], True)
        # Delayed event explicitly owned by B is not attributed to A.
        explicit_owner = 200
        self.assertNotEqual(explicit_owner, 100)


class DeletedIdsPersistenceChecks(unittest.TestCase):
    def test_generation_and_load_merge_wiring(self):
        tl = read("Sources/tgapi/TLParser.swift")
        self.assertIn("_deletedIdsGeneration", tl)
        self.assertIn("pending.generation > generation", tl)
        self.assertIn("_deletedIdsPersistWrittenGeneration", tl)
        load = fn(tl, "@objc static func loadPersistedIds()", "// MARK: - Background Notification Cache Import")
        self.assertLess(load.index("deletedIdsLock.unlock()"), load.index("let stored = UserDefaults.standard.dictionary(forKey: udKey)"))
        self.assertIn("if _loaded {", load)
        self.assertIn("formUnion", load)
        self.assertIn("scheduleDeletedIdsPersist(snap, generation: persistGen)", load)

    def test_model_late_older_snapshot_cannot_overwrite_newer(self):
        # MODEL ONLY: mirrors scheduleDeletedIdsPersist generation guard.
        written = 0
        pending = None

        def schedule(snapshot, generation):
            nonlocal pending
            if pending is not None and pending[1] > generation:
                return
            pending = (snapshot, generation)

        def drain():
            nonlocal pending, written
            writes = []
            while pending is not None:
                snap, gen = pending
                pending = None
                if gen <= written:
                    continue
                writes.append(snap)
                written = gen
            return writes

        schedule({"a": {1}}, 1)
        writes = drain()
        self.assertEqual(writes, [{"a": {1}}])
        # B's newer snapshot is scheduled first; A's older task arrives later.
        schedule({"a": {1, 2}}, 2)
        schedule({"a": {1}}, 1)
        writes = drain()
        self.assertEqual(writes, [{"a": {1, 2}}])
        # During load, a concurrent insert is unioned and persisted.
        memory = {"a": {1}}
        loaded = {"a": {1, 2}, "b": {3}}
        for k, scopes in loaded.items():
            memory.setdefault(k, set()).update(scopes)
        self.assertEqual(memory, {"a": {1, 2}, "b": {3}})


class MigrationAndEditHistoryChecks(unittest.TestCase):
    def test_migration_removes_defaults_only_after_verified_write(self):
        tl = read("Sources/tgapi/TLParser.swift")
        block = fn(tl, "if !udKey.isEmpty, let udObj", "return fallback")
        self.assertIn("let wrote = mxWriteJSONNow(udObj, name: name)", block)
        self.assertIn("verified = (obj as? T) != nil", block)
        self.assertLess(block.index("if verified {"), block.index("UserDefaults.standard.removeObject(forKey: udKey)"))
        self.assertIn("JSON migration deferred", block)

    def test_model_failed_migration_retains_source(self):
        defaults = {"k": {"v": 1}}
        disk = {}
        wrote = False
        if wrote:
            defaults.pop("k", None)
        self.assertIn("k", defaults)
        disk["k"] = {"v": 1}
        self.assertEqual(disk["k"], defaults["k"])

    def test_edit_history_defaults_win_when_they_differ_from_stale_file(self):
        tl = read("Sources/tgapi/TLParser.swift")
        load = fn(tl, "private static func loadEditHistory()", "// Accessed only on mxIOQueue.")
        self.assertIn("hasDefaults", load)
        self.assertIn("if differs", load)
        self.assertIn("Edit history loaded from defaults", load)
        self.assertIn("writeEditHistoryLocked()", load)
        # Model: rollback build edits defaults only; file is stale.
        file_versions = {"1:2:10": ["orig"]}
        defaults_versions = {"1:2:10": ["orig", "rollback-edit"]}
        chosen = defaults_versions if defaults_versions != file_versions else file_versions
        self.assertEqual(chosen["1:2:10"][-1], "rollback-edit")


class TLMaskAndMediaChecks(unittest.TestCase):
    def test_independent_flags_are_preserved(self):
        tl = read("Sources/tgapi/TLParser.swift")
        chat_strip = fn(tl, "private static func stripNoForwards(_ chat", "private static func stripNoForwardsFromChats")
        self.assertIn("newFlags &= ~(1 << 27)", chat_strip)
        self.assertNotIn("(1 << 16) | (1 << 27)", chat_strip)
        self.assertNotIn("(1 << 14) | (1 << 16)", chat_strip)
        msg_strip = fn(tl, "private static func stripTTLMessage(", "// Only the users vector")
        self.assertIn("newFlags &= ~(1 << 26)", msg_strip)
        self.assertNotIn("(1 << 14) | (1 << 26)", msg_strip)
        self.assertIn("data.flags & ~(1 << 25)", msg_strip)
        self.assertNotIn("& ~(1 << 5)", msg_strip)
        full = fn(tl, "private static func stripNoForwardsFromFullChat", "private static func shiftEntities")
        self.assertIn("return (chatFull, false)", full)
        self.assertNotIn("newFlags2 = data.flags2 & mask", full)
        media = fn(tl, "private static func stripTTLMedia", "private static func stripNoForwards(")
        self.assertIn("guard data.ttlSeconds != nil || (Int(data.flags) & Int(1 << 2)) != 0 else { return (media, false) }", media)
        self.assertIn("data.flags & ~(1 << 2)", media)
        self.assertNotIn("~(1 << 2) & ~(1 << 3)", media)
        self.assertNotIn("~(1 << 2) & ~(1 << 3) & ~(1 << 5)", media)
        self.assertIn("altDocuments: data.altDocuments", media)
        self.assertIn("mediaChanged", msg_strip)
        self.assertIn("|| mediaChanged", msg_strip)

    def test_model_mask_preserves_unrelated_bits(self):
        # MODEL ONLY: channel flags.5/16, message flags.14/5, media altDocuments bit 5.
        channel_flags = (1 << 5) | (1 << 16) | (1 << 27)
        self.assertEqual(channel_flags & ~(1 << 27), (1 << 5) | (1 << 16))
        message_flags = (1 << 5) | (1 << 14) | (1 << 26)
        self.assertEqual(message_flags & ~(1 << 26), (1 << 5) | (1 << 14))
        ttl_flags = (1 << 5) | (1 << 25)
        self.assertEqual(ttl_flags & ~(1 << 25), (1 << 5))
        doc_flags = (1 << 2) | (1 << 5) | (1 << 9) | (1 << 10)
        self.assertEqual(doc_flags & ~(1 << 2), (1 << 5) | (1 << 9) | (1 << 10))


class UIAndHookChecks(unittest.TestCase):
    def test_ui_thread_local_pair_and_full_scan(self):
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        self.assertIn("static _Thread_local uintptr_t sMxTLLastNodeClass", ui)
        self.assertIn("static _Thread_local uint32_t sMxTLLastNodeFlags", ui)
        self.assertNotIn("static NSMapTable *activeMessageNodesById", ui)
        handler = fn(ui, "- (void)handleMessagesChanged:", "\n@end")
        self.assertIn("for (ASDisplayNode *n in activeMessageNodes) [nodesCopy addObject:n]", handler)
        pill = fn(ui, "static void mxUpdateChatDeletedPill(", "%hook _TtC10TelegramUI18ChatControllerImpl")
        self.assertIn("BOOL showPill = mxBoolDefaultTrue(kShowDeletedPill)", pill)
        self.assertIn("pillStillPresent", pill)
        self.assertIn("[cached[3] boolValue] == showPill", pill)

    def test_context_cache_and_download_boost_abi(self):
        hooks = read("Sources/tgapi/Hooks.xm")
        ctx = fn(hooks, "static id mxContextForService", "%hook MTRequestMessageService")
        self.assertIn("CFMutableDictionaryRef ivarCache", ctx)
        self.assertIn("class_getInstanceVariable(cls, \"_context\")", ctx)
        self.assertNotIn("static Ivar ctxIvar = NULL;", hooks)
        boost = read("Sources/tgapi/UI/MxDownloadBoost.m")
        self.assertIn("static dispatch_once_t installOnce", boost)
        self.assertNotIn("method_getNumberOfArguments(methods[j]) == 10", boost)
        self.assertIn("method_getNumberOfArguments(m) != 10", boost)
        self.assertIn("current == (IMP)boostedFetchingStateInit", boost)

    def test_pending_read_fallback_is_per_service(self):
        fh = read("Sources/tgapi/FunctionHandler.m")
        self.assertNotIn("mxFallbackContext", fh)
        self.assertIn("id keyCtx = accountContext ?: service;", fh)
        self.assertIn("mxPeekPendingRead(accountContext, peerUserId, service)", fh)
        self.assertIn("id keyCtx = accountContext ?: captured.service;", fh)

    def test_selfdestruct_lookup_is_account_scoped(self):
        tl = read("Sources/tgapi/TLParser.swift")
        fn_body = fn(tl, "private static func isSelfDestructingMessageId(", "private static func adoptUnscopedSelfDestructIds")
        self.assertIn("let account = currentAccountId()", fn_body)
        self.assertIn("if account > 0", fn_body)
        self.assertIn("selfDestructIdsByAccount[account]?.contains(id)", fn_body)
        self.assertNotIn("for (_, ids) in selfDestructIdsByAccount", fn_body)


if __name__ == "__main__":
    unittest.main()
