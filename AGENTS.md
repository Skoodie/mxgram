# AGENTS.md — MxGram (Swiftgram iOS Tweak)

Compact engineering guide for AI agents (OpenCode / Codex) taking over audit, optimization, and development.

## Project Purpose
- **MxGram** (`Mx.dylib`) is an Objective-C / Objective-C++ / Swift Theos tweak for **Swiftgram** (and compatible Telegram iOS clients).
- Current branch: `test/mx70-delete-diag` (HEAD before this docs commit: `8c72606`).
- Latest published Feather test release: `v13.5.1-mx70-test37` (`13.5.1.77`, commit `8c72606`).
- Core features: Ghost Mode + Read on Reply + Keep Voice Unplayed, Anti-Delete (in-chat marker + journal + banner + optional photo previews), Anti-Edit (including A → B → A), Profile Change Log, Message Protection per account/chat, Background Notification Cache (NSE), Fake Location, Video-to-Voice, Download Boost, FilePickerFix, SideloadAppGroupFix, Ads/Content/Screenshot bypass, centralized Debug Logger & Compatibility Check.

## Upstream Swiftgram Compatibility
- **Upstream repository:** `https://github.com/Swiftgram/Telegram-iOS`
- **Target client:** Swiftgram `13.5.1 (374)`, Bundle ID `app.swiftgram.ios`
- **Compatible branch:** `release/13.5`
- **Pinned commit hash:** `25c6e3b6`
- **Telegram API Layer:** `236` (`Sources/tgapi/api_sources/Api0.swift`–`Api30.swift`)
- **Known test device:** iOS `27.3.1`, `arm64` (physical iPhone tests reported by user; automated runtime tests on iOS do not exist in this repo).

### Studying Upstream Swiftgram
Clone shallowly to verify hooks, Swift mangled class names, NotificationService behavior, or Postbox paths:
```bash
git clone --depth 1 --branch release/13.5 https://github.com/Swiftgram/Telegram-iOS.git /tmp/Swiftgram-iOS
git -C /tmp/Swiftgram-iOS checkout 25c6e3b6
```
Key upstream files to cross-check:
- `Telegram/NotificationService/Sources/NotificationService.swift` (MESSAGE_DELETED handling, empty notification delivery, NSE lifecycle)
- `submodules/MtProtoKit/` (`MTProto`, `MTRequest`, `MTRequestMessageService`)
- `submodules/TelegramUI/Sources/ChatControllerImpl.swift` (`_TtC10TelegramUI18ChatControllerImpl`)
- `submodules/Postbox/Sources/` (`PeerId`, `AccountRecordId`, `MediaBox` `postbox/media/telegram-cloud-photo-size-{dc}-{id}-{spec}`)
- `submodules/TelegramCore/` (message/update decoding, API Layer 236)

## Repository Layout
```text
Makefile                         # Theos arm64 build (target iphone:16.5:14.0, -Os/-Osize, ARC, ImageIO, z)
codemagic.yaml                   # macOS build-mx-dylib workflow (Xcode 16.4, Theos, ldid)
repo.json                        # Feather repo feed (updated on main branch ONLY for releases)
Mx.plist                         # Substrate filter plist
Mx.bundle/                       # Localization bundle (langs.json, en.lproj, ru.lproj)
generate_langs.py                # Localization helper
.github/workflows/               # build.yml, dylib.yml, ipa.yml (historically queued/failing; Codemagic is primary)
Sources/
  compat/roothide.h              # RootHide compatibility header
  tgapiC/                        # C/ObjC bridging module for Swift (include/Tweak.h, module.modulemap)
  tgapi/
    Constants.h                  # UserDefaults keys (kAntiRevoke, kSavePhotoPreviews, etc.)
    Headers.h                    # ObjC <-> Swift (TLParser) interface
    Hooks.xm                     # MTProto / MTRequest / UIView / NSNotificationCenter hooks
    FunctionHandler.m            # Outgoing RPC filtering (Ghost Mode, Read on Reply, voice, screenshots)
    GhostExceptions.{h,m}        # Account-scoped Ghost exceptions
    MxProtectionPolicy.{h,m}     # Global/account/chat protection rules
    MxSettingsHelpers.{h,m}      # Safe export/import allowlist, coordinate validation, fake-loc cache
    MxDefaultsMigration.m        # Legacy defaults migration
    TLParser.swift               # ~309 KB core: TL decoding, anti-delete, anti-edit, profile log, NSE import, Postbox photo lookup
    NSENotificationCache.xm      # NotificationService & UNUserNotificationCenter hooks
    LocationHook.xm              # CLLocationManager / MKCoreLocationProvider / DeviceLocationManager hooks
    VideoToVoice.xm              # Video-to-voice media picker hooks
    FilePickerFix.xm             # Document/iCloud picker & NSURL hooks
    SideloadAppGroupFix.xm       # NSFileManager / NSUserDefaults App Group redirection for sideloads
    Logger/Logger.{h,m}          # Centralized Debug Logger, privacy sanitizer, Test Recorder, rotation
    api_sources/                 # Generated TL API Layer 236 (Api0..Api30.swift, Buffer.swift, MxApiExtras.swift)
    UI/
      Mx.m                       # Main settings, unified journals (deleted/edited/profile), backup menu
      UIHooks.xm                 # TelegramUI / AsyncDisplayKit / Story hooks, chat shield, deleted pill, Island banner
      MxDesignSystem.{h,m}       # Shared UI styling, icons, avatars, mxJournalThumbnail (file: + base64)
      MxGhostPanel.inc           # Ghost Mode panel with expandable categories & icons
      MxJournalCard.inc          # Journal card cell (avatar, event badge, photo preview, edit diff)
      MxJournalStorage.inc       # Storage/retention UI per account
      MxMessageProtectionViewController.{h,m}  # Account/chat protection UI
      MxProfileTrackingViewController.{h,m}    # Profile tracking modes & user picker
      MxDebugLogViewController.{h,m}           # Debug log viewer, filters, search, Test Recorder, export
      MxPeerDetails.inc          # Peer ID / DC / estimated registration / profile history sheet
      MxDownloadBoost.m          # Dynamic hook on FetchingState init via objc_getClassList
      MxMenu.inc, Icons.h, EmbeddedLangs.h, LanguageSelector.m, LocationSelector.m, MxLocalization.m
tests/                           # 26 Python regression tests + 3 native ObjC test files (.m)
```

## Technologies
- **Objective-C / Objective-C++ (ARC)** + **Swift** (`-Osize`)
- **Theos + Logos** (`internal` generator) for hooks (`%hook`, `%ctor`, `MSHookMessageEx`/runtime lookup)
- **Frameworks:** `UIKit`, `Foundation`, `CoreServices`, `CoreLocation`, `UserNotifications`, `ImageIO`, `libz`
- **CI:** Codemagic (`mac_mini_m2`, Xcode 16.4, `build-mx-dylib`)

## Build & Test Commands
### Local unit tests (Windows/macOS/Linux, Python 3)
```bash
python -B -m unittest discover -s tests -p "test_*.py" -v
```
Last verified result at `8c72606`: `Ran 198 tests in 0.550s — OK (skipped=1)`.

### Single test file
```bash
python -B tests/test_journal_storage.py -v
python -B tests/test_mx58_batch_owner.py -v
```

### Native Objective-C tests (macOS only — not run on Windows)
- `tests/test_function_handler.m`
- `tests/test_logger_native.m`
- `tests/test_settings_and_location.m`

### Build `Mx.dylib` (macOS with Theos, matches `codemagic.yaml`)
```bash
export THEOS=/path/to/theos
make -j$(sysctl -n hw.ncpu) FINALPACKAGE=1 TARGET=iphone:clang:latest:14.0
# Output: .theos/obj/Mx.dylib -> copied to packages/Mx.dylib
```

## Development Rules
1. **Strict account isolation:** Never fall back to a global active account ID for background/NSE/multi-account events. Always key persistent caches by `(accountId, peer, msgId)`.
2. **Privacy by default:** Debug Logger and `MxSavePhotoPreviews` are OFF by default. Never log message texts, coordinates, or raw user identifiers in diagnostic reports. Never include message histories/snapshots/logs/saved coordinates in settings export.
3. **Logos & ObjC++ hygiene:** Keep C declarations in shared headers wrapped in `extern "C"`. Guard iOS 15+ APIs with `@available` (deployment target is `14.0`). Avoid unused static functions (`-Werror`/warnings). Remember ObjC `UIColor` uses `tertiarySystemFillColor` (not Swift's `tertiarySystemFill`).
4. **Release hygiene:** Never modify `main`, `repo.json`, tags, or publish IPA/Feather releases without explicit user instruction. Never commit `tests/__pycache__/`, tokens, or IPA binaries.
5. **Test before commit:** Always run `python -B -m unittest discover -s tests -p "test_*.py" -v` and `git diff --check`.
6. **Verify on macOS/Codemagic:** Python tests are mostly static/logic checks; they do **not** catch ObjC/Swift compiler errors. Confirm compilation via Theos/Codemagic before declaring a fix ready.

## Deeper Documentation
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — component map, hooks, data storage, threading
- [docs/PROJECT_STATUS.md](docs/PROJECT_STATUS.md) — feature matrix, known bugs, tested vs untested
- [docs/PERFORMANCE.md](docs/PERFORMANCE.md) — optimizations, hotspots, timers/observers, audit targets
- [docs/ROADMAP.md](docs/ROADMAP.md) — prioritized tasks, optimization plan, testing plan
