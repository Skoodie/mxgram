# Project Status — MxGram

Last updated against branch `test/mx70-delete-diag` at commit `8c72606` (`v13.5.1-mx70-test37`, Feather `13.5.1.77`).

## Feature Status Matrix
| Feature | Status | Evidence / Notes |
| --- | --- | --- |
| Ghost Mode (online, typing, read, stories, 15 nested action toggles) | Implemented & UI polished (`mx61`) | Verified in `tests/test_ghost_mode.py`, `test_ghost_panel.py`; user approved mx61 UI on iPhone. |
| Read on Reply (including groups) | Implemented | Double-handling of `readHistory` fixed in `mx40`; `maxId` snapshot logic covered by unit tests. |
| Keep Voice Unplayed | Implemented | Covered in `FunctionHandler.m` and `test_ghost_panel.py`. |
| Ghost Exceptions (per-account) | Implemented | `GhostExceptions.{h,m}`, multi-account isolation tested in Python tests. |
| Anti-Delete — Journal logging | Working (open & background) | Confirmed by user on iPhone for open and backgrounded app; cold-launch multi-account edge cases still under investigation. |
| Anti-Delete — In-chat preservation (message stays with trash icon) | Partial / **known issue** | User reports message still disappears from chat in some scenarios while appearing in journal (see Known Bugs). |
| Anti-Delete — Deleted pill & chat protection shield | Implemented (`mx69-test34/35`) | Positioned below pinned panels; physical iPhone verification on `test35+` pending. |
| Anti-Delete — In-app Dynamic Island banner | Implemented (`mx69-test30..33`) | Positioned below `safeAreaInsets`, configurable duration, pan-to-dismiss & close button in manual mode. |
| Anti-Delete — Photo previews in journal | Implemented (`test36`/`test37`, `8c72606`) | `8c72606` adds Postbox cache lookup + `pending_photo_refs.json` + 512 px decoding. **Not yet verified on physical iPhone.** |
| Anti-Edit (including A → B → A) | Implemented | Fixed in `mx41`; `_editLastDate` persistence across restarts covered by `test_anti_edit_and_logger.py`. |
| Profile Change Log & Tracking Modes | Implemented (`mx59`) | API flags fixed (`self=10`, `contact=11`, `mutual=12`, `deleted=13`, `min=20`); UI for All/Contacts/Selected/Off in `MxProfileTrackingViewController`. |
| Message Protection (per-account & per-chat rules) | Implemented (`mx50`–`mx69`) | Categorized peer picker (`Private`/`Groups`/`Channels`) and rule preview. |
| Background Notification Cache (NSE) | Implemented (`mx43`–`mx56`) | Writes before completion handler, handles `serviceExtensionTimeWillExpire`, maps `AccountRecordId`. Depends on iOS launching NSE and non-hidden notification previews. |
| Avatars in journal & protection lists | Implemented (`test36`, `7920955`) | Uses Telegram `strippedThumb` (inherently blurry ~30–40 px placeholder) or initials fallback. |
| Debug Logger, Compatibility Check & Test Recorder | Implemented (`mx41`, `mx68`) | Off by default, privacy sanitizer, rotation, session recording & export. Verified on iPhone (`mxgram-test-t0369a2d6.txt`). |
| Unified UI Design System (`mx61`/`mx62`) & Light/Dark Theme | Implemented (`mx62`, `mx67`, `mx68`) | `MxDesignSystem.{h,m}`; dynamic theme detection improved in `f516a85`. |
| Safe Settings Export/Import & Coordinate Validation | Implemented (`mx40`) | Excludes message histories, logs, and saved coordinates. |
| Fake Location, Video-to-Voice, Download Boost, FilePickerFix, SideloadAppGroupFix | Implemented | Legacy/existing modules; not systematically re-audited in `mx69`/`mx70`. |

## Known Bugs & Limitations
1. **Deleted messages still disappear from chat in some cases** (even when journal has the entry):
   - Three confirmed code paths in `Sources/tgapi/TLParser.swift` let deletions reach Swiftgram unzeroed while still logging them later:
     - `shouldKeepDeletedId` returns `false` when `confirmedActiveAccountId() == 0` (cold start before account resolution).
     - `neutralizeDeletions` returns `nil` when a deletion batch belongs to a non-active account (`uid != confirmedActiveAccountId()`).
     - `conflicting_self` guard returns `nil`.
   - Exact user conditions (foreground vs background vs killed, chat type, active vs second account) still need confirmation via a fresh Test Recorder report.
2. **Blurry avatars in journal/protection lists:**
   - `peerAvatars` in `TLParser.swift` only stores Telegram's `strippedThumb` (~30–40 px blur placeholder). Postbox avatar lookup is **not** implemented yet.
3. **Deleted photo previews (`test36` → `test37`):**
   - `MxSavePhotoPreviews` is **OFF by default**, so photos received before enabling it show only `"Фото"`.
   - Spoiler photos (`flags & (1 << 3)`), TTL photos, and live photos (`item.video != nil`) are intentionally skipped.
   - `8c72606` reads Postbox `telegram-cloud-photo-size-<dc>-<id>-<spec>` files, **but this exact path/filename resolution has NOT been tested on a physical iPhone yet.**
   - `postboxMediaDirs` relies on `_accountRecordToUserId` mapping already being populated; before that happens, it falls back to in-memory `photoCachedSize` / `photoStrippedSize`.
4. **Deleted photo previews in `upgraded_pending` path:**
   - In `5650b46`, `existing["photoPreview"]` preservation on cloud-scope pending upgrade was fixed; verify in real device testing that upgrades do not drop `"file:..."` references.
5. **Cold-launch NSE deletion with 2 accounts:**
   - Depends on Swiftgram's `NotificationService` receiving previewable content and on `AccountRecordId` -> `userId` mapping; exact iOS behavior when force-closed varies across push types.
6. **GitHub Actions CI status:**
   - `.github/workflows/*.yml` had queued/failing runs on recent commits; Codemagic `build-mx-dylib` is the currently reliable build pipeline.
7. **Native ObjC tests not run in this environment:**
   - `tests/test_function_handler.m`, `test_logger_native.m`, `test_settings_and_location.m` were **not** executed on Windows (require macOS toolchain).

## What Has Been Verified
- **Unit tests (Python):** `python -B -m unittest discover -s tests -p "test_*.py" -v` → **`198` tests, `OK (skipped=1)`** at commit `8c72606`.
- **Compilation (Codemagic `build-mx-dylib`, Xcode 16.4, Theos, arm64):**
  - Build `6b3646e3b130e06bebe03902` (`5650b46`): `finished`, `Mx.dylib` `3 408 256 B`, SHA-256 `95accf4ee77b925b42ad4f8d8ef2dd027621f1375139aaec5ac77de35ff1763f`.
  - Build `6b364b964ce2bca1a2dd9413` (`8c72606`): `finished`, `Mx.dylib` `3 444 608 B`, SHA-256 `bbd7301430dbfcc8ac6b440f2e29ce31359e7c79f2b6a1c4ae99e7a15e072dbb`.
- **IPA packaging:** `Swiftgram-13.5.1-Mx-test37.ipa` (`95 376 415 B`, `app.swiftgram.ios`, `13.5.1 (374)`, `testzip()` OK, single `Mx.dylib`, 3 `Mx.bundle` files), published as `v13.5.1-mx70-test37` (`repo.json` commit `a1de136` on `main`).
- **Physical iPhone verification:**
  - Verified on earlier builds: Ghost UI (`mx61`), Test Recorder & theme bug (`mx68` report `mxgram-test-t0369a2d6.txt`), background anti-delete text logging.
  - **Not yet verified on physical iPhone:** `8c72606` (`test37`) Postbox sharp photo previews, `pending_photo_refs.json` survival across app restart, and exact repro of disappearing in-chat deleted messages.
