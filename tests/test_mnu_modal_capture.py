"""MNU-09 regressions for capture policy on independently presented Mx UI.

Source contract checks only: final screenshots and secure-canvas support require iOS.
"""
from pathlib import Path
import re
import unittest

UI = Path(__file__).resolve().parents[1] / 'Sources/tgapi/UI'
DESIGN = (UI / 'MxDesignSystem.m').read_text(encoding='utf-8')
HEADER = (UI / 'MxDesignSystem.h').read_text(encoding='utf-8')
POLICY = DESIGN.split('@interface MxMenuCapturePolicy', 1)[1].split('// Decode only bounded thumbnails.', 1)[0]


class ModalCaptureTests(unittest.TestCase):
    def test_policy_is_owned_by_target_without_retaining_controller(self):
        self.assertIn('void mxProtectMenuController(UIViewController *controller);', HEADER)
        self.assertIn('@property(nonatomic, weak) UIViewController *controller;', POLICY)
        self.assertIn('@property(nonatomic, weak) CALayer *protectedLayer;', POLICY)
        self.assertIn('objc_setAssociatedObject(controller, kMxMenuCapturePolicyKey, policy', POLICY)
        self.assertIn('__weak MxMenuCapturePolicy *weakPolicy = policy;', POLICY)
        self.assertIn('[weakPolicy refresh]', POLICY)
        self.assertNotIn('window.layer', POLICY)
        self.assertNotIn('method_exchangeImplementations', POLICY)

    def test_modal_policy_loads_view_and_updates_its_own_layer_on_main(self):
        refresh = POLICY.split('- (void)refresh {', 1)[1].split('- (void)dealloc', 1)[0]
        self.assertIn('!NSThread.isMainThread || self.refreshing', refresh)
        self.assertLess(refresh.index('[controller loadViewIfNeeded]'), refresh.index('controller.view.layer'))
        self.assertIn('mxSetMenuCaptureProtection(layer, enabled)', refresh)
        self.assertIn('kProtectMxMenuCapture', refresh)
        self.assertIn('addObserverForName:NSUserDefaultsDidChangeNotification', POLICY)
        self.assertIn('queue:NSOperationQueue.mainQueue', POLICY)
        self.assertIn('objc_getAssociatedObject(controller, kMxMenuCapturePolicyKey)', POLICY)
        self.assertIn('if (!policy)', POLICY)

    def test_failure_rolls_back_claim_and_teardown_removes_observer(self):
        self.assertIn('self.refreshing = YES;', POLICY)
        self.assertIn('self.refreshing = NO;', POLICY)
        self.assertIn('setBool:NO forKey:kProtectMxMenuCapture', POLICY)
        self.assertIn('MxShowToast(', POLICY)
        cleanup = POLICY.split('- (void)dealloc', 1)[1].split('@end', 1)[0]
        self.assertIn('removeObserver:_settingsObserver', cleanup)
        self.assertIn('_applied && NSThread.isMainThread && _protectedLayer', cleanup)
        self.assertIn('mxSetMenuCaptureProtection(_protectedLayer, NO)', cleanup)

    def test_nested_modal_presentations_receive_policy_before_present(self):
        # These roots live outside MxMenuNavigationController's layer tree.
        # Include every owned presentation in these files so additions cannot silently regress.
        for filename in ['MxProfileTrackingViewController.m',
                         'MxMessageProtectionViewController.m',
                         'LanguageSelector.m', 'MxJournalStorage.inc', 'MxDebugLogViewController.m', 'Mx.m']:
            source = (UI / filename).read_text(encoding='utf-8')
            presents = list(re.finditer(r'\[(?:self|controller) presentViewController:(\w+) animated:YES', source))
            self.assertTrue(presents, filename)
            for present in presents:
                prefix = source[:present.start()].rstrip()
                self.assertTrue(prefix.endswith(f'mxProtectMenuController({present.group(1)});'),
                                f'{filename}: {present.group(1)}')
        activity = DESIGN.split('BOOL mxPresentSavedMediaForAccount(', 1)[1].split('UIImage *mxJournalAvatar', 1)[0]
        self.assertLess(activity.index('mxProtectMenuController(activity)'),
                        activity.index('[presenter presentViewController:activity'))


if __name__ == '__main__':
    unittest.main()
