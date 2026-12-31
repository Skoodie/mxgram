# Roadmap — MxGram

## P0 — Correctness & Stability (Next Up)
1. **Verify `test37` (`8c72606`) on physical iPhone:**
   - Enable **«Сохранять превью фото»**, send/receive a new photo, verify:
     - Sharp thumbnail renders in journal when deleted immediately.
     - Thumbnail survives app restart between receiving the photo and deleting it (`pending_photo_refs.json`).
     - Fallback works if Swiftgram has not downloaded the photo yet.
   - Confirm exact Postbox directory path on Swiftgram `13.5.1` sideloaded builds (`group.app.swiftgram.ios` vs `Application Support` / `Documents`).
2. **Diagnose remaining "message disappears from chat while logged in journal" reports:**
   - Collect a fresh **Test Recorder** report on iPhone reproducing the exact scenario (open / background / force-closed; private / group / channel; active vs second account).
   - Investigate the 3 unzeroed paths in `TLParser.swift` (`shouldKeepDeletedId` when `confirmedActiveAccountId() == 0`, `neutralizeDeletions` when `uid != confirmedActiveAccountId()`, and `conflicting_self`).
3. **Downscale & prune `photo_previews/` files:**
   - Resize copied Postbox photos to `<= 512 px` JPEG (instead of keeping up to `8 MB` raw files).
   - Delete orphaned `photo_previews/*.jpg` files when `_deletedLogCache` trims beyond 200 entries or when retention/per-peer clear runs.
   - Move `persistPhotoPreviewFromPostbox` I/O outside `deletedQueue.sync(flags: .barrier)`.

## P1 — UX & Visual Polish
1. **Sharp avatars in journal & protection lists:**
   - Currently `peerAvatars` only stores Telegram's blurry `strippedThumb`. Add optional Postbox avatar lookup (strictly account-scoped by `recordId`, reusing the `photo_previews/` downscaling helper) or fall back cleanly to initials when disabled/unavailable.
2. **Debounce `pending_photo_refs.json` writes:**
   - Batch persistence on a short delay (similar to `msg_snapshots_v2.json`) instead of writing synchronously on every photo message.
3. **Verify `MxSavePhotoPreviews` UX:**
   - Consider showing a concise hint in the journal card/settings when a photo was deleted while `MxSavePhotoPreviews` was OFF (so users know why only `"Фото"` is shown).

## P2 — Performance, Memory & Maintainability
1. **Observer & retain-cycle audit:**
   - Verify all `addObserverForName:...usingBlock:` tokens in `UIHooks.xm` and `addObserver` calls in `Mx.m` are removed in `dealloc` without retaining controllers.
2. **Reduce startup `objc_getClassList` overhead:**
   - Audit `MxDownloadBoost.m` and `FilePickerFix.xm` to see if targeted class lookup avoids full runtime class scanning on cold launch.
3. **Fix or remove stale GitHub Actions workflows:**
   - Inspect `.github/workflows/{build,dylib,ipa}.yml` (currently Codemagic is the working build pipeline).
4. **Incremental modularization (only after audit):**
   - Split photo-preview/avatar caching out of the ~309 KB `TLParser.swift` if further work expands media handling.

## Testing Plan
- **Automated (every commit):**
  - `python -B -m unittest discover -s tests -p "test_*.py" -v` (currently `198` tests, `OK`, `skipped=1`).
  - `git diff --check`.
- **Native ObjC tests (on macOS):**
  - Compile & run `tests/test_function_handler.m`, `tests/test_logger_native.m`, `tests/test_settings_and_location.m`.
- **CI Compilation (before any Feather release):**
  - Codemagic `build-mx-dylib` (`mac_mini_m2`, Xcode 16.4, Theos, `TARGET=iphone:clang:latest:14.0`).
- **Physical iPhone smoke matrix:**
  - Single account & two accounts; private chat, basic group, supergroup, channel.
  - App states: foreground, backgrounded, force-closed (NSE).
  - Features: Anti-Delete (in-chat + journal + banner + photo preview), Anti-Edit (A → B → A), Ghost Mode + Read on Reply, light/dark theme switching, backup export/import privacy check, Test Recorder export.
