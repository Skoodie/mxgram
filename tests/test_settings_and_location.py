#!/usr/bin/env python3
"""Host regression tests for MxGram settings backup, reset, migration,
fake location validation, and localization/documentation consistency.

NOTE: This checks source invariants and mirrors helper logic in Python on
Windows where clang/Theos is unavailable. It does NOT replace real iOS
compilation via Xcode/Theos/Codemagic or testing on a physical iPhone.
"""
import json
import math
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
HELPERS_M = ROOT / "Sources" / "tgapi" / "MxSettingsHelpers.m"
CONSTANTS_H = ROOT / "Sources" / "tgapi" / "Constants.h"
LOCATION_HOOK = ROOT / "Sources" / "tgapi" / "LocationHook.xm"
LOCATION_SELECTOR = ROOT / "Sources" / "tgapi" / "UI" / "LocationSelector.m"
MX_M = ROOT / "Sources" / "tgapi" / "UI" / "Mx.m"
GHOST_EX_M = ROOT / "Sources" / "tgapi" / "GhostExceptions.m"
GHOST_EX_H = ROOT / "Sources" / "tgapi" / "GhostExceptions.h"
MIGRATION_M = ROOT / "Sources" / "tgapi" / "MxDefaultsMigration.m"
LANG_SELECTOR_M = ROOT / "Sources" / "tgapi" / "UI" / "LanguageSelector.m"
LANGS_JSON = ROOT / "Mx.bundle" / "langs.json"
EN_STRINGS = ROOT / "Mx.bundle" / "en.lproj" / "Localizable.strings"
RU_STRINGS = ROOT / "Mx.bundle" / "ru.lproj" / "Localizable.strings"
EMBEDDED_LANGS = ROOT / "Sources" / "tgapi" / "UI" / "EmbeddedLangs.h"


def load_constant_macros():
    macros = {}
    text = CONSTANTS_H.read_text(encoding="utf-8")
    for m in re.finditer(r'#define\s+(\w+)\s+@"([^"]+)"', text):
        macros[m.group(1)] = m.group(2)
    return macros


def parse_schema_from_source():
    macros = load_constant_macros()
    text = HELPERS_M.read_text(encoding="utf-8")
    block = text.split("schema = @{", 1)[1].split("};", 1)[0]
    schema = {}
    for m in re.finditer(r'(@?"?[A-Za-z0-9_]+"?)\s*:\s*@\((MxSettingType\w+)\)', block):
        raw_key, vtype = m.group(1), m.group(2)
        if raw_key.startswith('@"') and raw_key.endswith('"'):
            key = raw_key[2:-1]
        else:
            assert raw_key in macros, f"Unknown macro in schema: {raw_key}"
            key = macros[raw_key]
        schema[key] = vtype
    return schema


def parse_resettable_keys_from_source(schema):
    macros = load_constant_macros()
    text = HELPERS_M.read_text(encoding="utf-8")
    keys = [k for k in schema if k != "MxLanguage"]
    fn_block = text.split("mxResettableSettingKeys(void)", 1)[1].split("\n}\n", 1)[0]
    for m in re.finditer(r'\[arr addObject:(\w+)\]', fn_block):
        sym = m.group(1)
        if sym == "key":
            continue
        assert sym in macros, f"Unknown macro in resettable keys: {sym}"
        keys.append(macros[sym])
    return keys


def is_valid_coord(lat, lon):
    return (
        isinstance(lat, (int, float))
        and not isinstance(lat, bool)
        and isinstance(lon, (int, float))
        and not isinstance(lon, bool)
        and math.isfinite(lat)
        and math.isfinite(lon)
        and -90.0 <= lat <= 90.0
        and -180.0 <= lon <= 180.0
    )


def read_saved_coord(store):
    lat = store.get("MxSavedLatitude")
    lon = store.get("MxSavedLongitude")
    if not is_valid_coord(lat, lon):
        return None
    return (float(lat), float(lon))


def export_settings(store, schema):
    out = {}
    for k in sorted(schema):
        if k not in store or store[k] is None:
            continue
        raw = store[k]
        t = schema[k]
        if t == "MxSettingTypeBool":
            if not isinstance(raw, (bool, int)):
                continue
            if k == "MxFakeLocation":
                continue
            out[k] = bool(raw)
        elif t == "MxSettingTypeDownloadBoost":
            if isinstance(raw, int) and not isinstance(raw, bool) and 0 <= raw <= 2:
                out[k] = raw
        elif t == "MxSettingTypeNonNegativeInt64":
            if isinstance(raw, int) and not isinstance(raw, bool) and raw >= 0:
                out[k] = raw
        elif t in ("MxSettingTypeLatitude", "MxSettingTypeLongitude"):
            # Excluded from normal export for privacy.
            continue
        elif t == "MxSettingTypeLanguage":
            if raw in ("en", "ru"):
                out[k] = raw
        elif t == "MxSettingTypeShortString":
            if isinstance(raw, str) and len(raw) <= 128:
                out[k] = raw
    return out


def import_settings(payload, store, schema):
    imported = 0
    rejected = 0
    fake_loc_blocked = False
    coord_import_failed = False
    if "MxSavedLatitude" in payload or "MxSavedLongitude" in payload:
        has_both = "MxSavedLatitude" in payload and "MxSavedLongitude" in payload
        lat = payload.get("MxSavedLatitude")
        lon = payload.get("MxSavedLongitude")
        if has_both and is_valid_coord(lat, lon):
            store["MxSavedLatitude"] = float(lat)
            store["MxSavedLongitude"] = float(lon)
            imported += 2
        else:
            coord_import_failed = True
            rejected += int("MxSavedLatitude" in payload) + int("MxSavedLongitude" in payload)

    has_fake_toggle = False
    req_fake_toggle = False
    for k, v in payload.items():
        if k in ("MxSavedLatitude", "MxSavedLongitude"):
            continue
        if k not in schema:
            rejected += 1
            continue
        t = schema[k]
        if t == "MxSettingTypeBool":
            if not isinstance(v, bool):
                rejected += 1
                continue
            if k == "MxFakeLocation":
                has_fake_toggle = True
                req_fake_toggle = v
            else:
                store[k] = v
                imported += 1
        elif t == "MxSettingTypeDownloadBoost":
            if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or int(v) != v or not (0 <= int(v) <= 2):
                rejected += 1
                continue
            store[k] = int(v)
            imported += 1
        elif t == "MxSettingTypeNonNegativeInt64":
            if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or int(v) != v or int(v) < 0:
                rejected += 1
                continue
            store[k] = int(v)
            imported += 1
        elif t == "MxSettingTypeLanguage":
            if v not in ("en", "ru"):
                rejected += 1
                continue
            store[k] = v
            imported += 1
        elif t == "MxSettingTypeShortString":
            if not isinstance(v, str) or len(v) > 128:
                rejected += 1
                continue
            store[k] = v.strip()
            imported += 1

    if has_fake_toggle:
        if req_fake_toggle and (coord_import_failed or read_saved_coord(store) is None):
            store["MxFakeLocation"] = False
            fake_loc_blocked = True
            rejected += 1
        else:
            store["MxFakeLocation"] = req_fake_toggle
            imported += 1

    if store.get("MxFakeLocation") and read_saved_coord(store) is None:
        store["MxFakeLocation"] = False

    return imported, rejected, fake_loc_blocked


def reset_settings(store, resettable):
    for k in resettable:
        store.pop(k, None)
    store["MxConfirmCalls"] = True
    store["MxHideMxBadge"] = True


def migrate_from_lead(store):
    if store.get("MxDefaultsMigratedFromLead"):
        return 0
    moved = 0
    for k, v in list(store.items()):
        if not k.startswith("Lead"):
            continue
        nk = "Mx" + k[4:]
        if nk in store:
            continue
        store[nk] = v
        moved += 1
    store["MxDefaultsMigratedFromLead"] = True
    return moved


def parse_strings_file(path):
    out = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if not s or s.startswith("/*") or s.startswith("//"):
            continue
        m = re.match(r'^"([^"]+)"\s*=\s*"(.*)";\s*$', s)
        if m:
            out[m.group(1)] = m.group(2)
    return out


class TestSettingsAndLocation(unittest.TestCase):
    def setUp(self):
        self.schema = parse_schema_from_source()
        self.resettable = parse_resettable_keys_from_source(self.schema)

    def test_sensitive_keys_excluded_from_export_schema(self):
        forbidden = {
            "MxEditHistoryByPeer",
            "MxEditLastDateByPeer",
            "MxEditHistory",
            "MxEditHistoryPeers",
            "MxDeletedMessagesLog",
            "MxEditedMessagesLog",
            "MxMsgSnapshots",
            "MxDeletedMsgIds",
            "MxProfileSnapshots",
            "MxProfileChanges",
            "MxPeerNamesCache",
            "MxSkipDeletedPeers",
            "MxGhostExceptions",
            "MxDefaultsMigratedFromLead",
            "MxLastKnownUserId",
            "MxWelcomeShown",
        }
        overlap = forbidden & set(self.schema)
        self.assertEqual(overlap, set(), f"Forbidden keys leaked into export schema: {overlap}")

    def test_export_contains_no_synthetic_messages_or_personal_data(self):
        store = {
            "MxAntiRevoke": True,
            "MxDownloadSpeedBoost": 2,
            "MxLanguage": "ru",
            "MxEditHistoryByPeer": {"123:1": ["SYNTHETIC_ORIG_7741", "SYNTHETIC_EDIT_9920"]},
            "MxEditHistory": {"1": ["LEGACY_SYNTHETIC_3312"]},
            "MxEditHistoryPeers": {"1": 123},
            "MxDeletedMessagesLog": [{"text": "SYNTHETIC_DELETED_5519"}],
            "MxEditedMessagesLog": [{"oldText": "SYNTHETIC_OLD_8831"}],
            "MxMsgSnapshots": {"1": {"text": "SYNTHETIC_SNAP_1142"}},
            "MxDeletedMsgIds": {"1": [0]},
            "MxProfileSnapshots": {"100": {"name": "Synthetic User"}},
            "MxProfileChanges": [{"detail": "SYNTHETIC_PROFILE_DIFF"}],
            "MxPeerNamesCache": {"100": {"name": "Cached Contact"}},
            "MxGhostExceptions": [{"id": 42, "name": "Alice Synthetic", "username": "alice_test"}],
            "MxSkipDeletedPeers": [42],
            "MxDefaultsMigratedFromLead": True,
            "MxLastKnownUserId": 1234567,
            "MxWelcomeShown": True,
            "MxFakeLocation": True,
            "MxSavedLatitude": 55.7558,
            "MxSavedLongitude": 37.6173,
            "SwiftgramSomeKey": "keep",
            "disableUnknownThirdParty": True,
        }
        exported = export_settings(store, self.schema)
        raw_json = json.dumps(exported, ensure_ascii=False)
        for token in ("SYNTHETIC_", "LEGACY_SYNTHETIC_", "Alice Synthetic", "Cached Contact"):
            self.assertNotIn(token, raw_json)
        self.assertEqual(exported["MxAntiRevoke"], True)
        self.assertEqual(exported["MxDownloadSpeedBoost"], 2)
        self.assertEqual(exported["MxLanguage"], "ru")
        self.assertNotIn("MxFakeLocation", exported)
        self.assertNotIn("MxSavedLatitude", exported)
        self.assertNotIn("MxSavedLongitude", exported)
        self.assertNotIn("55.7558", raw_json)
        self.assertNotIn("37.6173", raw_json)
        self.assertNotIn("SwiftgramSomeKey", exported)
        self.assertNotIn("disableUnknownThirdParty", exported)

    def test_import_rejects_unknown_keys_and_invalid_types(self):
        store = {
            "MxEditHistoryByPeer": {"10:5": ["KEEP_ME"]},
            "MxDefaultsMigratedFromLead": True,
        }
        payload = {
            "MxAntiRevoke": True,
            "disableTypingStatus": "true",
            "disableOnlineStatus": 123,
            "MxDownloadSpeedBoost": 1.5,
            "MxCustomStarsValue": -10,
            "MxFakeDeviceName": "x" * 200,
            "MxLanguage": "vi",
            "MxEditHistoryByPeer": {"1:1": ["POISON"]},
            "MxDefaultsMigratedFromLead": False,
            "MxGhostExceptions": [{"id": 9}],
            "MxFakeLocation": True,
            "MxSavedLatitude": 55.7558,
            "SwiftgramTheme": "dark",
        }
        imported, rejected, blocked = import_settings(payload, store, self.schema)
        self.assertEqual(imported, 1)
        self.assertEqual(rejected, 12)
        self.assertTrue(blocked)
        self.assertTrue(store["MxAntiRevoke"])
        self.assertFalse(store["MxFakeLocation"])
        self.assertNotIn("MxSavedLatitude", store)
        self.assertNotIn("disableTypingStatus", store)
        self.assertNotIn("disableOnlineStatus", store)
        self.assertNotIn("MxDownloadSpeedBoost", store)
        self.assertNotIn("MxCustomStarsValue", store)
        self.assertNotIn("MxFakeDeviceName", store)
        self.assertNotIn("MxLanguage", store)
        self.assertNotIn("SwiftgramTheme", store)
        self.assertEqual(store["MxEditHistoryByPeer"], {"10:5": ["KEEP_ME"]})
        self.assertTrue(store["MxDefaultsMigratedFromLead"])

    def test_import_backward_compat_supported_keys(self):
        store = {}
        payload = {
            "MxAntiRevoke": True,
            "MxDownloadSpeedBoost": 2,
            "MxCustomStarsEnabled": True,
            "MxCustomStarsValue": 5000,
            "MxFakeLocation": True,
            "MxSavedLatitude": 0,
            "MxSavedLongitude": 0,
            "MxFakeDeviceEnabled": True,
            "MxFakeDeviceName": "  iPhone 17 Pro  ",
            "MxLanguage": "en",
            "MxDownloadStories": False,
        }
        imported, rejected, blocked = import_settings(payload, store, self.schema)
        self.assertEqual(rejected, 0)
        self.assertFalse(blocked)
        self.assertGreaterEqual(imported, 10)
        self.assertTrue(store["MxFakeLocation"])
        self.assertEqual(store["MxSavedLatitude"], 0.0)
        self.assertEqual(store["MxSavedLongitude"], 0.0)
        self.assertEqual(store["MxFakeDeviceName"], "iPhone 17 Pro")

    def test_reset_preserves_histories_migration_language_and_non_mx_keys(self):
        must_keep = {
            "MxEditHistoryByPeer",
            "MxEditLastDateByPeer",
            "MxEditHistory",
            "MxEditHistoryPeers",
            "MxDeletedMessagesLog",
            "MxEditedMessagesLog",
            "MxMsgSnapshots",
            "MxDeletedMsgIds",
            "MxProfileSnapshots",
            "MxProfileChanges",
            "MxPeerNamesCache",
            "MxDefaultsMigratedFromLead",
            "MxLastKnownUserId",
            "MxWelcomeShown",
            "MxLanguage",
        }
        self.assertEqual(must_keep & set(self.resettable), set())
        self.assertIn("MxGhostExceptions", self.resettable)
        self.assertIn("MxSkipDeletedPeers", self.resettable)

    def test_lead_migration_then_repeated_resets_and_restarts(self):
        store = {"LeadAntiRevoke": True, "LeadFakeLocation": True, "SwiftgramKey": "ok"}
        moved = migrate_from_lead(store)
        self.assertEqual(moved, 2)
        self.assertTrue(store["MxDefaultsMigratedFromLead"])
        self.assertTrue(store["MxAntiRevoke"])

        store["MxEditHistoryByPeer"] = {"7:1": ["orig", "edit"]}
        store["MxLanguage"] = "ru"
        store["MxGhostExceptions"] = [{"id": 11}]

        for _ in range(3):
            reset_settings(store, self.resettable)
            self.assertNotIn("MxAntiRevoke", store)
            self.assertNotIn("MxFakeLocation", store)
            self.assertNotIn("MxGhostExceptions", store)
            self.assertTrue(store["MxConfirmCalls"])
            self.assertTrue(store["MxHideMxBadge"])
            self.assertTrue(store["LeadAntiRevoke"])
            self.assertTrue(store["MxDefaultsMigratedFromLead"])
            self.assertEqual(store["MxEditHistoryByPeer"], {"7:1": ["orig", "edit"]})
            self.assertEqual(store["MxLanguage"], "ru")
            self.assertEqual(store["SwiftgramKey"], "ok")
            # Simulated app restart
            self.assertEqual(migrate_from_lead(store), 0)
            self.assertNotIn("MxAntiRevoke", store)

    def test_all_coordinate_cases(self):
        valid_cases = [
            (55.7558, 37.6173),
            (0, 37.6173),
            (51.4779, 0),
            (0, 0),
            (-33.8688, 151.2093),
        ]
        for lat, lon in valid_cases:
            store = {"MxSavedLatitude": lat, "MxSavedLongitude": lon, "MxFakeLocation": True}
            self.assertEqual(read_saved_coord(store), (float(lat), float(lon)))
            # Normal settings export excludes coordinates and toggle for privacy.
            exp = export_settings(store, self.schema)
            self.assertNotIn("MxFakeLocation", exp)
            self.assertNotIn("MxSavedLatitude", exp)
            self.assertNotIn("MxSavedLongitude", exp)
            # Reset still removes saved coordinates and toggle.
            reset_settings(store, self.resettable)
            self.assertNotIn("MxFakeLocation", store)
            self.assertNotIn("MxSavedLatitude", store)
            self.assertNotIn("MxSavedLongitude", store)

        invalid_stores = [
            {},
            {"MxSavedLatitude": 55.7558},
            {"MxSavedLongitude": 37.6173},
            {"MxSavedLatitude": 91.0, "MxSavedLongitude": 0.0},
            {"MxSavedLatitude": -91.0, "MxSavedLongitude": 0.0},
            {"MxSavedLatitude": 0.0, "MxSavedLongitude": 181.0},
            {"MxSavedLatitude": 0.0, "MxSavedLongitude": -181.0},
            {"MxSavedLatitude": float("nan"), "MxSavedLongitude": 0.0},
            {"MxSavedLatitude": 0.0, "MxSavedLongitude": float("inf")},
            {"MxSavedLatitude": True, "MxSavedLongitude": 0.0},
            {"MxSavedLatitude": "55.0", "MxSavedLongitude": "37.0"},
        ]
        for bad in invalid_stores:
            bad = dict(bad)
            bad["MxFakeLocation"] = True
            self.assertIsNone(read_saved_coord(bad), f"Expected invalid: {bad}")
            exp = export_settings(bad, self.schema)
            self.assertNotIn("MxFakeLocation", exp)
            self.assertNotIn("MxSavedLatitude", exp)
            self.assertNotIn("MxSavedLongitude", exp)

    def test_import_invalid_or_incomplete_coords_blocks_activation_with_old_saved_point(self):
        # Device already has a valid saved coordinate, spoofing currently off.
        for bad_payload, min_rejected in (
            ({"MxFakeLocation": True, "MxSavedLatitude": 51.5074}, 2),
            ({"MxFakeLocation": True, "MxSavedLongitude": -0.1278}, 2),
            ({"MxFakeLocation": True, "MxSavedLatitude": 91.0, "MxSavedLongitude": 0.0}, 3),
            ({"MxFakeLocation": True, "MxSavedLatitude": 0.0, "MxSavedLongitude": float("nan")}, 3),
        ):
            store = {"MxSavedLatitude": 55.7558, "MxSavedLongitude": 37.6173, "MxFakeLocation": False}
            imported, rejected, blocked = import_settings(bad_payload, store, self.schema)
            self.assertTrue(blocked, f"Expected blocked for {bad_payload}")
            self.assertGreaterEqual(rejected, min_rejected)
            self.assertEqual(imported, 0)
            self.assertFalse(store["MxFakeLocation"])
            self.assertEqual(read_saved_coord(store), (55.7558, 37.6173))

    def test_source_wiring_invariants(self):
        mx_src = MX_M.read_text(encoding="utf-8")
        loc_hook = LOCATION_HOOK.read_text(encoding="utf-8")
        loc_sel = LOCATION_SELECTOR.read_text(encoding="utf-8")
        gx_src = GHOST_EX_M.read_text(encoding="utf-8")
        gx_hdr = GHOST_EX_H.read_text(encoding="utf-8")
        mig_src = MIGRATION_M.read_text(encoding="utf-8")

        self.assertIn("mxExportSettingsDictionary", mx_src)
        self.assertIn("mxImportSettingsDictionary", mx_src)
        self.assertIn("mxResetUserSettings", mx_src)
        self.assertIn("[MxGhostExceptions resetAll]", mx_src)
        self.assertIn("showLocationSelectorEnablingAfterSelection:", mx_src)
        self.assertIn("mxSyncFakeLocationFlagWithSavedCoordinate", mx_src)
        self.assertNotIn("floatForKey:FAKE_LATITUDE_KEY", mx_src)
        self.assertNotIn("floatForKey:FAKE_LONGITUDE_KEY", mx_src)

        self.assertIn("mxReadSavedFakeCoordinate", loc_hook)
        self.assertIn("mxIsValidCoordinate", loc_hook)
        self.assertNotIn("if (lat == 0.0 && lon == 0.0) return NO;", loc_hook)
        self.assertNotIn("atomic_store(&sMxFakeLocEnabled", loc_hook)

        helpers_h = (ROOT / "Sources" / "tgapi" / "MxSettingsHelpers.h").read_text(encoding="utf-8")
        self.assertIn('extern "C"', helpers_h)
        makefile_txt = (ROOT / "Makefile").read_text(encoding="utf-8")
        self.assertIn("CoreLocation", makefile_txt)

        self.assertIn("mxReadSavedFakeCoordinate", loc_sel)
        self.assertIn("mxSaveFakeCoordinate", loc_sel)
        self.assertNotIn("if (savedLongitude && savedLatitude)", loc_sel)
        self.assertNotIn("setFloat:", loc_sel)
        self.assertNotIn("floatForKey:", loc_sel)

        self.assertIn("+ (void)resetAll;", gx_hdr)
        self.assertIn("+ (void)resetAll", gx_src)
        self.assertIn("MxDefaultsMigratedFromLead", mig_src)

    def test_localization_and_readmes_match_two_languages(self):
        langs = json.loads(LANGS_JSON.read_text(encoding="utf-8"))
        self.assertEqual([x["code"] for x in langs], ["en", "ru"])

        lang_sel = LANG_SELECTOR_M.read_text(encoding="utf-8")
        self.assertIn('"code": @"en"', lang_sel)
        self.assertIn('"code": @"ru"', lang_sel)
        self.assertEqual(len(re.findall(r'"code":\s*@"([^"]+)"', lang_sel)), 2)

        en = parse_strings_file(EN_STRINGS)
        ru = parse_strings_file(RU_STRINGS)
        self.assertEqual(set(en), set(ru))

        emb = EMBEDDED_LANGS.read_text(encoding="utf-8")
        self.assertEqual(re.findall(r'if \(\[code isEqualToString:@"([^"]+)"\]\)', emb), ["en", "ru"])

        for fn, badge in (
            ("README.md", "languages-2-success"),
            ("README.vi.md", "ngôn%20ngữ-2-success"),
            ("README.zh.md", "语言-2-success"),
        ):
            txt = (ROOT / fn).read_text(encoding="utf-8")
            self.assertIn(badge, txt)
            self.assertNotIn("languages-10-success", txt)
            self.assertNotIn("10 built-in", txt)
            self.assertNotIn("10 ngôn ngữ", txt)
            self.assertNotIn("10 种语言", txt)


if __name__ == "__main__":
    unittest.main(verbosity=2)
