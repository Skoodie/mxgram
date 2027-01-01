# MX79 audit fixes

Base: `test/mx78-combined` at `fbb8edc`; implementation branch: `fix/mx79-audit`.
This is a targeted repair of `AUDIT_MX78_REPORT.md`, not a new audit.

| Group | IDs | Changes |
| --- | --- | --- |
| 1 | MX-02, MX-03, MX-08, MX-09, MX-11, MX-12 | Independent button visibility; retryable avatar misses and file/epoch validation; basic-chat noforwards bit 25 only; overlay settings export/reset; controls below in-context galleries; node-derived panel container metadata. |
| 2 | MX-05, MX-07, MX-10, MX-13 | Transport-owned message/name/version storage; reference-aware photo cleanup with epoch/toggle checks; successful persistence checkpoint before NSE inbox acknowledgement; account-scoped Ghost exceptions. |
| 3 | MX-01, MX-04, MX-06 | FilePickerFix safe-mode guard and accurate prompt; preserve privatepost and disable unsupported exact jumps; shared Anti-Revoke/Anti-AutoDelete NSE marker gate. |

## Explicit limits

- **MX-01:** safe mode skips main-app feature hooks and FilePickerFix for one launch. SideloadAppGroupFix deliberately remains enabled for sideload/Feather App Group compatibility. The separate NSE process is not disabled by the main-app latch. This is not a promise of a process with no hooks.
- **MX-04:** channels/supergroups retain `tg://privatepost?channel=...&post=...`. An already visible message can still be highlighted. For other messages in personal chats/basic groups the exact-jump action explains the limitation and is disabled; the existing chat-only action remains. No `openmessage` URL claims to support `message_id`.
- **MX-06:** the NSE gate now accepts Anti-Revoke **or** Anti-AutoDelete, but the wrapper can run after upstream has already deleted from Postbox. Reliable closed-app in-chat retention requires a **Swiftgram patch before the deletion transaction**, with explicit account ownership. No private Swift NotificationService hook was added. Empty notifications alone are not deletion evidence.
- **MX-13 migration:** the old global Ghost exception list has no provable account owner and remains inactive. Re-add exceptions explicitly for each account. Reset removes both old and account-scoped storage.

## Validation boundaries

Python source contracts and host-side models cover the repaired IDs, including failed-write/retry and late-copy scenarios. They do not execute Swift/Logos or reproduce iOS queue scheduling. The native Objective-C FunctionHandler fixture also exercises account-scoped exceptions, but requires a separate native run.

Before release, compile `Mx.dylib` with the supported macOS/Theos toolchain (arm64, deployment iOS 14) and run native fixtures. No iOS build or physical iPhone test was performed in the Windows workspace.

On a physical iPhone verify:

1. Background B responses and deletions while A is visible, overlapping peer/message IDs, unknown/retired contexts, account switch/logout, scoped Ghost typing/read exceptions.
2. NSE import with process termination before/after checkpoint, disk-write failure and retry after restart; AntiAutoDelete-only mode and cold app deletion limitations.
3. Photo retention/cap/manual clear/logout/reset/import-off, shared references across accounts and in-flight copies during toggle/clear.
4. Avatar miss then download, removed files and mapping/account changes; all four overlay reset/export toggles.
5. Both profile hide toggles; visible title-panel children, rotation, capture protection, current-context video gallery and repeated journal refresh.
6. Three-launch safe-mode sequence with working sideload App Group; privatepost channel jumps and honest non-channel navigation.

No changes to main, repo.json, release publishing or Feather deployment are part of this work.
