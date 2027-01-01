#!/usr/bin/env python3
"""Windows checks for the cold-delete A/B trace (mx71).

Coverage split:
- Static source checks verify the real ObjC/Swift wiring and privacy guardrails.
- Python model tests exercise the decision rules for duplicate delivery, the same
  msgId in two accounts, preview import before owner confirmation, and ordinary
  read without deletion. They are MODEL ONLY: Windows has no Swift/ObjC
  toolchain, so they do not execute the production Swift/ObjC functions.
- Helper tests execute tools/mx_trace_peer.py command/state logic with mocked
  Telegram callbacks (no network).
"""
from __future__ import annotations

import asyncio
import importlib.util
import io
import pathlib
import sys
import unittest
from contextlib import redirect_stdout

ROOT = pathlib.Path(__file__).resolve().parent.parent


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


def load_helper():
    path = ROOT / "tools" / "mx_trace_peer.py"
    spec = importlib.util.spec_from_file_location("mx_trace_peer", path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class StaticTraceWiring(unittest.TestCase):
    def test_scenario_and_report_wiring(self):
        logger_h = read("Sources/tgapi/Logger/Logger.h")
        logger_m = read("Sources/tgapi/Logger/Logger.m")
        dbg = read("Sources/tgapi/UI/MxDebugLogViewController.m")
        self.assertIn("MxTestScenarioColdDelete = 3", logger_h)
        self.assertIn("Закрытое приложение A/B", logger_m)
        self.assertIn("Closed app A/B", logger_m)
        self.assertIn("for (NSInteger sc = 0; sc <= 3; sc++)", dbg)
        for needle in [
            "--- A/B Summary ---",
            "repeat_delete=",
            "postbox=unchecked",
            "deleteMessagesWithGlobalIds",
            "applyDeleteMessages",
            "NSE unbound probes:",
            "Config: AntiRevoke=",
            "mxTestRecOpaqueOpLocked",
            "kMxTestRecAliasKey",
            "MxTestRecorderTraceNSEProbe",
            "MxTestRecorderTraceDelete",
            "MxTestRecorderTraceJournal",
            "MxTestRecorderTraceChat",
            "MxTestRecorderTraceHook",
            "trace_armed",
        ]:
            self.assertIn(needle, logger_m)

    def test_nse_probe_records_only_presence_type_location(self):
        nse = read("Sources/tgapi/NSENotificationCache.xm")
        for needle in [
            "nse_probe.json",
            "mxNSEProbeFields",
            "mxNSEProbeFieldToken",
            "mxNSEProbePayloadToken",
            "mxNSEProbeWrite",
            '@"loc_key": locKey',
            '@"msg_id": msgId',
            '@"account_id": accountId',
            '@"peer_id": peerId',
            '@"account_map": accountMap',
            '@"delete_type": deleteType',
            '@"payload": payload',
            '@"body": bodyState',
            '@"ids": ids',
            'mxNSEProbeWrite(@"request"',
            'mxNSEProbeWrite(@"delivered"',
        ]:
            self.assertIn(needle, nse)
        # Probe request is written before %orig; delivered probe is in wrapper.
        hook = nse[nse.index("- (void)didReceiveNotificationRequest"):]
        self.assertLess(hook.index('mxNSEProbeWrite(@"request"'), hook.index("%orig(request"))
        self.assertIn('mxNSEProbeWrite(@"delivered"', hook)
        # No raw push/body values are put into the probe dictionary.
        probe = nse[nse.index("static NSDictionary *mxNSEProbeFields"):nse.index("static void mxNSEProbeWrite")]
        self.assertNotIn('@"text"', probe)
        self.assertNotIn("payloadJson", probe)
        self.assertIn("mxNSEProbeValueType", nse)
        # Both deletion features share the explicit-marker gate (MX-06).
        self.assertIn('if (![shared boolForKey:@"MxAntiRevoke"] &&', nse)
        self.assertIn('![shared boolForKey:@"MxAntiAutoDelete"]) return YES;', nse)
        self.assertIn("mxNSESha256Prefix16", nse)

    def test_parser_trace_points_and_order(self):
        tl = read("Sources/tgapi/TLParser.swift")
        for needle in [
            "mxTraceDelete(",
            "mxTraceJournal(",
            "mxTracePreview(",
            "mxTraceHook(",
            "mxTraceNSEProbe(",
            "mxTraceNSEEvent(",
            "importNSEProbeEntries(from: dir)",
            "mxTraceOp(accountId:",
            "MxTestRecorderNoteIncomingMessage",
            "mxTraceNSEProbe(op: op,",
            "tl_output",
            "tl_update",
            "hookOut: decision.hookOut, modified: changed, didParse: true",
        ]:
            self.assertIn(needle, tl)
        # Probe import must run even when pending_cache.json is absent.
        imp = tl[tl.index("@objc static func importBackgroundNotificationCache"):]
        self.assertLess(imp.index("importNSEProbeEntries(from: dir)"), imp.index("guard FileManager.default.fileExists(atPath: cacheURL.path)"))
        # Preview import is traced with target account (before owner confirmation).
        self.assertIn('state: "imported", reconciled: reconciled', tl)
        self.assertIn('state: "deferred_owner"', tl)
        # source is threaded into parsed deletion decisions.
        self.assertIn("stripTTLUpdates(data.updates, users: data.users, source: source)", tl)
        self.assertIn("stripTTLUpdates(data.otherUpdates, users: data.users, source: source)", tl)
        self.assertIn("stripTTLUpdate(data.update, source: source)", tl)
        self.assertIn("neutralizeDeletions(data.messages, peer: cloudScope, owner: owner, source: source)", tl)
        # Same rules as before: missing owner proceeds; conflicting/other account keeps deletion.
        fn = tl[tl.index("private static func neutralizeDeletions("):tl.index("private static func stripAntiSelfDestruct(")]
        self.assertIn("guard antiRevoke || antiSelfDestruct else {", fn)
        self.assertIn("case .conflicting:", fn)
        self.assertIn("return nil", fn)
        self.assertIn("guard antiRevoke else { return nil }", fn)
        self.assertIn("let contextOwner = accountIdForNetworkContext(currentParsingNetworkContext())", fn)
        self.assertIn("protectDeletion(id: id, peer: peer, owner: ownerAccount)", fn)
        self.assertNotIn("let activeAcc = confirmedActiveAccountId()", fn)
        self.assertIn("account_unconfirmed", fn)

    def test_hooks_and_ui_trace_points(self):
        hooks = read("Sources/tgapi/Hooks.xm")
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        for needle in [
            'MxTestRecorderTraceHook("hook_response", "mtrequest"',
            'MxTestRecorderTraceHook("raw_fallback", "mtrequest"',
            'MxTestRecorderTraceHook("hook_parse", "parseMessage"',
            'MxTestRecorderTraceHook("raw_fallback", "parseMessage"',
        ]:
            self.assertIn(needle, hooks)
        for needle in [
            "mxTraceChatStateForChat",
            "mxTraceMarkerForNode",
            "mxTraceChatRecord",
            'mxTraceChatStateForChat(activeAcc, peerId, items)',
            "mxTraceMarkerForNode(node, isDeletedMsg)",
            "if (MxTestRecorderIsActive() && activeAcc > 0 && peerId != 0)",
        ]:
            self.assertIn(needle, ui)
        # Marker state must distinguish missing node vs existing node without marker.
        helper = ui[ui.index("static void mxTraceChatRecord"):ui.index("static void mxRenderMessageStatus")]
        self.assertIn('@"absent"', helper)
        self.assertIn('@"visible"', helper)
        self.assertIn('@"offscreen"', helper)
        self.assertIn('@"shown"', helper)
        self.assertIn("sub.tag == 8898", helper)

    def test_report_field_allowlist_covers_probe_and_privacy(self):
        logger_m = read("Sources/tgapi/Logger/Logger.m")
        allowed = logger_m[logger_m.index("mxTestRecAllowedFieldKeys"):logger_m.index("static id mxTestRecSanitizeValue")]
        for key in ["phase", "loc_key", "msg_id", "account_id", "peer_id", "messages",
                    "payload", "body", "account_map", "account_ns", "policy",
                    "delete_type", "ids", "nse_op", "hookOut", "packet",
                    "node", "marker", "journal", "preview", "postbox"]:
            self.assertIn(f'@"{key}"', allowed)
        self.assertNotIn('@"text"', allowed)
        # Report must not print journal text or names; only technical fields.
        report = logger_m[logger_m.index("NSString *MxTestRecorderBuildReport"):]
        self.assertNotIn('[@"text"]', report)
        self.assertNotIn('authorName', report)
        self.assertNotIn('peerName', report)


class ColdDeleteModel:
    """MODEL ONLY: mirrors TLParser/NSENotificationCache decision rules for tests."""

    def __init__(self):
        self.active = 0
        self.known_accounts = 1
        self.mapping = {}          # recordId -> uid
        self.snapshots = {}        # (uid, peer, msgId) -> (text, source)
        self.cloud = {}            # (uid, msgId) -> peer
        self.journal = []          # dicts
        self.pending = []          # dicts
        self.events = []           # (stage, fields)
        self.delete_decisions = []
        self.removed_from_chat = set()  # (uid, peer, msgId)
        self.policy = {}           # (uid, peer) -> bool, default True

    def _protect(self, uid, peer):
        return self.policy.get((uid, peer), True)

    def note_incoming(self, uid, peer, msg_id, role):
        self.events.append(("incoming", {"op": role, "source": "network"}))

    def import_preview(self, record_id, namespace, peer, msg_id, text):
        if record_id == 0:
            self.events.append(("preview", {"state": "rejected_unscoped"}))
            return False
        if namespace == "tg_user_id" and record_id > 0:
            uid = record_id
        else:
            uid = self.mapping.get(record_id, 0)
        if uid <= 0:
            # Real importer defers when own account is unknown and mapping absent.
            self.events.append(("preview", {"state": "deferred_mapping"}))
            return False
        self.snapshots[(uid, peer, msg_id)] = (text, "notification")
        if peer > -1_000_000_000_000:
            self.cloud[(uid, msg_id)] = peer
        self.events.append(("preview", {"op": f"op_{uid}", "state": "imported"}))
        # If a pending marker exists for this exact owner, reconcile it.
        for item in self.journal:
            if (item["accountId"], item["peer"], item["id"]) == (uid, peer, msg_id) and item["pending"]:
                item["text"] = text
                item["textSource"] = "notification"
                item["pending"] = False
                self.events.append(("preview", {"op": f"op_{uid}", "state": "reconciled"}))
        return True

    def enqueue_pending(self, msg_id, peer, account_id=0, source="sync_or_update"):
        for item in self.pending:
            if (item["id"], item["peer"], item["accountId"]) == (msg_id, peer, account_id):
                return False
        self.pending.append({"id": msg_id, "peer": peer, "accountId": account_id,
                             "source": source, "ts": 100.0})
        self.events.append(("pending", {"source": source}))
        return True

    def _resolve_owner(self, item):
        if item["accountId"] > 0:
            if item["peer"] != 0:
                return (item["accountId"], item["peer"]) if (item["accountId"], item["peer"], item["id"]) in self.snapshots else None
            hit = self.cloud.get((item["accountId"], item["id"]))
            return (item["accountId"], hit) if hit else None
        if self.known_accounts > 1:
            return (-1, item["peer"])
        if self.active <= 0:
            return None
        hit = self.cloud.get((self.active, item["id"]))
        if hit and (item["peer"] == 0 or hit == item["peer"]):
            return (self.active, hit)
        return None

    def flush_pending(self, reason="account_confirmed"):
        if self.active <= 0:
            return
        keep = []
        for item in list(self.pending):
            resolved = self._resolve_owner(item)
            if resolved is None:
                keep.append(item)
                continue
            owner, peer = resolved
            if owner == -1:
                self.events.append(("pending", {"state": "ambiguous_multi_account"}))
                continue
            self.record_journal(owner, peer, item["id"], deferred=True)
        self.pending = keep

    def confirm_account(self, uid):
        self.active = uid
        self.events.append(("account", {"state": "confirmed"}))
        self.flush_pending("account_confirmed")

    def record_journal(self, uid, peer, msg_id, deferred=False):
        if peer == 0:
            peer = self.cloud.get((uid, msg_id), 0)
        if not self._protect(uid, peer):
            self.events.append(("journal", {"outcome": "rejected_protection", "op": f"op_{uid}"}))
            return "rejected"
        for item in self.journal:
            if (item["accountId"], item["peer"], item["id"]) == (uid, peer, msg_id):
                if item["pending"] and (uid, peer, msg_id) in self.snapshots:
                    text, source = self.snapshots[(uid, peer, msg_id)]
                    item.update(text=text, textSource=source, pending=False)
                    self.events.append(("journal", {"outcome": "upgraded", "op": f"op_{uid}"}))
                    return "upgraded"
                self.events.append(("journal", {"outcome": "duplicate", "op": f"op_{uid}"}))
                return "duplicate"
        snap = self.snapshots.get((uid, peer, msg_id))
        item = {"accountId": uid, "peer": peer, "id": msg_id,
                "text": snap[0] if snap else "",
                "textSource": snap[1] if snap else "unavailable",
                "pending": snap is None}
        self.journal.append(item)
        self.events.append(("journal", {"outcome": "pending" if snap is None else "inserted",
                                        "op": f"op_{uid}", "source": item["textSource"]}))
        return "pending" if snap is None else "inserted"

    def neutralize(self, ids, peer, owner, source="api_response", container="cloud"):
        # owner: ("missing", None) | ("conflicting", None) | ("identified", uid)
        anti_revoke = True
        owner_decision, owner_uid = owner
        owner_account = owner_uid if owner_uid is not None else self.active
        if owner_decision == "conflicting":
            for msg_id in ids:
                self.delete_decisions.append({"id": msg_id, "owner": "conflicting", "hookOut": "kept",
                                              "modified": False, "source": source})
            return ids
        if owner_decision == "identified" and owner_uid != self.active:
            for msg_id in ids:
                self.delete_decisions.append({"id": msg_id, "owner": "other_account", "hookOut": "kept",
                                              "modified": False, "source": source})
                self.enqueue_pending(msg_id, peer, owner_uid, "batch_self")
            return ids
        kept, decisions = [], []
        for msg_id in ids:
            if self.active <= 0:
                self.enqueue_pending(msg_id, peer, 0, "sync_or_update")
                allow = False
            else:
                allow = self._protect(self.active, peer)
            if allow:
                decisions.append((msg_id, "removed"))
                self.record_journal(self.active, peer, msg_id)
            else:
                kept.append(msg_id)
                decisions.append((msg_id, "kept"))
        changed = kept != ids
        for msg_id, hook_out in decisions:
            self.delete_decisions.append({"id": msg_id, "owner": owner_decision,
                                          "hookOut": hook_out, "modified": changed,
                                          "source": source, "container": container})
            if not changed:
                # The deletion reaches Swiftgram; chat loses the message.
                if self.active > 0:
                    self.removed_from_chat.add((self.active, peer, msg_id))
        return kept

    def ordinary_read(self, uid, peer, msg_id):
        # removeDeliveredNotifications / read history is diagnostic-only.
        self.events.append(("nse_event", {"decision": "nse_delivered_removed",
                                          "reason": "center_api_ambiguous"}))
        # A preview may already exist; no deletion journal entry is created.
        self.events.append(("read", {"state": "no_delete"}))

    def repeat_delete_count(self, msg_id):
        return sum(1 for d in self.delete_decisions if d["id"] == msg_id)


class ColdDeleteModelTests(unittest.TestCase):
    """MODEL ONLY: decision-rule coverage; not execution of production Swift/ObjC."""

    def test_model_repeat_delete_delivery_same_message(self):
        m = ColdDeleteModel()
        m.active = 100
        m.note_incoming(100, 500, 7, "A")
        m.import_preview(100, "tg_user_id", 500, 7, "placeholder")
        # First delivery via api_response; second via parse_message (duplicate path).
        m.neutralize([7], 0, ("missing", None), source="api_response")
        m.neutralize([7], 0, ("missing", None), source="parse_message")
        self.assertEqual(m.repeat_delete_count(7), 2)
        self.assertTrue(all(d["hookOut"] == "removed" and d["modified"] for d in m.delete_decisions))
        self.assertEqual(len(m.journal), 1)
        self.assertEqual(m.journal[0]["text"], "placeholder")
        self.assertNotIn((100, 0, 7), m.removed_from_chat)
        # Report summary rule: >1 decision or >1 source => repeat_delete=yes.
        sources = {d["source"] for d in m.delete_decisions}
        self.assertTrue(len(m.delete_decisions) > 1 or len(sources) > 1)

    def test_model_same_id_in_different_accounts(self):
        m = ColdDeleteModel()
        m.known_accounts = 2
        m.mapping = {1: 100, 2: 200}
        # Same msgId 42 in two accounts, imported before confirmation.
        self.assertTrue(m.import_preview(100, "tg_user_id", 501, 42, "a"))
        self.assertTrue(m.import_preview(200, "tg_user_id", 502, 42, "b"))
        # Unscoped delete must be ambiguous in multi-account mode; no journal entry.
        m.confirm_account(100)
        m.enqueue_pending(42, 0, 0, "sync_or_update")
        m.flush_pending()
        self.assertEqual(m.journal, [])
        # Explicit owner A deletes only A's scoped snapshot/journal.
        m.record_journal(100, 501, 42)
        m.record_journal(200, 502, 42)
        self.assertEqual(len(m.journal), 2)
        self.assertEqual({(x["accountId"], x["peer"]) for x in m.journal}, {(100, 501), (200, 502)})
        # Same ID in B does not satisfy A's scoped lookup.
        self.assertNotEqual(m.snapshots.get((100, 502, 42)), m.snapshots.get((200, 502, 42)))
        self.assertEqual(m._resolve_owner({"accountId": 100, "peer": 502, "id": 42}), None)
        # Delete for B while active A keeps deletion (other_account) and queues B pending.
        before = len(m.journal)
        kept = m.neutralize([42], 502, ("identified", 200), source="api_response")
        self.assertEqual(kept, [42])
        self.assertEqual(len(m.journal), before)
        self.assertTrue(any(p["accountId"] == 200 for p in m.pending))

    def test_model_preview_import_before_owner_confirmation(self):
        m = ColdDeleteModel()
        m.active = 0
        m.known_accounts = 1
        # Delete arrives before account is confirmed: queue only, no journal yet.
        m.enqueue_pending(9, 0, 0, "sync_or_update")
        # NSE preview with explicit tg_user_id namespace imports while active == 0.
        self.assertTrue(m.import_preview(100, "tg_user_id", 500, 9, "from notification"))
        self.assertEqual(m.snapshots[(100, 500, 9)][1], "notification")
        self.assertNotIn((200, 500, 9), m.snapshots)
        # Preview event is recorded before account confirmation/journal flush.
        stages = [s for s, _ in m.events]
        self.assertIn("preview", stages)
        self.assertNotIn("account", stages)
        m.confirm_account(100)
        self.assertEqual(len(m.journal), 1)
        self.assertEqual(m.journal[0]["text"], "from notification")
        self.assertEqual(m.journal[0]["textSource"], "notification")
        self.assertFalse(m.journal[0]["pending"])
        # account_id namespace without mapping is deferred, not guessed to active.
        m2 = ColdDeleteModel()
        m2.active = 100
        self.assertFalse(m2.import_preview(777, "account_id", 500, 9, "deferred"))
        self.assertNotIn((100, 500, 9), m2.snapshots)
        self.assertTrue(any(f.get("state") == "deferred_mapping" for s, f in m2.events if s == "preview"))

    def test_model_ordinary_read_without_delete(self):
        m = ColdDeleteModel()
        m.active = 100
        m.import_preview(100, "tg_user_id", 500, 11, "preview only")
        m.ordinary_read(100, 500, 11)
        self.assertEqual(m.journal, [])
        self.assertEqual(m.delete_decisions, [])
        self.assertTrue(any(s == "nse_event" and f.get("decision") == "nse_delivered_removed"
                            for s, f in m.events))
        # Preview cache alone does not create a deletion journal entry.
        self.assertIn((100, 500, 11), m.snapshots)


class HelperTests(unittest.TestCase):
    def test_parse_command(self):
        helper = load_helper()
        self.assertEqual(helper.parse_command("send A"), ("send", "A"))
        self.assertEqual(helper.parse_command("delete both"), ("delete", "BOTH"))
        self.assertEqual(helper.parse_command("status"), ("status", None))
        self.assertEqual(helper.parse_command("quit"), ("quit", None))
        with self.assertRaises(ValueError):
            helper.parse_command("send C")
        with self.assertRaises(ValueError):
            helper.parse_command("delete")
        with self.assertRaises(ValueError):
            helper.parse_command("bogus")

    def test_state_flow_and_privacy_output(self):
        helper = load_helper()
        sent, deleted = [], []

        async def fake_send(text):
            sent.append(text)
            return {"id": len(sent), "text": text}

        async def fake_delete(messages):
            deleted.extend(m["id"] for m in messages)

        state = helper.TraceState(text_a="MxTrace-A", text_b="MxTrace-B",
                                  _send_fn=fake_send, _delete_fn=fake_delete)
        out = io.StringIO()
        with redirect_stdout(out):
            async def run():
                await state.execute("send", "A")
                await state.execute("send", "B")
                await state.execute("delete", "A")
                await state.execute("delete", "A")
                await state.execute("delete", "BOTH")
                await state.execute("status", None)
            asyncio.run(run())
        text = out.getvalue()
        self.assertEqual(sent, ["MxTrace-A", "MxTrace-B"])
        self.assertEqual(deleted, [1, 2])
        self.assertIn("sent A", text)
        self.assertIn("deleted A for everyone", text)
        self.assertIn("already-deleted", text)
        self.assertIn("A: deleted", text)
        self.assertIn("B: deleted", text)
        self.assertNotIn("MxTrace-A", text)
        self.assertNotIn("MxTrace-B", text)
        # No message id or chat id is printed.
        self.assertNotIn("id=", text)
        self.assertNotIn("123", text)


if __name__ == "__main__":
    unittest.main()
