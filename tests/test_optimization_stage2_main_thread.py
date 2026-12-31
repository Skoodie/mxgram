#!/usr/bin/env python3
"""Stage 2 regression tests for P0-4 (main-thread delivery of edited-message events).

Host-side static checks only; they do NOT replace Swift/ObjC compilation or
physical iPhone verification with Main Thread Checker.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
UIHOOKS = ROOT / "Sources" / "tgapi" / "UI" / "UIHooks.xm"


class EditedRealtimePostIsOnMain(unittest.TestCase):
    def test_post_is_wrapped_in_main_async(self):
        src = TLPARSER.read_text(encoding="utf-8")
        idx = src.index('NSNotification.Name("MxMessageEditedRealtime")')
        window = src[max(0, idx - 400):idx]
        self.assertIn("DispatchQueue.main.async", window)


class HandleMessagesChangedMainGuard(unittest.TestCase):
    def test_handler_guards_off_main_thread(self):
        src = UIHOOKS.read_text(encoding="utf-8")
        m = re.search(r"- \(void\)handleMessagesChanged:\(NSNotification \*\)note \{(.*?)\n\}", src, re.S)
        self.assertIsNotNone(m)
        body = m.group(1)
        self.assertIn("NSThread.isMainThread", body)
        self.assertIn("dispatch_async(dispatch_get_main_queue()", body)
        # Guard must run before any ASDisplayNode/UIView access.
        guard_pos = body.index("NSThread.isMainThread")
        for access in ("node.view", "setNeedsLayout", "getMessageIdFromNode"):
            self.assertGreater(body.index(access), guard_pos)


if __name__ == "__main__":
    unittest.main()
