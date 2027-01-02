# MX84: compact sheets, manual updates and Island banners

Base: `9df07a8` (`origin/fix/mx82-ui-polish`). Branch: `feat/mx84-ui-banners-updates`.

The implementation is split into three commits. Record their final IDs in the
delivery report after the required checks and commits:

1. `8952a54`: Content-sized short sheets and retained, disabled dependent switches.
2. `dddbac8`: Manual update checker and explicit build metadata.
3. Shared Island renderer, event coordinator, startup/edit options, placement and
   deletion details.

## Implemented behavior

- Shield settings and compact selectors opt into a shared content-size sheet.
  iOS 16+ uses a custom detent capped by the system's maximum. iOS 15 uses
  medium/large detents with scrolling. iOS 14 keeps the compatible page sheet.
  Content, width, Dynamic Type and keyboard changes request fresh measurements.
  The main settings menu and long screens retain their normal presentation.
- “Hide all” disables individual button-visibility switches and the dependent
  button screenshot-protection switch. Disabled switches are gray and retain
  their saved values. Menu capture protection, recording visibility and the
  screenshot RPC preference remain independent.
- “Check for updates” starts a request only after an explicit action. The checker
  validates the fixed HTTPS feed, HTTP response, bounded response size, numeric
  version and expected bundle. It handles cancellation, repeat taps, errors and
  timeouts. Release and IPA links open only after a separate tap.
- The shared black capsule renderer supplies matching mirrored contour halves,
  glow, Dynamic Type sizing, swipe dismissal, VoiceOver actions and Reduce Motion.
  Startup, deletion and optional edit events use the coordinator's common
  identity, queue and lifetime rules. Event position can be top or bottom.
- Startup is enabled by default and edit banners are disabled by default.
  Neither startup rendering nor display-version metadata makes a network request.
  Event banners respect confirmed account ownership and silent-chat rules.
- Tapping a deleted message's trash marker opens details for that exact
  `(accountId, peerId, messageId)`. The 14-point symbol has a 44-point accessible
  control target. Reused node identity and account generation are checked again
  before opening. Missing exact journal records remain unknown; a newer record
  from the same chat is never substituted. The top chat-count pill still opens
  that chat's journal directly.

## Version metadata contract

`MX_TWEAK_VERSION` is the human-readable tweak version. `MX_BUILD_COMMIT` is the
source commit. `MX_RELEASE_VERSION` must be supplied explicitly by a future IPA
packaging invocation using that package's actual numeric feed version, for
example `13.5.1.123`. A raw dylib or older installation with no such metadata has
an unknown installed release version. Its host Swiftgram version and the tweak's
display version are not substituted for the package version.

For an unknown installed release version, the checker can report the available
feed version but cannot truthfully claim that the installation is current or
outdated. This change does not modify the feed, release tags or publishing
workflow to manufacture that metadata.

## Edit event provenance limitation

The unchanged parser emits `MxMessageEditedRealtime` with message IDs after
persisting a newly discovered version. It does not include an account, peer or
live-update/history-response provenance. The bridge obtains ownership from
explicit account-scoped journal rows, baselines existing rows and suppresses
duplicates. It can identify a newly persisted edit since the baseline; it cannot
guarantee that the server delivered it as a live update rather than a newly
discovered historical response. Establishing that distinction requires a parser
contract change outside this branch's permitted files. It also cannot synthesize
a missing original text or a precise server-side deletion time.

## Automated validation

Run from this branch's isolated worktree before each commit:

```text
python -B -m unittest discover -s tests -p "test_*.py" -v
git diff --check
```

Validation of the exact first commit: **428 tests, OK (skipped=2)**. Validation
of the exact second commit: **442 tests, OK (skipped=3)**. Final integrated
validation: **478 tests, OK (skipped=3)**, and `git diff --check` passes. The
skips require Swift, macOS Foundation/clang++, and a C compiler respectively.
The final delivery report records the final banner commit ID. Python
source/logic checks validate specific contracts; they do not compile Objective-C,
Swift or Logos and do not render UIKit. Native macOS-only checks are skipped on
Windows. No macOS/Theos compilation or physical-device runtime test is claimed
by this document. External CI was not launched; that action was not authorized.

Before marking a device build ready, compile the exact final commit with the
repository's supported macOS/Theos toolchain. Preserve the iOS 14 deployment
target and arm64 architecture. Supply the actual package release version only
when producing a package that has that version.

## iPhone and iPad acceptance matrix

| Area | Cases | Expected result |
| --- | --- | --- |
| Short sheets | Shield with 3/4 rows; banner style/duration; language list | iOS 16+ fits actual content, final action visible, no blank lower field; iOS 15 medium/large fallback scrolls; iOS 14 presents normally |
| Layout | Largest accessibility text, portrait/landscape, safe-area cutout, iPad popover | Text stays readable, controls reachable, detents remeasure without oscillation, popover remains anchored |
| Settings retention | Change individual values; Hide all ON/OFF; scroll/reuse rows; repeat through search | Dependent switches gray/disabled under master, original ON/OFF values return, unrelated rows retain normal colors |
| Screenshot controls | Button protection before/after Hide all; menu protection; recording visibility | Only actual button dependency disables; saved values survive; independent preferences still work |
| Update startup | Launch app, open menu, search settings without choosing update action | No update-feed request |
| Version results | Numeric `.9`/`.10`, equal, older feed, unknown package metadata, invalid components/suffix | Numeric ordering, no downgrade offer, explicit unknown status, malformed versions rejected |
| Update failures | Offline, short timeout, non-2xx HTTP, oversized/malformed JSON, empty apps, wrong bundle, missing notes/URL | Responsive localized result, retry available, no accidental download or unvalidated link |
| Update lifetime | Rapid repeat tap; close before completion; retry then late old callback | One in-flight check; closed/stale UI is not updated |
| Startup banner | Fresh process, repeated foreground/chat opens, safe mode, setting OFF | One startup at most, no restart on foreground; safe mode/OFF suppresses it; draw about 1.05 s and disappearance by 2.5 s |
| Event duration | Delete/edit at each offered duration and “Until dismissed” | Contour/glow/removal share deadline; manual mode draws once then holds; no second timeout after replacement |
| Event interaction | Swipe, tap to journal, VoiceOver dismiss/escape, Reduce Motion | All supported dismiss/navigation actions work; static mirrored outline under Reduce Motion; outside touches reach the app |
| Delete batching | New unique ID; repeated duplicate; another chat; delete/edit competition; event during startup/fade | Unique same-chat events restart lifetime together; duplicates do not prolong it; account/chat/kind identities remain separate; bounded queue advances |
| Photo preview | Existing photo, no preview, photo followed by text, later photo, disable previews mid-read/display | Right-hand preview is 48×48 when available; latest available batch photo wins; stale/OFF callbacks do not restore a cleared image |
| Placement | Top/bottom with keyboard already open, keyboard appear/hide, rotation, floating iPad keyboard | Safe area and keyboard respected; selected placement stays within the application |
| Ownership/lifecycle | Account A/B/A; chat silent ON/OFF; protection/setting OFF while displayed; background; scene change | Stale content, queue, animations and callbacks are cancelled or rejected; no cross-account content |
| Deletion details | Different deleted messages in one chat; same IDs in other chats/accounts; marker reuse; known detection timestamp/source; missing exact record; copy; journal; account A/B/A | Exact account/peer/message metadata only; 44-point marker target; unknown remains unknown; copy/navigation validate identity; stale card closes; top count pill still opens journal directly |

Observe actual banner deadlines on a physical device; host timing tests do not
prove Core Animation frame timing. Check light and dark client themes for every
new screen, and both Russian and English strings.
