import os
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def read(rel):
    with open(os.path.join(ROOT, rel), "r", encoding="utf-8") as f:
        return f.read()


class ProfileLogSim:
    """Models fixed mx59 recordProfileChanges (min/deleted skip, scoped keys, missing != removed, dedup, LRU)."""

    def __init__(self, is_ru=True):
        self.is_ru = is_ru
        self.snapshots = {}
        self.changes = []

    def ingest(self, own_acc, user_id, flags=0, name=None, username=None, has_username=False, photo_id=None, now=100.0):
        if own_acc <= 0:
            return
        if (flags & (1 << 25)) != 0 or (flags & (1 << 11)) != 0:
            return
        if name is None and not has_username and photo_id is None:
            return
        key = f"{own_acc}:{user_id}"
        if key not in self.snapshots:
            snap = {"ts": now}
            if name is not None:
                snap["name"] = name
            if has_username and username is not None:
                snap["username"] = username
            if photo_id is not None:
                snap["photoId"] = photo_id
            self.snapshots[key] = snap
            return

        prev = dict(self.snapshots[key])
        diffs = []
        if name is not None:
            old_n = prev.get("name")
            if old_n is not None and old_n != name and (old_n or name):
                diffs.append(f"Изменил имя: {old_n or '—'} → {name or '—'}" if self.is_ru else f"Changed name: {old_n or '—'} → {name or '—'}")
            prev["name"] = name

        if has_username and username is not None:
            old_u = prev.get("username")
            if old_u is not None and old_u != username:
                if not old_u and username:
                    diffs.append(f"Установил имя пользователя: @{username}" if self.is_ru else f"Set username: @{username}")
                elif old_u and not username:
                    diffs.append(f"Удалил имя пользователя: @{old_u}" if self.is_ru else f"Removed username: @{old_u}")
                else:
                    diffs.append(f"Изменил имя пользователя: @{old_u} → @{username}" if self.is_ru else f"Changed username: @{old_u} → @{username}")
            prev["username"] = username

        if photo_id is not None:
            old_p = prev.get("photoId")
            if old_p is not None and old_p != photo_id:
                if not photo_id:
                    diffs.append("Удалил фотографию профиля" if self.is_ru else "Removed profile photo")
                else:
                    diffs.append("Обновил фотографию профиля" if self.is_ru else "Updated profile photo")
            prev["photoId"] = photo_id

        prev["ts"] = now
        self.snapshots[key] = prev

        if diffs:
            detail = "\n".join(diffs)
            if any(c["accountId"] == own_acc and c["id"] == user_id and c["detail"] == detail and (now - c["ts"]) < 60.0 for c in self.changes[:20]):
                return
            self.changes.insert(0, {"accountId": own_acc, "id": user_id, "detail": detail, "ts": now})

    def evict(self, max_count=500, keep_count=400):
        if len(self.snapshots) > max_count:
            items = sorted(self.snapshots.items(), key=lambda kv: kv[1]["ts"], reverse=True)[:keep_count]
            self.snapshots = dict(items)


class TestMx59ProfileChanges(unittest.TestCase):
    def test_source_wiring_mx59(self):
        tl = read("Sources/tgapi/TLParser.swift")
        self.assertIn("_profileSnapshotsCache", tl)
        self.assertIn("_profileChangesCache", tl)
        self.assertIn("ensureProfileCacheLocked", tl)
        self.assertIn("(flags & (1 << 25)) != 0", tl)
        self.assertIn("(flags & (1 << 11)) != 0", tl)
        self.assertIn('let key = "\\(ownAcc):\\(item.id)"', tl)
        self.assertIn("Установил имя пользователя: @", tl)
        self.assertIn("Изменил имя пользователя: @", tl)
        self.assertIn("Удалил имя пользователя: @", tl)
        self.assertIn("Изменил имя:", tl)
        self.assertIn("Обновил фотографию профиля", tl)
        self.assertIn("Удалил фотографию профиля", tl)
        # profileChanges(forPeerId:) must be account-scoped
        start = tl.index("func profileChanges(forPeerId peerId: NSNumber)")
        end = tl.index("func allProfileChanges()", start)
        self.assertIn("confirmedActiveAccountId()", tl[start:end])
        self.assertIn("acc == ownId && pid == target", tl[start:end])

    def test_partial_min_user_and_missing_fields_no_false_change(self):
        s = ProfileLogSim(is_ru=True)
        # Full snapshot
        s.ingest(100, 55, name="Иван", username="ivan_old", has_username=True, photo_id="123", now=10.0)
        # Partial `min` user arrives without username/photo -> must be ignored
        s.ingest(100, 55, flags=(1 << 25), name="Иван", username="", has_username=True, photo_id="", now=11.0)
        self.assertEqual(s.changes, [])
        # Full user arrives without username/photo fields (`None`) -> must NOT report removal
        s.ingest(100, 55, name="Иван", username=None, has_username=False, photo_id=None, now=12.0)
        self.assertEqual(s.changes, [])
        # Real username update IS recorded cleanly
        s.ingest(100, 55, username="ivan_new", has_username=True, now=13.0)
        self.assertEqual(len(s.changes), 1)
        self.assertEqual(s.changes[0]["detail"], "Изменил имя пользователя: @ivan_old → @ivan_new")
        # Duplicate within 60s suppressed
        s.ingest(100, 55, username="ivan_old", has_username=True, now=14.0)
        s.ingest(100, 55, username="ivan_new", has_username=True, now=15.0)
        self.assertEqual(len(s.changes), 2)

    def test_cross_account_isolation_and_lru_eviction(self):
        s = ProfileLogSim(is_ru=True)
        s.ingest(100, 77, name="A", username="uA", has_username=True, now=1.0)
        s.ingest(200, 77, name="B", username="uB", has_username=True, now=2.0)
        self.assertEqual(s.changes, [])
        for i in range(510):
            s.ingest(100, 1000 + i, name=f"U{i}", now=float(i))
        s.evict(max_count=500, keep_count=400)
        self.assertEqual(len(s.snapshots), 400)
        self.assertIn("100:1509", s.snapshots)
        self.assertNotIn("100:1000", s.snapshots)


if __name__ == "__main__":
    unittest.main()
