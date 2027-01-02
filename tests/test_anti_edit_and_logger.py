#!/usr/bin/env python3
"""Host regression tests for:
  1. Anti-Edit A -> B -> A tracking (mirrors TLParser.swift trackMessageVersions)
  2. Centralized MX Debug Logger (mirrors Logger.m privacy, rotation, bounds,
     filtering, spam protection, expiry, clear-during-write, concurrency)
  3. Source-wiring & privacy invariants across MxGram modules and backup schema.

NOTE: Runs on Python on Windows where clang/swiftc/Theos are unavailable.
Does NOT replace Xcode/Theos compilation or physical iPhone testing.
"""
import concurrent.futures
import os
import pathlib
import re
import tempfile
import threading
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
LOGGER_H = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.h"
LOGGER_M = ROOT / "Sources" / "tgapi" / "Logger" / "Logger.m"
TWEAK_H = ROOT / "Sources" / "tgapiC" / "include" / "Tweak.h"
DBG_VC_M = ROOT / "Sources" / "tgapi" / "UI" / "MxDebugLogViewController.m"
MX_M = ROOT / "Sources" / "tgapi" / "UI" / "Mx.m"
SETTINGS_M = ROOT / "Sources" / "tgapi" / "MxSettingsHelpers.m"


# --- Mirror of fixed TLParser.swift trackMessageVersions ---
class EditTrackerMirror:
    MAX_VERSIONS = 20
    MAX_MESSAGES = 2000

    def __init__(self):
        self.history = {}       # (peer, id) -> [str]
        self.last_date = {}     # (peer, id) -> int
        self.order = []
        self.edited_log = []
        self.realtime_events = 0
        self.lock = threading.Lock()

    def process(self, peer: int, msg_id: int, text: str, edit_date=None, outgoing: bool = False):
        if msg_id == 0 or not text or outgoing:
            return "ignored"
        key = (peer, msg_id)
        with self.lock:
            if key not in self.history:
                self.history[key] = [text]
                self.order.append(key)
                while len(self.order) > self.MAX_MESSAGES:
                    old = self.order.pop(0)
                    self.history.pop(old, None)
                    self.last_date.pop(old, None)
                return "original_recorded"

            versions = self.history[key]
            if edit_date is None:
                return "unchanged_no_edit_date" if versions[-1] == text else "no_edit_date"
            if key in self.last_date and edit_date < self.last_date[key]:
                return "stale_edit_date"
            if versions[-1] == text:
                return "duplicate_version"

            prev = versions[-1]
            versions.append(text)
            if len(versions) > self.MAX_VERSIONS:
                # Drop middle, keep index 0 (original)
                del versions[1 : len(versions) - self.MAX_VERSIONS + 1]
            self.last_date[key] = edit_date
            self.edited_log.insert(0, {"peer": peer, "id": msg_id, "old": prev, "new": text})
            self.realtime_events += 1
            return "version_saved"

    def simulate_restart(self):
        # Persisted MxEditHistoryByPeer and MxEditLastDateByPeer both survive restart.
        persisted_history = {k: list(v) for k, v in self.history.items()}
        persisted_dates = dict(self.last_date)
        self.history = persisted_history
        self.last_date = persisted_dates

    def load_legacy_without_dates(self, legacy_history):
        self.history = {k: list(v) for k, v in legacy_history.items()}
        self.last_date = {}


# --- Mirror of Logger.m sanitizer & storage/rotation engine ---
FORBIDDEN = (
    "/var/", "/private/", "/users/", "/containers/",
    "documents/", "library/", "http://", "https://",
    "token=", "auth=", "bearer ", "secret=",
    "password=", "cookie=", "apikey=", "session=",
    "key=",
)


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


def sanitize_field(s: str, cap: int) -> str:
    if not s:
        return ""
    if contains_forbidden(s):
        return "[redacted]"
    cleaned = "".join(
        ch for ch in s.replace("\r", " ").replace("\n", " ").replace("\t", " ")
        if 32 <= ord(ch) <= 126 and (ch.isalnum() or ch in "_-.:/ ")
    ).strip()
    return cleaned[: cap - 1]


class LoggerMirror:
    def __init__(self, directory: pathlib.Path, seg_max=4096, seg_count=5, total_max=20480):
        self.dir = directory
        self.seg_max = seg_max
        self.seg_count = seg_count
        self.total_max = total_max
        self.enabled = False
        self.level = 2  # INFO
        self.mask = 0x7FFF
        self.expires_at = 0.0
        self.lock = threading.Lock()
        self.ring = []
        self.events = 0
        self.dropped = 0
        self.suppressed = 0
        self.spam = {}
        self.clear_gen = 0
        self._in_logger = threading.local()

    def set_enabled(self, on: bool, duration_min: int = 15, now: float = None):
        now = time.time() if now is None else now
        if duration_min not in (5, 15, 30, 60):
            duration_min = 15
        self.enabled = on
        self.expires_at = (now + duration_min * 60.0) if on else 0.0

    def should_log(self, level: int, cat: int, now: float = None) -> bool:
        if not self.enabled:
            return False
        now = time.time() if now is None else now
        if self.expires_at > 0 and now >= self.expires_at:
            self.enabled = False
            self.expires_at = 0.0
            return False
        return level <= self.level and (self.mask & cat) != 0

    def _seg_path(self, i: int) -> pathlib.Path:
        return self.dir / ("mx_debug.log" if i == 0 else f"mx_debug.{i}.log")

    def _rotate_if_needed(self, incoming_len: int):
        active = self._seg_path(0)
        cur = active.stat().st_size if active.exists() else 0
        if cur + incoming_len <= self.seg_max:
            return
        oldest = self._seg_path(self.seg_count - 1)
        if oldest.exists():
            oldest.unlink()
        for i in range(self.seg_count - 2, -1, -1):
            src = self._seg_path(i)
            dst = self._seg_path(i + 1)
            if src.exists():
                if dst.exists():
                    dst.unlink()
                src.rename(dst)

    def _prune_total(self):
        files = sorted(self.dir.glob("mx_debug*.log"), key=lambda p: p.stat().st_mtime)
        total = sum(p.stat().st_size for p in files)
        for p in files:
            if total <= self.total_max:
                break
            sz = p.stat().st_size
            p.unlink()
            total -= sz

    def log(self, level: int, cat: int, event: str, reason: str = "", code: str = "", now: float = None):
        if getattr(self._in_logger, "active", False):
            return False
        if not self.should_log(level, cat, now=now):
            return False
        self._in_logger.active = True
        try:
            gen = self.clear_gen
            now = time.time() if now is None else now
            ce = sanitize_field(event, 68) or "event"
            cr = sanitize_field(reason, 52)
            cc = sanitize_field(code, 36)
            spam_key = (level, cat, ce, cr, cc)
            with self.lock:
                if gen != self.clear_gen:
                    return False
                ws, wc, sup = self.spam.get(spam_key, (now, 0, 0))
                if now - ws > 2.0:
                    self.spam[spam_key] = (now, 1, 0)
                    sup_note = sup
                elif wc >= 5:
                    self.spam[spam_key] = (ws, wc, sup + 1)
                    self.suppressed += 1
                    return False
                else:
                    self.spam[spam_key] = (ws, wc + 1, sup)
                    sup_note = 0

                line = f"[{int(now)}] [L{level}] [C{cat}] {ce}"
                if cr:
                    line += f" reason={cr}"
                if cc:
                    line += f" code={cc}"
                if sup_note:
                    line += f" suppressed={sup_note}"
                line += "\n"
                raw = line.encode("utf-8")
                self._rotate_if_needed(len(raw))
                with self._seg_path(0).open("ab") as f:
                    f.write(raw)
                self._prune_total()
                self.ring.append(line.strip())
                if len(self.ring) > 500:
                    self.ring.pop(0)
                self.events += 1
                return True
        finally:
            self._in_logger.active = False

    def clear(self):
        with self.lock:
            self.clear_gen += 1
            self.ring.clear()
            self.events = 0
            self.dropped = 0
            self.suppressed = 0
            self.spam.clear()
            for p in self.dir.glob("mx_debug*.log"):
                p.unlink()

    def total_bytes(self) -> int:
        return sum(p.stat().st_size for p in self.dir.glob("mx_debug*.log"))


class TestAntiEditAndLogger(unittest.TestCase):
    # --- Task 1: Anti-Edit ---
    def test_anti_edit_a_b_a_and_sequences(self):
        t = EditTrackerMirror()
        self.assertEqual(t.process(100, 1, "Привет"), "original_recorded")
        self.assertEqual(t.process(100, 1, "Пока", edit_date=10), "version_saved")
        self.assertEqual(t.process(100, 1, "Привет", edit_date=20), "version_saved")
        self.assertEqual(t.history[(100, 1)], ["Привет", "Пока", "Привет"])
        self.assertEqual(len(t.edited_log), 2)
        self.assertEqual(t.realtime_events, 2)

        # A -> B -> C -> A
        t2 = EditTrackerMirror()
        t2.process(100, 2, "A")
        t2.process(100, 2, "B", edit_date=1)
        t2.process(100, 2, "C", edit_date=2)
        t2.process(100, 2, "A", edit_date=3)
        self.assertEqual(t2.history[(100, 2)], ["A", "B", "C", "A"])

        # A -> B -> B (no duplicate)
        t3 = EditTrackerMirror()
        t3.process(100, 3, "A")
        self.assertEqual(t3.process(100, 3, "B", edit_date=1), "version_saved")
        self.assertEqual(t3.process(100, 3, "B", edit_date=2), "duplicate_version")
        self.assertEqual(t3.history[(100, 3)], ["A", "B"])
        self.assertEqual(t3.realtime_events, 1)

        # A -> B -> A -> B
        t4 = EditTrackerMirror()
        t4.process(100, 4, "A")
        t4.process(100, 4, "B", edit_date=1)
        t4.process(100, 4, "A", edit_date=2)
        t4.process(100, 4, "B", edit_date=3)
        self.assertEqual(t4.history[(100, 4)], ["A", "B", "A", "B"])

    def test_anti_edit_redelivery_stale_history_restart_and_cap(self):
        t = EditTrackerMirror()
        t.process(200, 5, "Привет")
        self.assertEqual(t.process(200, 5, "Пока", edit_date=100), "version_saved")
        # Duplicate redelivery
        self.assertEqual(t.process(200, 5, "Пока", edit_date=100), "duplicate_version")
        # Stale out-of-order editDate
        self.assertEqual(t.process(200, 5, "Старое", edit_date=90), "stale_edit_date")
        # History reload with no editDate
        self.assertEqual(t.process(200, 5, "Привет", edit_date=None), "no_edit_date")
        self.assertEqual(t.process(200, 5, "Пока", edit_date=None), "unchanged_no_edit_date")
        # Restart preserves BOTH history AND last_date: stale editDate=90 is still rejected!
        t.simulate_restart()
        self.assertEqual(t.process(200, 5, "УстаревшееПослеРестарта", edit_date=90), "stale_edit_date")
        self.assertEqual(t.process(200, 5, "Привет", edit_date=200), "version_saved")
        self.assertEqual(t.history[(200, 5)], ["Привет", "Пока", "Привет"])

        # Backward compat: legacy MxEditHistoryByPeer without MxEditLastDateByPeer
        tl = EditTrackerMirror()
        tl.load_legacy_without_dates({(400, 9): ["OldA", "OldB"]})
        self.assertEqual(tl.process(400, 9, "OldA", edit_date=50), "version_saved")
        tl.simulate_restart()
        self.assertEqual(tl.process(400, 9, "Stale", edit_date=40), "stale_edit_date")
        self.assertEqual(tl.history[(400, 9)], ["OldA", "OldB", "OldA"])

        # > 20 consecutive edits keeps original at index 0 and caps length at 20
        tc = EditTrackerMirror()
        tc.process(300, 1, "ORIG")
        for i in range(1, 28):
            tc.process(300, 1, f"v{i}", edit_date=i)
        self.assertEqual(len(tc.history[(300, 1)]), 20)
        self.assertEqual(tc.history[(300, 1)][0], "ORIG")
        self.assertEqual(tc.history[(300, 1)][-1], "v27")

        # Same message ID in different dialogs + outgoing ignored
        ts = EditTrackerMirror()
        ts.process(111, 7, "chat1-orig")
        ts.process(222, 7, "chat2-orig")
        ts.process(111, 7, "chat1-edit", edit_date=1)
        self.assertEqual(ts.history[(111, 7)], ["chat1-orig", "chat1-edit"])
        self.assertEqual(ts.history[(222, 7)], ["chat2-orig"])
        self.assertEqual(ts.process(111, 8, "mine", outgoing=True), "ignored")
        self.assertNotIn((111, 8), ts.history)

    # --- Task 2, 5, 6, 7: MX Debug Logger ---
    def test_logger_disabled_by_default_and_auto_expiry(self):
        with tempfile.TemporaryDirectory() as tmp:
            lg = LoggerMirror(pathlib.Path(tmp))
            self.assertFalse(lg.log(0, 1, "Should not write"))
            self.assertEqual(lg.events, 0)
            self.assertEqual(list(pathlib.Path(tmp).glob("*.log")), [])

            t0 = 1000.0
            lg.set_enabled(True, duration_min=5, now=t0)
            self.assertTrue(lg.log(2, 1, "Active event", now=t0 + 10))
            self.assertFalse(lg.log(2, 1, "Expired event", now=t0 + 301))
            self.assertFalse(lg.enabled)

    def test_logger_level_category_and_spam_filter(self):
        with tempfile.TemporaryDirectory() as tmp:
            lg = LoggerMirror(pathlib.Path(tmp))
            lg.set_enabled(True, duration_min=15)
            lg.level = 1  # WARN
            lg.mask = (1 << 2)  # ANTI_EDIT only
            self.assertFalse(lg.log(2, 1 << 2, "Info filtered out"))
            self.assertFalse(lg.log(0, 1 << 0, "Wrong category"))
            self.assertTrue(lg.log(1, 1 << 2, "Allowed warning"))

            # Spam suppression (>5 identical events in 2s)
            base = 2000.0
            lg.set_enabled(True, duration_min=15, now=base)
            sent = sum(lg.log(1, 1 << 2, "Repeated warn", now=base + i * 0.05) for i in range(12))
            self.assertEqual(sent, 5)
            self.assertEqual(lg.suppressed, 7)

    def test_logger_rotation_size_cap_concurrency_and_clear(self):
        with tempfile.TemporaryDirectory() as tmp:
            lg = LoggerMirror(pathlib.Path(tmp), seg_max=600, seg_count=5, total_max=3000)
            lg.set_enabled(True, duration_min=30)

            def writer(tid):
                for i in range(40):
                    lg.log(2, 1, f"evt_{tid}_{i}", reason="ok")

            with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
                futs = [ex.submit(writer, t) for t in range(6)]
                time.sleep(0.005)
                lg.clear()
                for f in futs:
                    f.result()

            self.assertLessEqual(lg.total_bytes(), 3000)
            # Final clear leaves zero files
            lg.clear()
            self.assertEqual(lg.total_bytes(), 0)
            self.assertEqual(lg.events, 0)

    def test_privacy_sanitizer_redacts_forbidden_values(self):
        samples = [
            "123456789",                           # user/chat ID
            "+79991234567",                        # phone
            "@alice_user",                         # username
            "/var/mobile/Containers/Data/app",     # path
            "55.7558, 37.6173",                    # coordinates
            "token=abcdef",                        # token
            "https://example.com/secret",          # URL
        ]
        for s in samples:
            self.assertEqual(sanitize_field(s, 52), "[redacted]", f"Should redact: {s}")
        self.assertEqual(sanitize_field("no_edit_date", 52), "no_edit_date")
        self.assertEqual(sanitize_field("EACCES", 36), "EACCES")

    def test_clear_deletes_all_segments_and_preserves_message_logs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            data_dir = root / "mx_data"
            log_dir = root / "mx_debug_logs"
            data_dir.mkdir()
            log_dir.mkdir()
            deleted_log = data_dir / "deleted_log.json"
            edited_log = data_dir / "edited_log.json"
            deleted_log.write_text('[{"text":"keep"}]', encoding="utf-8")
            edited_log.write_text('[{"oldText":"A","newText":"B"}]', encoding="utf-8")

            lg = LoggerMirror(log_dir, seg_max=300, seg_count=5, total_max=1500)
            lg.set_enabled(True, duration_min=15)
            # Generate enough unique events to force multiple rotated segments.
            for i in range(80):
                lg.log(2, 1 << (i % 14), f"bulk_evt_{i}", reason=f"r_{i}")
            self.assertGreater(len(list(log_dir.glob("mx_debug*.log"))), 1)
            self.assertLessEqual(lg.total_bytes(), 1500)

            lg.clear()
            self.assertEqual(list(log_dir.glob("mx_debug*.log")), [])
            self.assertEqual(lg.total_bytes(), 0)
            self.assertEqual(lg.events, 0)
            self.assertEqual(lg.suppressed, 0)
            self.assertTrue(deleted_log.exists())
            self.assertTrue(edited_log.exists())
            self.assertEqual(deleted_log.read_text(encoding="utf-8"), '[{"text":"keep"}]')

    def test_group_authors_are_scoped_and_optional(self):
        parser = (MX_M.parent.parent / "TLParser.swift").read_text(encoding="utf-8")
        mx = MX_M.read_text(encoding="utf-8")
        card = (MX_M.parent / "MxJournalCard.inc").read_text(encoding="utf-8")
        self.assertIn("case let .peerUser(user)? = data.fromId", parser)
        self.assertIn("peer: -data.chatId, id: data.id, sender: data.fromId", parser)
        self.assertIn("guard account > 0, peer < 0, id != 0, sender > 0", parser)
        # Both author paths must use the full identity. Unrelated scoped cleanup
        # helpers may legitimately construct the same key elsewhere in TLParser.
        for signature in ("private static func rememberGroupAuthor(account:",
                          "private static func groupAuthor(account:"):
            body = parser.split(signature, 1)[1].split("\n    }", 1)[0]
            self.assertEqual(body.count("EditKey(accountId: account, peer: peer, id: id).storageKey"), 1)
        self.assertIn('row["authorName"] as? String ?? ""', parser)
        self.assertIn("bannerTitle(author.name, baseName)", parser)
        self.assertIn("bannerTitle(author, chat)", parser)
        self.assertEqual(mx.count('@"displayName": displayName'), 2)
        self.assertIn('entry[@"displayName"] ?: entry[@"peerName"]', card)
        self.assertIn('owner.journalPeerTitle = entry[@"peerName"]', mx)

    def test_source_invariants_and_no_debug_keys_in_backup(self):
        tl = TLPARSER.read_text(encoding="utf-8")
        self.assertNotIn("guard original != data.message else { return }", tl)
        self.assertIn("versions.last != data.message", tl)
        self.assertIn("stale_edit_date", tl)
        self.assertIn('editDateUdKey = "MxEditLastDateByPeer"', tl)
        self.assertNotIn('appendingPathComponent("mx_del_diag.txt")', tl)

        lh = LOGGER_H.read_text(encoding="utf-8")
        lm = LOGGER_M.read_text(encoding="utf-8")
        th = TWEAK_H.read_text(encoding="utf-8")
        sm = SETTINGS_M.read_text(encoding="utf-8")
        mx = MX_M.read_text(encoding="utf-8")
        vc = DBG_VC_M.read_text(encoding="utf-8")
        ag = (ROOT / "Sources" / "tgapi" / "SideloadAppGroupFix.xm").read_text(encoding="utf-8")

        self.assertIn('extern "C"', lh)
        self.assertIn("MxDebugLogEvent", th)
        self.assertIn("kMxTotalMaxBytes = 5ULL * 1024ULL * 1024ULL", lm)
        self.assertIn("NSURLIsExcludedFromBackupKey", lm)
        self.assertIn("sMxRecursionKey", lm)
        # Legacy customLog / customLog2 must not format free-form strings.
        custom_tail = lm.split("void customLog(", 1)[1]
        self.assertNotIn("initWithFormat:", custom_tail)
        self.assertIn("unstructured_suppressed", custom_tail)

        # SideloadAppGroupFix must not log real group/keychain/bundle IDs or UUID paths.
        self.assertNotIn("kc=[", ag)
        self.assertNotIn("groups=[", ag)
        self.assertNotIn("bid=", ag)
        self.assertNotIn("lastPathComponent", ag)
        self.assertIn("mxShouldWriteAppGroupDiag", ag)

        # Compatibility Check must stay sanitized.
        compat_fn = mx.split("- (void)showCompatibilityCheck", 1)[1].split("- (void)presentLogScreenWithTitle", 1)[0]
        self.assertNotIn("kc=[", compat_fn)
        self.assertNotIn("groups=[", compat_fn)
        self.assertNotIn("mx_del_diag.txt", compat_fn)
        self.assertNotIn("mx_debug.txt", compat_fn)
        self.assertNotIn("mx_ag_diag.txt", compat_fn)
        self.assertNotIn("MxDebugLogExportSanitizedText", compat_fn)
        self.assertNotIn("getCurrentUserId", compat_fn)
        self.assertNotIn("User ID:", compat_fn)
        self.assertNotIn("Active & working", compat_fn)
        self.assertIn("MxDebugLogGetStats", compat_fn)
        self.assertIn("deletedMessagesLogForAccountId:confirmedAcc", compat_fn)
        self.assertIn("editedMessagesLogForAccountId:confirmedAcc", compat_fn)
        self.assertIn("action:@selector(refreshReport)", mx)
        self.assertIn("[Mx populateCompatibility:self];", mx)
        self.assertIn("journalActivityForAccountId:account", compat_fn)
        self.assertIn("onlineHidden, networkPointsFound, MxRequestOnline, nil", compat_fn)
        self.assertIn("mxBannersDismissedManually()", compat_fn)
        self.assertIn("mxCheckBaseline = [Mx compatibilityCountersWithStats:MxDebugLogGetStats()]", mx)
        self.assertIn("mxCheckAccountVersion != [TLParser accountStateVersion]", mx)
        self.assertIn("current >= previous ? current - previous : 0", compat_fn)
        self.assertIn("enabled && (!available || unexpected)", compat_fn)
        self.assertIn("enabled && events", compat_fn)
        self.assertIn('delta(@"sensitive")', compat_fn)
        self.assertIn('delta(@"restricted")', compat_fn)
        self.assertNotIn("featIcon(", compat_fn)
        self.assertIn("for (NSDictionary *r in funcRows)", compat_fn)

        self.assertIn("MxDebugLogViewController", mx)
        self.assertIn("UIActivityViewController", vc)
        # Debug session & edit date keys MUST NOT be exportable/importable via regular backup.
        for forbidden_key in (
            "MxDiagSessionEnabled",
            "MxDiagSessionLevel",
            "MxDiagSessionCategories",
            "MxDiagSessionDurationMin",
            "MxDiagSessionExpiresAt",
            "MxEditLastDateByPeer",
        ):
            self.assertNotIn(forbidden_key, sm)


if __name__ == "__main__":
    unittest.main(verbosity=2)
