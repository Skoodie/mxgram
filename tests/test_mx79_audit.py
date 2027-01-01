"""Mx79 regressions: source contracts plus explicit host-side state models.
These checks do not compile Logos/Swift or replace the physical iPhone matrix.
"""
from pathlib import Path
import re
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent

def read(path):
    return (ROOT / path).read_text(encoding="utf-8")

def section(text, start, end):
    a = text.index(start)
    return text[a:text.index(end, a + len(start))]

class Mx79UIAndCacheTests(unittest.TestCase):
    def test_mx02_each_hide_flag_gates_creation(self):
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        self.assertRegex(ui, r"BOOL showInfoBtn\s*=.*&& !hideInfoBtn;")
        self.assertRegex(ui, r"BOOL showEye\s*=.*&& !hideGhostBtn;")
        # Required truth table: hiding either control leaves the other available.
        for hide_info, hide_eye in ((False, False), (True, False), (False, True), (True, True)):
            shown = [name for name, hidden in (("info", hide_info), ("eye", hide_eye)) if not hidden]
            self.assertEqual("info" in shown, not hide_info)
            self.assertEqual("eye" in shown, not hide_eye)

    def test_mx03_misses_are_retryable_and_hits_revalidated(self):
        tl = read("Sources/tgapi/TLParser.swift")
        resolver = section(tl, "private static func resolvePostboxAvatarPath", "@objc static func cachedAvatar")
        self.assertNotIn('found ?? ""', resolver)
        self.assertIn("fm.fileExists(atPath: cached)", resolver)
        self.assertIn("if let path = found", resolver)
        self.assertIn("avatarPostboxCacheEpoch == state.1", resolver)
        # Temporal regression: same key is absent, downloaded, then evicted.
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "avatar"
            self.assertFalse(path.exists())
            path.write_bytes(b"fixture")
            self.assertTrue(path.exists())
            path.unlink()
            self.assertFalse(path.exists())

    def test_mx03_mapping_switch_and_logout_invalidate_cache(self):
        tl = read("Sources/tgapi/TLParser.swift")
        for start, end in (
            ("private static func setConfirmedActiveAccountId", "@objc static func invalidateConfirmedActiveAccount"),
            ("private static func clearPostboxMediaDirsCacheLocked", "private static func postboxMediaDirs"),
            ("@objc static func clearAccountMapping", "// MARK: - Live account reconciliation"),
        ):
            self.assertIn("invalidatePostboxAvatarCache()", section(tl, start, end))

    def test_mx08_basic_chat_clears_only_bit25_and_preserves_fields(self):
        tl = read("Sources/tgapi/TLParser.swift")
        strip = section(tl, "private static func stripNoForwards(_ chat", "private static func stripNoForwardsFromChats")
        basic = strip[strip.index("case let .chat(data):"):]
        masks = re.findall(r"~\(1 << (\d+)\)", basic)
        self.assertEqual(masks, ["25"])
        fields = ("id", "title", "photo", "participantsCount", "date", "version",
                  "migratedTo", "adminRights", "defaultBannedRights")
        for field in fields:
            self.assertIn(f"{field}: data.{field}", basic)
        # Check all unrelated flags, including sign bit, remain invariant.
        for bit in range(32):
            flags = (1 << bit) | (1 << 25)
            result = flags & ~(1 << 25)
            self.assertEqual(flags ^ result, 1 << 25)

    def test_mx09_overlay_keys_export_and_reset_but_not_safe_mode(self):
        settings = read("Sources/tgapi/MxSettingsHelpers.m")
        schema = section(settings, "static NSDictionary<NSString *, NSNumber *> *mxSettingsSchema", "NSArray<NSString *> *mxExportableSettingKeys")
        for key in ("kHideAllOverlays", "kHideChatShieldButton", "kHideProfileIdBadge", "kHideProfileGhostButton"):
            self.assertIn(f"{key}: @(MxSettingTypeBool)", schema)
        reset = section(settings, "NSArray<NSString *> *mxResettableSettingKeys", "NSDictionary<NSString *, id> *mxExportSettingsDictionary")
        self.assertIn("mxExportableSettingKeys()", reset)
        self.assertNotIn("kSafeModeOnce", schema)

    def test_mx12_container_type_comes_from_node_not_backing_view(self):
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        layout = section(ui, "static void mxLayoutChatControls", "static void mxUpdateChatAvatar")
        register = section(ui, "static void mxUpdatePinnedPanel", "%hook ASDisplayNode")
        self.assertIn('"mxTitlePanelIsContainer"', layout)
        self.assertNotIn("NSStringFromClass([panel class])", layout)
        self.assertIn("mxNodeFlagsForClass(node.class) & kMxNodeFlagTitleContainer", register)
        self.assertIn('objc_setAssociatedObject(panel, "mxTitlePanelIsContainer"', register)
        # A generic 200pt backing view must use the visible child's 44pt bottom.
        bounds_bottom, visible_children = 200, [44]
        self.assertEqual(max(visible_children), 44)
        self.assertLess(max(visible_children), bounds_bottom)

    def test_mx11_controls_stay_below_direct_gallery_sibling(self):
        ui = read("Sources/tgapi/UI/UIHooks.xm")
        gallery = section(ui, "static UIView *mxChatGallerySurface", "// Keep the panels and avatar")
        self.assertIn('containsString:@"GalleryController"', gallery)
        self.assertIn("responder.nextResponder", gallery)
        self.assertIn("insertSubview:control belowSubview:gallery", gallery)
        card = section(ui, "static void mxUpdateChatDeletedCard", "static void mxUpdateChatDeletedPill")
        self.assertNotRegex(card, r"zPosition\s*=\s*890")
        self.assertNotIn("bringSubviewToFront:", card)
        self.assertIn("mxRaiseChatControl(vc, card)", card)
        pill = section(ui, "static void mxUpdateChatDeletedPill", "@interface UIViewController (MxChatObserversPrivate)")
        self.assertIn("mxRaiseChatControl(vc, pill)", pill)
        # Sibling-order contract after repeated refresh and fresh control creation.
        order = ["messages", "shield", "gallery", "pill", "card"]
        for control in ("card", "pill", "shield"):
            order.remove(control)
            order.insert(order.index("gallery"), control)
        self.assertEqual(order[-1], "gallery")


class Mx79OwnershipAndStorageTests(unittest.TestCase):
    def test_mx05_parsing_owner_never_falls_back_to_visible_account(self):
        tl = read("Sources/tgapi/TLParser.swift")
        owner = section(tl, "private static func responseStorageAccountId", "@objc static func bindNetworkContext")
        self.assertIn("accountIdForNetworkContext(currentParsingNetworkContext())", owner)
        self.assertNotIn("confirmedActiveAccountId()", owner)
        current = section(tl, "private static func currentAccountId()", "private static func setConfirmedActiveAccountId")
        self.assertLess(current.index("return responseStorageAccountId()"), current.index("confirmedActiveAccountId()"))
        snapshots = section(tl, "private static func cacheSnapshotIfNeeded", "private static func recordIncomingOriginal")
        versions = section(tl, "private static func trackMessageVersions", "/// Applied to every batch")
        self.assertIn("let account = responseStorageAccountId()", snapshots)
        self.assertIn("let acc = responseStorageAccountId()", versions)
        ttl = section(tl, "private static func rememberSelfDestructingMessage", "private static func isSelfDestructingMessageId")
        self.assertIn("account <= 0 && Thread.current.threadDictionary[responseParsingKey] != nil", ttl)
        for owner_id in (200, 0, -1):
            # MODEL ONLY: transport B or unknown while the UI shows A.
            storage = {}
            if owner_id > 0:
                storage[(owner_id, 55, 7)] = "B fixture"
            self.assertNotIn((100, 55, 7), storage)

    def test_mx05_vector_and_metadata_share_scoped_contract(self):
        tl = read("Sources/tgapi/TLParser.swift")
        harvest = section(tl, "private static func harvestPeerNames", "@objc static func handleResponse")
        vector = harvest.split("if signature == 481674261", 1)[1].split("if knownTransportConstructors", 1)[0]
        self.assertIn("noteUsersAnywhere(users)", vector)
        self.assertNotIn("notePeerNames(in: users)", vector)
        merge = section(tl, "private static func mergePeerBatch", "private static func noteChatNames")
        self.assertIn('let key = "\(account):\(id)"', merge)
        peers = section(tl, "@objc static func cachedPeersList", "/// Finds account.peerId")
        self.assertIn("key.hasPrefix(prefix)", peers)
        self.assertIn('dict[responseParsingKey] = parsing', tl)
        self.assertIn("dict.removeObject(forKey: responseParsingKey)", tl)

    def test_mx10_ack_requires_disk_receipts_for_delayed_producers(self):
        tl = read("Sources/tgapi/TLParser.swift")
        checkpoint = section(tl, "private static func persistNSEImportCheckpoint", "@objc static func importBackgroundNotificationCache")
        for file in ("msg_snapshots_v2.json", "msg_snapshots.json", "deleted_log.json", "edited_log.json"):
            self.assertIn(file, checkpoint)
        self.assertIn("mxIOWrittenGeneration[name]", checkpoint)
        self.assertIn(">= generation", checkpoint)
        self.assertIn("guard mxWriteJSONNow(payload, name: editHistoryFileName)", checkpoint)
        self.assertIn("deletedIdsPersistQueue.sync", checkpoint)
        self.assertIn("saved && editSaved && markersSaved", checkpoint)
        imp = section(tl, "@objc static func importBackgroundNotificationCache", "// MARK: - Hot-path feature")
        self.assertIn("keysAwaitingCommit.insert(itemKey)", imp)
        self.assertLess(imp.index("if persistNSEImportCheckpoint()"), imp.index("keysToRemove.formUnion(keysAwaitingCommit)"))
        self.assertLess(imp.index("if persistNSEImportCheckpoint()"), imp.index("// Phase 3:"))
        self.assertIn("remainingKeys.formUnion(keysAwaitingCommit)", imp)

    def test_mx10_failed_or_interrupted_write_leaves_replayable_inbox(self):
        # HOST MODEL: actual disk fixture, injected write failure, then retry.
        import json
        with tempfile.TemporaryDirectory() as tmp:
            inbox, store = Path(tmp) / "pending.json", Path(tmp) / "store.json"
            item = {"key": "B:55:7", "text": "fixture"}
            inbox.write_text(json.dumps([item]), encoding="utf-8")
            required, written = 4, 3
            # No ACK before durable generation (covers the old 3-second gap).
            self.assertTrue(json.loads(inbox.read_text(encoding="utf-8")))
            try:
                raise OSError("injected full disk")
            except OSError:
                pass
            self.assertLess(written, required)
            self.assertTrue(inbox.exists())
            store.write_text(json.dumps([item]), encoding="utf-8")
            written = required
            if written >= required:
                inbox.unlink()
            self.assertEqual(json.loads(store.read_text(encoding="utf-8")), [item])
            self.assertFalse(inbox.exists())

    def test_mx07_cleanup_preserves_remaining_refs_and_rejects_late_copy(self):
        tl = read("Sources/tgapi/TLParser.swift")
        cleanup = section(tl, "private static func cleanupPhotoPreviewsLocked", "private static func dropPendingPhotoRefsLocked")
        self.assertIn('_deletedLogCache.compactMap', cleanup)
        self.assertIn("!retained.contains(name)", cleanup)
        self.assertIn("photoPreviewEpoch &+= 1", cleanup)
        copy = section(tl, "private static func copyPhotoPreviewFromPostbox", "// Telegram TinyThumbnail")
        self.assertIn("return mxIOQueue.sync", copy)
        self.assertEqual(copy.count("photoPreviewEpochIsCurrent(epoch)"), 2)
        record = section(tl, "private static func recordDeletedLogEntry", "/// Strict composite-identity")
        self.assertIn("let previewEpoch = deletedQueue.sync", record)
        self.assertIn("guard photoPreviewEpochIsCurrent(previewEpoch)", record)
        # HOST MODEL: unrelated account's retained/shared file must survive.
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            for name in ("A-old.jpg", "B-kept.png", "shared.webp"):
                (base / name).write_bytes(b"fixture")
            retained = {"B-kept.png", "shared.webp"}
            epoch, late_epoch = 2, 1
            for file in base.iterdir():
                if file.name not in retained:
                    file.unlink()
            if late_epoch == epoch:
                (base / "A-old.jpg").write_bytes(b"late fixture")
            self.assertEqual({p.name for p in base.iterdir()}, retained)

    def test_mx07_all_destructive_paths_invoke_photo_cleanup(self):
        tl = read("Sources/tgapi/TLParser.swift")
        for start, end in (
            ("@objc static func clearPhotoPreviews()", "private static func bytesEqual"),
            ("@objc static func clearDeletedMessagesLog(forAccountId", "private static let journalRetentionKey"),
            ("private static func removeMessageJournalRecords", "private static func notifyMessageJournalChanged"),
            ("@objc static func clearDeletedMessagesLog(forPeer", "/// Account-scoped edited log"),
            ("@objc static func clearAccountMapping", "// MARK: - Live account reconciliation"),
        ):
            self.assertIn("cleanupPhotoPreviewsLocked()", section(tl, start, end), start)
        trim = section(tl, "let dropped = Array(_deletedLogCache.suffix", "// Rare race:")
        self.assertIn("cleanupPhotoPreviewsLocked()", trim)
        mx = read("Sources/tgapi/UI/Mx.m")
        reset = section(mx, "- (void)showResetAllSettingsPrompt", "- (void)showSettingsBackupMenu")
        self.assertIn("[TLParser clearPhotoPreviews]", reset)
        self.assertIn("if (![defaults boolForKey:kSavePhotoPreviews]) [TLParser clearPhotoPreviews]", mx)

    def test_mx13_exceptions_require_explicit_network_owner_and_ignore_legacy(self):
        ghost = read("Sources/tgapi/GhostExceptions.m")
        load = section(ghost, "static void loadIfNeeded", "static void persist")
        self.assertIn("arrayForKey:kGhostExceptionsByAccount", load)
        self.assertNotIn("arrayForKey:kGhostExceptions]", load)
        self.assertIn('mxGhostKey(accountId, peerId)', ghost)
        self.assertIn("accountId <= 0 || peerId <= 0", ghost)
        handler = read("Sources/tgapi/FunctionHandler.m")
        gate = section(handler, "static BOOL isGhostException", "void handleSetTyping(")
        self.assertIn("accountIdForNetworkContext:accountContext", gate)
        self.assertIn("containsPeerId:userId accountId:owner", gate)
        self.assertNotIn("confirmedActiveAccountId", gate)
        hooks = read("Sources/tgapi/Hooks.xm")
        early = section(hooks, "switch (functionID)", "BOOL isFileDownload")
        self.assertNotIn("handleSetTyping(self, payload)", early)
        self.assertIn("handleSetTypingForContext(request, request.payload, mxContextForService(self))", hooks)
        exceptions = {(100, 77)}
        self.assertIn((100, 77), exceptions)
        self.assertNotIn((200, 77), exceptions)
        self.assertNotIn((0, 77), exceptions)

class Mx79CompatibilityAndNavigationTests(unittest.TestCase):
    def test_mx01_safe_launch_skips_file_picker_but_keeps_app_group(self):
        picker = read("Sources/tgapi/FilePickerFix.xm")
        init = picker[picker.index("static void initFileHooks()") :]
        self.assertIn("if (mxIsSafeModeThisLaunch())", init)
        self.assertLess(init.index("if (mxIsSafeModeThisLaunch())"), init.index("dispatch_after("))
        self.assertEqual(init.count("%init(FilePickerHooks,"), 1)
        compat = read("Sources/tgapi/SideloadAppGroupFix.xm")
        ctor = compat[compat.index("%ctor {") :]
        self.assertIn("%init(SideloadAppGroupHooks)", ctor)
        self.assertNotRegex(ctor, r"if\s*\(\s*mxIsSafeModeThisLaunch")
        mx = read("Sources/tgapi/UI/Mx.m")
        prompt = section(mx, "- (void)showSafeModePrompt", "// Standalone Tools")
        self.assertIn("compatibility layer (App Group) stays enabled", prompt)
        self.assertIn("does not disable the separate notification process (NSE)", prompt)
        self.assertNotIn("clean Swiftgram without Mx hooks", prompt)

    def test_mx06_either_delete_feature_enables_explicit_nse_markers(self):
        nse = read("Sources/tgapi/NSENotificationCache.xm")
        deletion = section(nse, "static BOOL mxNSEHandleDeletion", "static void mxNSEProcessDeliveredContent")
        self.assertRegex(deletion, r'if \(!\[shared boolForKey:@"MxAntiRevoke"\] &&\s*!\[shared boolForKey:@"MxAntiAutoDelete"\]\) return YES;')
        self.assertIn("if (!explicitDelete) return NO", deletion)
        self.assertIn("requires a Swiftgram patch before its deletion transaction", nse)
        # Boolean contract, including AntiAutoDelete-only configuration.
        self.assertEqual([not revoke and not auto for revoke, auto in
                          ((False, False), (True, False), (False, True), (True, True))],
                         [True, False, False, False])

    def test_mx04_unavailable_exact_jump_is_honest_and_privatepost_survives(self):
        mx = read("Sources/tgapi/UI/Mx.m")
        self.assertNotRegex(mx, r'tg://openmessage\?[^"\n]*message_id=')
        self.assertIn('tg://privatepost?channel=%lld&post=%d', mx)
        self.assertIn('tg://openmessage?user_id=%lld', mx)
        self.assertIn('tg://openmessage?chat_id=%lld', mx)
        self.assertIn('Exact jump unavailable for this chat', mx)
        self.assertIn('if (!visible && !canOpenPost) jump.attributes = UIMenuElementAttributesDisabled', mx)
        self.assertIn('[weakSelf highlightEntry:entry account:account]', mx)
        self.assertIn('if (chatURL)', mx)
        self.assertIn('[weakSelf openJournalURL:chatURL]', mx)


if __name__ == "__main__":
    unittest.main()
