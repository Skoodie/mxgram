# Performance & Resource Audit — MxGram

> **Note:** No Instruments / Xcode Energy / CPU / RAM profiling metrics have been collected on a physical iPhone in this repository. All items below are derived from **static code inspection** at commit `8c72606` and must be profiled on-device before claiming quantitative impact.

## Existing Optimizations
- Compiler optimization: `-Os` (ObjC/C) and `-Osize` (Swift), dead-strip linker flag (`-Wl,-dead_strip`) in `Makefile`.
- `Logger`: disabled by default; fast-path check `MxDebugLogShouldLog(level, category)` skips string formatting/allocation when off; disk log capped at `5 MB` with rotation and spam grouping.
- `mxJournalThumbnail` (`MxDesignSystem.m`): uses `NSCache` (`countLimit = 96`, `totalCostLimit = 12 MB`) and `ImageIO` `CGImageSourceCreateThumbnailAtIndex` (`maxPixelSize = 512`) instead of decoding full-resolution bitmaps into memory.
- `TLParser.swift`: bounded caches (`_deletedLogCache` max 200, `peerAvatars` max 500, `pendingPhotoPreviews` max 200, `pendingPhotoRefs` max 300); debounced/batched persistence for snapshots (`_snapshotPersistScheduled`) and peer names (`schedulePeerNamesPersistLocked`).
- Postbox photo copy (`8c72606`): uses `Data(contentsOf:options: .mappedIfSafe)`, checks file size `<= 8 MB`, regular file attribute, and image magic bytes before copying.

## Hotspots & Potential Performance Issues (Require Audit)
1. **Synchronous full-file JSON writes inside `deletedQueue` barriers (`TLParser.swift`):**
   - `mxSaveJSON(pendingPhotoRefs, name: "pending_photo_refs.json")` runs inside `deletedQueue.async(flags: .barrier)` on **every** incoming photo when `MxSavePhotoPreviews` is ON, and synchronously inside `deletedQueue.sync(flags: .barrier)` on deletion.
   - `mxSaveJSON(_deletedLogCache, name: "deleted_log.json")` rewrites the entire array (up to 200 entries, potentially containing base64 previews) atomically on every deletion.
   - **Impact:** Unnecessary flash I/O and barrier contention during media bursts. Recommend debouncing `pending_photo_refs.json` like `msg_snapshots_v2.json`.
2. **File copy instead of downscaled JPEG in `persistPhotoPreviewFromPostbox` (`TLParser.swift`):**
   - Copies the full cached Postbox file (up to `8 MB`) into `mx_data/photo_previews/` even though the journal only displays up to `512 px` thumbnails.
   - **Impact:** Storage growth (up to `200 * 8 MB` theoretical worst case) and extra write I/O. Recommend downscaling via `ImageIO` (`CGImageDestination`) to `<= 512 px` JPEG (e.g. quality `0.78`) before writing, or pruning orphaned files when `_deletedLogCache` drops entries beyond 200.
3. **Orphaned preview files in `mx_data/photo_previews/`:**
   - When `_deletedLogCache` trims beyond 200 entries (`prefix(200)`) or when journal retention/per-peer clear deletes entries, corresponding `photo_previews/*.jpg` files are **not** pruned (only `clearPhotoPreviews()` and account removal delete them).
   - **Impact:** Gradual disk leak over time.
4. **Synchronous `postboxMediaDirs` / `FileManager` probing on `deletedQueue` barrier:**
   - `persistPhotoPreviewFromPostbox` runs filesystem checks (`fileExists`, `attributesOfItem`, `Data(contentsOf:)`) while holding `deletedQueue.sync(flags: .barrier)`.
   - **Impact:** Can stall concurrent readers (`deletedQueue.sync`) and UI threads querying the journal during deletion bursts.
5. **Startup class-list scanning (`objc_getClassList`):**
   - `Sources/tgapi/UI/MxDownloadBoost.m:68–73` and `Sources/tgapi/FilePickerFix.xm:149–153` call `objc_getClassList` to locate target classes.
   - **Impact:** Cold-launch CPU overhead in a large Swift binary like Swiftgram (thousands of registered classes). Audit whether targeted `objc_getClass` or caching avoids the full scan.
6. **Hot-path hooks in `Hooks.xm` and `UIHooks.xm`:**
   - `Hooks.xm` hooks `UIView` and `NSNotificationCenter`, and `UIHooks.xm` hooks `ASDisplayNode` (twice), `ASControlNode`, and `UIScrollView`.
   - **Audit needed:** Ensure fast early-returns and minimal allocations inside layout/scroll/notification hooks.
7. **Large monolithic files:**
   - `TLParser.swift` (`~309 KB`), `Mx.m` (`~218 KB`), `UIHooks.xm` (`~172 KB`), `Logger.m` (`~128 KB`). Hard to review and optimize without profiling; consider incremental modularization only after audit.

## Timers, Background Work & Observers
### Timers
- `Sources/tgapi/LocationHook.xm:149`: repeating `NSTimer` (`20.0 s` interval, `lieToDelegateTimer`) pushing fake location to delegate. Verify it is invalidated cleanly when fake location is disabled or entering background to avoid battery drain.
- No other `NSTimer` / `CADisplayLink` / `DispatchSource` timers found in `Sources/`.

### NotificationCenter Observer Balance (Static Count)
Counts from grep (`addObserver` vs `removeObserver`):
- `Logger.m`: `2 / 0` (global process-lifetime observers for `DidEnterBackground` / `WillTerminate` — expected)
- `Hooks.xm`: `3 / 0` (global `%ctor` observers — expected)
- `MxDownloadBoost.m`: `1 / 0`, `VideoToVoice.xm`: `1 / 0` (global `%ctor` — expected)
- `Mx.m`: `7 / 2` (**audit for leaks** when settings/journal view controllers are pushed and dismissed repeatedly)
- `UIHooks.xm`: `11 / 4` (**audit block-based observer tokens** — `addObserverForName:object:queue:usingBlock:` retains the returned token and must be removed in `dealloc` or cleanup)
- `LocationHook.xm`: `4 / 1` (**audit cleanup**)
- `MxJournalStorage.inc`: `2 / 1`, `MxMessageProtectionViewController.m`: `3 / 2`, `MxProfileTrackingViewController.m`: `2 / 1` (verify `removeObserver:self` in `dealloc` covers all registered notifications)
- `MxDebugLogViewController.m`: `1 / 1`, `MxGhostPanel.inc`: `1 / 1` (balanced)

## Priority Audit Checklist for Next Agent
1. Verify `UIHooks.xm` and `Mx.m` observer token cleanup & retain cycles (weak-self in blocks).
2. Measure actual flash I/O and memory footprint of `photo_previews/` and `deleted_log.json` on device.
3. Move `persistPhotoPreviewFromPostbox` file copy/downscaling **outside** `deletedQueue.sync(flags: .barrier)`.
4. Verify `TLParser.swift` `deletedQueue` / `editQueue` / `peerNameQueue` lock ordering for any remaining deadlock or race risks.
5. Check `NSENotificationCache.xm` worst-case execution time against iOS's NSE wall-clock budget.
