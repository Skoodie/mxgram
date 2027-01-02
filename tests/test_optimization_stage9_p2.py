#!/usr/bin/env python3
"""Stage 9 regression tests for safe P2 fixes.

Host-side static checks only; they do NOT compile ObjC/Swift or verify runtime behavior.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
HOOKS = ROOT / "Sources" / "tgapi" / "Hooks.xm"
UIHOOKS = ROOT / "Sources" / "tgapi" / "UI" / "UIHooks.xm"
TLPARSER = ROOT / "Sources" / "tgapi" / "TLParser.swift"
BOOST = ROOT / "Sources" / "tgapi" / "UI" / "MxDownloadBoost.m"
GHOST = ROOT / "Sources" / "tgapi" / "GhostExceptions.m"
MXM = ROOT / "Sources" / "tgapi" / "UI" / "Mx.m"


class Stage9Invariants(unittest.TestCase):
    def test_nc_two_arg_hook(self):
        s = HOOKS.read_text(encoding="utf-8")
        self.assertIn("- (void)postNotificationName:(NSNotificationName)aName\n                      object:(id)anObject {", s)

    def test_ascontrol_flag_checked_first(self):
        s = UIHOOKS.read_text(encoding="utf-8")
        self.assertIn("if (controlEvents == (1 << 4) && atomic_load(&sMxConfirmCalls))", s)

    def test_localization_gesture_flag_atomic(self):
        s = UIHOOKS.read_text(encoding="utf-8")
        self.assertIn("static atomic_bool sMxGestureAttached = false;", s)
        self.assertNotIn("static BOOL _mxGestureAttached", s)
        self.assertIn("atomic_load(&sMxGestureAttached)", s)
        self.assertIn("atomic_store(&sMxGestureAttached, true)", s)

    def test_download_boost_scans_off_main(self):
        s = BOOST.read_text(encoding="utf-8")
        fn = s[s.index("+ (void)install {"):]
        self.assertIn("dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0)", fn)
        self.assertIn("dispatch_async(dispatch_get_main_queue()", fn)
        self.assertLess(fn.index("objc_copyClassList(&classCount)"), fn.index("dispatch_async(dispatch_get_main_queue()"))

    def test_mtrequest_lazy_account_context(self):
        s = HOOKS.read_text(encoding="utf-8")
        start = s.index("%hook MTRequestMessageService")
        body = s[start:s.index("%end", start)]
        self.assertNotIn("id accountCtx = mxContextForService(self);", body)
        self.assertIn("mxWrapReplyRequest(request, mxContextForService(self), self)", body)
        self.assertIn("handleMessageReadReceipt(request, request.payload, mxContextForService(self), self)", body)
        # Per-class ivar cache must not reuse one class's offset for another.
        ctx = s[s.index("static id mxContextForService(id service)"):s.index("%hook MTRequestMessageService")]
        self.assertIn("CFMutableDictionaryRef ivarCache", ctx)
        self.assertIn("CFDictionaryGetValueIfPresent(ivarCache", ctx)
        self.assertIn("class_getInstanceVariable(cls, \"_context\")", ctx)
        self.assertNotIn("static Ivar ctxIvar = NULL;", s)

    def test_flags2_mask_removed(self):
        s = TLPARSER.read_text(encoding="utf-8")
        self.assertNotIn("newFlags2 &= mask", s)

    def test_diag_hot_calls_guarded(self):
        s = TLPARSER.read_text(encoding="utf-8")
        self.assertNotIn('\n        diag("anti-edit RECORD id=', s)
        self.assertIn('if diagEnabled { diag("anti-edit RECORD', s)
        self.assertNotIn('\n        diag("anti-revoke: neutralised', s)
        self.assertIn('if diagEnabled { diag("anti-revoke: neutralised', s)

    def test_ghost_log_count_outside_lock(self):
        s = GHOST.read_text(encoding="utf-8")
        self.assertNotIn("(int64_t)sEntries.count, NULL", s)
        self.assertIn("NSUInteger count = 0;", s)

    def test_announcement_cache(self):
        s = MXM.read_text(encoding="utf-8")
        fn = s[s.index("- (void)fetchAnnouncement {"):]
        fn = fn[:fn.index("- (void)setupApplyButton")]
        self.assertIn("sCachedAnnouncements", fn)
        self.assertIn("timeIntervalSinceNow", fn)
        self.assertIn("sCachedAt = [NSDate date]", fn)


if __name__ == "__main__":
    unittest.main()
