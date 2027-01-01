import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

FLAG_SELF = 1 << 10
FLAG_CONTACT = 1 << 11
FLAG_MUTUAL_CONTACT = 1 << 12
FLAG_DELETED = 1 << 13
FLAG_MIN = 1 << 20
FLAG_APPLY_MIN_PHOTO = 1 << 25


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class ProfileLogSim:
    """Models corrected mx59 recordProfileChanges using official Telegram user flags."""

    def __init__(self, is_ru=True, mode=0, selected=None):
        self.is_ru = is_ru
        self.mode = mode  # 0=all, 1=contacts, 2=selected, 3=off
        self.selected = set(selected or [])
        self.snapshots = {}
        self.changes = []

    def ingest(self, own_acc, user_id, flags=0, name=None, username="", photo_id="", now=100.0):
        if own_acc <= 0 or self.mode == 3:
            return
        if (flags & FLAG_DELETED) != 0 or (flags & FLAG_MIN) != 0:
            return
        if self.mode == 1 and (flags & FLAG_CONTACT) == 0:
            return
        if self.mode == 2 and user_id not in self.selected:
            return
        key = f"{own_acc}:{user_id}"
        if key not in self.snapshots:
            snap = {"ts": now, "username": username, "photoId": photo_id}
            if name is not None:
                snap["name"] = name
            self.snapshots[key] = snap
            return

        prev = dict(self.snapshots[key])
        diffs = []
        if name is not None:
            old_n = prev.get("name")
            if old_n is not None and old_n != name and (old_n or name):
                diffs.append(f"Изменил имя: {old_n or '—'} → {name or '—'}")
            prev["name"] = name

        old_u = prev.get("username")
        if old_u is not None and old_u != username:
            if not old_u and username:
                diffs.append(f"Установил имя пользователя: @{username}")
            elif old_u and not username:
                diffs.append(f"Удалил имя пользователя: @{old_u}")
            else:
                diffs.append(f"Изменил имя пользователя: @{old_u} → @{username}")
        prev["username"] = username

        old_p = prev.get("photoId")
        if old_p is not None and old_p != photo_id:
            if not photo_id:
                diffs.append("Удалил фотографию профиля")
            else:
                diffs.append("Обновил фотографию профиля")
        prev["photoId"] = photo_id

        prev["ts"] = now
        self.snapshots[key] = prev

        if diffs:
            detail = "\n".join(diffs)
            last = next((c for c in self.changes if c["accountId"] == own_acc and c["id"] == user_id), None)
            if last and last["detail"] == detail and (now - last["ts"]) < 60.0:
                return
            self.changes.insert(0, {"accountId": own_acc, "id": user_id, "detail": detail, "ts": now})

    def evict(self, max_count=500, keep_count=400):
        if len(self.snapshots) > max_count:
            items = sorted(self.snapshots.items(), key=lambda kv: kv[1]["ts"], reverse=True)[:keep_count]
            self.snapshots = dict(items)


class TestMx59ProfileChanges(unittest.TestCase):
    def test_source_uses_official_telegram_user_flags(self):
        tl = read("Sources/tgapi/TLParser.swift")
        self.assertIn("let kUserFlagContact: Int = 1 << 11", tl)
        self.assertIn("let kUserFlagDeleted: Int = 1 << 13", tl)
        self.assertIn("let kUserFlagMin: Int     = 1 << 20", tl)
        self.assertIn("(flags & kUserFlagDeleted) != 0 || (flags & kUserFlagMin) != 0", tl)
        self.assertNotIn("(flags & (1 << 25)) != 0 || (flags & (1 << 11)) != 0", tl)
        self.assertIn("MxProfileChangesMode", tl)
        self.assertIn("MxProfileChangesSelectedUsers", tl)

        start = tl.index("func profileChanges(forPeerId peerId: NSNumber)")
        end = tl.index("func allProfileChanges()", start)
        self.assertIn("confirmedActiveAccountId()", tl[start:end])

    def test_contact_mutual_apply_min_photo_processed_and_deleted_min_skipped(self):
        s = ProfileLogSim()
        # Ordinary contact (bit 11) MUST be processed
        s.ingest(100, 1, flags=FLAG_CONTACT, name="Анна", username="anna1", photo_id="p1", now=1.0)
        s.ingest(100, 1, flags=FLAG_CONTACT, name="Анна", username="anna2", photo_id="p1", now=2.0)
        self.assertEqual(len(s.changes), 1)
        self.assertEqual(s.changes[0]["detail"], "Изменил имя пользователя: @anna1 → @anna2")

        # Mutual contact (bits 11 & 12) MUST be processed
        s.ingest(100, 2, flags=FLAG_CONTACT | FLAG_MUTUAL_CONTACT, name="Боб", username="bob1", photo_id="p1", now=1.0)
        s.ingest(100, 2, flags=FLAG_CONTACT | FLAG_MUTUAL_CONTACT, name="Боб", username="bob2", photo_id="p1", now=2.0)
        self.assertEqual(len(s.changes), 2)

        # apply_min_photo (bit 25) alone MUST NOT exclude user
        s.ingest(100, 3, flags=FLAG_APPLY_MIN_PHOTO, name="Макс", username="max1", photo_id="p1", now=1.0)
        s.ingest(100, 3, flags=FLAG_APPLY_MIN_PHOTO, name="Макс", username="max2", photo_id="p1", now=2.0)
        self.assertEqual(len(s.changes), 3)

        # Deleted account (bit 13) MUST be skipped
        s.ingest(100, 4, flags=FLAG_DELETED, name="Удалён", username="", photo_id="", now=1.0)
        self.assertNotIn("100:4", s.snapshots)

        # Min (bit 20) partial object MUST be skipped (even with apply_min_photo!)
        s.ingest(100, 1, flags=FLAG_MIN | FLAG_APPLY_MIN_PHOTO, name="Анна", username="", photo_id="", now=3.0)
        self.assertEqual(len(s.changes), 3)

    def test_real_username_removal_and_photo_removal(self):
        s = ProfileLogSim()
        s.ingest(100, 10, flags=FLAG_CONTACT, name="Ден", username="den_old", photo_id="99", now=1.0)
        # Full non-min user without username -> real removal!
        s.ingest(100, 10, flags=FLAG_CONTACT, name="Ден", username="", photo_id="99", now=2.0)
        self.assertEqual(s.changes[0]["detail"], "Удалил имя пользователя: @den_old")
        # Photo removed
        s.ingest(100, 10, flags=FLAG_CONTACT, name="Ден", username="", photo_id="", now=3.0)
        self.assertEqual(s.changes[0]["detail"], "Удалил фотографию профиля")

    def test_a_b_a_b_sequence_preserved_and_duplicate_suppressed(self):
        s = ProfileLogSim()
        s.ingest(100, 20, name="A", username="uA", now=1.0)
        s.ingest(100, 20, name="A", username="uB", now=2.0)
        s.ingest(100, 20, name="A", username="uB", now=3.0)  # duplicate redelivery
        s.ingest(100, 20, name="A", username="uA", now=4.0)
        s.ingest(100, 20, name="A", username="uB", now=5.0)
        self.assertEqual(len(s.changes), 3)

    def test_profile_modes_contacts_selected_off(self):
        sc = ProfileLogSim(mode=1)
        sc.ingest(100, 1, flags=0, name="Stranger", username="s")
        sc.ingest(100, 2, flags=FLAG_CONTACT, name="Friend", username="f")
        self.assertNotIn("100:1", sc.snapshots)
        self.assertIn("100:2", sc.snapshots)

        ss = ProfileLogSim(mode=2, selected=[7])
        ss.ingest(100, 6, flags=FLAG_CONTACT, name="No", username="n")
        ss.ingest(100, 7, flags=FLAG_CONTACT, name="Yes", username="y")
        self.assertNotIn("100:6", ss.snapshots)
        self.assertIn("100:7", ss.snapshots)

        so = ProfileLogSim(mode=3)
        so.ingest(100, 7, flags=FLAG_CONTACT, name="Off", username="o")
        self.assertEqual(so.snapshots, {})

    def test_cross_account_isolation_and_lru_eviction(self):
        s = ProfileLogSim()
        s.ingest(100, 77, name="A", username="uA", now=1.0)
        s.ingest(200, 77, name="B", username="uB", now=2.0)
        self.assertEqual(s.changes, [])
        for i in range(510):
            s.ingest(100, 1000 + i, name=f"U{i}", now=float(i))
        s.evict(max_count=500, keep_count=400)
        self.assertEqual(len(s.snapshots), 400)
        self.assertIn("100:1509", s.snapshots)
        self.assertNotIn("100:1000", s.snapshots)

    def test_per_account_tracking_api_and_legacy_migration(self):
        tl = read("Sources/tgapi/TLParser.swift")
        hdr = read("Sources/tgapi/Headers.h")
        for key in ("MxProfileChangesModeByAccount", "MxProfileChangesSelectedUsersByAccount", "MxProfileTrackingDidChange"):
            self.assertIn(key, tl)
        for sig in (
            "profileTrackingModeForAccountId:",
            "setProfileTrackingMode:(NSInteger)mode forAccountId:",
            "profileSelectedUsersForAccountId:",
            "addProfileSelectedUser:(int64_t)userId forAccountId:",
            "removeProfileSelectedUser:(int64_t)userId forAccountId:",
        ):
            self.assertIn(sig, hdr)
        self.assertIn("MxProfileChangesLog", tl)
        self.assertIn("MxProfileChangesMode", tl)

    def test_profile_tracking_ui_wired_into_mx_settings(self):
        mx = read("Sources/tgapi/UI/Mx.m")
        self.assertIn('#import "MxProfileTrackingViewController.h"', mx)
        self.assertIn("return 1 + (self.isContentExpanded ? 8 : 0);", mx)
        self.assertIn("if (cRow == 5 || cRow == 7)", mx)
        self.assertIn("Отслеживание профилей", mx)
        self.assertIn("Profile Tracking", mx)
        self.assertIn("MxProfileTrackingViewController *vc = [MxProfileTrackingViewController new];", mx)
        self.assertIn('@"action": @"profileTracking"', mx)
        self.assertNotIn('@"key": kProfileChangesLog', mx)
        self.assertIn("MxProfileTrackingDidChange", mx)

        vc = read("Sources/tgapi/UI/MxProfileTrackingViewController.m")
        self.assertIn("MxAccountDidChange", vc)
        self.assertIn("MxProfileTrackingDidChange", vc)
        self.assertIn("removeObserver:self", vc)
        self.assertIn("cachedPeersList", vc)
        self.assertIn("commitEditingStyle", vc)
        self.assertIn("onOpenProfileLog", vc)
        for title in ("Все пользователи", "Только контакты", "Выбранные пользователи", "Выключено"):
            self.assertIn(title, vc)

    def test_profile_glass_pill_tint_theme_and_dedup(self):
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        self.assertIn("mxExtractGlassOverlayTint", ui)
        self.assertIn("for (int i = 0; i < 32 && v; i++)", ui)
        self.assertIn("sub.tag == 887766", ui)
        self.assertIn("sub.tag == 887767", ui)
        self.assertIn("backdrop.overrideUserInterfaceStyle = ovStyle;", ui)
        self.assertIn("ref:%@:ov:%@:st:%ld:cls:%@", ui)


if __name__ == "__main__":
    unittest.main()
