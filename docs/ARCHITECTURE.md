# Architecture — MxGram

## High-Level Data Flow
```text
Incoming MTProto response (Hooks.xm: MTProto / MTRequest)
  -> TLParser.swift (parse API Layer 236 payload)
       -> harvest peer names & stripped avatars (peerNameQueue)
       -> cache snapshots / group authors / pending photo refs (deletedQueue)
       -> record edits / A->B->A versions (editQueue)
       -> neutralize deletions or enqueue pending deletion (pendingDeletionQueue)
       -> record profile changes (profileLogQueue)
       -> emit NSNotificationCenter events (MxDeletedLogUpdated, MxAccountDidChange, MxShowDeleteBanner, ...)
  -> UIHooks.xm (ChatControllerImpl, ASDisplayNode, Story views)
       -> deleted pill, chat shield, Island delete banner, peer details button
  -> Mx.m / MxJournalCard.inc / MxDesignSystem.m
       -> unified journals (deleted / edited / profile), settings screens

Outgoing MTProto request (Hooks.xm: MTRequest setPayload / MTRequestMessageService addRequest)
  -> FunctionHandler.m (Ghost Mode, Read on Reply maxId snapshot, Keep Voice Unplayed, anti-screenshot)
  -> GhostExceptions.m (per-account exceptions)

NotificationServiceExtension (NSENotificationCache.xm)
  -> caches notification text + account record context into App Group container
  -> TLParser.swift importBackgroundNotificationCache() reconciles on foreground/account mapping
```

## Core Modules
| File | Key Classes / Functions | Responsibility |
| --- | --- | --- |
| `Sources/tgapi/Hooks.xm` | `%hook MTRequest`, `%hook MTProto`, `%hook UIView`, `%hook NSNotificationCenter` | Intercepts outgoing/incoming MTProto traffic, feeds `FunctionHandler` and `TLParser`, handles anti-screenshot view hooks. |
| `Sources/tgapi/FunctionHandler.m` | `handleMessageReadReceipt`, Ghost RPC filters | Filters read receipts, typing/upload/record/sticker/game actions, Read on Reply, voice played receipts. |
| `Sources/tgapi/GhostExceptions.{h,m}` | Per-account exception store | Allows typing/read activity for excluded peers without leaking across accounts. |
| `Sources/tgapi/MxProtectionPolicy.{h,m}` | `MxProtectionShouldProtectDelete/Edit/CacheMessage` | Global, per-account, and per-chat rules for Anti-Delete and Anti-Edit. |
| `Sources/tgapi/MxSettingsHelpers.{h,m}` | Export/import allowlist, coordinate validation, `mxRefreshFakeLocationCache` | Prevents sensitive keys (histories, logs, coordinates) from leaking in backups; prevents partial fake-location activation. |
| `Sources/tgapi/TLParser.swift` | `TLParser` (`@objc(TLParser)`) | Central TL parser, snapshot store, deletion neutralization & pending queue, edit history, profile change log, NSE import, Postbox photo lookup, avatar cache. |
| `Sources/tgapi/NSENotificationCache.xm` | `%hook NotificationService`, `%hook UNUserNotificationCenter` | Caches notification payloads inside NSE before calling completion handler; respects privacy settings and `serviceExtensionTimeWillExpire`. |
| `Sources/tgapi/UI/UIHooks.xm` | TelegramUI / AsyncDisplayKit hooks | Chat deleted pill, protection shield, in-app Dynamic Island delete banner, peer details entry, story view hooks. |
| `Sources/tgapi/UI/Mx.m` | Settings & Journal controllers | Main settings UI, unified journal tabs, backup/restore UI, photo preview viewer modal. |
| `Sources/tgapi/UI/MxDesignSystem.{h,m}` | `MXSettingsStyle`, `MXSettingsRowCell`, `MXSettingsApplyBar`, `mxJournalThumbnail`, `mxJournalAvatar` | Shared mx61+ design system, icon rendering, image decoding/caching (`file:` and base64). |
| `Sources/tgapi/UI/MxJournalCard.inc` | `MXJournalCard` | Journal table cell with avatar, event badge, optional `108 pt` photo preview, expandable edit diff. |
| `Sources/tgapi/UI/MxMessageProtectionViewController.{h,m}` | Account/chat protection VC | Categorized peer picker (`Private`/`Groups`/`Channels`), per-account/chat toggles, rule preview. |
| `Sources/tgapi/UI/MxProfileTrackingViewController.{h,m}` | Profile tracking VC | Modes: All / Contacts / Selected / Off, searchable user picker. |
| `Sources/tgapi/UI/MxDebugLogViewController.{h,m}` | Debug log VC | Level/category filters, search, Test Recorder (`Start`/`Stop & Export`), report export. |
| `Sources/tgapi/UI/MxDownloadBoost.m` | Dynamic `objc_getClassList` hook | Hooks `FetchingState` init to boost download parameters. |
| `Sources/tgapi/Logger/Logger.{h,m}` | `MxDebugLogEvent`, sanitizer, rotation | Off-by-default ring/disk logger (`5 MB` cap), privacy redaction, Test Recorder sessions, compatibility stats. |
| `Sources/tgapi/LocationHook.xm` | `DeviceLocationManager`, `MKCoreLocationProvider`, `CLLocationManager` | Fake location spoofing with `NSTimer` (20s) pushing coordinates to delegate. |
| `Sources/tgapi/VideoToVoice.xm` | `TGMediaPickerGalleryInterfaceView`, `TGMediaAssetsController` | Video-to-voice conversion entry points. |
| `Sources/tgapi/FilePickerFix.xm` | `LegacyMediaPickerDocumentViewController`, `LegacyMediaPickerUIICloudFileController`, `NSURL` | Fixes sideloaded document/iCloud file picking. |
| `Sources/tgapi/SideloadAppGroupFix.xm` | `NSFileManager`, `NSUserDefaults` | Redirects App Group container access when sideloaded/re-signed. |

## Logos Hooks Inventory
Verified via grep across `Sources/`:
- `Hooks.xm`: `MTRequest` (with `@property fakeData`), `UIView`, `NSNotificationCenter`, `MTProto`, `%ctor`
- `UIHooks.xm`: `_TtC10TelegramUI30ChatPresentationInterfaceState`, `_TtC30ChatPresentationInterfaceState30ChatPresentationInterfaceState`, `TGLocalization`, `ASDisplayNode` (two `%hook` blocks: lines 529 and 2945), `_TtC10TelegramUI18ChatControllerImpl`, `_TtC10TelegramUI22TelegramRootController`, `ASControlNode`, `INPreferences`, `UIScrollView`, `_TtCC22StoryPeerListComponent22StoryPeerListComponent4View`, `_TtCC20StoryContainerScreen30StoryItemSetContainerComponent4View`
- `NSENotificationCache.xm`: `NotificationService`, `UNUserNotificationCenter`, `%ctor`
- `LocationHook.xm`: `DeviceLocationManager`, `MKCoreLocationProvider`, `CLLocationManager`
- `VideoToVoice.xm`: `TGMediaPickerGalleryInterfaceView`, `TGMediaAssetsController`, `%ctor`
- `FilePickerFix.xm`: `LegacyMediaPickerDocumentViewController`, `LegacyMediaPickerUIICloudFileController`, `NSURL`
- `SideloadAppGroupFix.xm`: `NSFileManager`, `NSUserDefaults`, `%ctor`
- **Dynamic runtime hooks (no `%hook`):** `MxDownloadBoost.m` (`objc_getClassList` -> `FetchingState` `init` via `method_getImplementation`), `FilePickerFix.xm` (also scans `objc_getClassList`).

Upstream class names to re-verify on any Swiftgram update: all `_TtC*` / `_TtCC*` Swift mangled names in `UIHooks.xm`, `NotificationService`, `MTRequest`, `MTProto`, `DeviceLocationManager.DeviceLocationManager`.

## Data Storage & Caching
Base tweak data directory: `<Application Support>/mx_data/` (`TLParser.swift:mxDataDir`, `MxDesignSystem.m:mxPhotoPreviewsDir`).
- `deleted_log.json` — deleted message journal (capped at 200 entries; strips `photoPreview` when `MxSavePhotoPreviews` is OFF).
- `edited_log.json` — edit history journal.
- `msg_snapshots_v2.json` & `msg_snapshots.json` — message text/media label snapshots for Anti-Delete.
- `msg_authors.json` — cached sender references for group messages.
- `peer_names.json` & `peer_avatars.json` — cached peer metadata & `strippedThumb` avatars (capped at 500).
- `pending_photo_refs.json` — lightweight `{id, dc, sizes}` refs for deleted photo lookup (added in `8c72606`, capped at 300, persisted only when `MxSavePhotoPreviews` is ON).
- `photo_previews/<accountId>_<peer>_<msgId>_<photoId>.jpg` — copied Postbox image files referenced by `"file:<name>"` in `deleted_log.json` (added in `8c72606`; removed on `clearPhotoPreviews()` or account removal).
- `NSE` App Group cache (`pending_cache.json`) — written by `NotificationService` and imported by `TLParser.importBackgroundNotificationCache()`.
- **Postbox read-only lookup (`TLParser.swift:postboxMediaDirs`):** reads `telegram-data/account-<recordId>/postbox/media/telegram-cloud-photo-size-<dcId>-<photoId>-<spec>` (and `media/cache/`) using only the `recordId` mapped to the target `accountId` via `_accountRecordToUserId`.
- **In-memory caches:** `pendingPhotoPreviews` (capped at 200), `NSCache` in `mxJournalThumbnail` (`countLimit = 96`, `totalCostLimit = 12 MB`, `maxPixelSize = 512`, base64 limit `131072` chars).

## Concurrency Model
`TLParser.swift` uses 9 named `DispatchQueue`s:
1. `com.mx.deletedIds` (`deletedQueue`, **concurrent**; uses `.sync` and `.sync(flags: .barrier)` / `.async(flags: .barrier)`)
2. `com.mx.pendingDeletions` (`pendingDeletionQueue`, serial)
3. `com.mx.accountMap` (`accountMapQueue`, serial)
4. `com.mx.nse.import` (`nseImportQueue`, serial, `qos: .utility`)
5. `com.mx.editHistory` (`editQueue`, **concurrent**)
6. `com.mx.diagSignatures` (`signatureQueue`, serial)
7. `com.mx.peerNames` (`peerNameQueue`, **concurrent**)
8. `com.mx.profileLog` (`profileLogQueue`, serial)
9. `com.mx.voiceUploads` (`voiceQueue`, **concurrent**)

All UI updates and `NotificationCenter` UI refreshes are dispatched to `DispatchQueue.main` / `NSOperationQueue.mainQueue`.
Note: avoid nested `deletedQueue.sync` inside `deletedQueue` blocks (previous deadlock class fixed in `mx54` by moving `flushPendingDeletions` orchestration off `deletedQueue`).
