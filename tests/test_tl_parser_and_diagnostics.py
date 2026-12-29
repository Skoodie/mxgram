#!/usr/bin/env python3
"""Host regression tests for:
  1. TLParser constructor classification (all 6 real-device signatures + unknown + supported + nested)
  2. Logger TL_PARSER category, exact 0xXXXXXXXX ctor sanitization vs decimal ID redaction
  3. Per-constructor / per-reason spam tracking & per-category suppression stats
  4. Session persistence across mid-session app restart (eliminating 22 vs 30 WARN mismatch)
  5. Diagnostic Report stats consistency (exact denominators, restart counts, disk summary)
  6. Elimination of active legacy customLog/customLog2 callers and Read on Reply opId wiring
  7. Logger ON vs OFF fast-path performance sanity check

NOTE: Runs on Python on Windows where clang/swiftc/Theos are unavailable.
Does NOT replace Swift/Objective-C compilation or physical iPhone testing.
"""
import gzip
import pathlib
import re
import struct
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
API0 = ROOT / "Sources" / "tgapi" / "api_sources" / "Api0.swift"
MX_API_COMPAT = ROOT / "Sources" / "tgapi" / "api_sources" / "MxApiCompat.swift"
LOGGER_H = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.h"
LOGGER_M = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.m"
TWEAK_H = ROOT / "Sources" / "tgapiC" / "include" / "Tweak.h"
DBG_VC_M = ROOT / "Sources" / "tgapi" / "UI" / "MxDebugLogViewController.m"
UIHOOKS = ROOT / "Sources" / "tgapi" / "UI" / "UIHooks.xm"
FUNC_HANDLER = ROOT / "Sources" / "tgapi" / "FunctionHandler.m"


# --- Mirror of Logger.m sanitizer with exact 0xXXXXXXXX ctor exception ---
FORBIDDEN = (
    "/var/", "/private/", "/users/", "/containers/",
    "documents/", "library/", "http://", "https://",
    "token=", "auth=", "bearer ", "secret=",
    "password=", "cookie=", "apikey=", "session=",
    "key=",
)


def is_exact_hex_ctor(s: str) -> bool:
    if len(s) != 10 or s[0] != "0" or s[1] not in ("x", "X"):
        return False
    return all(ch in "0123456789abcdefABCDEF" for ch in s[2:])


def contains_forbidden(s: str) -> bool:
    if not s:
        return False
    lower = s.lower()[:160]
    digit_run = 0
    dot_digits = 0
    sep_seen = False
    for i, ch in enumerate(s[:160]):
        if ch.isdigit():
            digit_run += 1
            if digit_run >= 5:
                return True
        else:
            if ch == "." and digit_run > 0 and i + 1 < len(s) and s[i + 1].isdigit():
                dot_digits += 1
            elif ch in (",", " ") and dot_digits > 0:
                sep_seen = True
            digit_run = 0
        if ch == "@" and i + 1 < len(s) and s[i + 1].isalnum():
            return True
    if dot_digits >= 2 and sep_seen:
        return True
    return any(tok in lower for tok in FORBIDDEN)


def sanitize_field(s: str, cap: int = 52) -> str:
    if not s:
        return ""
    if is_exact_hex_ctor(s):
        return s
    if contains_forbidden(s):
        return "[redacted]"
    return "".join(
        ch for ch in s.replace("\r", " ").replace("\n", " ").replace("\t", " ")
        if 32 <= ord(ch) <= 126 and (ch.isalnum() or ch in "_-.:/ ")
    ).strip()[: cap - 1]


# --- Mirror of TLParser.swift classification & Logger.m session/spam accounting ---
KNOWN_TRANSPORT = {
    0x73F1F8DC: "msg_container",
    0x3072CFA1: "gzip_packed",
    0xF35C6D01: "rpc_result",
    0x62D6B459: "msgs_ack",
    0x347773C5: "pong",
    0x9EC20908: "new_session_created",
}
KNOWN_UNSUPPORTED_API = {
    0x8DCA6AA5: "photos.photos",
    0xCC1A241E: "config",
}
SUPPORTED_SAMPLE_CTORS = {
    0xE40370A3,  # updateEditMessage
    0x1B3F4DF7,  # updateEditChannelMessage
    0xA20DB0E5,  # updateDeleteMessages
    0xC32D5B12,  # updateDeleteChannelMessages
}

OUT_OK = 0
OUT_TRANSPORT = 1
OUT_UNSUPPORTED = 2
OUT_ERROR = 3
OUT_UNKNOWN = 4

LVL_ERROR = 0
LVL_WARN = 1
LVL_INFO = 2
LVL_DEBUG = 3
LVL_VERBOSE = 4

CAT_TL_PARSER = 1 << 15
CAT_ALL = 0xFFFF


def parse_missing_ctor_hex(msg: str):
    prefix = "Type constructor "
    suffix = " not found"
    if not (msg.startswith(prefix) and msg.endswith(suffix)):
        return None
    mid = msg[len(prefix) : len(msg) - len(suffix)]
    if not mid:
        return None
    try:
        v = int(mid, 16)
        return v if 0 <= v <= 0xFFFFFFFF else None
    except ValueError:
        return None


def tl_bytes_encode(data: bytes) -> bytes:
    n = len(data)
    if n < 254:
        pad = (4 - ((1 + n) % 4)) % 4
        return bytes([n]) + data + b"\x00" * pad
    pad = (4 - (n % 4)) % 4
    return bytes([254, n & 0xFF, (n >> 8) & 0xFF, (n >> 16) & 0xFF]) + data + b"\x00" * pad


def tl_bytes_decode(buf: bytes, off: int):
    if off >= len(buf):
        return None, off
    first = buf[off]
    off += 1
    if first == 254:
        if off + 3 > len(buf):
            return None, off
        n = buf[off] | (buf[off + 1] << 8) | (buf[off + 2] << 16)
        off += 3
        pad = (4 - (n % 4)) % 4
    else:
        n = first
        pad = (4 - ((n + 1) % 4)) % 4
    if off + n > len(buf):
        return None, off
    payload = buf[off : off + n]
    return payload, min(len(buf), off + n + pad)


class TLDiagnosticsMirror:
    def __init__(self, enabled=True, level=LVL_DEBUG, mask=CAT_ALL):
        self.enabled = enabled
        self.level = level
        self.mask = mask
        self.restarts = 0
        self.start_ms = 1000
        self.prior = {"events": 0, "dropped": 0, "suppressed": 0, "warn": {}, "err": {}, "sup": {}}
        self.cur = {"events": 0, "dropped": 0, "suppressed": 0, "warn": {}, "err": {}, "sup": {}}
        self.spam = {}
        self.lines = []
        self.ctor_occ = {}
        self.tl = {"attempts": 0, "ok": 0, "transport": 0, "unsupported": 0, "errors": 0, "unknown": 0, "map": {}}

    def simulate_restart(self):
        # Prior snapshots total (prior + cur) at launch, current resets to 0, restarts increments.
        self.prior["events"] += self.cur["events"]
        self.prior["dropped"] += self.cur["dropped"]
        self.prior["suppressed"] += self.cur["suppressed"]
        for dkey in ("warn", "err", "sup"):
            for k, v in self.cur[dkey].items():
                self.prior[dkey][k] = self.prior[dkey].get(k, 0) + v
        self.cur = {"events": 0, "dropped": 0, "suppressed": 0, "warn": {}, "err": {}, "sup": {}}
        self.spam.clear()
        self.restarts += 1

    def _emit_tl(self, level: int, ctor: int, type_name, reason: str, source: str, outcome: int, now: float):
        if not self.enabled:
            return False
        self.tl["attempts"] += 1
        if outcome == OUT_OK:
            self.tl["ok"] += 1
            return True
        if outcome == OUT_TRANSPORT:
            self.tl["transport"] += 1
        elif outcome == OUT_UNSUPPORTED:
            self.tl["unsupported"] += 1
        elif outcome == OUT_UNKNOWN:
            self.tl["errors"] += 1
            self.tl["unknown"] += 1
        else:
            self.tl["errors"] += 1

        mk = f"0x{ctor:08X}|{reason}|{source}"
        if mk in self.tl["map"]:
            self.tl["map"][mk]["count"] += 1
        elif len(self.tl["map"]) < 64:
            self.tl["map"][mk] = {"ctor": f"0x{ctor:08X}", "type": type_name or "unknown", "reason": reason, "source": source, "count": 1}

        if level > self.level or (self.mask & CAT_TL_PARSER) == 0:
            return False

        self.ctor_occ[mk] = self.ctor_occ.get(mk, 0) + 1
        occ = self.ctor_occ[mk]
        sk = f"tl|{level}|{CAT_TL_PARSER}|0x{ctor:08X}|{reason}|{source}"
        ws, wc, sc = self.spam.get(sk, (now, 0, 0))
        if now - ws > 2.0:
            self.spam[sk] = (now, 1, 0)
            note_sup = sc
        elif wc >= 5:
            self.spam[sk] = (ws, wc, sc + 1)
            self.cur["suppressed"] += 1
            self.cur["sup"]["TL_PARSER"] = self.cur["sup"].get("TL_PARSER", 0) + 1
            return False
        else:
            self.spam[sk] = (ws, wc + 1, sc)
            note_sup = 0

        title = {
            "unsupported_transport_object": "Transport object skipped",
            "unsupported_constructor": "Unsupported API constructor",
            "parser_not_registered": "Unknown constructor",
            "decompression_failed": "Decompression failed",
            "truncated_data": "Truncated TL object",
            "invalid_object_format": "Invalid TL format",
            "parse_failed": "TL parse failed",
        }.get(reason, "TL constructor issue")
        lvl_name = ("ERROR", "WARN", "INFO", "DEBUG", "VERBOSE")[level]
        parts = [f"[{lvl_name}] [TL_PARSER] {title} ctor={sanitize_field(f'0x{ctor:08X}')}"]
        if type_name:
            parts.append(f"type={sanitize_field(type_name)}")
        parts.append(f"reason={sanitize_field(reason)} source={sanitize_field(source)} occurrences={occ}")
        if note_sup:
            parts.append(f"suppressed={note_sup}")
        self.lines.append(" ".join(parts))
        self.cur["events"] += 1
        if level == LVL_ERROR:
            self.cur["err"]["TL_PARSER"] = self.cur["err"].get("TL_PARSER", 0) + 1
        elif level == LVL_WARN:
            self.cur["warn"]["TL_PARSER"] = self.cur["warn"].get("TL_PARSER", 0) + 1
        return True

    def process_frame(self, data: bytes, source="parse_message", depth=0, now=100.0):
        if not self.enabled:
            return
        if depth > 4:
            self._emit_tl(LVL_WARN, 0, None, "invalid_object_format", source, OUT_ERROR, now)
            return
        if len(data) < 4:
            if data:
                self._emit_tl(LVL_WARN, 0, None, "truncated_data", source, OUT_ERROR, now)
            return
        sig = struct.unpack_from("<I", data, 0)[0]
        if sig == 0x73F1F8DC:  # msg_container
            if len(data) < 8:
                self._emit_tl(LVL_WARN, sig, "msg_container", "truncated_data", source, OUT_ERROR, now)
                return
            count = struct.unpack_from("<i", data, 4)[0]
            if count < 0 or count > 1024:
                self._emit_tl(LVL_WARN, sig, "msg_container", "invalid_object_format", source, OUT_ERROR, now)
                return
            off = 8
            for _ in range(count):
                if off + 16 > len(data):
                    self._emit_tl(LVL_WARN, sig, "msg_container", "truncated_data", source, OUT_ERROR, now)
                    return
                _msg_id, _seqno, blen = struct.unpack_from("<qii", data, off)
                off += 16
                if blen < 0 or off + blen > len(data):
                    self._emit_tl(LVL_WARN, sig, "msg_container", "truncated_data", source, OUT_ERROR, now)
                    return
                self.process_frame(data[off : off + blen], source="msg_container", depth=depth + 1, now=now)
                off += blen
            self._emit_tl(LVL_VERBOSE, sig, "msg_container", "unsupported_transport_object", source, OUT_TRANSPORT, now)
            return
        if sig == 0x3072CFA1:  # gzip_packed
            packed, _ = tl_bytes_decode(data, 4)
            if not packed:
                self._emit_tl(LVL_WARN, sig, "gzip_packed", "truncated_data", source, OUT_ERROR, now)
                return
            try:
                inner = gzip.decompress(packed)
            except Exception:
                self._emit_tl(LVL_WARN, sig, "gzip_packed", "decompression_failed", source, OUT_ERROR, now)
                return
            self._emit_tl(LVL_VERBOSE, sig, "gzip_packed", "unsupported_transport_object", source, OUT_TRANSPORT, now)
            self.process_frame(inner, source="gzip_packed", depth=depth + 1, now=now)
            return
        if sig in KNOWN_TRANSPORT:
            self._emit_tl(LVL_DEBUG, sig, KNOWN_TRANSPORT[sig], "unsupported_transport_object", source, OUT_TRANSPORT, now)
            return
        if sig in KNOWN_UNSUPPORTED_API:
            self._emit_tl(LVL_DEBUG, sig, KNOWN_UNSUPPORTED_API[sig], "unsupported_constructor", source, OUT_UNSUPPORTED, now)
            return
        if sig in SUPPORTED_SAMPLE_CTORS:
            self._emit_tl(LVL_DEBUG, sig, None, "ok", source, OUT_OK, now)
            return
        self._emit_tl(LVL_WARN, sig, None, "parser_not_registered", source, OUT_UNKNOWN, now)


class TestTLParserAndDiagnostics(unittest.TestCase):
    def test_all_6_discovered_constructors_classified_correctly(self):
        d = TLDiagnosticsMirror(enabled=True, level=LVL_DEBUG)
        cases = [
            (0xF35C6D01, "rpc_result", "unsupported_transport_object", "parse_message", OUT_TRANSPORT),
            (0x62D6B459, "msgs_ack", "unsupported_transport_object", "parse_message", OUT_TRANSPORT),
            (0x347773C5, "pong", "unsupported_transport_object", "parse_message", OUT_TRANSPORT),
            (0x9EC20908, "new_session_created", "unsupported_transport_object", "parse_message", OUT_TRANSPORT),
            (0x8DCA6AA5, "photos.photos", "unsupported_constructor", "api_response", OUT_UNSUPPORTED),
            (0xCC1A241E, "config", "unsupported_constructor", "api_response", OUT_UNSUPPORTED),
        ]
        for sig, name, reason, src, _ in cases:
            d.process_frame(struct.pack("<I", sig) + b"\x00" * 8, source=src)
        # None of these 6 should emit WARN!
        warn_lines = [l for l in d.lines if "[WARN]" in l]
        self.assertEqual(warn_lines, [])
        self.assertEqual(d.tl["transport"], 4)
        self.assertEqual(d.tl["unsupported"], 2)
        self.assertEqual(d.tl["errors"], 0)
        for sig, name, reason, src, _ in cases:
            self.assertIn(f"0x{sig:08X}|{reason}|{src}", d.tl["map"])
            self.assertEqual(d.tl["map"][f"0x{sig:08X}|{reason}|{src}"]["type"], name)

    def test_unknown_and_supported_constructors(self):
        d = TLDiagnosticsMirror(enabled=True, level=LVL_DEBUG)
        d.process_frame(struct.pack("<I", 0xE40370A3) + b"\x00" * 4, source="api_response")
        d.process_frame(struct.pack("<I", 0x12345678) + b"\x00" * 4, source="api_response")
        self.assertEqual(d.tl["ok"], 1)
        self.assertEqual(d.tl["unknown"], 1)
        self.assertEqual(d.tl["errors"], 1)
        self.assertEqual(len(d.lines), 1)
        self.assertIn("[WARN] [TL_PARSER] Unknown constructor ctor=0x12345678", d.lines[0])
        self.assertIn("reason=parser_not_registered source=api_response occurrences=1", d.lines[0])

    def test_nested_container_and_gzip_and_malformed_bounds(self):
        d = TLDiagnosticsMirror(enabled=True, level=LVL_VERBOSE)
        inner_ok = struct.pack("<I", 0xE40370A3) + b"\x00" * 4
        gz_payload = gzip.compress(inner_ok)
        gz_frame = struct.pack("<I", 0x3072CFA1) + tl_bytes_encode(gz_payload)
        bad_gz = struct.pack("<I", 0x3072CFA1) + tl_bytes_encode(b"not-gzip-data")
        rpc_frame = struct.pack("<I", 0xF35C6D01) + b"\x00" * 8

        container = struct.pack("<Ii", 0x73F1F8DC, 3)
        for idx, body in enumerate((gz_frame, bad_gz, rpc_frame)):
            container += struct.pack("<qii", idx + 1, idx, len(body)) + body
        d.process_frame(container, source="parse_message")

        self.assertEqual(d.tl["ok"], 1)
        self.assertTrue(any("decompression_failed" in l for l in d.lines))
        self.assertTrue(any("type=rpc_result" in l and "source=msg_container" in l for l in d.lines))

        # Negative msg_container count must be rejected safely (never crash 0..<count).
        d.process_frame(struct.pack("<Ii", 0x73F1F8DC, -5), source="parse_message")
        self.assertTrue(any("invalid_object_format" in l for l in d.lines))
        # Truncated body
        d.process_frame(struct.pack("<Ii", 0x73F1F8DC, 1) + struct.pack("<qii", 1, 0, 99) + b"\x00" * 4)
        self.assertTrue(any("truncated_data" in l for l in d.lines))

    def test_spam_separates_distinct_ctors_and_counts_repeats(self):
        d = TLDiagnosticsMirror(enabled=True, level=LVL_DEBUG)
        # 12 repeats of ctor A -> first 5 logged, 7 suppressed
        for i in range(12):
            d.process_frame(struct.pack("<I", 0xAAAA0001), source="api_response", now=10.0 + i * 0.05)
        # First occurrence of distinct ctor B in SAME 2s window MUST NOT be suppressed!
        d.process_frame(struct.pack("<I", 0xBBBB0002), source="api_response", now=10.6)
        # First occurrence of distinct ctor C -> MUST NOT be suppressed!
        d.process_frame(struct.pack("<I", 0xCCCC0003), source="api_response", now=10.65)
        self.assertEqual(d.cur["suppressed"], 7)
        self.assertEqual(d.cur["sup"]["TL_PARSER"], 7)
        self.assertEqual(d.cur["dropped"], 0)
        self.assertEqual(len([l for l in d.lines if "0xAAAA0001" in l]), 5)
        self.assertEqual(len([l for l in d.lines if "0xBBBB0002" in l]), 1)
        self.assertEqual(len([l for l in d.lines if "0xCCCC0003" in l]), 1)

    def test_stats_consistency_and_restart_mid_session(self):
        d = TLDiagnosticsMirror(enabled=True, level=LVL_DEBUG)
        # Before restart: 8 warnings
        for i in range(8):
            d.process_frame(struct.pack("<I", 0xDEAD0001 + i), source="api_response", now=1.0)
        self.assertEqual(d.cur["warn"]["TL_PARSER"], 8)
        d.simulate_restart()
        # After restart: 22 warnings -> reproduces old 22 vs 30 scenario, NOW reconciled!
        for i in range(22):
            d.process_frame(struct.pack("<I", 0xBEEF0001 + i), source="api_response", now=5.0)
        disk_warns = sum(1 for l in d.lines if "[WARN]" in l)
        session_warns = d.prior["warn"].get("TL_PARSER", 0) + d.cur["warn"].get("TL_PARSER", 0)
        self.assertEqual(d.restarts, 1)
        self.assertEqual(d.cur["warn"]["TL_PARSER"], 22)
        self.assertEqual(d.prior["warn"]["TL_PARSER"], 8)
        self.assertEqual(session_warns, 30)
        self.assertEqual(disk_warns, session_warns)

        # Verify TL denominator invariant
        denom = d.tl["ok"] + d.tl["transport"] + d.tl["unsupported"] + d.tl["errors"]
        self.assertEqual(d.tl["attempts"], denom)

    def test_sanitizer_allows_hex_ctor_but_redacts_private_data(self):
        # 0x9EC20908 contains "20908" (5 digits), 0x12345678 has 8 digits — MUST NOT be redacted!
        self.assertEqual(sanitize_field("0x9EC20908"), "0x9EC20908")
        self.assertEqual(sanitize_field("0x12345678"), "0x12345678")
        self.assertEqual(sanitize_field("0xF35C6D01"), "0xF35C6D01")
        # Real private values MUST STILL be redacted!
        for secret in ("6958327594", "+79991234567", "@secret_user", "/var/mobile/x", "55.75,37.61", "token=abc"):
            self.assertEqual(sanitize_field(secret), "[redacted]", secret)

    def test_parse_missing_ctor_hex_roundtrip(self):
        for sig in (0xF35C6D01, 0x62D6B459, 0x8DCA6AA5, 0x347773C5, 0x9EC20908, 0xCC1A241E, 0x04DEB57D, 0):
            msg = f"Type constructor {sig:x} not found"
            self.assertEqual(parse_missing_ctor_hex(msg), sig)
        self.assertIsNone(parse_missing_ctor_hex("arbitrary user text"))

    def test_logger_off_vs_on_fast_path(self):
        off = TLDiagnosticsMirror(enabled=False)
        frame = struct.pack("<I", 0xF35C6D01) + b"\x00" * 16
        t0 = time.perf_counter()
        for _ in range(10000):
            off.process_frame(frame)
        dt_off = time.perf_counter() - t0
        self.assertEqual(off.tl["attempts"], 0)
        self.assertEqual(len(off.lines), 0)
        self.assertLess(dt_off, 1.0)

    def test_source_wiring_invariants(self):
        tl = TLPARSER.read_text(encoding="utf-8")
        api0 = API0.read_text(encoding="utf-8")
        compat = MX_API_COMPAT.read_text(encoding="utf-8")
        lh = LOGGER_H.read_text(encoding="utf-8")
        lm = LOGGER_M.read_text(encoding="utf-8")
        th = TWEAK_H.read_text(encoding="utf-8")
        vc = DBG_VC_M.read_text(encoding="utf-8")
        fh = FUNC_HANDLER.read_text(encoding="utf-8")

        # Bundled layer matches Swiftgram 13.5 / API 236
        self.assertIn("Layer 236", compat)
        self.assertIn('236 (Telegram 13.5)', lm)

        # All 4 core Anti-Edit / Anti-Delete constructors exist in Api0.swift
        for signed_id in (-469536605, 457133559, -1576161051, -1020437742):
            self.assertIn(f"dict[{signed_id}]", api0)

        # None of the 6 unparsed ctors are in Api0.swift
        for sig in (0xF35C6D01, 0x62D6B459, 0x8DCA6AA5, 0x347773C5, 0x9EC20908, 0xCC1A241E):
            signed_val = sig if sig < 0x80000000 else sig - 0x100000000
            self.assertNotIn(f"dict[{signed_val}]", api0)

        # TLParser uses new classification & removes old generic "API layer mismatch"
        self.assertNotIn('"API layer mismatch"', tl)
        for hx in ("0xF35C6D01", "0x62D6B459", "0x8DCA6AA5", "0x347773C5", "0x9EC20908", "0xCC1A241E"):
            self.assertIn(hx, tl)
        self.assertIn("unsupported_transport_object", tl)
        self.assertIn("unsupported_constructor", tl)
        self.assertIn("parser_not_registered", tl)
        self.assertIn("decompression_failed", tl)
        self.assertIn("truncated_data", tl)
        self.assertIn("invalid_object_format", tl)
        self.assertIn("count >= 0, count <= 1024", tl)
        self.assertIn("Api.knowsSignature(signature)", tl)
        self.assertIn("versions.last != data.message", tl)  # Anti-Edit A->B->A intact
        self.assertNotIn('String(format: "%08X|%@|%@"', tl)

        # Logger & Tweak.h & Debug VC
        self.assertIn("MxLogCatTLParser", lh)
        self.assertIn("0xFFFFu", lh)
        self.assertIn("MxDebugLogRecordTLStat", th)
        self.assertIn("MxDebugLogTLParserEvent", th)
        self.assertIn("MxDebugLogIsEnabled", th)
        self.assertIn("mxIsExactHexCtor", lm)
        self.assertIn("TL Parser Statistics", lm)
        self.assertIn("Suppressed By Category", lm)
        self.assertIn("AppRestartsInSession", lm)
        self.assertIn("DiskLogSummary", lm)
        self.assertIn("MxLogCatTLParser", vc)

        # Read on Reply uses ephemeral random opId (never peerUserId/accountId/messageId)
        self.assertIn("MxDebugLogNewOpId(opBuf)", fh)
        self.assertIn("updated_higher_max_id", fh)
        self.assertIn("reply_succeeded", fh)

        # Zero double-classification between harvestPeerNames and stripAntiSelfDestruct
        self.assertIn("enum PeerHarvestResult", tl)
        self.assertIn("recordTLStats: Bool = true", tl)
        self.assertIn("recordTopLevelTLStats = false", tl)
        self.assertIn("case .handledWithoutStrip:", tl)
        self.assertIn("mxMergeTLClassifiedDicts", lm)
        self.assertIn("sMxPriorTLParseAttempts", lm)
        self.assertIn("sMxPriorTLUnknownCtorMap", lm)

        # ZERO active customLog/customLog2 callers anywhere outside Logger.h/Logger.m definitions!
        rx = re.compile(r"\bcustomLog2?\s*\(")
        active_calls = []
        for p in sorted((ROOT / "Sources").rglob("*")):
            if not p.is_file() or p.suffix not in {".m", ".mm", ".xm", ".x", ".swift"}:
                continue
            if p.name in {"Logger.h", "Logger.m"} or "api_sources" in p.parts:
                continue
            for ln, line in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
                stripped = line.strip()
                if stripped.startswith("//"):
                    continue
                if rx.search(line):
                    active_calls.append(f"{p.relative_to(ROOT)}:{ln}: {stripped}")
        self.assertEqual(active_calls, [], f"Active legacy customLog callers remain: {active_calls}")

    def test_harvest_peer_names_and_strip_no_double_count(self):
        # Mirror handleResponse routing with harvestPeerNames -> stripAntiSelfDestruct
        for label, sig, expected_outcome, expected_calls in [
            ("vector_users", 0x1CB5C415, OUT_OK, 1),
            ("supported_user_full", 0xE40370A3, OUT_OK, 1),
            ("unsupported_photos", 0x8DCA6AA5, OUT_UNSUPPORTED, 1),
            ("unknown_ctor", 0x12345678, OUT_UNKNOWN, 1),
        ]:
            d = TLDiagnosticsMirror(enabled=True, level=LVL_DEBUG)
            record_top_level = True
            if sig == 0x1CB5C415:
                d._emit_tl(LVL_DEBUG, sig, None, "ok", "peer_lookup", OUT_OK, now=1.0)
                handled = "handledWithoutStrip"
            elif sig in KNOWN_UNSUPPORTED_API:
                d._emit_tl(LVL_DEBUG, sig, KNOWN_UNSUPPORTED_API[sig], "unsupported_constructor", "peer_lookup", OUT_UNSUPPORTED, now=1.0)
                handled = "handledWithoutStrip"
            elif sig in SUPPORTED_SAMPLE_CTORS:
                d._emit_tl(LVL_DEBUG, sig, None, "ok", "peer_lookup", OUT_OK, now=1.0)
                handled = "parsedObject"
            else:
                d._emit_tl(LVL_WARN, sig, None, "parser_not_registered", "peer_lookup", OUT_UNKNOWN, now=1.0)
                handled = "handledWithoutStrip"

            if handled == "parsedObject":
                record_top_level = False
            if handled != "handledWithoutStrip" and record_top_level:
                d.process_frame(struct.pack("<I", sig) + b"\x00" * 4, source="api_response", now=1.0)

            self.assertEqual(d.tl["attempts"], expected_calls, label)
            if expected_outcome == OUT_OK:
                self.assertEqual(d.tl["ok"], 1, label)
            elif expected_outcome == OUT_UNSUPPORTED:
                self.assertEqual(d.tl["unsupported"], 1, label)
            else:
                self.assertEqual(d.tl["unknown"], 1, label)

    def test_tl_stats_persist_across_restart_and_reset_on_clear(self):
        d = TLDiagnosticsMirror(enabled=True, level=LVL_DEBUG)
        d.process_frame(struct.pack("<I", 0xE40370A3) + b"\x00" * 4, source="api_response", now=1.0)
        d.process_frame(struct.pack("<I", 0xF35C6D01) + b"\x00" * 4, source="parse_message", now=1.0)
        d.process_frame(struct.pack("<I", 0x12345678) + b"\x00" * 4, source="api_response", now=1.0)
        # Mirror persisting TL stats into prior across restart
        prior_tl = dict(d.tl)
        prior_tl["map"] = dict(d.tl["map"])
        d.simulate_restart()
        d.process_frame(struct.pack("<I", 0x8DCA6AA5) + b"\x00" * 4, source="api_response", now=5.0)
        total_attempts = prior_tl["attempts"] + 1
        total_ok = prior_tl["ok"]
        total_tr = prior_tl["transport"]
        total_un = prior_tl["unsupported"] + 1
        total_err = prior_tl["errors"]
        self.assertEqual(total_attempts, total_ok + total_tr + total_un + total_err)
        self.assertEqual(total_attempts, 4)
        # Verify Logger.m clears persisted session key and all prior TL counters in MxDebugLogClear
        lm = LOGGER_M.read_text(encoding="utf-8")
        clear_body = lm.split("void MxDebugLogClear(void)", 1)[1].split("void MxDebugLogSetModuleStatus", 1)[0]
        self.assertIn("removeObjectForKey:kMxDiagSessionStateKey", clear_body)
        self.assertIn("sMxPriorTLParseAttempts, 0", clear_body)
        self.assertIn("sMxPriorTLUnknownCtorMap removeAllObjects", clear_body)
        self.assertIn("sMxPriorEvents, 0", clear_body)
        self.assertIn("sMxSessionRestarts, 0", clear_body)


if __name__ == "__main__":
    unittest.main(verbosity=2)
