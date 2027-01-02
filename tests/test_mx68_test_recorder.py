import os
import unittest
from source_helpers import read_with_local_includes

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    if rel.endswith("UI/UIHooks.xm"):
        return read_with_local_includes(os.path.join(ROOT, rel))
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class TestMx68TestRecorder(unittest.TestCase):
    def test_logger_api_and_privacy_invariants(self):
        hdr = read("Sources/tgapi/Logger/Logger.h")
        impl = read("Sources/tgapi/Logger/Logger.m")
        for sym in (
            "MxTestScenarioSwitches",
            "MxTestScenarioTheme",
            "MxTestScenarioBanner",
            "MxTestRecorderIsActive",
            "MxTestRecorderStart",
            "MxTestRecorderFinish",
            "MxTestRecorderOnAppLaunch",
            "MxTestRecorderStatus",
            "MxTestRecorderNewOpId",
            "MxTestRecorderRecordEvent",
            "MxTestRecorderBuildReport",
        ):
            self.assertIn(sym, hdr)
            self.assertIn(sym, impl)
        # No new background timers; off-main serial queue; bounded buffer
        self.assertIn("kMxTestRecMaxEvents = 1024", impl)
        self.assertIn('dispatch_queue_create("com.mx.testrecorder", DISPATCH_QUEUE_SERIAL)', impl)
        self.assertIn("mxTestRecAllowedFieldKeys", impl)
        self.assertIn("mxTestRecRestorePreviousLoggerSettings", impl)
        self.assertIn("mxTestRecCheckExpiry", impl)
        self.assertIn("MxTestRecorderOnAppLaunch();", impl)
        self.assertNotIn("NSTimer", impl)

    def test_three_scenarios_instrumented(self):
        prot = read("Sources/tgapi/UI/MxMessageProtectionViewController.m")
        for tok in ("switch_tap", "switch_geom_before", "switch_geom_after", "table_update", "account_delete", "account_edit"):
            self.assertIn(tok, prot)

        design = read("Sources/tgapi/UI/MxDesignSystem.m")
        for tok in ("theme_resolve", "explicit_override", "luminance_estimate", "status_bar", "trait_collection", "system_fallback"):
            self.assertIn(tok, design)

        hooks = read("Sources/tgapi/UI/UIHooks.xm")
        for tok in ("banner_skipped", "banner_requested", "banner_attached", "no_window", "account_mismatch", "banner_disabled"):
            self.assertIn(tok, hooks)

    def test_debug_log_ui_wires_record_test_section(self):
        vc = read("Sources/tgapi/UI/MxDebugLogViewController.m")
        for tok in ("MxDbgSecTestRec", "Записать тест", "Начать тест", "Закончить и экспортировать", "Экспорт отчёта теста", "MxTestRecorderBuildReport()"):
            self.assertIn(tok, vc)


if __name__ == "__main__":
    unittest.main()
