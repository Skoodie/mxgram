# MX82 UI polish

Base: `bbc9310` (test44). Branch: `fix/mx82-ui-polish`.
Target: Swiftgram 13.5.1 (374), upstream `25c6e3b6`; iOS deployment target 14.

## Changes

1. Chat shield: weak reference to the real AvatarNode inside ChatAvatarNavigationNode; live bounds conversion on repeated node/controller layouts. Both sizes share the avatar center. Left position mirrors its safe-area inset; pinned panels, gallery order and 44-point hit areas are preserved.
2. Buttons outside menu: dedicated InsetGrouped settings screen with five visibility switches and size/side checkmark choices. Hide all overrides display without rewriting individual choices. Existing schema/reset keys are unchanged. Main-thread defaults observers refresh mounted chat controls and weakly tracked profile headers.
3. Message journal: clear cell/selection/targeted-preview backgrounds, rounded card previews, stable card highlight color and in-place edit expansion. Message mapping retains exact authorId/fromId. Positive authors open their profile; unknown group/channel authors never fall back to the chat as a profile. Separate chat action says Open group/channel.
4. Message Protection: real own-account and chat avatars, large local Postbox resources preferred across scoped roots, 128-pixel ImageIO decode, initials fallback, descriptive account/chat source labels and consistent grouped backgrounds.
5. Profile Tracking: Add User and selected-user rows use the configured account's real avatars with initials fallback and source explanations.
6. Ghost Exceptions: real scoped avatars with initials fallback, a direct home-menu entry and an explicit Ghost-panel label.
7. Profiles journal: Open chat and Open profile also work without a username using the positive peer ID. Each action retains canUseJournalMenuForAccount; deferred URL navigation rechecks the account and account-state generation.
8. Home and nested Mx settings use the shared dynamic page background; the home table is InsetGrouped without doubled horizontal card margins.

All new labels are in RU/EN bundle and embedded translations. No new logs, requests, media downloads, deletion behavior or account-owner inference were added.

## Evidence and limitations

- Upstream ChatAvatarNavigationNode uses a 44-point container with a centered 38-point AvatarNode. Geometry reads the current image view bounds rather than storing its frame.
- `submodules/TelegramUI/Sources/OpenUrl.swift` at `25c6e3b6` handles `tg://user?id=` by loading the CloudUser peer in the current account and opening peer info. A missing local author can therefore leave navigation unavailable; it never opens the group as that author.
- Avatar lookups use explicit account/peer keys and the existing confirmed record mapping for Postbox roots. Missing/small resources are not permanently cached. An absent file/metadata produces initials; no network fetch is introduced. Reopening/reloading a list retries the lookup.
- Host checks: `python -B -m unittest discover -s tests -p "test_*.py"` — 403 tests, OK (1 skipped). `git diff --check` — clean. Existing geometry tests now assert live-center frame expressions and retain safe-area, touch-target, pinned-panel, gap and gallery-order checks.
- Initial native run `53202558846` compiled Swift/Logos and found an Objective-C type error in preview validation (`id<NSCopying>` has no declared `isKindOfClass:`). Concurrent remote commit `f2a3366` supplies the local `id` fix before runtime class checking; the follow-up preserves it and adds a regression. Real avatar rows explicitly set their circular clipping and icon slot width. The artifact-only `dylib.yml` workflow is rerun on the final head; it does not publish a release/feed/IPA. Python checks cannot establish UIKit appearance.

## iPhone checks after building Mx.dylib

- On Swiftgram 13.5.1 (374), test normal/compact and right/left positions in portrait/landscape, after reopening chats, avatar appearance and pinned-panel changes. Confirm shield center and gallery layer order.
- Toggle all five visibility settings, size and side; return to an already mounted chat/profile. Verify immediate updates and Hide all priority, then settings reset/export/import.
- In both themes tap edited cards repeatedly, expand/collapse originals, long-press and dismiss previews. Confirm no flash, clipping or scroll jump.
- In groups/channels test a known positive author and an unknown/anonymous author; verify author profile versus the separately labeled group/channel action. Test Profiles journal chat/profile actions without usernames.
- With two accounts sharing the same peer IDs, check avatars and labels in account chooser, Add Chat, Add User and Ghost Exceptions. Switch accounts while pickers/context menus are open; stale actions must not navigate or mutate another account.
- Test a missing avatar, then let Swiftgram download it and reopen the list; confirm initials become a sharp photo. Check RU/EN, large text, and matching main/nested/Message Protection backgrounds.

Protected branches, repo.json, releases and Feather are outside this change.
