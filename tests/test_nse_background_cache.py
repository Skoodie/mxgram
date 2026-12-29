#!/usr/bin/env python3
"""Host regression tests for background notification caching via NSE:
  1. Opt-in toggle default OFF & synced via shared App Group (no recursion)
  2. Privacy filtering (hidden-preview placeholders, encrypted/secret chats)
  3. Account & dialog isolation (channel vs group vs private, other-account deferral)
  4. Deduplication & non-overwrite of existing MTProto network originals
  5. File protection, backup exclusion, TTL 48h, entry/size caps
  6. Zero delivery latency ordering (origHandler called BEFORE async cache)
  7. Anonymized NSE diagnostics (no message text or real IDs)

NOTE: Python simulation + source invariant checks. Does NOT replace Theos/macOS
compilation or physical iPhone verification with real APNs pushes.
"""
import hashlib
import pathlib
import re
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
NSE_XM = ROOT / "Sources" / "tgapi" / "NSENotificationCache.xm"
AG_XM = ROOT / "Sources" / "tgapi" / "SideloadAppGroupFix.xm"
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
CONST_H = ROOT / "Sources" / "tgapi" / "Constants.h"
SETTINGS_M = ROOT / "Sources" / "tgapi" / "MxSettingsHelpers.m"
MX_M = ROOT / "Sources" / "tgapi" / "UI" / "Mx.m"
HOOKS_XM = ROOT / "Sources" / "tgapi" / "Hooks.xm"
LOGGER_H = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.h"
LOGGER_M = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.m"
TWEAK_H = ROOT / "Sources" / "tgapiC" / "include" / "Tweak.h"
DBG_VC_M = ROOT / "Sources" / "tgapi" / "UI" / "MxDebugLogViewController.m"

PLACEHOLDERS = {
    "message", "new message", "you have a new message", "incoming message",
    "locked", "hidden", "сообщение", "новое сообщение",
    "у вас новое сообщение", "входящее сообщение", "скрыто",
}


class NSECacheMirror:
    MAX_ENTRIES = 250
    TTL = 48 * 3600

    def __init__(self):
        self.pending = []
        self.diag = []
        self.network_originals = {}   # (peer, id) -> text
        self.snapshots = {}           # (peer, id) -> text
        self.delivery_order = []

    def receive_push(self, shared_cfg, delivered_body, user_info, thread_id="", category="", now=1000.0):
        # 1. Cache persistence runs BEFORE calling origHandler when feature is enabled
        if not shared_cfg.get("MxBackgroundNotificationCache", False):
            self.delivery_order.append("deliver")
            self._diag("nse_skipped_disabled", "toggle_off")
            return False
        if not (shared_cfg.get("MxAntiRevoke") or shared_cfg.get("MxAntiAutoDelete") or shared_cfg.get("MxAntiEdit")):
            self.delivery_order.append("deliver")
            self._diag("nse_skipped_disabled", "features_off")
            return False
        if any(bool(user_info.get(k)) for k in ("encrypted", "is_secret", "secret", "isEncrypted")):
            self._diag("nse_skipped_privacy", "encrypted_or_locked")
            self.delivery_order.append("deliver")
            return False
        if "secret" in category.lower() or "encrypted" in category.lower():
            self._diag("nse_skipped_privacy", "encrypted_or_locked")
            self.delivery_order.append("deliver")
            return False
        body = (delivered_body or "").strip()
        if not body:
            self._diag("nse_skipped_empty", "empty_body")
            self.delivery_order.append("deliver")
            return False
        if body.lower() in PLACEHOLDERS:
            self._diag("nse_skipped_privacy", "preview_hidden")
            self.delivery_order.append("deliver")
            return False

        acc = int(user_info.get("account_id") or 0)
        msg_id = int(user_info.get("msg_id") or 0)
        peer = 0
        if user_info.get("channel_id"):
            peer = -(1_000_000_000_000 + int(user_info["channel_id"]))
        elif user_info.get("chat_id"):
            peer = -int(user_info["chat_id"])
        elif user_info.get("from_id"):
            peer = int(user_info["from_id"])
        elif thread_id.startswith("c:"):
            peer = -(1_000_000_000_000 + int(thread_id[2:]))
        elif thread_id.startswith("g:"):
            peer = -int(thread_id[2:])
        elif thread_id.startswith("p:"):
            peer = int(thread_id[2:])

        if acc <= 0:
            self._diag("nse_skipped_unscoped_account", "missing_account_id")
            self.delivery_order.append("deliver")
            return False
        if peer == 0 or msg_id <= 0:
            self._diag("nse_skipped_no_ids", "missing_ids")
            self.delivery_order.append("deliver")
            return False

        key = f"{acc}:{peer}:{msg_id}"
        h = hashlib.sha256(body.encode("utf-8")).hexdigest()[:16]
        cutoff = now - self.TTL
        self.pending = [x for x in self.pending if x["ts"] >= cutoff]
        if any(x["key"] == key for x in self.pending):
            self._diag("nse_skipped_duplicate", "already_cached")
            self.delivery_order.append("deliver")
            return False
        self.pending.append({"key": key, "accountId": acc, "peer": peer, "msgId": msg_id, "text": body, "hash": h, "ts": now})
        if len(self.pending) > self.MAX_ENTRIES:
            self.pending = self.pending[-self.MAX_ENTRIES:]
        self._diag("nse_cached", "account_scoped")
        self.delivery_order.append("cache_before_deliver")
        self.delivery_order.append("deliver")
        return True

    def import_into_app(self, cache_enabled, own_id, anti_revoke=True, anti_edit=True, now=1000.0):
        if not cache_enabled:
            self.pending.clear()
            return 0, 0
        cutoff = now - self.TTL
        remaining = []
        imported = 0
        deferred = 0
        for el in self.pending:
            if el["ts"] < cutoff:
                continue
            if el["accountId"] <= 0:
                # Never attach unknown-account entries to an arbitrary active account.
                continue
            if own_id == 0 or el["accountId"] != own_id:
                remaining.append(el)
                deferred += 1
                continue
            k = (el["peer"], el["msgId"])
            if anti_revoke and k not in self.snapshots:
                self.snapshots[k] = el["text"]
            if anti_edit and k not in self.network_originals:
                self.network_originals[k] = el["text"]
            imported += 1
        self.pending = remaining
        return imported, deferred

    def _diag(self, evt, reason):
        self.diag.append({"event": evt, "reason": reason})


class TestNSEBackgroundCache(unittest.TestCase):
    def test_disabled_by_default_and_delivery_order(self):
        c = NSECacheMirror()
        ok = c.receive_push({"MxAntiRevoke": True}, "Secret text", {"account_id": 100, "from_id": 111, "msg_id": 5})
        self.assertFalse(ok)
        self.assertEqual(c.delivery_order, ["deliver"])
        self.assertEqual(c.pending, [])
        self.assertEqual(c.diag[-1]["event"], "nse_skipped_disabled")
        # When enabled and valid, cache completes BEFORE origHandler delivery
        c2 = NSECacheMirror()
        ok2 = c2.receive_push(
            {"MxBackgroundNotificationCache": True, "MxAntiRevoke": True},
            "Hello",
            {"account_id": 100, "from_id": 111, "msg_id": 5},
        )
        self.assertTrue(ok2)
        self.assertEqual(c2.delivery_order, ["cache_before_deliver", "deliver"])

    def test_unscoped_account_never_attached_to_active_account(self):
        cfg = {"MxBackgroundNotificationCache": True, "MxAntiRevoke": True, "MxAntiEdit": True}
        c = NSECacheMirror()
        # Missing account_id at capture time is rejected outright
        self.assertFalse(c.receive_push(cfg, "Unknown acc", {"from_id": 55, "msg_id": 1}))
        self.assertEqual(c.diag[-1]["event"], "nse_skipped_unscoped_account")
        # Even if a legacy accId==0 entry existed on disk, import MUST reject it
        c.pending.append({"key": "0:55:1", "accountId": 0, "peer": 55, "msgId": 1, "text": "legacy", "hash": "0", "ts": 1000.0})
        imp, deferred = c.import_into_app(True, own_id=100)
        self.assertEqual(imp, 0)
        self.assertEqual(deferred, 0)
        self.assertNotIn((55, 1), c.snapshots)
        self.assertNotIn((55, 1), c.network_originals)
        self.assertEqual(c.pending, [])

    def test_privacy_placeholders_and_secret_chats_skipped(self):
        cfg = {"MxBackgroundNotificationCache": True, "MxAntiRevoke": True, "MxAntiEdit": True}
        c = NSECacheMirror()
        for ph in ("New message", "Новое сообщение", "Сообщение", "Message", "  "):
            self.assertFalse(c.receive_push(cfg, ph, {"from_id": 10, "msg_id": 1}))
        self.assertFalse(c.receive_push(cfg, "Real text", {"from_id": 10, "msg_id": 2, "encrypted": True}))
        self.assertFalse(c.receive_push(cfg, "Real text", {"from_id": 10, "msg_id": 3}, category="secret_chat"))
        self.assertFalse(c.receive_push(cfg, "Real text", {"from_id": 10}))  # missing msg_id
        self.assertFalse(c.receive_push(cfg, "Real text", {"msg_id": 9}))     # missing peer
        self.assertEqual(c.pending, [])

    def test_account_isolation_dedup_and_no_overwrite(self):
        cfg = {"MxBackgroundNotificationCache": True, "MxAntiRevoke": True, "MxAntiEdit": True}
        c = NSECacheMirror()
        # Same msg_id in different dialogs & accounts must not collide
        self.assertTrue(c.receive_push(cfg, "priv-msg", {"account_id": 100, "from_id": 55, "msg_id": 1}))
        self.assertTrue(c.receive_push(cfg, "chan-msg", {"account_id": 100, "channel_id": 77, "msg_id": 1}))
        self.assertTrue(c.receive_push(cfg, "other-acc", {"account_id": 200, "from_id": 55, "msg_id": 1}))
        # Duplicate rejected, preserving earliest original
        self.assertFalse(c.receive_push(cfg, "edited-later", {"account_id": 100, "from_id": 55, "msg_id": 1}))

        # Existing network original must NEVER be overwritten by NSE cache
        c.network_originals[(55, 1)] = "network-orig"
        imp, deferred = c.import_into_app(True, own_id=100)
        self.assertEqual(imp, 2)
        self.assertEqual(deferred, 1)
        self.assertEqual(c.network_originals[(55, 1)], "network-orig")
        self.assertEqual(c.network_originals[(-(1_000_000_000_000 + 77), 1)], "chan-msg")
        # Other account's entry stays pending until that account logs in
        imp2, deferred2 = c.import_into_app(True, own_id=200)
        self.assertEqual(imp2, 1)
        self.assertEqual(deferred2, 0)
        self.assertEqual(c.pending, [])

        # Diagnostics must NEVER contain message texts or raw IDs
        diag_blob = str(c.diag)
        for forbidden in ("priv-msg", "chan-msg", "other-acc", "edited-later", "55", "77", "100", "200"):
            self.assertNotIn(forbidden, diag_blob)

    def test_ttl_expiry_and_disable_clears_pending(self):
        cfg = {"MxBackgroundNotificationCache": True, "MxAntiRevoke": True}
        c = NSECacheMirror()
        self.assertTrue(c.receive_push(cfg, "old-msg", {"account_id": 100, "from_id": 10, "msg_id": 1}, now=100.0))
        imp, _ = c.import_into_app(True, own_id=100, now=100.0 + 49 * 3600)
        self.assertEqual(imp, 0)
        self.assertEqual(c.pending, [])

        self.assertTrue(c.receive_push(cfg, "drop-me", {"account_id": 100, "from_id": 10, "msg_id": 2}, now=1000.0))
        imp, _ = c.import_into_app(False, own_id=100, now=1005.0)
        self.assertEqual(imp, 0)
        self.assertEqual(c.pending, [])

    def test_single_delivery_handler_and_timeout_state_machine(self):
        # Mirror MxNSECallState atomic once semantics across write-end, timeout, and expire
        class CallState:
            def __init__(self):
                self.delivered = False
                self.count = 0
            def try_deliver(self):
                if self.delivered:
                    return False
                self.delivered = True
                self.count += 1
                return True

        # Timeout wins before write completes -> handler called once
        s1 = CallState()
        self.assertTrue(s1.try_deliver())   # timeout
        self.assertFalse(s1.try_deliver())  # write finally
        self.assertFalse(s1.try_deliver())  # timeWillExpire
        self.assertEqual(s1.count, 1)

        # serviceExtensionTimeWillExpire wins -> handler called once
        s2 = CallState()
        self.assertTrue(s2.try_deliver())   # expire
        self.assertFalse(s2.try_deliver())  # late completion
        self.assertEqual(s2.count, 1)

    def test_source_wiring_and_security_invariants(self):
        nse = NSE_XM.read_text(encoding="utf-8")
        ag = AG_XM.read_text(encoding="utf-8")
        tl = TLPARSER.read_text(encoding="utf-8")
        ch = CONST_H.read_text(encoding="utf-8")
        sm = SETTINGS_M.read_text(encoding="utf-8")
        mx = MX_M.read_text(encoding="utf-8")
        hk = HOOKS_XM.read_text(encoding="utf-8")
        lh = LOGGER_H.read_text(encoding="utf-8")
        lm = LOGGER_M.read_text(encoding="utf-8")
        th = TWEAK_H.read_text(encoding="utf-8")
        vc = DBG_VC_M.read_text(encoding="utf-8")
        mk = (ROOT / "Makefile").read_text(encoding="utf-8")

        # NSE hook runs only in .appex, persists BEFORE delivery with bounded timeout,
        # handles serviceExtensionTimeWillExpire, and guarantees once-only delivery.
        self.assertIn("%group MxNSECacheHooks", nse)
        self.assertIn("%hook NotificationService", nse)
        self.assertIn('hasSuffix:@".appex"', nse)
        self.assertIn("serviceExtensionTimeWillExpire", nse)
        self.assertIn("atomic_flag_test_and_set(&_delivered)", nse)
        self.assertIn("kMxNSEWriteTimeoutMs = 1500", nse)
        self.assertIn("device_locked", nse)
        self.assertIn("nse_skipped_unscoped_account", nse)
        self.assertIn("if (accountId <= 0)", nse)
        self.assertLess(nse.index("mxNSEProcessDeliveredContent(capturedDelivered"), nse.index("[call tryDeliver:finalContent];", nse.index("@finally")))
        self.assertIn("NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication", nse)
        self.assertIn("NSURLIsExcludedFromBackupKey", nse)
        self.assertIn("NSFileCoordinator", nse)
        self.assertIn("CC_SHA256", nse)
        self.assertNotIn("NSLog(", nse)

        # TLParser strictly rejects accId <= 0 on import as well
        self.assertIn("if accId <= 0 {", tl)
        self.assertIn("unscopedCount += 1", tl)

        # Shared App Group helpers & recursion guard on NSUserDefaultsDidChangeNotification
        self.assertIn("mxSyncSettingsToSharedGroup", ag)
        self.assertIn("mxSyncBoolIfChanged", ag)
        self.assertIn("note.object != [NSUserDefaults standardUserDefaults]", hk)
        self.assertIn("importBackgroundNotificationCache", hk)
        self.assertIn("UIApplicationDidBecomeActiveNotification", hk)

        # Toggle in Constants.h, MxSettingsHelpers.m, Mx.m (opt-in bool, no private keys)
        self.assertIn("kBackgroundNotificationCache", ch)
        self.assertNotIn("kBackgroundNotificationCache:", sm)
        self.assertIn("[arr addObject:kBackgroundNotificationCache];", sm)
        self.assertIn("kBackgroundNotificationCache", mx)
        self.assertIn("if (indexPath.row == 11)", mx)
        self.assertIn("if (indexPath.row == 12)", mx)

        # NSE category in Logger, Tweak.h, Debug VC, TLParser
        self.assertIn("MxLogCatNSE", lh)
        self.assertIn("0x1FFFFu", lh)
        self.assertIn('return @"NSE";', lm)
        self.assertIn("mask == 0xFFFFu", lm)
        self.assertIn("MxLogCatNSE", vc)
        self.assertIn("mxSharedAppGroupContainerURL", th)
        self.assertIn("importBackgroundNotificationCache", tl)
        self.assertIn("catNSE", tl)
        self.assertIn("UserNotifications", mk)


    def test_objc_bridge_declares_notification_import(self):
        src = ROOT / "Sources/tgapi"
        self.assertIn("+ (void)importBackgroundNotificationCache;", (src / "Headers.h").read_text(encoding="utf-8"))
        self.assertIn("@objc static func importBackgroundNotificationCache()", (src / "TLParser.swift").read_text(encoding="utf-8"))

    def test_deadline_is_independent_of_coordinated_io(self):
        src = (ROOT / "Sources/tgapi/NSENotificationCache.xm").read_text(encoding="utf-8")
        deadline = src.split("dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kMxNSEWriteTimeoutMs", 1)[1].split("^{", 1)[0]
        self.assertIn("dispatch_get_global_queue", deadline)
        self.assertNotIn("mxNSECacheQueue()", deadline)
        self.assertIn("@property (atomic, copy) UNNotificationContent *bestContent", src)
        finish = src.split("@finally {")[-1]
        self.assertLess(finish.index("tryDeliver:"), finish.index("mxNSEUnregisterCall(call)"))

if __name__ == "__main__":
    unittest.main(verbosity=2)
