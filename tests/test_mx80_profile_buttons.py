"""MX80 profile copying and chat control contracts; host checks, not iOS UI tests."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / "Sources/tgapi/UI"
HOOKS = (UI / "UIHooks.xm").read_text(encoding="utf-8")
PROFILE = (UI / "MxPeerDetails.inc").read_text(encoding="utf-8")
MENU = (UI / "Mx.m").read_text(encoding="utf-8")
OVERLAYS = (UI / "MxOverlaySettingsViewController.m").read_text(encoding="utf-8")
HELPERS = (ROOT / "Sources/tgapi/MxSettingsHelpers.m").read_text(encoding="utf-8")
LAYOUT = HOOKS.split("static void mxLayoutChatControls(", 1)[1].split("static void mxUpdateChatAvatar", 1)[0]


def section(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


def layout_metric(name, compact):
    """Read actual production constants instead of keeping separate test sizes."""
    values = re.search(rf"CGFloat {name} = compact \? ([\d.]+) : ([\d.]+);", LAYOUT)
    return float(values.group(1 if compact else 2))


class ProfileCopyTests(unittest.TestCase):
    def test_whole_row_selection_copies_each_explicit_payload(self):
        selection = section(PROFILE, "didSelectRowAtIndexPath:", "\n@end")
        self.assertIn("if (path.section == 0)", selection)
        self.assertIn("[self copyDetailAtIndex:path.row]", selection)
        copy = section(PROFILE, "- (void)copyDetailAtIndex:", "- (void)copyAllDetails")
        self.assertIn("index >= self.details.count", copy)
        self.assertIn("item.count <= 5 || [item[4] length] == 0", copy)
        self.assertIn("UIPasteboard.generalPasteboard.string = self.peerIdText;", copy)
        self.assertIn("UIPasteboard.generalPasteboard.string = item[4];", copy)
        self.assertIn("MxHapticLight();", copy)
        self.assertIn("MxShowToast([MxLocalization localizedStringForKey:item[5]])", copy)
        rows = section(HOOKS, "NSMutableArray<NSArray *> *rows =", "UIViewController *presenter =")
        self.assertIn('idStr, idStr, @"PROFILE_ID_COPIED"', rows)
        self.assertIn('handle, handle, @"PROFILE_USERNAME_COPIED"', rows)
        self.assertIn('regEst ?: @"", @"PROFILE_DATE_COPIED"', rows)
        self.assertIn('[username hasPrefix:@"@"]', rows)

    def test_copy_glyph_and_accessibility_do_not_create_a_second_tap_target(self):
        self.assertIn('systemImageNamed:@"doc.on.doc" withConfiguration:config', PROFILE)
        self.assertIn("copyIcon.tintColor = UIColor.secondaryLabelColor", PROFILE)
        self.assertIn("copyIcon.isAccessibilityElement = NO", PROFILE)
        self.assertIn("cell.accessoryView = copyIcon", PROFILE)
        self.assertIn("cell.accessoryView = nil", PROFILE)
        self.assertIn("cell.accessibilityValue = item[3]", PROFILE)
        self.assertIn("canCopy ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText", PROFILE)
        self.assertNotIn("addGestureRecognizer:", PROFILE)

    def test_copy_all_is_the_last_section_and_preserves_labels(self):
        self.assertIn("numberOfSectionsInTableView:(UITableView *)tableView { return 3; }", PROFILE)
        self.assertIn("BOOL copyAll = path.section == 2", PROFILE)
        self.assertIn("else if (path.section == 2)", PROFILE)
        copy_all = section(PROFILE, "- (void)copyAllDetails", "didSelectRowAtIndexPath:")
        self.assertIn('stringWithFormat:@"%@: %@", item[2], item[3]', copy_all)
        self.assertIn('componentsJoinedByString:@"\\n"', copy_all)
        self.assertIn("if (lines.count == 0) return", copy_all)
        self.assertIn("MxHapticLight();", copy_all)

    def test_stale_account_and_a_b_a_switch_cannot_copy(self):
        scope = section(PROFILE, "- (BOOL)accountScopeIsCurrent", "- (void)peerAccountDidChange")
        self.assertIn("self.accountId > 0", scope)
        self.assertIn("[TLParser confirmedActiveAccountId] == self.accountId", scope)
        self.assertIn("[TLParser accountStateVersion] == self.accountVersion", scope)
        for action, end in (("- (void)copyDetailAtIndex:", "- (void)copyAllDetails"),
                            ("- (void)copyAllDetails", "didSelectRowAtIndexPath:")):
            body = section(PROFILE, action, end)
            self.assertLess(body.index("accountScopeIsCurrent"), body.index("UIPasteboard"))
        changed = section(PROFILE, "- (void)peerAccountDidChange:", "numberOfSectionsInTableView:")
        for statement in ("dispatch_get_main_queue()", "self.details = @[]", "self.peerIdText = nil",
                          "self.showChanges = nil", "[self closePeerDetails]"):
            self.assertIn(statement, changed)
        self.assertIn('name:@"MxAccountDidChange" object:nil', PROFILE)
        self.assertIn("removeObserver:self", PROFILE)


class ChatButtonSettingsTests(unittest.TestCase):
    def test_both_preferences_are_exportable_and_resettable(self):
        schema = section(HELPERS, "static NSDictionary<NSString *, NSNumber *> *mxSettingsSchema", "NSArray<NSString *> *mxExportableSettingKeys")
        menu = section(MENU, "- (void)showOverlayButtonsMenu", "- (void)showSafeModePrompt")
        self.assertIn("MxOverlaySettingsViewController", menu)
        for key in ("kChatButtonsCompact", "kChatButtonsOnLeft"):
            self.assertIn(f"{key}: @(MxSettingTypeBool)", schema)
            self.assertIn(f"forKey:{key}", OVERLAYS)
            self.assertIn(f"boolForKey:{key}", LAYOUT)
        self.assertIn("for (NSString *key in mxExportableSettingKeys())", HELPERS)
        self.assertIn("[arr addObject:key]", HELPERS)

    def test_left_right_compact_normal_fit_safe_area_with_touch_targets(self):
        # Exercise the production center/frame formulas, including a live avatar
        # whose inset differs from the fallback and asymmetric landscape insets.
        shield = "shieldCenterX - buttonHeight * 0.5, top, buttonHeight, buttonHeight"
        pill = "pillX, top, pillWidth, buttonHeight"
        self.assertIn(f"CGRectMake({shield})", LAYOUT)
        self.assertIn(f"CGRectMake({pill})", LAYOUT)
        self.assertIn("shieldCenterX = CGRectGetMidX(avatarRect)", LAYOUT)
        self.assertIn("shieldCenterX = safeLeft + safeRight - shieldCenterX", LAYOUT)
        self.assertIn("CGFloat pillX = onLeft ? CGRectGetMaxX(shieldFrame) + 8.0", LAYOUT)
        self.assertIn(": CGRectGetMinX(shieldFrame) - 8.0 - pillWidth", LAYOUT)
        for width, safe_left, safe_right in ((320, 0, 0), (390, 0, 0), (844, 59, 59), (844, 59, 21)):
            for avatar_inset in (24, 28, 35):
                for compact in (False, True):
                    for on_left in (False, True):
                        right_center = width-safe_right-avatar_inset
                        center = safe_left+(width-safe_right)-right_center if on_left else right_center
                        values = dict(shieldCenterX=center, top=160,
                                      buttonHeight=layout_metric("buttonHeight", compact),
                                      pillWidth=layout_metric("pillWidth", compact))
                        shield_frame = eval(f"({shield})", {"__builtins__": {}}, values)
                        pill_x = (shield_frame[0]+shield_frame[2]+8 if on_left
                                  else shield_frame[0]-8-values["pillWidth"])
                        values["pillX"] = pill_x
                        pill_frame = eval(f"({pill})", {"__builtins__": {}}, values)
                        for x, y, w, h in (shield_frame, pill_frame):
                            expanded_x = max(0, (44-w)/2)
                            self.assertGreaterEqual(x-expanded_x, safe_left)
                            self.assertLessEqual(x+w+expanded_x, width-safe_right)
                            self.assertGreaterEqual(y-max(0, (44-h)/2), 152)
                        self.assertEqual(shield_frame[0]+shield_frame[2]/2, center)
                        self.assertEqual(pill_frame[3], shield_frame[3])
                        self.assertEqual(pill_frame[0]-shield_frame[0]-shield_frame[2] if on_left
                                         else shield_frame[0]-pill_frame[0]-pill_frame[2], 8)

    def test_size_changes_resize_contents_and_preserve_accessibility_hit_area(self):
        self.assertLess(layout_metric("buttonHeight", True), layout_metric("buttonHeight", False))
        self.assertLess(layout_metric("pillWidth", True), layout_metric("pillWidth", False))
        self.assertIn("count.frame = CGRectMake(textLeft, 0, pillWidth - textLeft - 2.0, buttonHeight)", LAYOUT)
        self.assertIn("(buttonHeight - iconSize) * 0.5", LAYOUT)
        self.assertIn("setPreferredSymbolConfiguration:config", LAYOUT)
        hit = section(HOOKS, "static CGRect mxChatControlHitBounds", "static BOOL mxViewIsVisibleInRoot")
        self.assertIn("44.0 - CGRectGetWidth(view.bounds)", hit)
        self.assertIn("44.0 - CGRectGetHeight(view.bounds)", hit)
        self.assertEqual(hit.count("CGRectContainsPoint(mxChatControlHitBounds(self), point)"), 2)
        self.assertIn("[MxChatControlButton buttonWithType:UIButtonTypeSystem]", HOOKS)
        self.assertIn("[[MxChatControlPill alloc] initWithEffect:", HOOKS)

    def test_live_relayout_keeps_title_panels_gallery_order_and_observer_lifetime(self):
        self.assertIn('"mxTitlePanelIsContainer"', LAYOUT)
        self.assertIn("for (UIView *sub in panel.subviews)", LAYOUT)
        self.assertIn("CGRectGetMaxY(bounds) + 8.0", LAYOUT)
        self.assertIn("mxChatGallerySurface(root)", LAYOUT)
        self.assertIn("insertSubview:shield belowSubview:gallery", LAYOUT)
        self.assertIn("insertSubview:pill belowSubview:gallery", LAYOUT)
        self.assertNotIn("kMxChatDeletedCardTag", LAYOUT)
        self.assertNotIn("mxLayoutChatDeletedCardContent", LAYOUT)
        observers = section(HOOKS, "- (void)mxEnsureChatObservers {", "- (void)viewDidLoad {")
        self.assertIn("addObserverForName:NSUserDefaultsDidChangeNotification", observers)
        self.assertIn("if (controller.isViewLoaded) {", observers)
        self.assertIn("mxUpdateChatDeletedPill(controller, YES)", observers)
        self.assertIn("mxLayoutChatControls(controller.view)", observers)
        self.assertIn('"mxChatButtonsLayoutObs", nil', observers)
        self.assertIn("removeObserver:layoutToken", observers)

    def test_new_strings_have_matching_bundle_and_embedded_translations(self):
        embedded = (UI / "EmbeddedLangs.h").read_text(encoding="utf-8")
        keys = {"PROFILE_COPY_HINT", "PROFILE_ID_COPIED", "PROFILE_USERNAME_COPIED", "PROFILE_DATE_COPIED",
                "PROFILE_COPY_ALL", "PROFILE_ALL_COPIED", "CHAT_BUTTON_SIZE", "CHAT_BUTTON_COMPACT",
                "CHAT_BUTTON_NORMAL", "CHAT_BUTTON_POSITION", "CHAT_BUTTON_LEFT", "CHAT_BUTTON_RIGHT"}
        for language in ("en", "ru"):
            bundle = (ROOT / "Mx.bundle" / f"{language}.lproj/Localizable.strings").read_text(encoding="utf-8")
            pairs = dict(re.findall(r'"([A-Z_]+)"\s*=\s*("(?:\\.|[^"\\])*")\s*;', bundle))
            branch = section(embedded, f'if ([code isEqualToString:@"{language}"])', "};")
            for key in keys:
                self.assertIn(key, pairs)
                value = json.loads(pairs[key])
                self.assertTrue(value)
                self.assertIn(f'@"{key}": @{json.dumps(value, ensure_ascii=False)}', branch)


if __name__ == "__main__":
    unittest.main()
