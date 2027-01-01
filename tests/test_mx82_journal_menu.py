"""MX82 journal/navigation and shared UI source contracts.

These tests cover the mixed Objective-C boundary. Native preview rendering and
Swiftgram deep-link navigation still require the pinned client on an iPhone.
"""
from pathlib import Path
import json
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / 'Sources/tgapi/UI'
MAIN = (UI / 'Mx.m').read_text(encoding='utf-8')
CARD = (UI / 'MxJournalCard.inc').read_text(encoding='utf-8')
MENU = (UI / 'MxMenu.inc').read_text(encoding='utf-8')
GHOST = (UI / 'MxGhostPanel.inc').read_text(encoding='utf-8')
STYLE = (UI / 'MxDesignSystem.m').read_text(encoding='utf-8')


def section(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]


class MX82JournalAndMenuTests(unittest.TestCase):
    def test_author_profile_precedes_chat_identity_and_survives_mapping(self):
        helper = section(MAIN, 'static NSURL *MxLogProfileURLForEntry(', 'static NSString *MxLogChatActionTitle(')
        self.assertLess(helper.index('entry[@"authorId"]'), helper.index('entry[@"peer"]'))
        self.assertIn('if (author <= 0) author = [entry[@"fromId"] longLongValue]', helper)
        self.assertIn('if (author > 0)', helper)
        self.assertIn('@"tg://user?id=%lld", author', helper)
        self.assertLess(helper.index('if (peer <= 0) return nil'), helper.index('entry[@"username"]'))
        self.assertIn('@"tg://user?id=%lld", peer', helper)
        self.assertIn('valid.invertedSet', helper)
        for field in ('authorId', 'fromId'):
            self.assertEqual(MAIN.count(f'@"{field}": entry[@"{field}"] ?: @0'), 2)

    def test_message_chat_destination_is_honestly_named(self):
        helper = section(MAIN, 'static NSString *MxLogChatActionTitle(', '@implementation MxSearchableLogViewController')
        for key in ('MX82_OPEN_CHANNEL', 'MX82_OPEN_GROUP', 'MX82_OPEN_CHAT'):
            self.assertIn(f'TGLoc(@"{key}")', helper)
        context = section(MAIN, 'contextMenuConfigurationForRowAtIndexPath:', '\n@end')
        self.assertIn('actionWithTitle:MxLogChatActionTitle(entry)', context)
        for variable in ('chatURL', 'profileURL'):
            handler = section(context, f'if ({variable})', '\n      }')
            self.assertIn('canUseJournalMenuForAccount:account', handler)
            self.assertIn(f'openJournalURL:{variable}', handler)
        # Profile rows preserve the peer ID, and both URL actions have no tab exclusion.
        profile = section(MAIN, 'for (NSDictionary *entry in rawProfiles)', 'targetVC.deletedItems')
        self.assertIn('@"peer": entry[@"id"] ?: @0', profile)

    def test_deferred_navigation_rechecks_account_and_generation(self):
        method = section(MAIN, '- (void)openJournalURL:', '- (void)tableView:')
        gate = method.index('account != [TLParser confirmedActiveAccountId]')
        self.assertLess(gate, method.index('MxOpenTelegramURL(url)'))
        self.assertIn('version != [TLParser accountStateVersion]', method)
        self.assertIn('completion:open', method)
        self.assertIn('dispatch_get_main_queue(), open', method)

    def test_preview_has_transparent_rounded_card_and_stale_identity_guard(self):
        preview = section(MAIN, '- (UITargetedPreview *)journalPreviewForTableView:', '- (UIContextMenuConfiguration *)tableView:')
        for token in ('canUseJournalMenuForAccount:account', '[TLParser accountStateVersion]',
                      'isEqual:identity[@"entry"]', '!cell.panel.window',
                      'parameters.backgroundColor = UIColor.clearColor',
                      'bezierPathWithRoundedRect:cell.panel.bounds',
                      'initWithView:cell.panel parameters:parameters'):
            self.assertIn(token, preview)
        self.assertIn('id rawIdentifier = (id)configuration.identifier', preview)
        self.assertIn('[rawIdentifier isKindOfClass:NSDictionary.class]', preview)
        self.assertNotIn('[configuration.identifier isKindOfClass:', preview)
        self.assertIn('previewForHighlightingContextMenuWithConfiguration:', preview)
        self.assertIn('previewForDismissingContextMenuWithConfiguration:', preview)
        self.assertIn('@"version": @(contextVersion), @"entry": entry', MAIN)

    def test_edit_expansion_preserves_card_and_clear_highlight(self):
        edit = section(MAIN, 'if (entry[@"oldText"] && entry[@"newText"])', 'UIImage *preview =')
        self.assertNotIn('reloadRowsAtIndexPaths', edit)
        self.assertIn('cellForRowAtIndexPath:path', edit)
        self.assertIn('[cell configure:item', edit)
        self.assertIn('performBatchUpdates:nil completion:nil', edit)
        self.assertIn('performWithoutAnimation', edit)
        for token in ('self.contentView.backgroundColor = UIColor.clearColor',
                      '[UIBackgroundConfiguration clearConfiguration]',
                      'self.selectedBackgroundView.backgroundColor = UIColor.clearColor',
                      '[super setSelected:selected animated:NO]',
                      '[super setHighlighted:highlighted animated:NO]'):
            self.assertIn(token, CARD)
        self.assertNotIn('highlighted ? UIColor.systemGray4Color', CARD)

    def test_ghost_and_home_share_scope_and_design(self):
        self.assertIn('@(GHOST_EXCEPTIONS)', MENU)
        self.assertIn('TGLoc(@"MX82_GHOST_EXCEPTIONS")', GHOST)
        ghost = section(MAIN, 'NSString *avatar = [self canUseGhostException:entry]', 'cell.titleLabel.text =')
        self.assertIn('cachedSettingsAvatarForId:peerId.longLongValue accountId:self.ghostExceptionsAccountId', ghost)
        self.assertIn('cell.iconView.hidden = NO', ghost)
        home = section(MAIN, '- (void)setupHome', '- (void)openMenuRoute:')
        self.assertIn('style:UITableViewStyleInsetGrouped', home)
        self.assertIn('table.backgroundColor = [MXSettingsStyle pageBackgroundColor]', home)
        self.assertIn('self.view.backgroundColor = [MXSettingsStyle pageBackgroundColor]', home)
        self.assertIn('[_panel.leadingAnchor constraintEqualToAnchor:body.leadingAnchor]', MENU)
        self.assertIn('[_panel.trailingAnchor constraintEqualToAnchor:body.trailingAnchor]', MENU)
        self.assertIn('colorWithDynamicProvider:', section(STYLE, '+ (UIColor *)pageBackgroundColor', '+ (UIColor *)cardBackgroundColor'))

    def test_all_mx82_strings_have_matching_bundle_and_embedded_values(self):
        embedded = (UI / 'EmbeddedLangs.h').read_text(encoding='utf-8')
        sources = '\n'.join((UI / name).read_text(encoding='utf-8') for name in
            ('Mx.m', 'MxMenu.inc', 'MxGhostPanel.inc', 'MxOverlaySettingsViewController.m',
             'MxMessageProtectionViewController.m', 'MxProfileTrackingViewController.m'))
        keys = set(re.findall(r'@"((?:MX82_|MX_OVERLAYS_)[A-Z_]+)"', sources))
        self.assertGreaterEqual(len(keys), 19)
        for lang in ('en', 'ru'):
            bundle = (ROOT / f'Mx.bundle/{lang}.lproj/Localizable.strings').read_text(encoding='utf-8')
            pairs = dict(re.findall(r'^"([A-Z0-9_]+)"\s*=\s*("(?:\\.|[^"\\])*");', bundle, re.M))
            branch = section(embedded, f'if ([code isEqualToString:@"{lang}"])', '};')
            for key in keys:
                self.assertIn(key, pairs)
                self.assertTrue(json.loads(pairs[key]))
                self.assertIn(f'@"{key}": @{pairs[key]}', branch)


if __name__ == '__main__':
    unittest.main()
