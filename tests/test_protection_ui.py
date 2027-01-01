"""Source-level checks for the account chooser and rules editor."""
import unittest
from pathlib import Path

src = Path(__file__).resolve().parents[1] / "Sources/tgapi"
ui = (src / "UI/MxMessageProtectionViewController.m").read_text(encoding="utf-8")
account, chooser = ui.split("@implementation MxMessageProtectionViewController", 1)


class ProtectionUI(unittest.TestCase):
    def test_chooser_selects_by_identity_and_does_not_change_flags(self):
        self.assertIn("[accounts insertObject:current atIndex:0]", chooser)
        self.assertIn("self.accountIds[indexPath.row]", chooser)
        self.assertIn("vc.accountId = aid", chooser)
        self.assertNotIn("MxProtectionSetAccountFlags", chooser)
        self.assertIn("viewWillAppear:", chooser)
        self.assertIn("NSDictionary *rule = MxProtectionGetAccountRule(aid)", chooser)
        self.assertIn("cell.subtitleLabel.text = mxProtSummary(rule)", chooser)
        self.assertIn("self.mode == MxAccountProtectionModeOff", chooser)
        self.assertIn('self.mode == MxAccountProtectionModeSelected && rule[@"hasExplicitFlags"] == nil', chooser)

    def test_default_and_explicit_flags_are_distinct(self):
        policy = (src / "MxProtectionPolicy.m").read_text(encoding="utf-8")
        getter = policy.split("NSDictionary *MxProtectionGetAccountRule", 1)[1].split("void MxProtectionSetAccountFlags", 1)[0]
        self.assertIn("hasExplicitFlags", getter)
        self.assertIn('MxAccountProtectionModeAll && ![rule[@"hasExplicitFlags"] boolValue]', account)
        self.assertIn("edit ? mxProtAccountFlag(rule, NO) : sw.isOn", account)
        self.assertIn("edit ? sw.isOn : mxProtAccountFlag(rule, YES)", account)

    def test_pinned_panel_offsets_both_chat_buttons(self):
        hooks = (src / "UI/UIHooks.xm").read_text(encoding="utf-8")
        layout = hooks.split("static void mxLayoutChatControls(", 1)[1].split("%hook ASDisplayNode", 1)[0]
        self.assertIn("ChatPinnedMessageTitlePanelNode", hooks)
        self.assertIn("CGRectGetMaxY(bounds) + 8.0", layout)
        # Both controls use the same pinned-panel-adjusted top with live avatar geometry.
        self.assertIn("shieldCenterX - buttonHeight * 0.5, top, buttonHeight, buttonHeight", layout)
        self.assertIn("CGRectMake(pillX, top, pillWidth, buttonHeight)", layout)
        self.assertLess(layout.index("CGRectGetMaxY(bounds) + 8.0"), layout.index("CGRect shieldFrame ="))
        self.assertIn("shieldCenterX = CGRectGetMidX(avatarRect)", layout)
        self.assertIn("box.object = nil", layout)
        self.assertIn("mxUpdatePinnedPanel(self, NO)", hooks)

    def test_chat_rows_separate_from_feature_switches(self):
        self.assertIn("if (section == 0) return 2;", account)
        self.assertIn("if (section == 1) return 4;", account)
        self.assertIn("indexPath.section == 2 && indexPath.row == 0", account)
        self.assertIn("if (!MxProtectionGetPeerRule(self.accountId, self.editingPeer))", account)
        self.assertIn("detail.draftRule =", account)
        self.assertIn("action:@selector(saveDraftRule)", account)
        self.assertIn('if (!pid || rules[MxProtectionPeerNamespaceKey(pid)]) continue;', ui)
        self.assertIn('if (![peer[@"type"] isEqualToString:type]) continue;', ui)
        self.assertIn('self.categories.selectedSegmentIndex', ui)
        self.assertNotIn("accountId, namespace, peerId", ui)
        self.assertIn("Пока ничего не сохраняется", account)
        self.assertIn("Nothing is saved yet", account)
