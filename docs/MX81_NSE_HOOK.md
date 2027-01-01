# MX-81: verified Swift ABI evidence and fail-closed boundary

Scope: supplied Swiftgram 13.5.1 (374) IPA and upstream `25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f`.
Reviewed: initial exports/bindings and callsites; follow-up owner path, exported text/path getters, String bridge and synthetic Clang arm64 lowering.
Not validated: live interception, integrated Apple Clang/ARC replacement, complete Array/ownership handling and runtime Transaction-to-account binding. Follow-up source pairing and compiler evidence appear below.
Completeness: partial; sufficient to reject installing an unverified hook, not evidence of intrinsic impossibility.
Inventory complete: yes for this evidence slice.

## Inputs and method

User-provided IPA: `C:\Users\canye\Downloads\v\mx53-3222258\Swiftgram-13.5.1-Mx-test13.ipa`.
Only ZIP extraction and static Mach-O inspection were performed; no IPA code was executed, no decryption or protection bypass was used.
`LC_ENCRYPTION_INFO_64.cryptid == 0` in all three images below. Existing injected dylibs in this IPA mean its executable hash is evidence for this supplied artifact, not a hash claim about every build with the same version.

IPA Info.plist confirms:

- Host: `app.swiftgram.ios`, `13.5.1`, `374`, executable `Swiftgram`.
- Extension: `app.swiftgram.ios.NotificationService`, `13.5.1`, `374`, executable `NotificationServiceExtensionv1`.
- Extension path: `Payload/Swiftgram.app/PlugIns/NotificationServiceExtensionv1.appex`.

Initial tools: Python `zipfile`, `plistlib`, LIEF and scratch Capstone 5.0.9. The follow-up also cross-compiles a synthetic fixture using Zig 0.14.1 / Clang 19.1.7. No Apple SDK, Swift compiler, native Theos build or iPhone runtime validation is available.

| Image relative to Payload/Swiftgram.app | arm64 LC_UUID | SHA-256 |
| --- | --- | --- |
| `PlugIns/NotificationServiceExtensionv1.appex/NotificationServiceExtensionv1` | `B764C7FE-9E49-376F-9EB8-F2AE364ADBEE` | `f01d848eb827a4b059c7e3f735a12b178b7105fe540e0f7559e81918648cd0f0` |
| `Frameworks/TelegramCoreFramework.framework/TelegramCoreFramework` | `042ABC7F-D18B-3642-93B3-708615E619A9` | `070f09596133b826fa7901f25d6e92256d784c86b93af363baad9e7d661af4ff` |
| `Frameworks/PostboxFramework.framework/PostboxFramework` | `59A2FA8C-A84F-3DF0-B6F6-A574BA9B67A0` | `e2c6676be4bf77305835312b0d035081eef377c38fa195162114a0eb55014905` |

## Exact symbols and source signatures

Delete Mach-O symbol (leading underscore is Mach-O decoration):

```text
_$s12TelegramCore24_internal_deleteMessages11transaction8mediaBox3ids0D5Media37manualAddMessageThreadStatsDifferencey7Postbox11TransactionC_AH0jH0CSayAH0M2IdVGSbyAH0mN3KeyV_S2itcSgtF
```

The name passed to Darwin `dlsym` starts with `$s`, without the initial Mach-O `_`.

[DeleteMessages.swift:42](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/TelegramCore/Sources/TelegramEngine/Messages/DeleteMessages.swift#L42):

```swift
public func _internal_deleteMessages(
    transaction: Transaction,
    mediaBox: MediaBox,
    ids: [MessageId],
    deleteMedia: Bool = true,
    manualAddMessageThreadStatsDifference: ((MessageThreadKey, Int, Int) -> Void)? = nil
)
```

Read Mach-O symbol:

```text
_$s7Postbox11TransactionC10getMessageyAA0D0CSgAA0D2IdVF
```

[Postbox.swift:934](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/Postbox/Sources/Postbox.swift#L934):

```swift
public func getMessage(_ id: MessageId) -> Message?
```

This is a `Transaction` instance method. The declarations are Swift-native; they are not C/Objective-C entrypoints.

## Actual export owners and bindings

`LC_DYLD_EXPORTS_TRIE` confirms REGULAR exports (flags 0):

- Delete: `TelegramCoreFramework`, image-relative code address `0x6daa6c`.
- Read: `PostboxFramework`, image-relative code address `0x193de8`.

The NSE executable imports both via chained bindings:

- Read GOT slot VA `0x100051d10` -> `@rpath/PostboxFramework.framework/PostboxFramework`.
- Delete GOT slot VA `0x1000520e8` -> `@rpath/TelegramCoreFramework.framework/TelegramCoreFramework`.
- TelegramCore additionally imports read via slot `0xfb9bd8` -> PostboxFramework.

The selected LIEF `symbols`/nlist entries have value zero and `UNDEFINED` even for exports whose symbols originate from `DYLD_EXPORT`. They alone do not describe the exports. The export trie and binding tables establish these owners; no re-export to TelegramUI or the main executable was found for either selected function.

All addresses here are evidence for this artifact only, never proposed hook offsets.

## Direct code paths: read BL, delete tail branches

[NotificationService.swift:2553](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/Telegram/NotificationService/Sources/NotificationService.swift#L2553) handles `.deleteMessage(ids)` with `stateManager.postbox.transaction`, calls delete at line 2557, and generates empty notification content after completion. This confirms source ordering before content delivery.

The supplied executable has direct machine branches, rather than only string/symbol references:

```asm
; NSE transaction closure thunk; x0 is transaction, x20 is closure context
0x100041538: ldp x1, x2, [x20, #0x10] ; captured mediaBox and ids
0x10004153c: b   #0x100034f28
0x100034f28: mov w3, #1             ; deleteMedia true
0x100034f2c: mov x4, #0             ; optional callback function nil
0x100034f30: mov x5, #0             ; optional callback context nil
0x100034f34: b   #0x100046c7c       ; delete import stub (tail branch)
; stub uses GOT slot 0x1000520e8
```

The executable also contains a direct read call:

```asm
0x100031ebc: mov x0, x25
0x100031ec0: mov x1, x21
0x100031ec4: mov x2, x20
0x100031ec8: mov x20, x24           ; Transaction self
0x100031ecc: bl  #0x10004709c       ; read import stub -> GOT 0x100051d10
0x100031ed0: mov x21, x0
0x100031ed4: cbz x0, #0x100031fb4   ; nil optional Message
```

These are static callsites, not proof that a particular push exercised them on a phone.

## Lowered registers and ARC evidence

The delete entry body saves:

```asm
0x6daa80: mov x22, x5
0x6daa84: mov x23, x4
0x6daa88: mov x21, x2
0x6daa8c: mov x25, x1
0x6daa90: mov x19, x0
0x6daaa0: tbz w3, #0, #0x6daaf8
```

| Entry | Observed register contract |
| --- | --- |
| Delete free function | `x0` Transaction reference, `x1` MediaBox reference, `x2` Swift Array storage value, `w3` Bool, `x4` optional Swift thick-closure function, `x5` closure context |
| Delete `x20` | No self argument for this free function; body sets it for subsequent Swift method/closure calls. The caller closure uses x20 as its capture context before tail-calling delete. |
| Delete `x6`, `x7` | No formal arguments demonstrated. Entry uses `x6` temporarily to save LR around an outlined prologue. Do not infer additional arguments from registers containing values. |
| Read method | `x20` Transaction self; MessageId aggregate is passed across `x0`, `x1`, `x2`; optional Message reference returned in `x0`, zero for nil |

[Message.swift:3](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/Postbox/Sources/Message.swift#L3) defines MessageId as PeerId + Int32 namespace + Int32 id; [Peer.swift:112](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/Postbox/Sources/Peer.swift#L112) defines PeerId as Namespace + Id, not a single in-memory Int64.
The inspected delete loop has 24-byte array element stride and loads consistent with `w0 = peer namespace`, `x1 = peer id`, `x2 = message namespace in low 32 bits / message id in high 32 bits` for calls to read.
This differs from the serialized PeerId/MessageId format and is not a license to treat arbitrary Swift values as C structures.

Delete calls the same read function through:

```asm
0x6ddb4c: mov x20, x19              ; Transaction self
0x6ddb50: b   #0xc44694             ; read import stub -> slot 0xfb9bd8
```

Read results are used and released in the delete body. For example the helpers at `0x6dda38` and `0x6dda7c` pass Message references from x20/x26 into stub `0xc47c58`, which resolves to `_swift_release` through GOT `0xfbcd00`. This is evidence of an owned result at those callers.
The collection paths use `_swift_bridgeObjectRetain` (stub `0xc479d0`) and `_swift_bridgeObjectRelease` (stub `0xc479b8`), rather than Objective-C retain/release assumptions. The NSE read caller additionally calls `_swift_retain` on the result before storing/using it.

No hidden generic metadata or witness argument was observed at these selected non-generic entrypoints. Generic witness tables, inlining or a missing symbol are therefore not established blockers for this exact IPA. The read implementation is a thunk into shared outlined code, so a source declaration and this partial disassembly alone do not certify a replacement's full ownership/calling convention.

## Why production interception remains disabled

1. An integrated Swift-compatible replacement/trampoline has not been built or exercised against the pinned image. The follow-up synthetic compiler fixture proves the scalar calling-convention form only. An ordinary C function pointer declaration is insufficient for Transaction.getMessage because its self arrives in `x20`, and a Swift thick closure is not an Objective-C block.
2. Bounded Swift Array enumeration and native ownership transfers remain unvalidated. The follow-up below narrows the earlier Message/String-layout concern: exported getters plus the standard String bridge avoid raw Message field access and String content decoding. No guessed offsets should be installed.
3. Delete receives no AccountRecordId or userId. [NotificationService.swift:962](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/Telegram/NotificationService/Sources/NotificationService.swift#L962) resolves a record by matching the push notification key, then passes that record to standaloneStateManager at line 1012. The delete closure captures mediaBox and ids, not that record. The follow-up establishes the selected NSE source pairing and exact directory-to-record conversion, but no runtime-validated generic Transaction/MediaBox -> record bridge. Existing record->user mapping cannot create that missing runtime proof.
4. No real iPhone tests established runtime hit coverage, expiry interaction, sync/pts behavior or safe database retention.

Therefore the defensible implementation is a bounded, image-scoped, presence-only diagnostic probe that always reports disabled. It must never invoke or cast the function addresses, read Postbox, install hooks, infer an owner, write deletion events or ACK imports. A no-op probe does not fulfill pre-deletion journaling, and that limitation must be explicit.

This is a verification gap and a reason to stop short of a hook; it is not a claim that safe interception is impossible. A source-level change at NotificationService.swift:2557 has exact record context available in its lexical scope and could take a snapshot through a typed Transaction before deletion, but requires a separately built and validated upstream integration.

## Follow-up from c1bac58: account path and synchronous ABI

This continuation reuses the original delete/read symbol evidence above. No new branch or production interception was added. The results distinguish the selected NSE source path, compiler lowering, and a live injected bridge.

| Question | Result |
| --- | --- |
| Which account owns the inspected NSE deletion transaction? | The source uses the same selected record's `stateManager.postbox` for Transaction and MediaBox; actual binary path construction agrees |
| How does its media directory encode the record? | Exact unsigned decimal `UInt64(bitPattern: recordId)`; reverse with `Int64(bitPattern:)` before signed mapping lookup |
| Can Message text/path be read without guessed fields or String decoding? | Exported getters and the existing Swift String-to-NSString bridge provide that narrower interface |
| Can the observed registers be expressed without assembly/new Swift closures? | Yes, synthetic Clang `swiftcall`/`swift_context` cross-compilation proves this machine-call form |
| Is a fully safe injected Transaction/account/ARC/trampoline integration established? | **No.** Missing checks below keep production `abi_owner_unverified`; no new deletion/text is captured |

### Exact selected-record and directory chain

All upstream links below use `25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f`:

1. [NotificationService.swift:70](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/Telegram/NotificationService/Sources/NotificationService.swift#L70) appends `/telegram-data` to the actual App Group container. At lines 973-981 the notification-key match selects a record; lines 1009-1015 pass its exact ID to `standaloneStateManager`. The displayed/last account is not the owner input.
2. [Account.swift:1864](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/TelegramCore/Sources/Account/Account.swift#L1864) forms `rootPath/accountRecordIdPathName(id)` and opens its `/postbox` with `useCopy: false`. [Account.swift:301](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/TelegramCore/Sources/Account/Account.swift#L301) spells the component as `account-\(UInt64(bitPattern: id.int64))`. AccountRecordId itself stores signed Int64.
3. [Postbox.swift:5620](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/Postbox/Sources/Postbox.swift#L5620) creates `MediaBox(basePath: basePath + "/media")`. [MediaBox.swift:143](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/Postbox/Sources/MediaBox.swift#L143) exposes `public let basePath: String`.
4. At the inspected [NSE delete case:2555](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/Telegram/NotificationService/Sources/NotificationService.swift#L2555), both `mediaBox` and the transaction come from the **same** `stateManager.postbox`.

Thus the selected source relation is:

```text
actual App Group container
  /telegram-data/account-<UInt64 decimal>/postbox/media
                              |
                 Int64(bitPattern: unsigned)
                              |
        MxAccountMappingTable[decimal signed record]
```

Actual TelegramCore instructions corroborate the path, beyond the source declaration: formatter at image VA `0x5578c` stores input bits unchanged and uses UInt64 metadata/witness imports through GOT `0xfbc9f8`/`0xfbca10`; `0x557cc` calls UInt64 description. `standaloneStateManager` saves its record `x2` in `x23`, calls this formatter at `0x63364`, appends `/postbox`, and calls `openPostbox` via helper `0x758f4`. These addresses are offline evidence, never hook offsets.

`TLParser.swift` already persists signed record keys. `SideloadAppGroupFix.xm::mxSyncSettingsToSharedGroup` copies/removes the table in the shared suite; `MxProtectionPolicy.m::MxProtectionResolveMappedUserId` uses the signed record lookup. Mapping may be missing or stale in NSE: absence, inconsistency or unconfirmed ownership must skip capture. Merely sharing a container does not make a mapping complete.

The tests use a stricter **candidate lexical model**, not a runtime owner resolver: require the actual root and exact four-component suffix, ASCII canonical unsigned decimal in 1...UInt64.max, no sign/leading zero/extra ancestor/dot/traversal, then signed bit-pattern conversion and an exact positive integer mapping. Unsupported path aliases fail closed. It performs no directory scanning. A future native implementation must safely obtain the path, validate canonical container identity and Transaction pairing; string parsing alone establishes neither.

**Scope limit:** `_internal_deleteMessages` accepts Transaction and MediaBox independently. The selected NSE case proves their source pairing for that case, not for every caller reached by a process-wide function replacement. A safe implementation must restrict itself to a validated callsite/context or independently verify the Transaction account. No caller-address filter or pointer-to-owner registry was installed here.

Transaction's `postbox` is private **weak** storage ([Postbox.swift:24](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/Postbox/Sources/Postbox.swift#L24)). Actual `Transaction.getState` calls helper `0x1d0690`, which passes `self + 0x18` to `_swift_weakLoadStrong`; direct raw/Objective-C ivar reads are not valid substitutes. A typed upstream implementation could inspect `transaction.getState() as? AuthorizedAccountState`, but the injected tweak has no validated optional-existential/dynamic-cast bridge for that identity check. Retaining Transaction cannot strengthen the weak Postbox reference or extend its valid transaction: [Postbox.swift:4155](https://github.com/Swiftgram/Telegram-iOS/blob/25c6e3b6c59b5cbb08cbcfbc848c3bdc62e0008f/submodules/Postbox/Sources/Postbox.swift#L4155) runs the closure, marks Transaction disposed, then commits.

### New getter and String bridge evidence

| Interface (Mach-O symbol) | Owning image / VA | Observed contract |
| --- | --- | --- |
| `_$s7Postbox7MessageC4textSSvg` | PostboxFramework / `0xd5c64` | `x20` Message self; owned two-word String in `x0/x1` |
| `_$s7Postbox8MediaBoxC8basePathSSvg` | PostboxFramework / `0x7c3e0` | `x20` MediaBox self; owned two-word String in `x0/x1` |
| `_$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF` | NSE import from libswiftFoundation; stub `0x100047348` | String register words `x0/x1` to NSString reference `x0` |

The text getter loads its own field internally and calls a helper that retains the second String word with `swift_bridgeObjectRetain`. Helpers return the words in `x0/x1` and restore caller `x20`. The path getter follows the same pattern. The tweak need not dereference the observed fields (`+0xf8`, `+0x10`) or understand small/native/foreign String content representation.

An existing NSE caller at `0x100018778..0x100018790` calls a String getter, preserves `x1`, bridges the words, releases that Swift String word via `swift_bridgeObjectRelease`, then returns the Foundation object. This is evidence consistent with owned NSString return; the actual ObjC ARC transfer remains untested. The native Message result from getMessage requires Swift release, not objc_release. Conversely, bridged NSString requires the validated Foundation ownership transfer. `void *` declarations provide no automatic ownership.

### Reproducible compiler-only proof

`tests/fixtures/mx81_swiftcall_probe.c` is a freestanding synthetic fixture, excluded from the Theos source glob. It contains no target symbol lookup, hook installation, Foundation code or executable entrypoint. Its pointer callbacks are **not linked or run**. It tests these forms:

```c
typedef void * __attribute__((swiftcall)) (*ReadMessage)(
    U32 peerNamespace, U64 peerId, U64 packedMessageNamespaceAndId,
    void *transaction __attribute__((swift_context)));
typedef StringWords __attribute__((swiftcall)) (*GetString)(
    void *instance __attribute__((swift_context)));
```

Official Zig 0.14.1's bundled Clang 19.1.7 cross-compiled the fixture with:

```text
zig cc -target aarch64-ios.14.0 -ffreestanding -fno-stack-protector
    -O2 -g0 -Wall -Wextra -Werror -S <fixture> -o <temporary assembly>
zig cc <same flags> -S -emit-llvm <fixture> -o <temporary LLVM IR>
```

The actual output has `.build_version ios, 14, 0`, `swiftcc` and `swiftself`. It moves self to `x20`, passes the observed MessageId scalar envelope in `w0/x1/x2`, preserves caller `x20`, returns the 16-byte String envelope in `x0/x1` without `sret/x8`, and preserves all six delete arguments across an ordinary observer call before forwarding them. This verifies an expressible machine-call form, without assembly or C MessageId layout assumptions. The untouched callback function/context words can be forwarded; there is no need to construct, retain or invoke a new Swift thick closure.

Compiler archive: [official download](https://ziglang.org/download/0.14.1/zig-x86_64-windows-0.14.1.zip), SHA-256 `554f5378228923ffd558eac35e21af020c73789d87afeabf4bfd16f2e6feed2c`, checked against the official download index. Compiler/caches stay outside the repository and no PATH/SDK installation was performed. An earlier scratch lowering used Zig's default iOS 12; the committed test uses explicit `aarch64-ios.14.0` and checks the emitted deployment version. This is **not** an Apple Clang, ObjC ARC, Swift linker or Theos build.

### What the synchronous design can avoid, and what is still missing

Read-only capture can in principle borrow Transaction only for the current call, fetch bounded messages synchronously, use getters plus the platform String bridge, release temporary Swift results, and let only Foundation copies/primitive identities escape. The original deletion receives all six original arguments unchanged once. Retaining Transaction or constructing a thick closure is unnecessary for this design.

The following remain explicit enable blockers:

- Exact runtime Transaction/account identity for **all covered calls**, or a verified restriction to the proven NSE case; parsing an arbitrary MediaBox argument does not prove it belongs to Transaction.
- Real bounded `[MessageId]` enumeration. The original binary has count/24-byte-stride evidence, but no validated Swift Array reader/module bridge is implemented. Getter availability does not close this boundary.
- Actual Apple Clang/ARC integration and runtime nil/non-nil Message, empty/small/long/non-ASCII String ownership checks. Compiler lowering alone does not validate retains, releases, Foundation transfers or lifetime.
- A validated function interception/trampoline engine. The current Logos `internal` backend lacks `%hookf`; the synthetic fixture installs no trampoline and tests no instruction relocation.
- An atomic **preview plus marker** producer with durable-success reporting, bounded NSE latency/memory, failure/expiry behavior and MX-10 replay. The old void writer/independent timeout cannot promise a new pre-delete capture succeeded. Blocking disk coordination inside the Postbox transaction would need its own bounded failure design.

Consequently the production code is unchanged from `c1bac58`, always disabled, with no new queue producer or deletion/text capture. No setting advertises an available interception: there is no enabled state to roll back. A future enabled implementation must add the requested default-off kill switch before integration. No Postbox deletion is canceled, delayed by a new hook or filtered.

### Follow-up validation

`tests/test_mx81_nse_boundary.py` adds 11 checks: signed/unsigned conversion boundaries, exact-root/path rejection, missing-owner behavior, App Group mapping sync, disabled production boundary, new artifact observations and synthetic compiler lowering. The lexical owner resolver exists **only in the test model**. It must not be cited as an implemented production identity bridge.

`tests/fixtures/mx81_nse_boundary.json` holds 11 short instruction slices across the previously identified three images. With `MX81_IPA_PATH` set, the test reads the supplied ZIP, rejects encrypted images, checks its thin arm64 layout, image hashes/UUIDs and those new bytes. It neither executes the IPA nor repeats delete/read symbol discovery; hashes/bytes are offline observations, not runtime authorization.

The optional compiler test uses `MX81_ZIG_EXE`, writes assembly/IR and both compiler caches only in a temporary directory, and removes them on completion. Neither optional check downloads anything. When inputs are absent these two tests are explicitly skipped.

Validation results and device requirements are recorded in the validation section below.

## Implementation in feat/mx81-nse-hook

Base: `bbc93103174f7952a0dd96b251d42f539b6f577d`. No pre-delete replacement is installed. Pre-Postbox journaling and Postbox retention are **not implemented** by this diagnostic fallback.

`NSENotificationCache.xm` adds presence-only preflight to the existing opt-in `nse_diag.json` write. The record event is `NSE pre-delete disabled`, with one of these fixed reasons:

| Reason | Meaning |
| --- | --- |
| `unsupported_process` | Exact extension path/identifier/executable or parent app identifier did not match |
| `unsupported_version` | Either host or extension is not exactly 13.5.1 (374) |
| `unsupported_arch` | Compilation target differs from the inspected arm64 slice (arm64e excluded) |
| `feature_disabled` | Background cache opt-in or `MxAntiRevoke || MxAntiAutoDelete` is off |
| `delete_symbol_unavailable` | Delete image is not loaded, symbol is absent, or `dladdr` owner path differs |
| `read_symbol_unavailable` | Read image is not loaded, symbol is absent, or `dladdr` owner path differs |
| `abi_owner_unverified` | Both symbols resolve, but ABI/owner verification is incomplete; interception remains disabled |

Only the exact host/extension/version passes to two image-specific `dlopen(..., RTLD_LAZY | RTLD_NOLOAD)` lookups, cached with `dispatch_once`. `dlsym` names omit the extra Mach-O underscore. `dladdr` must match the exact expected framework path, and the handle is closed. A not-yet-loaded image stays unavailable for that process; there is no retry loop or address scan. UUIDs, instruction bytes and full signatures are **not runtime-validated**; there is deliberately no enabled state even when symbol presence matches. These checks must not be repurposed as authorization to install a hook.

The status is deduplicated per reason while present in the bounded diagnostic ring, then persisted with its existing `NSFileCoordinator`/atomic write. Diagnostics require `MxDiagSessionEnabled` and the NSE category. No extra file, synchronous flush, queue, completion wrapper, timeout, account inference, Postbox access or pending-cache producer was added. Only fixed technical tokens and a timestamp are recorded; no dyld error/path/address, UUID, message content, identifiers, push payload or correlation ID is logged in the new record. Existing cache hooks keep their existing compatibility scope; the strict checks above govern only the new pre-delete probe.

## Existing pending_cache and MX-10 boundary

The fallback leaves the cache writer, importer, feature policy and completion lifecycle unchanged. It cannot guarantee recovery of a message deleted before the existing content wrapper runs.

- Signed AccountRecordId values must resolve through the existing `MxAccountMappingTable`; an explicit positive `tg_user_id` is already a user identity. Active/last accounts and message IDs cannot supply the missing Transaction owner.
- Existing explicit `MESSAGE_DELETED` capture still requires `MxAntiRevoke || MxAntiAutoDelete`, cache opt-in and exact mapped owner plus protection policy. Empty notifications are not deletion evidence.
- Preview and deletion must be distinct pending rows. The marker's `text` is ignored by the importer; snapshots install before markers, regardless of row order. A future capture must preserve both rows and their composite `(account, peer, message)` identity.
- Pending rows are acknowledged only after `persistNSEImportCheckpoint()` confirms the relevant written generations, edit storage and deletion markers. Failure keeps rows replayable; ACK rereads the latest inbox to preserve concurrent additions.
- The current pending writer returns `void`; it supplies no durable-success receipt on which a deletion-suppression decision could rely. The existing 1.5-second delivery timeout and expiry may deliver before blocked I/O finishes. Atomic writes are not an unconditional persistence guarantee on timeout, full disk or termination.

Postbox retention is intentionally absent. No deletion argument/vector is filtered, no transaction is delayed for new I/O, and no claim is made about pts/sync safety of suppressing deletion. Even a confirmed owner would not establish that sync invariant by itself.

## Validation and physical iPhone checks

At `c1bac58`: `python -B -m unittest discover -s tests -p "test_*.py"` ran 399 tests, OK (1 skipped because Swift is unavailable), including 13 initial MX-81 source-contract/host-model tests. `git diff --check`: clean. The unchanged base also ran successfully: 386 tests, 1 skipped. The pre-existing Python invalid-escape SyntaxWarning in `test_mx79_audit.py` is unchanged.

The new tests cover process/version/symbol failure guards, disabled-only behavior, the delete-feature OR gate, signed owner mapping, separate preview/marker rows, MX-10 checkpoint-before-ACK/replay, diagnostic privacy, and the existing once-only/deadline/expiry contract. They do not execute the iOS probe, compile Logos or prove native ABI/runtime behavior. No Xcode/iOS SDK/Theos toolchain is available on this Windows host; native compilation remains required before device use. No release or deployment was performed.

Follow-up suite: **410 tests, OK**. Default environment skips 3 (Swift, supplied IPA, optional compiler); with `MX81_IPA_PATH` and `MX81_ZIG_EXE` supplied locally, only the pre-existing Swift test is skipped. The supplied-IPA byte checks and iOS 14 compiler/IR/assembly checks ran successfully. `git diff --check` is clean. No Apple native build or runtime capture was performed.

On a physical iPhone, after a native build of this branch:

1. Enable the opt-in cache, diagnostics with NSE category, and Anti-Revoke or Anti-AutoDelete. Cold-launch NSE on 13.5.1 (374), then import diagnostics in the main app. Expect `NSE pre-delete disabled` / `abi_owner_unverified` if both images resolve; a symbol-unavailable reason is a safe disabled result. The status appears only when an existing diagnostic event is written and the App Group is writable.
2. Check an unsupported version/build and disabled feature combinations: no new symbol lookup after the applicable guard; no Swift interception on any configuration. Main-app execution never installs a new hook. AntiAutoDelete-only must pass the feature gate; AntiEdit-only must not.
3. Exercise normal delivery and `serviceExtensionTimeWillExpire`, including duplicate/late content callbacks, device locked before/after first unlock, and slow/full storage. Delivery should retain the existing exactly-once behavior. This branch adds no stronger guarantee for blocked disk I/O.
4. With two accounts and colliding peer/message IDs, verify existing scoped cache/import behavior and unknown/unmapped ownership. Check checkpoint failure/restart replay and concurrent NSE additions. Inspect exported diagnostics for absence of content and real IDs.
5. Before enabling a future capture, validate exact selected-callsite/Transaction identity, unknown/mismatched owners, signed records, bounded array batches, nil messages, and empty/small/long/non-ASCII text with synthetic fixtures. Verify ownership cleanup and original argument forwarding under the actual Apple build; no real IDs, paths or text belong in diagnostics. The disabled branch by itself cannot run these capture checks.
6. A closed-app deletion is still allowed to remove its Postbox message; this branch must not be presented as working pre-delete retention or guaranteed journaling. A future enabled implementation requires a separately reviewed typed ABI bridge, exact Transaction-to-record binding and runtime tests before any capture; database retention additionally requires a proved pts/sync contract.

## Reference Files

- `ios-logos-tweak/SKILL.md`: Logos/backend and symbol-resolution constraints; the existing `internal` generator cannot express `%hookf`.
- `swift-code-review/SKILL.md` and `references/data-api-and-platform-boundaries.md`: evidence scope, unsafe ABI, persistence and validation limits.
- `swift-code-review/references/concurrency-and-lifetime.md`: callback completion, lifetime and expiry invariants.
- `swift-security/SKILL.md` and `references/common-anti-patterns.md`: privacy review, especially sensitive diagnostic data. No Keychain, credentials or cryptographic code changed.
