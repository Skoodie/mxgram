# Cold-delete A/B trace (test/mx71-cold-delete-trace)

## Basis

- Branch: `test/mx71-cold-delete-trace`, based on `optimization/deepseek` @ `541d166`
  (the current stage10 diagnostic build). `test/mx70-delete-diag` (`d083f9d`) was
  compared as well; the cold-start path, NSE ordering and pending/owner rules are
  the same in both branches, and `541d166` already has the extra rewrite
  diagnostics needed for this test.
- Exact installed IPA version on the phone is unknown. If the phone still has
  `v13.5.1-mx70-test37` (`d083f9d`), the conclusions about `neutralizeDeletions`
  apply as well, but the new `delete_decision`/`nse_probe` events require this
  test build. Do not change `main`, `test/mx70-delete-diag` or Feather.

## One run on iPhone (one private chat, two messages A and B)

Prerequisites: Anti-Delete enabled for the account/chat, `Background Notification
Cache` enabled, the Debug Log enabled (the test recorder enables it itself),
and the test build installed. Keep one account active for the clean A/B run;
repeat with two accounts only after the first report is exported.

Windows helper (second test account):

```powershell
pip install telethon
$env:TG_API_ID = "..."; $env:TG_API_HASH = "..."
python tools\mx_trace_peer.py --peer @your_test_peer --session tools\mx_trace_peer
```

Helper prints only `sent A`, `deleted A for everyone`, etc., never message text,
phone numbers, chat IDs or message IDs. Delete the `.session` file after the test.

1. From the helper type `send A` (message A). On iPhone open the chat and verify
   A is visible.
2. In MxGram → Debug Log → **Record Test** choose **Closed app A/B** and start a
   test (15 minutes is enough). This binds the last incoming message as `A` and
   starts the diagnostics session. Do not change Anti-Delete rules.
3. Fully close Swiftgram through the app switcher.
4. In the helper type `send B` (message B). Wait for the iPhone notification with
   a visible preview. Do not open the app.
5. In the helper type `delete both` (or `delete A` then `delete B`) before opening
   Swiftgram. This deletes for everyone.
6. Open Swiftgram, wait for synchronization, open the same chat, then open the
   journal (trash pill or Mx → Deleted messages).
7. Return to Debug Log → **Record Test** → **Finish and Export** (or export the
   report row) and export one `mxgram-test-*.txt` file.

Minimal iPhone actions: open chat, start/stop test mode, close app, reopen app,
open chat/journal, export one report.

## What the report contains

- `A/B Summary`: one opaque operation id (`op_xxxxxxxx`) for A and one for B.
  A and B are assigned without exporting account/peer/message IDs; the salt and
  alias map are kept locally only.
- `delete_paths`, `repeat_delete`, `last_delete` with source, container, owner
  decision, protection policy, `hookOut`, `modified`, `packet`, `didParse`.
- `last_nse`: field presence/type/location for `loc-key`, `msg_id`, `accountId`,
  `peerId`, `messages`, opaque `p`, body state, account mapping, policy and
  delete type. Values and push bytes are never stored.
- `last_preview`, `last_journal`, `last_chat` (node visible/offscreen/absent,
  marker shown/absent, journal present/absent).
- `postbox=unchecked` (не проверено): the current `.dylib` cannot read Postbox
  reliably. The minimal Swiftgram diagnostic point is
  `submodules/Postbox/Sources/Postbox.swift` `deleteMessagesWithGlobalIds`
  (log requested/mapped counts and `messageIdsForGlobalIds` before deletion)
  and `submodules/TelegramCore/Sources/State/Sync/UpdateInterpreter+Messages.swift`
  `applyDeleteMessages` (log update message count and whether each id maps to a
  stored message). For a read-only presence check, expose `hasMessage(id)` or a
  debug count from `Postbox`/`MessageHistoryTable` and call it from the trace.
- Timeline with timestamps for every event, including `nse_event` outcomes from
  the existing NSE diagnostic stream and unbound `nse_*` probes (opaque pushes
  without IDs cannot be assigned to A or B by NSE alone).

## Expected results (A and B)

| Stage | A (already in chat before closing) | B (first received while closed) |
|---|---|---|
| NSE request probe | raw push usually only `p=opaque/top`; `loc_key/msg_id/account_id/peer_id=absent`; `delete_type=none` | raw push only `p=opaque/top`; no IDs; `delete_type=none` |
| NSE delivered probe | upstream `.deleteMessage` generates empty content: fields absent, `body=empty`, `phase=delivered` | preview push: `body=visible`, `msg_id/account_id/peer_id=string/top`, `account_map=resolved`, `delete_type=none` |
| NSE events | usually no `Deletion marker stored` (no explicit loc-key); `nse_delivered_removed` alone is not evidence of deletion | `Cache write completed` / `nse_skipped_duplicate`; no deletion marker unless raw payload exposed one |
| Preview/journal | A's snapshot was cached before close (`preview=network/cached`); journal entry can appear as pending/resolved via sync or NSE | preview imported after launch (`preview=notification/imported`, maybe `reconciled`); journal entry text source `notification` if import survives policy/account mapping |
| Delete path | `delete_decision`: source `api_response` or `parse_message`, `container=cloud/channel`, `owner=explicit_self/no_self/conflicting/other_account`, `policy=allow/deny`, `hookOut=removed` when neutralized, `modified=1`, `packet=rewritten` | same; if missing from Postbox and only journal exists, deletion still reaches Swiftgram and `hookOut` may be `removed` for the update without creating a chat node |
| Chat | If neutralized and message stays in Postbox: `chat_state node=visible marker=shown` (or marker absent if layout/realtime did not run). If NSE already deleted it from Postbox: `node=absent` even with `Deletion neutralized` in the update path. | Usually `node=absent` unless the shared Postbox still has B; a journal entry alone never creates a chat node. |
| Journal | Entry persists (local file). `last_journal` shows `inserted/upgraded/duplicate` and source. | Entry only if preview or another snapshot exists; otherwise pending/expired placeholder. |

## How to read the key outcomes

- **`Deletion neutralized` means only that `neutralizeDeletions` changed the parsed
  update inside this hook call.** Check `last_delete packet=rewritten` plus
  `tl_update`/`tl_output` modified events and `hookOut=removed` for the op. It
  does not prove Swiftgram still had the message in its Postbox, and it does not
  prove NSE did not delete it earlier.
- **Repeated delete delivery** is confirmed when `repeat_delete=yes`: more than
  one `delete_decision` for the same op or more than one `delete_paths` source
  (for example `api_response` and `parse_message`, or a second response/hook).
  `raw_fallback` events with `modified=1` show another hook path changed bytes.
- **Evidence B was absent from Postbox:** `node=absent` in `chat_state` on the
  opened chat together with `journal=present` and a deletion update that was
  processed. Since `postbox=unchecked`, this is an inference from the UI, not a
  direct Postbox read; confirm with the Swiftgram diagnostic point above. If
  `node=visible marker=absent`, the message exists but its badge was not drawn;
  if `node=offscreen`, the node exists outside the visible viewport.
- **Where a Swiftgram patch is required:** NSE deletes Postbox in
  `NotificationService.swift` `.deleteMessage` before Mx's contentHandler, and
  NSE never exposes the decrypted deletion payload to Mx. A minimal fork patch
  should (a) emit an explicit App Group deletion event with `recordId`, `peerId`,
  `msgIds`, timestamp before `_internal_deleteMessages`, and (b) skip deletion
  for protected chats or let the main app decide; also pass account context into
  `MTRequest`/transport so `TLParser` does not infer owner from active account.

## Windows checks

```powershell
python -B -m unittest tests.test_mx71_cold_delete_trace -v
python -B -m unittest discover -s tests -p "test_*.py" -v
```

`test_mx71_cold_delete_trace.py` has static source checks, Python model tests
(clearly marked MODEL ONLY, because Windows has no Swift/ObjC toolchain) and
helper command/state tests with mocked Telegram callbacks. The existing
`tests/test_mx58_batch_owner.py` additionally executes the production Swift
owner resolver on macOS/Codemagic (skipped on Windows); the Codemagic workflow
runs it before building `Mx.dylib`.
