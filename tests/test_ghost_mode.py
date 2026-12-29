"""
Host-side regression tests for MxGram Ghost Mode fixes (commit 66bb253+).

NOTE: These tests run on Python without an iOS runtime / Xcode.
A direct Objective-C regression harness also lives at tests/test_function_handler.m
for compiling directly against FunctionHandler.m on macOS/Linux.
"""
import struct
import unittest
import weakref

# TL constructors (matching FunctionHandler.m & Api8.swift)
INPUT_PEER_EMPTY = 2134579434
INPUT_PEER_SELF = 2107670217
INPUT_PEER_CHAT = 900291769
INPUT_PEER_USER = -571955892
INPUT_PEER_CHANNEL = 666680316
INPUT_PEER_USER_FROM_MESSAGE = -1468331492
INPUT_PEER_CHANNEL_FROM_MESSAGE = -1121318848

MSG_SEND_MESSAGE = -17526942
MSG_SEND_MEDIA = 53536639
MSG_SEND_MULTI_MEDIA = 469278068
MSG_READ_HISTORY = 238054714

DECISION_ALLOW = 1
DECISION_BLOCK = 2


def read_input_peer(data: bytes, offset: int, depth: int = 0):
    if data is None or depth > 8 or offset < 0 or offset + 4 > len(data):
        return offset, 0
    ctor, = struct.unpack_from("<i", data, offset)
    offset += 4
    if ctor in (INPUT_PEER_EMPTY, INPUT_PEER_SELF):
        return offset, 0
    if ctor == INPUT_PEER_CHAT:
        return (len(data), 0) if offset + 8 > len(data) else (offset + 8, 0)
    if ctor == INPUT_PEER_USER:
        if offset + 16 > len(data):
            return len(data), 0
        uid, = struct.unpack_from("<q", data, offset)
        return offset + 16, uid
    if ctor == INPUT_PEER_CHANNEL:
        return (len(data), 0) if offset + 16 > len(data) else (offset + 16, 0)
    if ctor == INPUT_PEER_USER_FROM_MESSAGE:
        offset, _ = read_input_peer(data, offset, depth + 1)
        if offset < 0 or offset + 12 > len(data):
            return len(data), 0
        offset += 4  # msg_id:int
        uid, = struct.unpack_from("<q", data, offset)
        return offset + 8, uid
    if ctor == INPUT_PEER_CHANNEL_FROM_MESSAGE:
        offset, _ = read_input_peer(data, offset, depth + 1)
        if offset < 0 or offset + 12 > len(data):
            return len(data), 0
        return offset + 12, 0
    return offset, 0


def pack_peer_user(uid: int, access_hash: int = 0x11223344) -> bytes:
    return struct.pack("<iqq", INPUT_PEER_USER, uid, access_hash)


def pack_peer_channel(cid: int, access_hash: int = 0x55667788) -> bytes:
    return struct.pack("<iqq", INPUT_PEER_CHANNEL, cid, access_hash)


def pack_peer_chat(chat_id: int) -> bytes:
    return struct.pack("<iq", INPUT_PEER_CHAT, chat_id)


def pack_peer_user_from_message(nested: bytes, msg_id: int, uid: int) -> bytes:
    return struct.pack("<i", INPUT_PEER_USER_FROM_MESSAGE) + nested + struct.pack("<iq", msg_id, uid)


def pack_peer_channel_from_message(nested: bytes, msg_id: int, cid: int) -> bytes:
    return struct.pack("<i", INPUT_PEER_CHANNEL_FROM_MESSAGE) + nested + struct.pack("<iq", msg_id, cid)


def pack_read_history(peer_bytes: bytes, max_id: int = 100) -> bytes:
    return struct.pack("<i", MSG_READ_HISTORY) + peer_bytes + struct.pack("<i", max_id)


def pack_send(ctor: int, peer_bytes: bytes) -> bytes:
    return struct.pack("<ii", ctor, 0) + peer_bytes


class FakeContext:
    pass


class FakeRequest:
    def __init__(self, payload: bytes = b""):
        self.payload = payload
        self.fake_data = None
        self.read_decision = None
        self.reply_wrapped = False
        self.completed = lambda res, info, err: None


class FakeService:
    def __init__(self, ctx, state):
        self.ctx = ctx
        self.state = state
        self.forwarded = []
        self.blocked = 0

    def add_request(self, req: FakeRequest):
        if req.fake_data is None and len(req.payload) >= 4:
            fid, = struct.unpack_from("<i", req.payload, 0)
            if fid in (MSG_SEND_MESSAGE, MSG_SEND_MEDIA, MSG_SEND_MULTI_MEDIA):
                self.state.wrap_reply(req, self.ctx, self)
            elif fid == MSG_READ_HISTORY:
                self.state.handle_read_receipt(req, req.payload, self.ctx, self)
        if req.fake_data is not None:
            self.blocked += 1
            return
        self.forwarded.append(req)


class GhostState:
    def __init__(self):
        self.ghost_mode = False
        self.hide_read = False
        self.read_on_reply = False
        self.exceptions = set()
        self.pending = weakref.WeakKeyDictionary()
        self.generation = 0

    def clear_pending(self):
        self.generation += 1
        self.pending.clear()

    def set_read_on_reply(self, val: bool):
        prev = self.read_on_reply
        self.read_on_reply = val
        if prev and not val:
            self.clear_pending()

    def reset_decision(self, req: FakeRequest):
        if req.read_decision == DECISION_BLOCK:
            req.fake_data = None
        req.read_decision = None
        req.reply_wrapped = False

    def wrap_reply(self, req: FakeRequest, ctx, svc: FakeService):
        if not self.read_on_reply or len(req.payload) < 12 or req.reply_wrapped:
            return
        _, uid = read_input_peer(req.payload, 8)
        if uid == 0:
            return
        req.reply_wrapped = True
        per_peer = self.pending.get(ctx)
        captured = per_peer.get(uid) if per_peer else None
        orig = req.completed
        had_ctx = ctx is not None
        weak_ctx = weakref.ref(ctx) if ctx is not None else None

        def wrapped(res, info, err):
            if err is None and self.read_on_reply and captured is not None:
                c = weak_ctx() if weak_ctx is not None else None
                if not had_ctx or c is not None:
                    if not captured["replayed"] and captured["generation"] == self.generation:
                        captured["replayed"] = True
                        cur_per_peer = self.pending.get(c)
                        if cur_per_peer and cur_per_peer.get(uid) is captured:
                            cur_per_peer.pop(uid, None)
                            if not cur_per_peer:
                                self.pending.pop(c, None)
                        replay = FakeRequest(captured["payload"])
                        replay.read_decision = DECISION_ALLOW
                        target_svc = captured["service"]()
                        if target_svc is not None:
                            target_svc.add_request(replay)
            if orig:
                orig(res, info, err)

        req.completed = wrapped

    def handle_read_receipt(self, req: FakeRequest, payload: bytes, ctx, svc: FakeService):
        if not req or not payload or len(payload) < 4:
            return
        if req.read_decision is not None:
            if req.read_decision == DECISION_BLOCK and req.fake_data is None:
                req.fake_data = b"EMPTY_AFFECTED"
            return
        hide_active = self.ghost_mode and self.hide_read
        if not hide_active and not self.read_on_reply:
            req.read_decision = DECISION_ALLOW
            return
        off, uid = read_input_peer(payload, 4)
        max_id = struct.unpack_from("<i", payload, off)[0] if off + 4 <= len(payload) else 0
        read_on_reply_applies = self.read_on_reply and uid != 0
        if not hide_active and not read_on_reply_applies:
            req.read_decision = DECISION_ALLOW
            return
        if uid != 0 and uid in self.exceptions:
            req.read_decision = DECISION_ALLOW
            return
        if read_on_reply_applies:
            per_peer = self.pending.setdefault(ctx, {})
            existing = per_peer.get(uid)
            if not existing or not (max_id > 0 and existing["max_id"] >= max_id):
                per_peer[uid] = {
                    "payload": payload,
                    "max_id": max_id,
                    "generation": self.generation,
                    "replayed": False,
                    "service": weakref.ref(svc),
                }
        req.fake_data = b"EMPTY_AFFECTED"
        req.read_decision = DECISION_BLOCK


class TestGhostModeFixes(unittest.TestCase):
    # --- Bug #2: read_Input_Peer ---
    def test_input_peer_user_and_from_message(self):
        data = pack_read_history(pack_peer_user(123456789), 42)
        off, uid = read_input_peer(data, 4)
        self.assertEqual((uid, off), (123456789, len(data) - 4))

        nested = pack_peer_channel(999888777)
        data2 = pack_read_history(pack_peer_user_from_message(nested, 77, 42424242), 55)
        off2, uid2 = read_input_peer(data2, 4)
        self.assertEqual((uid2, off2), (42424242, len(data2) - 4))

        data3 = pack_read_history(pack_peer_user_from_message(pack_peer_user(1), 9, 222222), 10)
        self.assertEqual(read_input_peer(data3, 4)[1], 222222)

    def test_channel_chat_truncated_and_deep_nesting(self):
        for peer in (pack_peer_channel(555), pack_peer_chat(666),
                     pack_peer_channel_from_message(pack_peer_channel(1), 2, 3)):
            data = pack_read_history(peer, 1)
            self.assertEqual(read_input_peer(data, 4), (len(data) - 4, 0))
        trunc = struct.pack("<i", INPUT_PEER_USER_FROM_MESSAGE) + pack_peer_channel(1) + struct.pack("<i", 7)
        self.assertEqual(read_input_peer(trunc, 0), (len(trunc), 0))
        self.assertEqual(read_input_peer(struct.pack("<i", INPUT_PEER_USER_FROM_MESSAGE) * 12, 0)[1], 0)

    # --- Point 1: Groups not locked unread when Ghost Mode is off ---
    def test_group_allowed_when_ghost_off_read_on_reply_on(self):
        st = GhostState()
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        req = FakeRequest(pack_read_history(pack_peer_chat(900), 10))
        svc.add_request(req)
        self.assertIsNone(req.fake_data)
        self.assertEqual(len(svc.forwarded), 1)

    def test_group_blocked_when_ghost_on_hide_read_on(self):
        st = GhostState()
        st.ghost_mode = True
        st.hide_read = True
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        req = FakeRequest(pack_read_history(pack_peer_chat(900), 10))
        svc.add_request(req)
        self.assertIsNotNone(req.fake_data)
        self.assertEqual(len(svc.forwarded), 0)

    # --- Points 3 & 4: Replay on success, failed/offline, consecutive, incoming ---
    def test_replay_only_on_success_and_no_stale_permission(self):
        st = GhostState()
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        peer = pack_peer_user(1001)

        r1 = FakeRequest(pack_read_history(peer, 100))
        svc.add_request(r1)
        self.assertIsNotNone(r1.fake_data)

        # Failed / offline send must NOT replay
        s_fail = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        svc.add_request(s_fail)
        s_fail.completed(None, None, "OFFLINE")
        self.assertEqual(len(svc.forwarded), 1)

        # Successful send replays exact readHistory(peer, 100)
        s_ok = FakeRequest(pack_send(MSG_SEND_MEDIA, peer))
        svc.add_request(s_ok)
        s_ok.completed(True, None, None)
        self.assertEqual(len(svc.forwarded), 3)
        self.assertEqual(svc.forwarded[-1].payload, r1.payload)

        # Second consecutive send in now-read chat does NOT replay anything
        s_ok2 = FakeRequest(pack_send(MSG_SEND_MULTI_MEDIA, peer))
        svc.add_request(s_ok2)
        s_ok2.completed(True, None, None)
        self.assertEqual(len(svc.forwarded), 4)

        # New incoming message after reply is blocked cleanly again
        r2 = FakeRequest(pack_read_history(peer, 105))
        svc.add_request(r2)
        self.assertIsNotNone(r2.fake_data)

    def test_already_read_chat_leaves_no_stale_state(self):
        st = GhostState()
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        peer = pack_peer_user(1002)
        s = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        svc.add_request(s)
        s.completed(True, None, None)
        self.assertEqual(len(st.pending), 0)

    def test_toggle_read_on_reply_off_and_on_clears_pending(self):
        st = GhostState()
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        peer = pack_peer_user(1003)
        svc.add_request(FakeRequest(pack_read_history(peer, 10)))
        st.set_read_on_reply(False)
        st.set_read_on_reply(True)
        s = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        svc.add_request(s)
        s.completed(True, None, None)
        self.assertEqual(len(svc.forwarded), 1)

    def test_higher_max_id_replaces_lower_not_vice_versa(self):
        st = GhostState()
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        peer = pack_peer_user(1004)
        svc.add_request(FakeRequest(pack_read_history(peer, 50)))
        svc.add_request(FakeRequest(pack_read_history(peer, 40)))
        s = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        svc.add_request(s)
        s.completed(True, None, None)
        _, off = read_input_peer(svc.forwarded[-1].payload, 4)
        replayed_max, = struct.unpack_from("<i", svc.forwarded[-1].payload, len(svc.forwarded[-1].payload) - 4)
        self.assertEqual(replayed_max, 50)

    # --- Point 2: Multi-account isolation & logout ---
    def test_multi_account_isolation_and_logout_cleanup(self):
        st = GhostState()
        st.set_read_on_reply(True)
        ctx_a, ctx_b = FakeContext(), FakeContext()
        svc_a = FakeService(ctx_a, st)
        svc_b = FakeService(ctx_b, st)
        peer = pack_peer_user(2002)

        svc_b.add_request(FakeRequest(pack_read_history(peer, 30)))
        s_a = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        svc_a.add_request(s_a)
        s_a.completed(True, None, None)
        self.assertEqual(len(svc_b.forwarded), 0)

        # Deleting ctx_b (logout) automatically drops pending state
        del svc_b
        del ctx_b
        import gc
        gc.collect()
        self.assertEqual(len(st.pending), 0)

    # --- Point 5: mxResetReadReceiptDecision preserves foreign fakeData ---
    def test_reset_preserves_foreign_fake_data(self):
        st = GhostState()
        other = FakeRequest()
        other.fake_data = b"TYPING_BLOCK"
        st.reset_decision(other)
        self.assertEqual(other.fake_data, b"TYPING_BLOCK")

        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        r = FakeRequest(pack_read_history(pack_peer_user(3003), 9))
        svc.add_request(r)
        self.assertIsNotNone(r.fake_data)
        st.reset_decision(r)
        self.assertIsNone(r.fake_data)

    # --- Ghost Exceptions with InputPeerUserFromMessage ---
    def test_exception_add_remove_with_user_from_message(self):
        st = GhostState()
        st.ghost_mode = True
        st.hide_read = True
        svc = FakeService(FakeContext(), st)
        peer = pack_peer_user_from_message(pack_peer_channel(900), 12, 8888)

        r1 = FakeRequest(pack_read_history(peer, 1))
        svc.add_request(r1)
        self.assertIsNotNone(r1.fake_data)

        st.exceptions.add(8888)
        r2 = FakeRequest(pack_read_history(peer, 2))
        svc.add_request(r2)
        self.assertIsNone(r2.fake_data)

        st.exceptions.remove(8888)
        r3 = FakeRequest(pack_read_history(peer, 3))
        svc.add_request(r3)
        self.assertIsNotNone(r3.fake_data)

    # --- Idempotent repeated addRequest ---
    def test_repeated_add_request_is_idempotent(self):
        st = GhostState()
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        peer = pack_peer_user(5005)
        r = FakeRequest(pack_read_history(peer, 77))
        svc.add_request(r)
        svc.add_request(r)
        self.assertEqual(r.read_decision, DECISION_BLOCK)
        self.assertEqual(svc.blocked, 2)

    # --- Mid-flight maxId race & generation invalidation ---
    def test_mid_flight_incoming_stays_unread_and_no_double_replay(self):
        st = GhostState()
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        peer = pack_peer_user(9001)

        svc.add_request(FakeRequest(pack_read_history(peer, 100)))
        r1 = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        r2 = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        svc.add_request(r1)
        svc.add_request(r2)

        # New message 105 arrives while r1 and r2 are in flight.
        svc.add_request(FakeRequest(pack_read_history(peer, 105)))

        r1.completed(True, None, None)
        self.assertEqual(len(svc.forwarded), 3)
        max_id, = struct.unpack_from("<i", svc.forwarded[-1].payload, len(svc.forwarded[-1].payload) - 4)
        self.assertEqual(max_id, 100)

        # Parallel reply2 must not double-replay 100 or mark 105 read.
        r2.completed(True, None, None)
        self.assertEqual(len(svc.forwarded), 3)

        # Next reply replays 105.
        r3 = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        svc.add_request(r3)
        r3.completed(True, None, None)
        self.assertEqual(len(svc.forwarded), 5)
        max_id2, = struct.unpack_from("<i", svc.forwarded[-1].payload, len(svc.forwarded[-1].payload) - 4)
        self.assertEqual(max_id2, 105)

    def test_mid_flight_toggle_off_on_invalidates_snapshot(self):
        st = GhostState()
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        peer = pack_peer_user(9002)
        svc.add_request(FakeRequest(pack_read_history(peer, 42)))
        s = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        svc.add_request(s)
        st.set_read_on_reply(False)
        st.set_read_on_reply(True)
        s.completed(True, None, None)
        self.assertEqual(len(svc.forwarded), 1)

    def test_already_read_chat_ignores_message_arriving_mid_flight(self):
        st = GhostState()
        st.set_read_on_reply(True)
        svc = FakeService(FakeContext(), st)
        peer = pack_peer_user(9003)
        s = FakeRequest(pack_send(MSG_SEND_MESSAGE, peer))
        svc.add_request(s)
        svc.add_request(FakeRequest(pack_read_history(peer, 200)))
        s.completed(True, None, None)
        self.assertEqual(len(svc.forwarded), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
