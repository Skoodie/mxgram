"""MX82 avatar/source contracts. Native UIKit/ImageIO validation needs iPhone.

Use source assertions for the Swift/ObjC ownership boundary and a bounded
filesystem scenario for late large-resource availability across Postbox roots.
"""
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
TL = (ROOT / "Sources/tgapi/TLParser.swift").read_text(encoding="utf-8")
PROTECTION = (ROOT / "Sources/tgapi/UI/MxMessageProtectionViewController.m").read_text(encoding="utf-8")
PROFILE = (ROOT / "Sources/tgapi/UI/MxProfileTrackingViewController.m").read_text(encoding="utf-8")
DESIGN = (ROOT / "Sources/tgapi/UI/MxDesignSystem.m").read_text(encoding="utf-8")


def section(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class MX82AvatarRegressions(unittest.TestCase):
    def test_settings_avatar_requires_exact_account_and_real_file(self):
        getter = section(TL, "@objc static func cachedSettingsAvatar(", "private static func updateAvatar(")
        self.assertIn("guard accountId > 0, id != 0", getter)
        self.assertIn('peerAvatars["\\(accountId):\\(id)"]', getter)
        self.assertIn("resolvePostboxAvatarPath(accountId: accountId", getter)
        self.assertIn('return "postbox:', getter)
        for forbidden in ('info["preview"]', "confirmedActiveAccountId", "currentAccountId"):
            self.assertNotIn(forbidden, getter)
        # An identical peer in another owner namespace cannot satisfy a miss.
        avatars = {(101, 7): "owner-a", (202, 7): "owner-b"}
        self.assertEqual(avatars.get((202, 7)), "owner-b")
        self.assertIsNone(avatars.get((303, 7)))

    def test_photo_metadata_survives_missing_stripped_thumbnail(self):
        merge = section(TL, "private static func mergeAvatars(", "private static var _peerNames:")
        self.assertIn('if info["id"] != "0"', merge)
        self.assertIn('peerAvatars[key] = merged', merge)
        self.assertIn('previous["id"] == info["id"]', merge)
        self.assertIn('merged["dc"] = previous["dc"]', merge)
        self.assertIn('peerAvatars.removeValue(forKey: key)', merge)
        self.assertNotIn('if info["preview"] != nil', merge)

    def test_large_resource_precedes_small_across_roots_and_can_arrive_late(self):
        resolver = section(TL, "private static func resolvePostboxAvatarPath(", "@objc static func cachedAvatar(")
        self.assertLess(resolver.index('-1-0-0"'), resolver.index('-0-0-0"'))
        self.assertLess(resolver.index("for fname in candidates"), resolver.index("for mediaDir in mediaDirs"))
        self.assertIn('if let path = found, path.hasSuffix("-1-0-0")', resolver)
        self.assertNotIn('found ?? ""', resolver)
        self.assertIn("fm.fileExists(atPath: cached)", resolver)
        with tempfile.TemporaryDirectory() as tmp:
            roots = [Path(tmp) / "media", Path(tmp) / "cache"]
            for root in roots:
                root.mkdir()
            large, small = "avatar-1-0-0", "avatar-0-0-0"
            def lookup():
                return next((root / name for name in (large, small) for root in roots
                             if (root / name).is_file()), None)
            self.assertIsNone(lookup())
            (roots[0] / small).write_bytes(b"small")
            self.assertEqual(lookup(), roots[0] / small)
            (roots[1] / large).write_bytes(b"large")
            self.assertEqual(lookup(), roots[1] / large)
            (roots[1] / large).unlink()
            self.assertEqual(lookup(), roots[0] / small)

    def test_account_and_profile_rows_use_owned_avatars_with_initials_fallback(self):
        self.assertIn("cachedSettingsAvatarForId:aid accountId:aid", PROTECTION)
        self.assertIn("cachedSettingsAvatarForId:uid accountId:self.accountId", PROFILE)
        self.assertIn("cachedSettingsAvatarForId:uidNum.longLongValue accountId:self.activeAccountId", PROFILE)
        helper = section(PROTECTION, "static UIImage *mxProtSettingsAvatar(", "static NSString *mxProtPeerTypeLabel(")
        self.assertIn('[encoded hasPrefix:@"postbox:"] ? encoded : nil', helper)
        self.assertIn("mxJournalAvatar(", helper)
        self.assertIn("mxProtSettingsAvatar([TLParser cachedAvatarForId:peer accountId:self.accountId]", PROTECTION)
        avatar = section(DESIGN, "UIImage *mxJournalAvatar(", "@implementation MXSettingsStyle")
        self.assertIn("mxDecodeThumbnail(encoded, 128)", avatar)
        self.assertIn("initials", avatar)
        # Real photos need explicit circular clipping; configureIconSymbol only
        # records its radius for generated SF icons, not arbitrary assigned photos.
        for source, expected in ((PROTECTION, 1), (PROFILE, 2)):
            self.assertEqual(source.count("cell.iconSlotWidth.constant = 34.0"), expected)
            self.assertEqual(source.count("cell.iconView.layer.cornerRadius = 17.0"), expected)

    def test_picker_style_and_source_explanations(self):
        for source in (PROFILE, PROTECTION):
            picker = source.split("@implementation ", 1)[1].split("@end", 1)[0]
            self.assertIn("UITableViewStyleInsetGrouped", picker)
            self.assertIn("[MXSettingsStyle pageBackgroundColor]", picker)
            self.assertIn("[MXSettingsStyle cardBackgroundColor]", picker)
            self.assertIn("UITableViewAutomaticDimension", picker)
            self.assertIn("if (!self.accountInvalidated) [self.tableView reloadData]", picker)
            self.assertNotIn("UIColor.whiteColor", picker)
        self.assertIn('@"MX82_PROTECTION_CHAT_SOURCE"', PROTECTION)
        self.assertIn('@"MX82_PROTECTION_ACCOUNTS_SOURCE"', PROTECTION)
        self.assertIn('@"MX82_PROFILE_USER_SOURCE"', PROFILE)
        self.assertIn('@"MX82_PROFILE_USER_SOURCE_DETAIL"', PROFILE)
        self.assertIn('mxProtPeerTypeLabel(p[@"type"])', PROTECTION)


if __name__ == "__main__":
    unittest.main()
