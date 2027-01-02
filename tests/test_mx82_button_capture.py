"""Button-only screenshot policy boundaries; native policy execution on macOS.

The native check compiles the actual policy functions with Foundation view/layer
fakes. It verifies state/lifetime/error handling, not UIKit screenshot rendering.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Sources/tgapi"
HOOKS = (SRC / "UI/UIHooks.xm").read_text(encoding="utf-8")
MENU = (SRC / "UI/Mx.m").read_text(encoding="utf-8")
SETTINGS = (SRC / "UI/MxOverlaySettingsViewController.m").read_text(encoding="utf-8")


def region(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


POLICY = "static NSMapTable<UIView *, NSNumber *> *mxCaptureButtons;" + region(
    HOOKS, "static NSMapTable<UIView *, NSNumber *> *mxCaptureButtons;",
    "// Mounted profile headers")


class ButtonCaptureTests(unittest.TestCase):
    def test_policy_is_separate_opt_in_and_safe_settings_value(self):
        constants = (SRC / "Constants.h").read_text(encoding="utf-8")
        self.assertIn('#define kProtectMxButtonsCapture @"MxProtectButtonsCapture"', constants)
        self.assertIn("kProtectMxButtonsCapture: @NO", HOOKS)
        self.assertIn("kProtectMxButtonsCapture: @(MxSettingTypeBool)",
                      (SRC / "MxSettingsHelpers.m").read_text(encoding="utf-8"))
        for independent in ("kProtectMxMenuCapture", "kHideMxDuringCapture", "kDisableScreenshotNotification"):
            self.assertNotIn(independent, POLICY)
        self.assertNotIn("isCaptured", POLICY)
        self.assertNotIn("UIApplicationUserDidTakeScreenshotNotification", POLICY)

    def test_only_explicit_button_layers_enter_the_secure_registry(self):
        registrations = re.findall(r"^\s+mxRegisterCaptureButton\((\w+)\);", HOOKS, re.M)
        self.assertCountEqual(registrations, ["infoBtn", "button", "badge", "shield", "pill"])
        self.assertIn("mxSetMenuCaptureProtection(view.layer, enabled)", POLICY)
        for unrelated in ("mxCaptureOverlays", "window.layer", "superview", "view.hidden", "setHidden:"):
            self.assertNotIn(unrelated, POLICY)
        visibility = region(HOOKS, "static void mxApplyOverlayVisibility(", "static void mxSetOverlayHidden(")
        self.assertNotIn("sMxProtectButtonsCapture", visibility)

    def test_existing_and_new_controls_apply_on_main_without_retaining_views(self):
        prefs = region(HOOKS, "static void mxRefreshUIPrefs(", "enum {")
        self.assertIn("[defaults boolForKey:kProtectMxButtonsCapture]", prefs)
        self.assertIn("mxRefreshButtonCaptureProtection(nil)", prefs)
        register = region(POLICY, "static void mxRegisterCaptureButton(", "\n}")
        self.assertIn("weakToStrongObjectsMapTable", register)
        self.assertIn("mxRefreshButtonCaptureProtection(view)", register)
        for entry in ("static void mxRefreshButtonCaptureProtection(", "static void mxRegisterCaptureButton("):
            body = region(POLICY, entry, "\n}")
            self.assertIn("!NSThread.isMainThread", body)
            self.assertIn("__weak UIView *", body)
            self.assertIn("dispatch_get_main_queue()", body)

    def test_failed_cleanup_is_retried_on_activation_without_a_preference_change(self):
        observer = region(HOOKS,
            "for (NSNotificationName name in @[UIScreenCapturedDidChangeNotification, UIApplicationDidBecomeActiveNotification])",
            "}];")
        self.assertIn("queue:NSOperationQueue.mainQueue", observer)
        self.assertIn("mxRefreshButtonCaptureProtection(nil)", observer)

    def test_state_is_committed_only_on_success_and_failure_rolls_back(self):
        apply = region(POLICY, "static BOOL mxApplyButtonCaptureProtection(", "\n}")
        self.assertLess(apply.index("if (!mxSetMenuCaptureProtection(view.layer, enabled)) return NO"),
                        apply.index("setObject:@(enabled)"))
        refresh = region(POLICY, "static void mxRefreshButtonCaptureProtection(", "static void mxRegisterCaptureButton(")
        self.assertIn("atomic_store(&sMxProtectButtonsCapture, false)", refresh)
        self.assertIn("mxApplyButtonCaptureProtection(button, NO)", refresh)
        self.assertIn("setBool:NO forKey:kProtectMxButtonsCapture", refresh)
        self.assertNotIn("setBool:YES forKey:kProtectMxButtonsCapture", refresh)
        self.assertIn("postNotificationName:NSUserDefaultsDidChangeNotification", refresh)

    def test_ui_switch_is_live_and_preserved_when_all_buttons_are_hidden(self):
        capture_cell = region(SETTINGS, "if (path.section == 2) {", "if (path.section == 0) {")
        self.assertIn("cell.toggleSwitch.enabled = ![defaults boolForKey:kHideAllOverlays]", capture_cell)
        self.assertIn("boolForKey:kProtectMxButtonsCapture", capture_cell)
        self.assertIn("mxApplyEnabledAppearanceToCell:cell", capture_cell)
        handler = region(SETTINGS, "- (void)mxCaptureChanged:", "- (void)mxVisibilityChanged:")
        self.assertIn("setBool:sender.on forKey:kProtectMxButtonsCapture", handler)
        self.assertIn("[self mxPublishChanges]", handler)
        self.assertNotIn("markPendingChanges", handler)
        self.assertIn('@"key": kProtectMxButtonsCapture', MENU)
        pending = re.search(r"if \([^{}]+kProtectMxButtonsCapture[^{}]+\) \{\s*\[self markPendingChanges\];", MENU)
        self.assertIsNotNone(pending)
        self.assertIn("![switchKey isEqualToString:kProtectMxButtonsCapture]", pending.group(0))

    def test_shared_secure_helper_retains_the_local_anti_screenshot_exception(self):
        network = (SRC / "Hooks.xm").read_text(encoding="utf-8")
        helper = region(network, "BOOL mxSetMenuCaptureProtection(", "%group MainAppHooks")
        self.assertIn("field.secureTextEntry = enabled", helper)
        cleanup = helper.split("@finally", 1)[1]
        self.assertIn('[canvas setValue:original forKey:@"layer"]', cleanup)
        self.assertIn("sMxApplyingMenuProtection = NO", cleanup)
        bypass = region(network, "%hook UITextField", "%hook NSNotificationCenter")
        self.assertEqual(bypass.count("!sMxApplyingMenuProtection && atomic_load(&sMxDisableScreenshot)"), 2)

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("clang++"),
                         "requires macOS Foundation and clang++")
    def test_actual_policy_state_transitions_failures_and_weak_lifetime(self):
        harness = r'''#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include <assert.h>
#define kProtectMxButtonsCapture @"MxButtonCaptureTest"
#define MX_LOG_DEBUG(...) do {} while (0)
@interface CALayer : NSObject
@property BOOL secure;
@property BOOL failEnable;
@property BOOL failDisable;
@property NSUInteger calls;
@end
@implementation CALayer
@end
@interface UIView : NSObject
@property(nonatomic, strong) CALayer *layer;
@property BOOL hidden;
@end
@implementation UIView
- (instancetype)init { if ((self = [super init])) _layer = [CALayer new]; return self; }
@end
static BOOL mxSetMenuCaptureProtection(CALayer *layer, BOOL enabled) {
    layer.calls++;
    if ((enabled && layer.failEnable) || (!enabled && layer.failDisable)) return NO;
    layer.secure = enabled;
    return YES;
}
static NSString *MxEffectiveLanguageCode(void) { return @"en"; }
static void MxShowToast(NSString *message) {}
// Keep the actual policy isolated from the host's persistent preferences.
@interface MxTestDefaults : NSObject
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *values;
+ (instancetype)standardUserDefaults;
- (BOOL)boolForKey:(NSString *)key;
- (void)setBool:(BOOL)value forKey:(NSString *)key;
- (void)removeObjectForKey:(NSString *)key;
@end
@implementation MxTestDefaults
+ (instancetype)standardUserDefaults {
    static MxTestDefaults *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ defaults = [MxTestDefaults new]; });
    return defaults;
}
- (instancetype)init {
    if ((self = [super init])) _values = [NSMutableDictionary dictionary];
    return self;
}
- (BOOL)boolForKey:(NSString *)key { return [self.values[key] boolValue]; }
- (void)setBool:(BOOL)value forKey:(NSString *)key { self.values[key] = @(value); }
- (void)removeObjectForKey:(NSString *)key { [self.values removeObjectForKey:key]; }
@end
#define NSUserDefaults MxTestDefaults
''' + POLICY + r'''
int main(void) {
  @autoreleasepool {
    assert(NSThread.isMainThread);
    UIView *a = [UIView new];
    a.hidden = YES;
    mxRegisterCaptureButton(a);
    assert(!a.layer.secure && a.layer.calls == 0);
    atomic_store(&sMxProtectButtonsCapture, true);
    mxRefreshButtonCaptureProtection(nil);
    assert(a.layer.secure && a.hidden);
    NSUInteger calls = a.layer.calls;
    mxRefreshButtonCaptureProtection(nil);
    mxRegisterCaptureButton(a);
    assert(a.layer.calls == calls);
    UIView *b = [UIView new];
    mxRegisterCaptureButton(b);
    assert(b.layer.secure && !b.hidden);
    atomic_store(&sMxProtectButtonsCapture, false);
    mxRefreshButtonCaptureProtection(nil);
    assert(!a.layer.secure && !b.layer.secure && a.hidden && !b.hidden);
    // Partial opt-in plus failed cleanup: desired stays OFF, while the
    // still-protected layer is tracked accurately for an activation retry.
    a.layer.failEnable = YES;
    b.layer.failDisable = YES;
    atomic_store(&sMxProtectButtonsCapture, true);
    mxRefreshButtonCaptureProtection(nil);
    assert(!atomic_load(&sMxProtectButtonsCapture));
    assert(![NSUserDefaults.standardUserDefaults boolForKey:kProtectMxButtonsCapture]);
    assert(!a.layer.secure && b.layer.secure);
    assert(![[mxCaptureButtons objectForKey:a] boolValue]);
    assert([[mxCaptureButtons objectForKey:b] boolValue]);
    a.layer.failEnable = NO;
    b.layer.failDisable = NO;
    mxRefreshButtonCaptureProtection(nil);
    assert(!a.layer.secure && !b.layer.secure);
    assert(![[mxCaptureButtons objectForKey:b] boolValue]);
    atomic_store(&sMxProtectButtonsCapture, true);
    mxRefreshButtonCaptureProtection(nil);
    a.layer.failDisable = YES;
    atomic_store(&sMxProtectButtonsCapture, false);
    mxRefreshButtonCaptureProtection(nil);
    assert(!atomic_load(&sMxProtectButtonsCapture));
    assert(![NSUserDefaults.standardUserDefaults boolForKey:kProtectMxButtonsCapture]);
    assert(a.layer.secure && !b.layer.secure);
    a.layer.failDisable = NO;
    mxRefreshButtonCaptureProtection(nil);
    assert(!a.layer.secure && !b.layer.secure);
    NSUInteger count = mxCaptureButtons.keyEnumerator.allObjects.count;
    __weak UIView *weakButton;
    @autoreleasepool {
      UIView *temporary = [UIView new];
      weakButton = temporary;
      mxRegisterCaptureButton(temporary);
      assert(mxCaptureButtons.keyEnumerator.allObjects.count == count + 1);
    }
    assert(!weakButton);
    assert(mxCaptureButtons.keyEnumerator.allObjects.count == count);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kProtectMxButtonsCapture];
  }
  return 0;
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "button_capture.mm"
            binary = Path(tmp) / "button_capture"
            source.write_text(harness, encoding="utf-8")
            build = subprocess.run([shutil.which("clang++"), "-fobjc-arc", "-fblocks", "-std=c++17",
                                    "-framework", "Foundation", str(source), "-o", str(binary)],
                                   capture_output=True, text=True)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
