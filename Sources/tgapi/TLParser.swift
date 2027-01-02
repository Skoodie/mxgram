import Foundation
import ObjectiveC
import tgapiC
import os

@objc(TLParser)
class TLParser: NSObject {
    @objc static var sharedContext: Any?

    // Message ids saved from deletion, each with the conversation it was
    // deleted from.
    //
    // Message ids are not unique on their own: channel and supergroup numbering
    // restarts at 1 per peer. A bare set of ids therefore put the trash icon on
    // every message that happened to share a number with something deleted
    // somewhere else — a message plainly still there, flagged as revoked.
    //
    // updateDeleteChannelMessages names its channel. updateDeleteMessages does
    // not, and does not need to: it covers private chats and basic groups,
    // whose ids all come from one per-account sequence. Those are stored under
    // cloudScope and match any non-channel message.
    private static let deletedQueue = DispatchQueue(label: "com.mx.deletedIds",
                                                    attributes: .concurrent)
    private static let cloudScope: Int64 = 0
    /// Every scope a given id was deleted from.
    ///
    /// A set, not one value. The pencil badge had the same shape of bug and the
    /// same symptom: one slot per bare id means the second chat to delete a
    /// message of that number takes the slot from the first, and the first
    /// chat's marker vanishes. Channels number from 1, so ids collide constantly.
    private static var _deletedIds = [String: Set<Int64>]()
    private static let udKey = "MxDeletedMsgIdsByAccount"
    private static var _loaded = false
    // Guards _deletedIds and _loaded. Never held while touching deletedQueue,
    // UserDefaults or any other lock; isDeleted() on the main thread only takes
    // this lock, so it can no longer block behind deletedQueue's JSON/file I/O.
    private static let deletedIdsLock = NSLock()
    private static let deletedIdsPersistQueue = DispatchQueue(label: "com.mx.deletedIds.persist", qos: .utility)
    // Accessed only on deletedIdsPersistQueue.
    private static var _deletedIdsPersistPending: (snapshot: [String: Set<Int64>], generation: UInt64)?
    private static var _deletedIdsPersistInFlight = false
    private static var _deletedIdsPersistWrittenGeneration: UInt64 = 0
    // Guarded by deletedIdsLock; monotonic generation closes the race where an
    // older snapshot is enqueued after a newer one and would overwrite it.
    private static var _deletedIdsGeneration: UInt64 = 0
    private static var protectedChannelIds = Set<Int64>()

    /// Called from ObjC (Hooks.xm) before zeroing message IDs in anti-revoke.
    /// `peer` is cloudScope for the account-wide id sequence, or a channel's
    /// peer key as peerKey(_:) encodes it.
    private static func isDeletedScopeAllowed(peer: Int64) -> Bool {
        if peer < -1_000_000_000_000 {
            return (UserDefaults.standard.object(forKey: "MxAntiRevokeChannels") as? Bool) ?? true
        } else if peer < 0 {
            return (UserDefaults.standard.object(forKey: "MxAntiRevokeGroups") as? Bool) ?? true
        } else {
            return (UserDefaults.standard.object(forKey: "MxAntiRevokePrivate") as? Bool) ?? true
        }
    }

    private static let accountStateLock = NSLock()
    private static var _confirmedAccountId: Int64 = 0
    private static var _accountStateVersion: UInt64 = 0
    private static let protStatCtxInvalidations: Int32 = 10

    /// Strictly confirmed active UI account id (set only by AccountContext
    /// registration or verified sharedContext). Returns 0 when unknown.
    @objc static func confirmedActiveAccountId() -> Int64 {
        accountStateLock.lock()
        let id = _confirmedAccountId
        accountStateLock.unlock()
        return id
    }

    @objc static func accountStateVersion() -> UInt64 {
        accountStateLock.lock()
        let v = _accountStateVersion
        accountStateLock.unlock()
        return v
    }

    private static func currentAccountId() -> Int64 {
        if Thread.current.threadDictionary[responseParsingKey] != nil {
            return responseStorageAccountId()
        }
        let confirmed = confirmedActiveAccountId()
        if confirmed > 0 { return confirmed }
        return 0
    }

    private static func setConfirmedActiveAccountId(_ userId: Int64, reason: String) {
        guard userId > 0 else { return }
        accountStateLock.lock()
        let prev = _confirmedAccountId
        let changed = (prev != userId)
        var newVer = _accountStateVersion
        if changed {
            _confirmedAccountId = userId
            _accountStateVersion &+= 1
            newVer = _accountStateVersion
        }
        accountStateLock.unlock()

        if changed {
            invalidatePostboxAvatarCache()
            adoptUnscopedSelfDestructIds(for: userId)
            UserDefaults.standard.set(userId, forKey: "MxLastKnownUserId")
            MxProtectionRegisterKnownAccountId(userId)
            mxLog(logInfo, catCore, "Active account confirmed", reason: reason)
            if prev > 0 {
                MxDebugLogRecordAccountStat(accStatSwitches, 1)
                mxLog(logInfo, catCore, "Account switch detected", reason: reason)
                mxLog(logInfo, catCore, "Log cache invalidated", reason: "account_switched")
            } else {
                // Measure cold-launch account confirmation delay if deletions waited.
                pendingDeletionLock.lock()
                let firstTs = _firstColdLaunchDeletionAt
                _firstColdLaunchDeletionAt = 0
                pendingDeletionLock.unlock()
                if firstTs > 0 {
                    let delayMs = max(0.0, (Date().timeIntervalSince1970 - firstTs) * 1000.0)
                    mxLog(logInfo, catCore, "AccountConfirmationDelayMs", reason: reason, durMs: delayMs)
                }
            }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: NSNotification.Name("MxAccountDidChange"),
                                                object: nil,
                                                userInfo: [
                                                    "accountId": NSNumber(value: userId),
                                                    "stateVersion": NSNumber(value: newVer),
                                                    "invalidated": NSNumber(value: false),
                                                ])
                if accountStateVersion() == newVer { flushLaunchBanner() }
            }
            // Flush any cold-launch deletions queued while active account was unconfirmed.
            flushPendingDeletions(reason: "account_confirmed")
            pruneMessageJournal(forAccountId: userId)
        }
    }

    /// Explicitly invalidates `_confirmedAccountId` back to 0 on confirmed logout,
    /// account removal, or lost context. Never call for transient nil lookups.
    @objc static func invalidateConfirmedActiveAccount(reason: String) {
        invalidatePostboxAvatarCache()
        accountStateLock.lock()
        let prev = _confirmedAccountId
        guard prev != 0 else {
            accountStateLock.unlock()
            return
        }
        _confirmedAccountId = 0
        _accountStateVersion &+= 1
        let newVer = _accountStateVersion
        accountStateLock.unlock()

        MxDebugLogRecordProtectionStat(protStatCtxInvalidations, 1)
        mxLog(logInfo, catCore, "Account context invalidated", reason: reason)
        mxLog(logInfo, catCore, "Log cache invalidated", reason: reason)
        if reason == "logout" || reason == "account_removed" {
            clearPendingDeletions(forAccountId: prev)
            clearSelfDestructIds(forAccountId: prev)
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NSNotification.Name("MxAccountDidChange"),
                                            object: nil,
                                            userInfo: [
                                                "accountId": NSNumber(value: 0),
                                                "stateVersion": NSNumber(value: newVer),
                                                "invalidated": NSNumber(value: true),
                                            ])
            launchBanner = nil
        }
    }

    // Cloud ids are unique within one account only. Legacy snapshots
    // are usable solely when their stored owner matches the requested uid.
    private static func cloudSnapshotLocked(_ uid: Int64, _ id: Int32) -> [String: Any]? {
        guard uid > 0, let entry = _msgTextById["\(uid):\(id)"] ?? _msgTextById["\(id)"],
              (entry["accountId"] as? NSNumber)?.int64Value == uid else { return nil }
        return entry
    }

    private static func resolveDeletedPeer(id: Int32, peer: Int64, owner ownId: Int64) -> Int64 {
        if peer != 0 { return peer }
        return deletedQueue.sync {
            if let entry = cloudSnapshotLocked(ownId, id) {
                if let p = (entry["peer"] as? NSNumber)?.int64Value, p != 0 {
                    return p
                }
            }
            return 0
        }
    }

    // MARK: - Cold-Launch PendingDeletionQueue
    // Buffers confirmed deletion sync events arriving BEFORE active AccountContext
    // is confirmed (e.g. cold launch race seen in report #14). Never stores message
    // text, never polls, never blocks main thread, and never blindly assigns an
    // unowned deletion to whichever account opens first.
    private enum DeleteRecordResult {
        case inserted
        case upgradedPending
        case duplicate
        case pendingText
        case rejectedPolicy
        case rejectedAccount
    }

    private struct PendingDeletionItem {
        let seq: UInt64
        let id: Int32
        let peer: Int64
        let accountId: Int64
        let receivedAt: TimeInterval
        let source: String
        let corrId: String
        let mediaOperation: MxSavedMediaLifecycle.Operation?
    }

    // Dedicated SERIAL queue for PendingDeletionQueue processing.
    // NEVER executes inside `deletedQueue` so calling `deletedQueue.sync`
    // and `recordDeletedLogEntry` can NEVER deadlock.
    private static let pendingDeletionQueue = DispatchQueue(label: "com.mx.pendingDeletions")
    private static let pendingDeletionLock = NSLock()
    private static var _pendingDeletions: [PendingDeletionItem] = []
    private static var _pendingDeletionSeq: UInt64 = 0
    private static var _pendingDeletionEpoch: UInt64 = 0
    private static var _firstColdLaunchDeletionAt: TimeInterval = 0
    private static let kMaxPendingDeletions = 128
    private static let kPendingDeletionTTL: TimeInterval = 60.0

    private static func makeCorrId() -> String {
        var buf = [CChar](repeating: 0, count: 9)
        MxDebugLogNewOpId(&buf)
        return String(cString: buf)
    }

    private static func enqueuePendingDeletion(id: Int32, peer: Int64, accountId: Int64 = 0, source: String = "sync_or_update") {
        let mediaOperation = currentSavedMediaOperation()
        guard id > 0 else { return }
        let now = Date().timeIntervalSince1970
        let hasVisibleAccount = confirmedActiveAccountId() > 0
        var isDup = false
        var corrId = ""
        var qSize: Int64 = 0

        pendingDeletionLock.lock()
        // Prune expired items first
        _pendingDeletions.removeAll { (now - $0.receivedAt) > kPendingDeletionTTL }
        if _pendingDeletions.contains(where: { $0.id == id && $0.peer == peer && $0.accountId == accountId }) {
            isDup = true
        } else {
            if _firstColdLaunchDeletionAt == 0 && !hasVisibleAccount {
                _firstColdLaunchDeletionAt = now
            }
            _pendingDeletionSeq &+= 1
            corrId = makeCorrId()
            _pendingDeletions.append(PendingDeletionItem(
                seq: _pendingDeletionSeq,
                id: id,
                peer: peer,
                accountId: accountId,
                receivedAt: now,
                source: source,
                corrId: corrId,
                mediaOperation: mediaOperation
            ))
            if _pendingDeletions.count > kMaxPendingDeletions {
                _pendingDeletions.removeFirst(_pendingDeletions.count - kMaxPendingDeletions)
            }
        }
        qSize = Int64(_pendingDeletions.count)
        pendingDeletionLock.unlock()

        if isDup {
            mxLog(logDebug, catAntiDelete, "PendingDeletionDuplicate", reason: source)
            return
        }
        if !hasVisibleAccount {
            mxLog(logDebug, catAntiDelete, "ColdLaunchDeletionReceived", reason: source, opId: corrId)
            mxLog(logDebug, catAntiDelete, "DeletionBeforeAccountConfirmed", reason: "account_unconfirmed", opId: corrId)
        }
        mxLog(logInfo, catAntiDelete, "PendingDeletionQueued", reason: source, count: qSize, opId: corrId)
        mxLog(logDebug, catAntiDelete, "PendingDeletionQueueSize", count: qSize)
    }

    private static func clearPendingDeletions(forAccountId accountId: Int64) {
        pendingDeletionLock.lock()
        _pendingDeletionEpoch &+= 1
        if accountId > 0 {
            _pendingDeletions.removeAll { $0.accountId == accountId || $0.accountId == 0 }
        } else {
            _pendingDeletions.removeAll()
        }
        pendingDeletionLock.unlock()
    }

    /// O(1) strict ownership resolution.
    /// - If `item.accountId > 0`: explicitly owned by that account.
    /// - If `item.accountId == 0` with multiple authorized accounts: a single local
    ///   snapshot in account A does NOT prove a peerless deletion wasn't for account B,
    ///   so return owner == -1 (`ambiguous_multi_account`).
    /// - If `item.accountId == 0` with a single authorized account (`activeAcc`):
    ///   verify in O(1) that `activeAcc` actually holds a scoped snapshot for `(peer, id)`.
    private static func resolveConfirmedOwnerLocked(for item: PendingDeletionItem, activeAcc: Int64, knownAccountCount: Int) -> (owner: Int64, peer: Int64)? {
        if item.accountId > 0 {
            if item.peer != 0 {
                let key = "\(item.accountId):\(item.peer):\(item.id)"
                guard _msgTextSnapshots[key] != nil else { return nil }
                return (item.accountId, item.peer)
            }
            if let entry = cloudSnapshotLocked(item.accountId, item.id),
               let p = (entry["peer"] as? NSNumber)?.int64Value, p != 0 {
                return (item.accountId, p)
            }
            return nil
        }

        // Strict multi-account isolation: never attribute an unscoped delete
        // solely because one account happens to have a cached message with the same id.
        if knownAccountCount > 1 {
            return (-1, item.peer)
        }

        guard activeAcc > 0 else { return nil }
        if item.peer < -1_000_000_000_000 {
            let key = "\(activeAcc):\(item.peer):\(item.id)"
            return (_msgTextSnapshots[key] != nil) ? (activeAcc, item.peer) : nil
        }
        if let entry = cloudSnapshotLocked(activeAcc, item.id),
           let ep = (entry["peer"] as? NSNumber)?.int64Value, ep != 0 {
            if item.peer != 0 && ep != item.peer { return nil }
            return (activeAcc, ep)
        }
        return nil
    }

    private static func flushPendingDeletions(reason: String) {
        pendingDeletionQueue.async {
            let activeAcc = confirmedActiveAccountId()
            guard activeAcc > 0 else { return }

            pendingDeletionLock.lock()
            guard !_pendingDeletions.isEmpty else {
                pendingDeletionLock.unlock()
                return
            }
            let epochAtStart = _pendingDeletionEpoch
            let snapshot = _pendingDeletions
            pendingDeletionLock.unlock()

            let mappedDistinctCount = accountMapQueue.sync { Set(_accountRecordToUserId.values).count }
            let liveCount = liveAccountIdsOnDisk()?.count
            let knownCount = liveCount ?? max(MxProtectionKnownAccountIds().count, mappedDistinctCount)
            let now = Date().timeIntervalSince1970
            var doneSeqs = Set<UInt64>()
            var toRecord: [(item: PendingDeletionItem, owner: Int64, peer: Int64)] = []

            for item in snapshot {
                if (now - item.receivedAt) > kPendingDeletionTTL {
                    doneSeqs.insert(item.seq)
                    mxTracePending(accountId: activeAcc, peer: item.peer, id: item.id, state: "expired", reason: "ttl_expired")
                    mxLog(logDebug, catAntiDelete, "NotificationSnapshotMissing", reason: "ttl_expired", opId: item.corrId)
                    mxLog(logDebug, catAntiDelete, "PendingDeletionExpired", reason: "ttl_expired", opId: item.corrId)
                    continue
                }
                let resolved = deletedQueue.sync {
                    resolveConfirmedOwnerLocked(for: item, activeAcc: activeAcc, knownAccountCount: knownCount)
                }
                guard let res = resolved else {
                    // Snapshot may still arrive from NSE import; keep until TTL.
                    mxTracePending(accountId: activeAcc, peer: item.peer, id: item.id, state: "waiting", reason: "no_scoped_snapshot")
                    continue
                }
                doneSeqs.insert(item.seq)
                if res.owner == -1 {
                    mxTracePending(accountId: activeAcc, peer: item.peer, id: item.id, state: "ambiguous", reason: "multi_account_unscoped_delete")
                    mxLog(logDebug, catAntiDelete, "AccountOwnershipAmbiguous", reason: "multi_account_unscoped_delete", opId: item.corrId)
                    mxLog(logDebug, catAntiDelete, "PendingDeletionRejected", reason: "ambiguous_multi_account", opId: item.corrId)
                    continue
                }
                mxTracePending(accountId: res.owner, peer: res.peer, id: item.id, state: "owner_confirmed", reason: reason)
                mxLog(logDebug, catAntiDelete, "AccountOwnershipConfirmed", reason: reason, opId: item.corrId)
                mxLog(logDebug, catAntiDelete, "NotificationSnapshotMatched", reason: "scoped_snapshot", opId: item.corrId)
                toRecord.append((item, res.owner, res.peer))
            }

            pendingDeletionLock.lock()
            // Remove ONLY items whose exact monotonic `seq` finished processing.
            // Newly added items (even with the same id/peer) stay intact.
            _pendingDeletions.removeAll { doneSeqs.contains($0.seq) }
            let epochChanged = (_pendingDeletionEpoch != epochAtStart)
            let remaining = Int64(_pendingDeletions.count)
            pendingDeletionLock.unlock()

            mxLog(logDebug, catAntiDelete, "PendingDeletionQueueSize", count: remaining)

            // Abort side effects if logout/clear happened while resolving snapshot.
            guard !epochChanged, confirmedActiveAccountId() == activeAcc else { return }

            for rec in toRecord {
                let globalOn = UserDefaults.standard.bool(forKey: "MxAntiRevoke") ||
                               UserDefaults.standard.bool(forKey: "MxAntiAutoDelete")
                guard globalOn,
                      MxProtectionShouldProtectDelete(rec.owner, rec.peer),
                      isDeletedScopeAllowed(peer: rec.peer),
                      !isPeerSkippedForDeleted(rec.peer) else {
                    mxTracePending(accountId: rec.owner, peer: rec.peer, id: rec.item.id, state: "rejected", reason: "protection_disabled")
                    mxLog(logDebug, catAntiDelete, "PendingDeletionRejected", reason: "protection_disabled", opId: rec.item.corrId)
                    mxLog(logDebug, catUI, "DeferredBannerSuppressed", reason: "protection_disabled", opId: rec.item.corrId)
                    continue
                }

                // Single path for journal write + banner decision (NO double enqueueLaunchBanner!).
                rememberDeletion(accountId: rec.owner, peer: rec.peer, id: rec.item.id)
                let outcome = recordDeletedLogEntry(
                    id: rec.item.id,
                    peer: rec.peer,
                    owner: rec.owner,
                    deletedAt: rec.item.receivedAt,
                    isDeferred: true,
                    mediaOperation: rec.item.mediaOperation
                )
                switch outcome {
                case .inserted:
                    mxLog(logInfo, catAntiDelete, "DeferredDeletionMatched", reason: rec.item.source, opId: rec.item.corrId)
                    mxLog(logInfo, catAntiDelete, "DeferredJournalEntryCreated", reason: rec.item.source, opId: rec.item.corrId)
                    mxLog(logInfo, catAntiDelete, "PendingDeletionProcessed", reason: reason, opId: rec.item.corrId)
                case .upgradedPending:
                    mxLog(logInfo, catAntiDelete, "DeferredDeletionMatched", reason: rec.item.source, opId: rec.item.corrId)
                    mxLog(logInfo, catAntiDelete, "DeferredJournalEntryUpdated", reason: rec.item.source, opId: rec.item.corrId)
                    mxLog(logInfo, catAntiDelete, "PendingDeletionProcessed", reason: reason, opId: rec.item.corrId)
                case .duplicate:
                    mxLog(logDebug, catAntiDelete, "DeferredJournalDuplicatePrevented", reason: rec.item.source, opId: rec.item.corrId)
                case .pendingText:
                    mxLog(logDebug, catAntiDelete, "NotificationSnapshotMissing", reason: "still_pending", opId: rec.item.corrId)
                case .rejectedPolicy, .rejectedAccount:
                    mxLog(logDebug, catAntiDelete, "DeferredJournalEntryRejected", reason: "policy_or_account", opId: rec.item.corrId)
                }
            }
        }
    }

    // UI visibility checks must not enqueue new deletion events.
    @objc static func shouldKeepDeletedId(_ id: Int32, peer: Int64) -> Bool {
        protectedDeletionPeer(id: id, peer: peer, owner: confirmedActiveAccountId()) != nil
    }

    private static func protectedDeletionPeer(id: Int32, peer: Int64, owner: Int64) -> Int64? {
        guard id > 0, owner > 0 else { return nil }
        let resolved = resolveDeletedPeer(id: id, peer: peer, owner: owner)
        // Unresolved cloud ids can belong to a private chat or a group.
        if resolved == cloudScope && !isDeletedScopeAllowed(peer: -1) { return nil }
        guard MxProtectionShouldProtectDelete(owner, resolved),
              isDeletedScopeAllowed(peer: resolved),
              !isPeerSkippedForDeleted(resolved) else { return nil }
        return resolved
    }

    // Use one owner and peer for the policy, marker and journal. The visible
    // account may change while this response is being processed.
    private static func protectDeletion(id: Int32, peer: Int64, owner: Int64) -> Bool {
        guard let resolved = protectedDeletionPeer(id: id, peer: peer, owner: owner) else { return false }
        rememberDeletion(accountId: owner, peer: resolved, id: id)
        recordDeletedLogEntry(id: id, peer: resolved, owner: owner, mediaOperation: currentSavedMediaOperation())
        return true
    }

    @objc static func processRawDeletion(_ id: Int32, peer: Int64, networkContext: Any?) -> Bool {
        let gate = pushResponseAccountGate(networkContext)
        defer { popResponseAccountGate(gate) }
        let owner = accountIdForNetworkContext(networkContext)
        guard owner > 0 else { return false }
        let flags = featureFlags()
        guard flags.antiRevoke || flags.antiAutoDelete ||
              (flags.antiSelfDestruct && isSelfDestructingMessageId(id, peer: peer, owner: owner)) else { return false }
        return protectDeletion(id: id, peer: peer, owner: owner)
    }

    private static func rememberDeletion(accountId: Int64, peer: Int64, id: Int32) {
        guard accountId > 0 else { return }
        let key = "\(accountId):\(id)"
        deletedIdsLock.lock()
        guard _deletedIds[key, default: []].insert(peer).inserted else {
            deletedIdsLock.unlock()
            return
        }
        if _deletedIds.count > 1000 {
            let oldest = _deletedIds.keys.filter { $0 != key }.min {
                deletedIdsKeyMessageId($0) < deletedIdsKeyMessageId($1)
            }
            if let oldest = oldest { _deletedIds.removeValue(forKey: oldest) }
        }
        _deletedIdsGeneration &+= 1
        let generation = _deletedIdsGeneration
        let snapshot = _deletedIds
        deletedIdsLock.unlock()
        scheduleDeletedIdsPersist(snapshot, generation: generation)
    }

    /// Extracts the numeric message id from a `"accountId:id"` key without
    /// allocating substrings/splits. Mirrors the previous split-based eviction
    /// ordering exactly (numeric id, smallest first).
    private static func deletedIdsKeyMessageId(_ key: String) -> Int32 {
        guard let colon = key.lastIndex(of: ":") else { return 0 }
        let start = key.index(after: colon)
        guard start < key.endIndex else { return 0 }
        var value: Int64 = 0
        for ch in key[start...] {
            guard let digit = ch.wholeNumberValue, digit >= 0, digit <= 9 else { return 0 }
            value = value * 10 + Int64(digit)
            if value >= Int64(Int32.max) { return Int32.max }
        }
        return Int32(value)
    }

    /// Serialises MxDeletedMsgIdsByAccount off the hot path. Runs only on
    /// deletedIdsPersistQueue; coalesces bursts to the latest generation so a
    /// late older snapshot can never overwrite a newer one.
    private static func scheduleDeletedIdsPersist(_ snapshot: [String: Set<Int64>], generation: UInt64) {
        deletedIdsPersistQueue.async {
            if let pending = _deletedIdsPersistPending, pending.generation > generation {
                return
            }
            _deletedIdsPersistPending = (snapshot, generation)
            if _deletedIdsPersistInFlight { return }
            _deletedIdsPersistInFlight = true
            while let pending = _deletedIdsPersistPending {
                _deletedIdsPersistPending = nil
                if pending.generation <= _deletedIdsPersistWrittenGeneration { continue }
                var saved = [String: [NSNumber]]()
                saved.reserveCapacity(pending.snapshot.count)
                for (key, scopes) in pending.snapshot {
                    saved[key] = scopes.map { NSNumber(value: $0) }
                }
                UserDefaults.standard.set(saved, forKey: udKey)
                _deletedIdsPersistWrittenGeneration = pending.generation
            }
            _deletedIdsPersistInFlight = false
        }
    }

    private static var isRu: Bool {
        if let saved = UserDefaults.standard.string(forKey: "MxLanguage") {
            return saved == "ru"
        }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("ru") == true
    }

    private static let kDeletedLogKey = "MxDeletedMessagesLog"
    private static let kEditedLogKey = "MxEditedMessagesLog"
    private static let kSkipDeletedPeersKey = "MxSkipDeletedPeers"
    private static let kMsgSnapshotsKey = "MxMsgSnapshots"
    private static var _snapshotPersistScheduled = false

    private static let mxDataDir: URL? = {
        let fm = FileManager.default
        guard let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = appSup.appendingPathComponent("mx_data", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }()

    // MARK: - Centralized MX Debug Logger bridge (via tgapiC)
    private static let logErr: Int32 = 0
    private static let logWarn: Int32 = 1
    private static let logInfo: Int32 = 2
    private static let logDebug: Int32 = 3
    private static let logVerbose: Int32 = 4

    private static let catCore: UInt32 = 1 << 0
    private static let catHooks: UInt32 = 1 << 1
    private static let catAntiEdit: UInt32 = 1 << 2
    private static let catAntiDelete: UInt32 = 1 << 3
    private static let catMedia: UInt32 = 1 << 6
    private static let catUI: UInt32 = 1 << 10
    private static let catStorage: UInt32 = 1 << 11
    private static let catPerf: UInt32 = 1 << 13
    private static let catTLParser: UInt32 = 1 << 15
    private static let catNSE: UInt32 = 1 << 16

    private static let tlOutcomeParsedOK: Int32 = 0
    private static let tlOutcomeTransportSkipped: Int32 = 1
    private static let tlOutcomeUnsupportedSkipped: Int32 = 2
    private static let tlOutcomeParseError: Int32 = 3
    private static let tlOutcomeUnknownCtor: Int32 = 4
    private static let tlOutcomeMalformed: Int32 = 5
    private static let tlOutcomeUnexpected: Int32 = 6

    @inline(__always)
    private static func mxLog(_ level: Int32,
                              _ category: UInt32,
                              _ event: StaticString,
                              reason: String? = nil,
                              code: String? = nil,
                              durMs: Double = -1.0,
                              count: Int64 = Int64.min,
                              opId: String? = nil) {
        guard MxDebugLogShouldLog(level, category) else { return }
        event.withUTF8Buffer { evtBuf in
            let evtPtr = String(decoding: evtBuf, as: UTF8.self)
            evtPtr.withCString { eC in
                let callWith: (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = { rC, cC, oC in
                    MxDebugLogEvent(level, category, eC, rC, cC, durMs, count, oC)
                }
                let runOp: (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = { rC, cC in
                    if let o = opId {
                        o.withCString { oC in callWith(rC, cC, oC) }
                    } else {
                        callWith(rC, cC, nil)
                    }
                }
                if let r = reason, let c = code {
                    r.withCString { rC in c.withCString { cC in runOp(rC, cC) } }
                } else if let r = reason {
                    r.withCString { rC in runOp(rC, nil) }
                } else if let c = code {
                    c.withCString { cC in runOp(nil, cC) }
                } else {
                    runOp(nil, nil)
                }
            }
        }
    }

    // MARK: - Cold-delete trace bridge (Test Recorder scenario 3)

    private static func mxTraceResolvePeer(id: Int32, peer: Int64, accountId: Int64) -> Int64 {
        if peer != 0 { return peer }
        let primaryAcc = accountId > 0 ? accountId : currentAccountId()
        let fallbackAcc = currentAccountId()
        var resolved: Int64 = 0
        deletedQueue.sync {
            if primaryAcc > 0, let entry = cloudSnapshotLocked(primaryAcc, id),
               let p = (entry["peer"] as? NSNumber)?.int64Value, p != 0 {
                resolved = p
                return
            }
            if fallbackAcc > 0, fallbackAcc != primaryAcc, let entry = cloudSnapshotLocked(fallbackAcc, id),
               let p = (entry["peer"] as? NSNumber)?.int64Value, p != 0 {
                resolved = p
                return
            }
            let targetAcc = primaryAcc > 0 ? primaryAcc : fallbackAcc
            guard targetAcc > 0 else { return }
            for (key, _) in _msgTextSnapshots {
                let parts = key.split(separator: ":")
                guard parts.count == 3,
                      Int64(parts[0]) == targetAcc,
                      Int32(parts[2]) == id,
                      let p = Int64(parts[1]), p != 0 else { continue }
                resolved = p
                return
            }
            for entry in _deletedLogCache {
                let acc = (entry["accountId"] as? NSNumber)?.int64Value ?? 0
                let eid = (entry["id"] as? NSNumber)?.int32Value ?? 0
                if acc == targetAcc, eid == id,
                   let p = (entry["peer"] as? NSNumber)?.int64Value, p != 0 {
                    resolved = p
                    return
                }
            }
        }
        return resolved
    }

    private static func mxTraceOp(accountId: Int64, peer: Int64, id: Int32, role: String? = nil) -> String? {
        guard MxTestRecorderIsActive() else { return nil }
        let resolvedPeer = mxTraceResolvePeer(id: id, peer: peer, accountId: accountId)
        if let role = role {
            var op: String?
            role.withCString { rC in
                op = MxTestRecorderRegisterMessage(accountId, resolvedPeer, id, rC)
            }
            if let op = op, !op.isEmpty { return op }
        }
        return MxTestRecorderRegisterMessage(accountId, resolvedPeer, id, nil)
    }

    private static func mxTraceDelete(accountId: Int64,
                                      peer: Int64,
                                      id: Int32,
                                      source: String,
                                      container: String,
                                      owner: String,
                                      policy: String,
                                      hookOut: String,
                                      modified: Bool,
                                      didParse: Bool) {
        guard MxTestRecorderIsActive() else { return }
        let op = mxTraceOp(accountId: accountId, peer: peer, id: id)
        source.withCString { sC in
            container.withCString { cC in
                owner.withCString { oC in
                    policy.withCString { pC in
                        hookOut.withCString { hC in
                            if let op = op, !op.isEmpty {
                                op.withCString { opC in
                                    MxTestRecorderTraceDelete(opC, sC, cC, oC, pC, hC, modified ? 1 : 0, didParse ? 1 : 0)
                                }
                            } else {
                                MxTestRecorderTraceDelete(nil, sC, cC, oC, pC, hC, modified ? 1 : 0, didParse ? 1 : 0)
                            }
                        }
                    }
                }
            }
        }
    }

    private static func mxTraceJournal(accountId: Int64,
                                       peer: Int64,
                                       id: Int32,
                                       outcome: String,
                                       textSource: String,
                                       status: String,
                                       hasText: Bool,
                                       deferred: Bool) {
        guard let op = mxTraceOp(accountId: accountId, peer: peer, id: id) else { return }
        op.withCString { opC in
            outcome.withCString { oC in
                textSource.withCString { tC in
                    status.withCString { sC in
                        MxTestRecorderTraceJournal(opC, oC, tC, sC, hasText ? 1 : 0, deferred ? 1 : 0)
                    }
                }
            }
        }
    }

    private static func mxTracePreview(accountId: Int64,
                                       peer: Int64,
                                       id: Int32,
                                       source: String,
                                       state: String,
                                       reconciled: Bool) {
        guard let op = mxTraceOp(accountId: accountId, peer: peer, id: id) else { return }
        op.withCString { opC in
            source.withCString { sC in
                state.withCString { stC in
                    MxTestRecorderTracePreview(opC, sC, stC, reconciled ? 1 : 0)
                }
            }
        }
    }

    private static func mxTraceHook(stage: String,
                                    source: String,
                                    path: String,
                                    container: String,
                                    didParse: Bool,
                                    modified: Bool) {
        guard MxTestRecorderIsActive() else { return }
        stage.withCString { stC in
            source.withCString { sC in
                path.withCString { pC in
                    container.withCString { cC in
                        MxTestRecorderTraceHook(stC, sC, pC, cC, didParse ? 1 : 0, modified ? 1 : 0)
                    }
                }
            }
        }
    }

    private static func mxTraceNSEProbe(op: String,
                                        phase: String,
                                        locKey: String,
                                        msgId: String,
                                        accountId: String,
                                        peerId: String,
                                        messagesField: String,
                                        payload: String,
                                        body: String,
                                        accountMap: String,
                                        accountNs: String,
                                        policy: String,
                                        deleteType: String,
                                        ids: String,
                                        extraOp: String) {
        guard MxTestRecorderIsActive() else { return }
        op.withCString { oC in
            phase.withCString { phC in
                locKey.withCString { lC in
                    msgId.withCString { mC in
                        accountId.withCString { aC in
                            peerId.withCString { pC in
                                messagesField.withCString { msC in
                                    payload.withCString { plC in
                                        body.withCString { bC in
                                            accountMap.withCString { amC in
                                                accountNs.withCString { anC in
                                                    policy.withCString { poC in
                                                        deleteType.withCString { dtC in
                                                            ids.withCString { iC in
                                                                extraOp.withCString { eC in
                                                                    MxTestRecorderTraceNSEProbe(oC, phC, lC, mC, aC, pC, msC, plC, bC, amC, anC, poC, dtC, iC, eC)
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func mxTraceNSEEvent(op: String, event: String, reason: String, count: Int64) {
        guard MxTestRecorderIsActive() else { return }
        op.withCString { oC in
            event.withCString { eC in
                reason.withCString { rC in
                    MxTestRecorderTraceNSEEvent(oC, eC, rC, count)
                }
            }
        }
    }

    private static func mxTracePending(accountId: Int64, peer: Int64, id: Int32, state: String, reason: String) {
        guard let op = mxTraceOp(accountId: accountId, peer: peer, id: id) else { return }
        op.withCString { opC in
            state.withCString { sC in
                reason.withCString { rC in
                    MxTestRecorderTracePending(opC, sC, rC)
                }
            }
        }
    }

    private static func mxTLContainerToken(_ result: Any) -> String {
        if let updates = result as? Api.Updates {
            switch updates {
            case .updates: return "Updates.updates"
            case .updateShort: return "Updates.updateShort"
            case .updateShortMessage: return "Updates.updateShortMessage"
            case .updateShortChatMessage: return "Updates.updateShortChatMessage"
            case .updateShortSentMessage: return "Updates.updateShortSentMessage"
            case .updatesCombined: return "Updates.updatesCombined"
            default: return "Updates.other"
            }
        }
        if let difference = result as? Api.updates.Difference {
            switch difference {
            case .difference: return "updates.Difference.difference"
            case .differenceSlice: return "updates.Difference.slice"
            case .differenceEmpty: return "updates.Difference.empty"
            default: return "updates.Difference.other"
            }
        }
        if let channelDifference = result as? Api.updates.ChannelDifference {
            switch channelDifference {
            case .channelDifference: return "updates.ChannelDifference.channelDifference"
            case .channelDifferenceEmpty: return "updates.ChannelDifference.empty"
            case .channelDifferenceTooLong: return "updates.ChannelDifference.tooLong"
            default: return "updates.ChannelDifference.other"
            }
        }
        if result is Api.Update { return "Update" }
        if result is Api.Message { return "Message" }
        return "other"
    }

    private static func mxTraceRelevantContainer(_ token: String) -> Bool {
        return token.hasPrefix("Updates") || token.hasPrefix("updates") || token == "Update"
    }

    private static func mxLoadJSON<T>(_ name: String, udKey: String, as type: T.Type, fallback: T) -> T {
        let start = CFAbsoluteTimeGetCurrent()
        if let url = mxDataDir?.appendingPathComponent(name) {
            do {
                let data = try Data(contentsOf: url)
                if let obj = try JSONSerialization.jsonObject(with: data) as? T {
                    let dur = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
                    mxLog(logDebug, catStorage, "JSON loaded", durMs: dur, count: Int64(data.count))
                    return obj
                }
            } catch let err as NSError {
                if err.domain != NSCocoaErrorDomain || err.code != NSFileReadNoSuchFileError {
                    mxLog(logWarn, catStorage, "JSON load failed", code: "E\(err.code)")
                }
            }
        }
        if !udKey.isEmpty, let udObj = UserDefaults.standard.object(forKey: udKey) as? T {
            let wrote = mxWriteJSONNow(udObj, name: name)
            var verified = false
            if wrote, let url = mxDataDir?.appendingPathComponent(name),
               let data = try? Data(contentsOf: url),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                verified = (obj as? T) != nil
            }
            if verified {
                UserDefaults.standard.removeObject(forKey: udKey)
                mxLog(logInfo, catStorage, "JSON migrated from defaults")
            } else {
                mxLog(logWarn, catStorage, "JSON migration deferred", reason: "write_or_verify_failed")
            }
            return udObj
        }
        return fallback
    }

    // MARK: - Async JSON persistence

    private struct MxPendingJSONWrite {
        let obj: Any
        let generation: UInt64
    }

    // Single serial utility queue for every JSON/file write that used to run
    // inside deletedQueue/editQueue/peerNameQueue barriers. Producers only
    // enqueue an immutable COW snapshot; the newest generation per file wins
    // (coalescing), and .atomic keeps the previous file valid on a crash.
    private static let mxIOQueue = DispatchQueue(label: "com.mx.io.persist", qos: .utility)
    private static let mxIOLock = NSLock()
    private static var mxIOPending: [String: MxPendingJSONWrite] = [:]
    private static var mxIOGeneration: [String: UInt64] = [:]
    private static var mxIOWrittenGeneration: [String: UInt64] = [:]
    private static var mxIOWorkerActive = false

    @discardableResult
    private static func mxWriteJSONNow(_ obj: Any, name: String) -> Bool {
        guard let url = mxDataDir?.appendingPathComponent(name),
              JSONSerialization.isValidJSONObject(obj) else { return false }
        let start = CFAbsoluteTimeGetCurrent()
        do {
            let data = try JSONSerialization.data(withJSONObject: obj, options: [])
            try data.write(to: url, options: .atomic)
            let dur = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            if dur > 50.0 {
                mxLog(logWarn, catPerf, "Slow JSON write", durMs: dur, count: Int64(data.count))
            } else {
                mxLog(logVerbose, catStorage, "JSON saved", durMs: dur, count: Int64(data.count))
            }
            return true
        } catch let err as NSError {
            mxLog(logErr, catStorage, "Write failed", code: "E\(err.code)")
            return false
        }
    }

    /// Synchronous write for one-time migrations outside any hot path.
    private static func mxSaveJSON(_ obj: Any, name: String) {
        _ = mxWriteJSONNow(obj, name: name)
    }

    /// Schedules a snapshot for writing off the caller's barrier. The caller
    /// passes a COW value snapshot taken at the moment of mutation.
    @discardableResult
    private static func mxScheduleJSONSave(_ obj: Any, name: String) -> UInt64 {
        mxIOLock.lock()
        let generation = (mxIOGeneration[name] ?? 0) &+ 1
        mxIOGeneration[name] = generation
        mxIOPending[name] = MxPendingJSONWrite(obj: obj, generation: generation)
        let startWorker = !mxIOWorkerActive
        if startWorker { mxIOWorkerActive = true }
        mxIOLock.unlock()
        if startWorker {
            mxIOQueue.async { mxDrainIOWrites() }
        }
        return generation
    }

    /// Schedules a file operation (e.g. removing a directory) after pending
    /// JSON writes have been flushed on the same serial queue.
    private static func mxScheduleIOBlock(_ block: @escaping () -> Void) {
        mxIOQueue.async {
            mxDrainIOWrites()
            block()
        }
    }

    private static func mxDrainIOWrites() {
        while true {
            mxIOLock.lock()
            if mxIOPending.isEmpty {
                mxIOWorkerActive = false
                mxIOLock.unlock()
                return
            }
            let batch = mxIOPending
            mxIOPending.removeAll(keepingCapacity: true)
            mxIOLock.unlock()
            for (name, write) in batch {
                mxIOLock.lock()
                let written = mxIOWrittenGeneration[name] ?? 0
                mxIOLock.unlock()
                guard write.generation > written else { continue }
                if mxWriteJSONNow(write.obj, name: name) {
                    mxIOLock.lock()
                    if write.generation > (mxIOWrittenGeneration[name] ?? 0) {
                        mxIOWrittenGeneration[name] = write.generation
                    }
                    mxIOLock.unlock()
                }
            }
        }
    }

    /// Flushes queued JSON writes before the app is suspended. Called from the
    /// main app's UIApplicationDidEnterBackgroundNotification observer.
    @objc static func flushPendingWrites() {
        let semaphore = DispatchSemaphore(value: 0)
        mxIOQueue.async {
            mxDrainIOWrites()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 2.0)
    }

    private static let nseStatNotificationsReceived: Int32 = 0
    private static let nseStatCacheWritesCompleted: Int32 = 1
    private static let nseStatCacheEntriesImported: Int32 = 2
    private static let nseStatImportDeferred: Int32 = 3
    private static let nseStatImportRetries: Int32 = 4
    private static let nseStatNamespaceMismatches: Int32 = 5
    private static let nseStatAccountMismatches: Int32 = 6
    private static let nseStatOwnAccountUnavailable: Int32 = 7
    private static let nseStatDuplicatesSkipped: Int32 = 8
    private static let nseStatExpiredDropped: Int32 = 9
    private static let nseStatRejectedEntries: Int32 = 10
    private static let nseStatLateReconciliations: Int32 = 11
    private static let nseStatAccountContextReceived: Int32 = 12
    private static let nseStatAccountObjectResolved: Int32 = 13
    private static let nseStatAccountRecordIdResolved: Int32 = 14
    private static let nseStatAccountUserIdResolved: Int32 = 15
    private static let nseStatMappingsAvailable: Int32 = 16
    private static let nseStatMappingsCreated: Int32 = 17
    private static let nseStatMappingsRestored: Int32 = 18
    private static let nseStatMappingsUpdated: Int32 = 19
    private static let nseStatMappingLookupSuccess: Int32 = 20
    private static let nseStatMappingLookupFailure: Int32 = 21
    private static let nseStatPendingCacheEntries: Int32 = 22
    private static let nseStatUniqueDeferredEntries: Int32 = 23
    private static let nseStatImportAttempts: Int32 = 24
    private static let nseStatImportSuccess: Int32 = 25
    private static let accStatRecognized: Int32 = 0
    private static let accStatSwitches: Int32 = 1
    private static let accStatScopedDeleted: Int32 = 2
    private static let accStatScopedEdited: Int32 = 3
    private static let accStatLegacyUnscoped: Int32 = 4
    private static let accStatCrossAccountExcluded: Int32 = 5
    private static let accStatScopedClearOps: Int32 = 6
    private static let accStatRefreshFailures: Int32 = 7

    private static var _uniqueDeferredKeys = Set<String>()
    private static var _mappingsRestoredLogged = false

    private static var _msgTextSnapshots: [String: String] = {
        return mxLoadJSON("msg_snapshots_v2.json", udKey: "", as: [String: String].self, fallback: [:])
    }()
    private static var _msgTextSources = [String: String]()
    // Only the sender reference is cached. Resolve the name when creating a journal entry.
    private static var groupAuthors = mxLoadJSON("msg_authors.json", udKey: "", as: [String: NSNumber].self, fallback: [:])
    private static var groupAuthorsDirty = false
    // Pending previews stay in memory. Only the deleted journal entry owns a persistent copy.
    private static var pendingPhotoPreviews = [String: String]()
    private static let photoPreviewsKey = "MxSavePhotoPreviews"
    private static let photoPreviewsDirName = "photo_previews"
    private static var pendingPhotoRefs: [String: [String: Any]] = {
        guard UserDefaults.standard.bool(forKey: photoPreviewsKey) else { return [:] }
        return mxLoadJSON("pending_photo_refs.json", udKey: "", as: [String: [String: Any]].self, fallback: [:])
    }()
    // Opt-in copies of media from deleted/expiring messages. Files stay in
    // mx_data/media and are never uploaded, logged or included in backups.
    private static let savedMediaKey = "MxSaveProtectedMedia"
    private static let savedMediaDirName = "media"
    private static let maxSavedMediaBytes = 50 * 1024 * 1024
    private static let savedMediaLifecycle = MxSavedMediaLifecycle()
    private static var pendingMediaRefs: [String: [String: Any]] = {
        guard UserDefaults.standard.bool(forKey: savedMediaKey) else { return [:] }
        return mxLoadJSON("pending_media_refs.json", udKey: "", as: [String: [String: Any]].self, fallback: [:])
    }()

    private static var photoPreviewsDir: URL? {
        guard let base = mxDataDir else { return nil }
        return base.appendingPathComponent(photoPreviewsDirName, isDirectory: true)
    }

    private static var savedMediaDir: URL? {
        guard let base = mxDataDir else { return nil }
        return base.appendingPathComponent(savedMediaDirName, isDirectory: true)
    }

    private static let photoPreviewEpochLock = NSLock()
    private static var photoPreviewEpoch: UInt64 = 0

    private static func currentPhotoPreviewEpoch() -> UInt64 {
        photoPreviewEpochLock.lock()
        defer { photoPreviewEpochLock.unlock() }
        return photoPreviewEpoch
    }

    private static func photoPreviewEpochIsCurrent(_ epoch: UInt64) -> Bool {
        return UserDefaults.standard.bool(forKey: photoPreviewsKey) && currentPhotoPreviewEpoch() == epoch
    }

    private static func photoPreviewFileName(_ value: Any?) -> String? {
        guard let ref = value as? String, ref.hasPrefix("file:") else { return nil }
        let name = String(ref.dropFirst(5))
        guard !name.isEmpty, name.count <= 160, !name.contains("/"),
              !name.contains("\\"), !name.contains("..") else { return nil }
        return name
    }

    // Called under deletedQueue's barrier. Bump before scheduling deletion;
    // new copies capture their epoch under that queue and are ordered after it.
    private static func cleanupPhotoPreviewsLocked() {
        photoPreviewEpochLock.lock()
        photoPreviewEpoch &+= 1
        photoPreviewEpochLock.unlock()
        let retained = Set(_deletedLogCache.compactMap { photoPreviewFileName($0["photoPreview"]) })
        guard let dir = photoPreviewsDir else { return }
        mxScheduleIOBlock {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            for name in files where !retained.contains(name) {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    private static func dropPendingPhotoRefsLocked(accountId: Int64, peer: Int64? = nil) {
        let prefix = peer.map { "\(accountId):\($0):" } ?? "\(accountId):"
        pendingPhotoPreviews = pendingPhotoPreviews.filter { !$0.key.hasPrefix(prefix) }
        pendingPhotoRefs = pendingPhotoRefs.filter { !$0.key.hasPrefix(prefix) }
        mxScheduleJSONSave(pendingPhotoRefs, name: "pending_photo_refs.json")
    }

    private static func isSafePhotoSizeSpec(_ spec: String) -> Bool {
        guard !spec.isEmpty, spec.count <= 16 else { return false }
        for scalar in spec.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) ||
                     (v >= 0x61 && v <= 0x7A) || v == 0x5F
            if !ok { return false }
        }
        return true
    }

    private static func photoRef(_ media: Api.MessageMedia?) -> [String: Any]? {
        guard case let .messageMediaPhoto(item)? = media, item.ttlSeconds == nil, item.video == nil,
              (item.flags & (1 << 3)) == 0, case let .photo(photo)? = item.photo,
              photo.id != 0, photo.dcId > 0 else { return nil }
        var types = [String]()
        for size in photo.sizes {
            switch size {
            case let .photoSize(s):
                if isSafePhotoSizeSpec(s.type) && !types.contains(s.type) { types.append(s.type) }
            case let .photoSizeProgressive(s):
                if isSafePhotoSizeSpec(s.type) && !types.contains(s.type) { types.append(s.type) }
            case let .photoCachedSize(s):
                if isSafePhotoSizeSpec(s.type) && !types.contains(s.type) { types.append(s.type) }
            default: break
            }
        }
        return ["id": NSNumber(value: photo.id), "dc": NSNumber(value: photo.dcId), "sizes": types]
    }

    private static func supportedImageExtension(_ data: Data) -> String? {
        if data.count >= 3 && data[0] == 0xff && data[1] == 0xd8 && data[2] == 0xff { return "jpg" } // JPEG
        if data.count >= 8 && data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) { return "png" } // PNG
        if data.count >= 12 && data[0] == 0x52 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x46 &&
           data[8] == 0x57 && data[9] == 0x45 && data[10] == 0x42 && data[11] == 0x50 { return "webp" } // WEBP
        return nil
    }

    private static func isSupportedImageData(_ data: Data) -> Bool {
        return supportedImageExtension(data) != nil
    }

    // Cache of resolved Postbox media directories per account. Guarded by
    // accountMapQueue (same queue as the record-id mapping). Invalidated when
    // the mapping changes or is cleared; lazily rescanned on a lookup miss.
    private static var _postboxMediaDirsCache: [Int64: [URL]] = [:]

    private static func clearPostboxMediaDirsCacheLocked() {
        _postboxMediaDirsCache.removeAll()
        invalidatePostboxAvatarCache()
    }

    private static func postboxMediaDirs(forAccountId accountId: Int64, forceRefresh: Bool = false) -> [URL] {
        guard accountId > 0 else { return [] }
        if !forceRefresh {
            let cached: [URL]? = accountMapQueue.sync {
                if let hit = _postboxMediaDirsCache[accountId], !hit.isEmpty { return hit }
                return nil
            }
            if let cached = cached { return cached }
        }
        let recordId = accountMapQueue.sync {
            _accountRecordToUserId.first(where: { $0.value == accountId })?.key
        }
        guard let recId = recordId, recId != 0 else { return [] }
        let unsignedName = "account-\(UInt64(bitPattern: recId))"
        let signedName = "account-\(recId)"
        let folderNames = unsignedName == signedName ? [unsignedName] : [unsignedName, signedName]

        let fm = FileManager.default
        var roots = [URL]()
        let bundleId = Bundle.main.bundleIdentifier ?? "app.swiftgram.ios"
        if let grp = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.\(bundleId)") {
            roots.append(grp)
        }
        if let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            roots.append(appSup)
        }
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots.append(docs)
        }
        var out = [URL]()
        for root in roots {
            let tgData = root.appendingPathComponent("telegram-data", isDirectory: true)
            for fname in folderNames {
                let mediaDir = tgData.appendingPathComponent(fname, isDirectory: true)
                    .appendingPathComponent("postbox", isDirectory: true)
                    .appendingPathComponent("media", isDirectory: true)
                if fm.fileExists(atPath: mediaDir.path) {
                    out.append(mediaDir)
                    let cacheDir = mediaDir.appendingPathComponent("cache", isDirectory: true)
                    if fm.fileExists(atPath: cacheDir.path) { out.append(cacheDir) }
                }
            }
        }
        if !out.isEmpty || forceRefresh {
            accountMapQueue.sync {
                if out.isEmpty {
                    _postboxMediaDirsCache.removeValue(forKey: accountId)
                } else {
                    _postboxMediaDirsCache[accountId] = out
                }
            }
        }
        return out
    }

    private static func persistPhotoPreviewFromPostbox(ref: [String: Any], accountId: Int64, peer: Int64, id: Int32, epoch: UInt64) -> String? {
        guard photoPreviewEpochIsCurrent(epoch), accountId > 0, id != 0,
              let photoId = (ref["id"] as? NSNumber)?.int64Value, photoId != 0,
              let dcId = (ref["dc"] as? NSNumber)?.int32Value, dcId > 0,
              let dir = photoPreviewsDir else { return nil }
        let declared = (ref["sizes"] as? [String]) ?? []
        var preferred = ["x", "m", "y", "w", "z", "s"]
        for t in declared where !t.isEmpty && !preferred.contains(t) { preferred.append(t) }
        let cachedDirs = postboxMediaDirs(forAccountId: accountId)
        if let hit = copyPhotoPreviewFromPostbox(mediaDirs: cachedDirs, preferred: preferred, dcId: dcId, photoId: photoId, accountId: accountId, peer: peer, id: id, dir: dir, epoch: epoch) {
            return hit
        }
        // Lazy revalidation: the Postbox directories may not have existed (or
        // may have changed) when the cache was populated.
        let refreshedDirs = postboxMediaDirs(forAccountId: accountId, forceRefresh: true)
        if refreshedDirs != cachedDirs {
            return copyPhotoPreviewFromPostbox(mediaDirs: refreshedDirs, preferred: preferred, dcId: dcId, photoId: photoId, accountId: accountId, peer: peer, id: id, dir: dir, epoch: epoch)
        }
        return nil
    }

    private static func copyPhotoPreviewFromPostbox(mediaDirs: [URL], preferred: [String], dcId: Int32, photoId: Int64, accountId: Int64, peer: Int64, id: Int32, dir: URL, epoch: UInt64) -> String? {
        let fm = FileManager.default
        let maxBytes = 8 * 1024 * 1024
        for mediaDir in mediaDirs {
            let basePath = mediaDir.standardizedFileURL.path + "/"
            for spec in preferred where isSafePhotoSizeSpec(spec) {
                let candidate = mediaDir.appendingPathComponent("telegram-cloud-photo-size-\(dcId)-\(photoId)-\(spec)")
                guard candidate.standardizedFileURL.path.hasPrefix(basePath),
                      let attrs = try? fm.attributesOfItem(atPath: candidate.path),
                      let fsize = (attrs[.size] as? NSNumber)?.intValue,
                      fsize > 32, fsize <= maxBytes,
                      (attrs[.type] as? FileAttributeType) == .typeRegular,
                      let data = try? Data(contentsOf: candidate, options: .mappedIfSafe),
                      let ext = supportedImageExtension(data),
                      isSupportedImageData(data) else { continue }
                let fileName = "\(accountId)_\(peer)_\(id)_\(photoId).\(ext)"
                let dest = dir.appendingPathComponent(fileName)
                // Serialize actual writes with cleanup, outside deletedQueue.
                return mxIOQueue.sync {
                    guard photoPreviewEpochIsCurrent(epoch) else { return nil }
                    do {
                        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                        try data.write(to: dest, options: .atomic)
                        guard photoPreviewEpochIsCurrent(epoch) else {
                            try? fm.removeItem(at: dest)
                            return nil
                        }
                        return "file:\(fileName)"
                    } catch {
                        return nil
                    }
                }
            }
        }
        return nil
    }

    // Telegram TinyThumbnail JPEG tables, Swiftgram/Telegram-iOS@25c6e3b6.
    private static let tinyJPEGHeader = Data(base64Encoded:
        "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDACgcHiMeGSgjISMtKygwPGRBPDc3PHtYXUlkkYCZlo+AjIqgtObDoKra" +
        "rYqMyP/L2u71////m8H////6/+b9//j/2wBDASstLTw1PHZBQXb4pYyl+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4" +
        "+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj4+Pj/wAARCAAAAAADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAA" +
        "AAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAk" +
        "M2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKT" +
        "lJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QA" +
        "HwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdh" +
        "cRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hp" +
        "anN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk" +
        "5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwA=")

    private static func tinyPreview(_ buffer: Buffer?) -> String? {
        guard let buffer = buffer, buffer.size > 3, buffer.size <= 2048,
              var jpeg = tinyJPEGHeader, jpeg.count > 166 else { return nil }
        let bytes = buffer.makeData()
        guard bytes[0] == 1, bytes[1] > 0, bytes[2] > 0 else { return nil }
        jpeg[164] = bytes[1]
        jpeg[166] = bytes[2]
        jpeg.append(contentsOf: bytes.dropFirst(3))
        jpeg.append(contentsOf: [0xff, 0xd9])
        return jpeg.base64EncodedString()
    }

    private static func photoPreview(_ media: Api.MessageMedia?) -> String? {
        guard case let .messageMediaPhoto(item)? = media, item.ttlSeconds == nil, item.video == nil,
              (item.flags & (1 << 3)) == 0, case let .photo(photo)? = item.photo else { return nil }
        var tiny: String?
        for size in photo.sizes {
            switch size {
            case let .photoCachedSize(cached) where cached.bytes.size <= 12 * 1024 &&
                cached.w > 0 && cached.w <= 256 && cached.h > 0 && cached.h <= 256:
                let bytes = cached.bytes.makeData()
                if bytes.starts(with: [0xff, 0xd8]) { return bytes.base64EncodedString() }
            case let .photoStrippedSize(stripped):
                tiny = tinyPreview(stripped.bytes)
            default: break
            }
        }
        return tiny
    }

    @objc static func clearPhotoPreviews() {
        deletedQueue.async(flags: .barrier) {
            pendingPhotoPreviews.removeAll()
            pendingPhotoRefs.removeAll()
            mxScheduleJSONSave([String: [String: Any]](), name: "pending_photo_refs.json")
            var changed = false
            for index in _deletedLogCache.indices {
                if _deletedLogCache[index].removeValue(forKey: "photoPreview") != nil { changed = true }
            }
            if changed { mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json") }
            cleanupPhotoPreviewsLocked()
        }
    }

    private static func bytesEqual(_ bytes: [UInt8], _ ascii: String, at offset: Int = 0) -> Bool {
        let target = Array(ascii.utf8)
        guard offset >= 0, bytes.count >= offset + target.count else { return false }
        for index in 0..<target.count where bytes[offset + index] != target[index] { return false }
        return true
    }

    private static func mediaMimeExtension(_ mime: String) -> String {
        switch mime.lowercased() {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        case "audio/ogg", "audio/opus": return "ogg"
        case "audio/mpeg": return "mp3"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/flac": return "flac"
        case "application/pdf": return "pdf"
        case "application/zip": return "zip"
        default: return ""
        }
    }

    private static func mediaFilePrefix(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 16)
        return data.isEmpty ? nil : data
    }

    private static func detectMediaExtension(_ prefix: Data, kind: String, mime: String, fileName: String) -> String? {
        let bytes = [UInt8](prefix)
        var ext: String?
        if bytes.count >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff {
            ext = "jpg"
        } else if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4e && bytes[3] == 0x47 &&
                  bytes[4] == 0x0d && bytes[5] == 0x0a && bytes[6] == 0x1a && bytes[7] == 0x0a {
            ext = "png"
        } else if bytes.count >= 12 && bytesEqual(bytes, "RIFF") && bytesEqual(bytes, "WEBP", at: 8) {
            ext = "webp"
        } else if bytesEqual(bytes, "GIF87a") || bytesEqual(bytes, "GIF89a") {
            ext = "gif"
        } else if bytesEqual(bytes, "OggS") {
            ext = "ogg"
        } else if bytesEqual(bytes, "fLaC") {
            ext = "flac"
        } else if bytesEqual(bytes, "ftyp", at: 4) {
            ext = (kind == "audio" || kind == "voice") ? "m4a" : "mp4"
        } else if bytes.count >= 4 && bytes[0] == 0x1a && bytes[1] == 0x45 && bytes[2] == 0xdf && bytes[3] == 0xa3 {
            ext = "webm"
        } else if bytes.count >= 12 && bytesEqual(bytes, "RIFF") && bytesEqual(bytes, "WAVE", at: 8) {
            ext = "wav"
        } else if bytesEqual(bytes, "ID3") {
            ext = "mp3"
        } else if bytes.count >= 2 && bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0 {
            ext = "mp3"
        } else if bytesEqual(bytes, "%PDF") {
            ext = "pdf"
        } else if bytes.count >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4b && bytes[2] == 0x03 && bytes[3] == 0x04 {
            ext = "zip"
        }
        if kind == "photo" || kind == "image" {
            guard let value = ext, ["jpg", "png", "webp", "gif"].contains(value) else { return nil }
            return value
        }
        if kind == "video" {
            guard let value = ext, ["mp4", "webm"].contains(value) else { return nil }
            return value
        }
        if kind == "voice" || kind == "audio" {
            guard let value = ext, ["ogg", "mp3", "m4a", "wav", "flac", "webm"].contains(value) else { return nil }
            return value
        }
        if let value = ext { return value }
        let nameExt = (fileName as NSString).pathExtension.lowercased()
        if !nameExt.isEmpty && nameExt.count <= 8 &&
           nameExt.allSatisfy({ $0.isLetter || $0.isNumber }) {
            return nameExt
        }
        let mimeExt = mediaMimeExtension(mime)
        if !mimeExt.isEmpty { return mimeExt }
        return "bin"
    }

    private static func copyVerifiedMediaFile(source: URL, dir: URL, baseName: String, kind: String,
                                             mime: String, fileName: String, ttl: Bool,
                                             ticket: MxSavedMediaLifecycle.Ticket) -> [String: Any]? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: source.path),
              let fsize = (attrs[.size] as? NSNumber)?.int64Value,
              fsize > 32, fsize <= Int64(maxSavedMediaBytes),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let prefix = mediaFilePrefix(source),
              let ext = detectMediaExtension(prefix, kind: kind, mime: mime, fileName: fileName) else { return nil }
        guard let dest = savedMediaLifecycle.copy(source: source, directory: dir, baseName: baseName,
            ext: ext, ticket: ticket, queue: mxIOQueue,
            enabled: { UserDefaults.standard.bool(forKey: savedMediaKey) }) else { return nil }
        var out: [String: Any] = [
            "mediaFile": "file:\(dest.lastPathComponent)",
            "mediaKind": kind,
            "mediaSize": NSNumber(value: fsize),
            "mediaTTL": NSNumber(value: ttl)
        ]
        if !mime.isEmpty { out["mediaMime"] = mime }
        return out
    }

    private static func copyProtectedMediaFromPostbox(mediaDirs: [URL], ref: [String: Any], kind: String,
                                                      ttl: Bool, accountId: Int64, peer: Int64,
                                                      id: Int32, dir: URL,
                                                      ticket: MxSavedMediaLifecycle.Ticket) -> [String: Any]? {
        if kind == "photo" || kind == "image" {
            guard let photoId = (ref["id"] as? NSNumber)?.int64Value, photoId != 0,
                  let dcId = (ref["dc"] as? NSNumber)?.int32Value, dcId > 0 else { return nil }
            let declared = (ref["sizes"] as? [String]) ?? []
            var preferred = ["x", "m", "y", "w", "z", "s"]
            for t in declared where !t.isEmpty && !preferred.contains(t) { preferred.append(t) }
            let baseName = "\(accountId)_\(peer)_\(id)_\(photoId)"
            for mediaDir in mediaDirs {
                for spec in preferred {
                    let candidate = mediaDir.appendingPathComponent("telegram-cloud-photo-size-\(dcId)-\(photoId)-\(spec)")
                    if let saved = copyVerifiedMediaFile(source: candidate, dir: dir, baseName: baseName,
                                                         kind: "photo", mime: "image/jpeg", fileName: "", ttl: ttl, ticket: ticket) {
                        return saved
                    }
                }
            }
            return nil
        }
        guard let docId = (ref["docId"] as? NSNumber)?.int64Value, docId != 0,
              let dcId = (ref["dc"] as? NSNumber)?.int32Value, dcId > 0 else { return nil }
        let mime = (ref["mime"] as? String) ?? ""
        let fileName = (ref["name"] as? String) ?? ""
        let baseName = "\(accountId)_\(peer)_\(id)_\(docId)"
        let candidateName = "telegram-cloud-document-\(dcId)-\(docId)"
        for mediaDir in mediaDirs {
            let candidate = mediaDir.appendingPathComponent(candidateName)
            if let saved = copyVerifiedMediaFile(source: candidate, dir: dir, baseName: baseName,
                                                 kind: kind, mime: mime, fileName: fileName, ttl: ttl, ticket: ticket) {
                return saved
            }
        }
        return nil
    }

    private static func persistProtectedMediaFromPostbox(ref: [String: Any], accountId: Int64, peer: Int64,
                                                         id: Int32, ticket: MxSavedMediaLifecycle.Ticket) -> [String: Any]? {
        guard savedMediaTicketIsCurrent(ticket), accountId == ticket.account, peer == ticket.peer,
              id == ticket.id, let dir = savedMediaDir else { return nil }
        let kind = (ref["kind"] as? String) ?? "document"
        let ttl = (ref["ttl"] as? NSNumber)?.boolValue ?? false
        let cachedDirs = postboxMediaDirs(forAccountId: accountId)
        if let hit = copyProtectedMediaFromPostbox(mediaDirs: cachedDirs, ref: ref, kind: kind, ttl: ttl,
                                                   accountId: accountId, peer: peer, id: id, dir: dir, ticket: ticket) {
            return hit
        }
        let refreshedDirs = postboxMediaDirs(forAccountId: accountId, forceRefresh: true)
        if refreshedDirs != cachedDirs {
            return copyProtectedMediaFromPostbox(mediaDirs: refreshedDirs, ref: ref, kind: kind, ttl: ttl,
                                                 accountId: accountId, peer: peer, id: id, dir: dir, ticket: ticket)
        }
        return nil
    }

    private static func protectedMediaRef(for media: Api.MessageMedia?) -> [String: Any]? {
        guard let media = media else { return nil }
        switch media {
        case let .messageMediaPhoto(item):
            if let videoDoc = item.video, case let .document(doc) = videoDoc, doc.id != 0, doc.dcId > 0 {
                return documentMediaRef(videoDoc, ttl: item.ttlSeconds != nil)
            }
            guard case let .photo(photo)? = item.photo, photo.id != 0, photo.dcId > 0 else { return nil }
            var types = [String]()
            for size in photo.sizes {
                switch size {
                case let .photoSize(s):
                    if !s.type.isEmpty && !types.contains(s.type) { types.append(s.type) }
                case let .photoSizeProgressive(s):
                    if !s.type.isEmpty && !types.contains(s.type) { types.append(s.type) }
                case let .photoCachedSize(s):
                    if !s.type.isEmpty && !types.contains(s.type) { types.append(s.type) }
                default: break
                }
            }
            return ["kind": "photo", "id": NSNumber(value: photo.id), "dc": NSNumber(value: photo.dcId),
                    "sizes": types, "ttl": NSNumber(value: item.ttlSeconds != nil)]
        case let .messageMediaDocument(item):
            guard let document = item.document else { return nil }
            return documentMediaRef(document, ttl: item.ttlSeconds != nil)
        default:
            return nil
        }
    }

    private static func documentMediaRef(_ document: Api.Document, ttl: Bool) -> [String: Any]? {
        guard case let .document(doc) = document, doc.id != 0, doc.dcId > 0 else { return nil }
        var isVideo = false
        var isVoice = false
        var isAudio = false
        var isSticker = false
        var fileName = ""
        for attr in doc.attributes {
            switch attr {
            case .documentAttributeVideo(_):
                isVideo = true
            case let .documentAttributeAudio(audio):
                if (Int(audio.flags) & Int(1 << 10)) != 0 { isVoice = true } else { isAudio = true }
            case .documentAttributeSticker(_):
                isSticker = true
            case let .documentAttributeFilename(nameData):
                fileName = nameData.fileName
            default:
                break
            }
        }
        let mime = doc.mimeType.lowercased()
        let kind: String
        if isVideo || mime.hasPrefix("video/") {
            kind = "video"
        } else if isVoice {
            kind = "voice"
        } else if isAudio || mime.hasPrefix("audio/") {
            kind = "audio"
        } else if isSticker {
            kind = "sticker"
        } else if mime.hasPrefix("image/") {
            kind = "image"
        } else {
            kind = "document"
        }
        var ref: [String: Any] = [
            "kind": kind,
            "docId": NSNumber(value: doc.id),
            "dc": NSNumber(value: doc.dcId),
            "size": NSNumber(value: doc.size),
            "mime": doc.mimeType,
            "ttl": NSNumber(value: ttl)
        ]
        if !fileName.isEmpty { ref["name"] = String(fileName.prefix(120)) }
        return ref
    }

    @objc static func savedMediaPath(forFileRef fileRef: String) -> String? {
        guard fileRef.hasPrefix("file:") else { return nil }
        let name = String(fileRef.dropFirst(5))
        guard !name.isEmpty, name.count <= 160,
              !name.contains("/"), !name.contains("\\"), !name.contains(".."),
              let dir = savedMediaDir else { return nil }
        let path = dir.appendingPathComponent(name).path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return path
    }

    private static func savedMediaTicket(account: Int64, peer: Int64, id: Int32,
                                         operation: MxSavedMediaLifecycle.Operation?) -> MxSavedMediaLifecycle.Ticket? {
        return savedMediaLifecycle.capture(account: account, peer: peer, id: id,
            enabled: UserDefaults.standard.bool(forKey: savedMediaKey), operation: operation)
    }

    private static func savedMediaTicketIsCurrent(_ ticket: MxSavedMediaLifecycle.Ticket?) -> Bool {
        return savedMediaLifecycle.isCurrent(ticket, enabled: UserDefaults.standard.bool(forKey: savedMediaKey))
    }

    // Caller owns deletedQueue's barrier. Invalidate pending producers as well
    // as copies already reading Postbox; a reused message ID gets a new epoch.
    private static func invalidateSavedMediaRecordsLocked(_ entries: [[String: Any]]) {
        var changed = false
        for entry in entries {
            guard let account = (entry["accountId"] as? NSNumber)?.int64Value, account > 0,
                  let peer = (entry["peer"] as? NSNumber)?.int64Value, peer != 0,
                  let id = (entry["id"] as? NSNumber)?.int32Value, id != 0 else { continue }
            savedMediaLifecycle.invalidate(account: account, peer: peer, id: id)
            let key = EditKey(accountId: account, peer: peer, id: id).storageKey
            if pendingMediaRefs.removeValue(forKey: key) != nil { changed = true }
        }
        if changed { mxScheduleJSONSave(pendingMediaRefs, name: "pending_media_refs.json") }
    }

    @objc static func clearSavedMedia() {
        deletedQueue.async(flags: .barrier) {
            savedMediaLifecycle.invalidateAll()
            pendingMediaRefs.removeAll()
            mxScheduleJSONSave([String: [String: Any]](), name: "pending_media_refs.json")
            if let dir = savedMediaDir {
                mxScheduleIOBlock {
                    try? FileManager.default.removeItem(at: dir)
                }
            }
            var changed = false
            for index in _deletedLogCache.indices {
                for key in ["mediaFile", "mediaKind", "mediaMime", "mediaSize", "mediaTTL"] {
                    if _deletedLogCache[index].removeValue(forKey: key) != nil { changed = true }
                }
            }
            if changed { mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json") }
        }
    }

    private static func removeMediaFiles(forEntries entries: [[String: Any]]) {
        guard let dir = savedMediaDir else { return }
        // Reference-aware cleanup: another retained journal row may share this file.
        let retained = Set(_deletedLogCache.compactMap { photoPreviewFileName($0["mediaFile"]) })
        var names = [String]()
        for entry in entries {
            guard let ref = entry["mediaFile"] as? String, ref.hasPrefix("file:") else { continue }
            let name = String(ref.dropFirst(5))
            if !name.isEmpty, name.count <= 160,
               !name.contains("/"), !name.contains("\\"), !name.contains("..") {
                if !retained.contains(name) { names.append(name) }
            }
        }
        guard !names.isEmpty else { return }
        mxScheduleIOBlock {
            let fm = FileManager.default
            for name in names {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    private static func removeMediaFiles(accountId: Int64, peer: Int64? = nil) {
        guard accountId > 0, let dir = savedMediaDir else { return }
        let prefix = (peer != nil && peer! != 0) ? "\(accountId)_\(peer!)_" : "\(accountId)_"
        mxScheduleIOBlock {
            let fm = FileManager.default
            if let items = try? fm.contentsOfDirectory(atPath: dir.path) {
                for item in items where item.hasPrefix(prefix) {
                    try? fm.removeItem(at: dir.appendingPathComponent(item))
                }
            }
        }
    }

    private static func dropPendingMediaRefs(accountId: Int64, peer: Int64? = nil) {
        savedMediaLifecycle.invalidate(account: accountId, peer: peer)
        let prefix = (peer != nil && peer! != 0) ? "\(accountId):\(peer!):" : "\(accountId):"
        let before = pendingMediaRefs.count
        pendingMediaRefs = pendingMediaRefs.filter { !$0.key.hasPrefix(prefix) }
        if pendingMediaRefs.count != before {
            mxScheduleJSONSave(pendingMediaRefs, name: "pending_media_refs.json")
        }
    }

    private static func rememberGroupAuthor(account: Int64, peer: Int64, id: Int32, sender: Int64) {
        guard account > 0, peer < 0, id != 0, sender > 0 else { return }
        guard MxProtectionShouldCacheMessage(account, peer) ||
              (isAntiEditEnabled && MxProtectionShouldProtectEdit(account, peer)) else { return }
        let key = EditKey(accountId: account, peer: peer, id: id).storageKey
        deletedQueue.async(flags: .barrier) {
            guard groupAuthors[key]?.int64Value != sender else { return }
            groupAuthors[key] = NSNumber(value: sender)
            if groupAuthors.count > 3000 {
                for old in groupAuthors.keys.prefix(600) where old != key {
                    groupAuthors.removeValue(forKey: old)
                }
            }
            groupAuthorsDirty = true
            scheduleSnapshotPersistLocked()
        }
    }

    private static func groupAuthor(account: Int64, peer: Int64, id: Int32) -> (name: String, id: Int64) {
        guard account > 0, peer < 0, account == confirmedActiveAccountId() else { return ("", 0) }
        let key = EditKey(accountId: account, peer: peer, id: id).storageKey
        guard let sender = deletedQueue.sync(execute: { groupAuthors[key] }),
              let info = cachedPeerInfo(forId: sender) else { return ("", 0) }
        let name = (info["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return (name, sender.int64Value) }
        if let username = info["username"], !username.isEmpty { return ("@\(username)", sender.int64Value) }
        return ("", 0)
    }

    private static func bannerTitle(_ author: String, _ chat: String) -> String {
        return author.isEmpty ? chat : "\(author) · \(chat)"
    }
    private static var _msgTextById: [String: [String: Any]] = {
        return mxLoadJSON("msg_snapshots.json", udKey: kMsgSnapshotsKey, as: [String: [String: Any]].self, fallback: [:])
    }()
    private static var _deletedLogCache: [[String: Any]] = {
        var records = mxLoadJSON("deleted_log.json", udKey: kDeletedLogKey, as: [[String: Any]].self, fallback: [])
        if !UserDefaults.standard.bool(forKey: photoPreviewsKey) && records.contains(where: { $0["photoPreview"] != nil }) {
            for index in records.indices { records[index].removeValue(forKey: "photoPreview") }
            mxSaveJSON(records, name: "deleted_log.json")
        }
        return records
    }()
    private static var _editedLogCache: [[String: Any]] = {
        return mxLoadJSON("edited_log.json", udKey: kEditedLogKey, as: [[String: Any]].self, fallback: [])
    }()

    private static func scheduleSnapshotPersistLocked() {
        guard !_snapshotPersistScheduled else { return }
        _snapshotPersistScheduled = true
        deletedQueue.asyncAfter(deadline: .now() + 3.0, flags: .barrier) {
            _snapshotPersistScheduled = false
            mxScheduleJSONSave(_msgTextSnapshots, name: "msg_snapshots_v2.json")
            mxScheduleJSONSave(_msgTextById, name: "msg_snapshots.json")
            if groupAuthorsDirty {
                mxScheduleJSONSave(groupAuthors, name: "msg_authors.json")
                groupAuthorsDirty = false
            }
        }
    }

    @objc static func isPeerSkippedForDeleted(_ peer: Int64) -> Bool {
        guard peer != 0 else { return false }
        let arr = (UserDefaults.standard.array(forKey: kSkipDeletedPeersKey) as? [NSNumber]) ?? []
        return arr.contains { $0.int64Value == peer }
    }

    @objc static func toggleSkipPeerForDeleted(_ peer: Int64) {
        guard peer != 0 else { return }
        deletedQueue.async(flags: .barrier) {
            var arr = (UserDefaults.standard.array(forKey: kSkipDeletedPeersKey) as? [NSNumber]) ?? []
            if let idx = arr.firstIndex(where: { $0.int64Value == peer }) {
                arr.remove(at: idx)
            } else {
                arr.append(NSNumber(value: peer))
            }
            mxIOQueue.async { UserDefaults.standard.set(arr, forKey: kSkipDeletedPeersKey) }
        }
    }

    private static func cacheMessageSnapshot(id: Int32, peer: Int64, text: String, source: String = "network", accountId: Int64 = 0) {
        guard id != 0, !text.isEmpty else { return }
        let resolvedAcc = accountId > 0 ? accountId : currentAccountId()
        guard MxProtectionShouldCacheMessage(resolvedAcc, peer) else { return }
        deletedQueue.async(flags: .barrier) {
            _msgTextSnapshots["\(resolvedAcc):\(peer):\(id)"] = text
            _msgTextSources["\(resolvedAcc):\(peer):\(id)"] = source
            if resolvedAcc == 0 {
                _msgTextSnapshots["\(peer):\(id)"] = text
                _msgTextSources["\(peer):\(id)"] = source
            }
            if _msgTextSnapshots.count > 3000 {
                for k in _msgTextSnapshots.keys.prefix(600) {
                    _msgTextSnapshots.removeValue(forKey: k)
                    _msgTextSources.removeValue(forKey: k)
                }
            }
            // Only store cloud-scope ids (private chats and legacy groups) in the
            // peer-agnostic fallback table so per-channel ids (starting at 1) never
            // overwrite private chat snapshots.
            if peer >= -1_000_000_000_000 {
                _msgTextById["\(resolvedAcc):\(id)"] = ["peer": peer, "text": text, "source": source, "accountId": resolvedAcc]
                if _msgTextById.count > 2000 {
                    for k in _msgTextById.keys.prefix(400) {
                        _msgTextById.removeValue(forKey: k)
                    }
                }
            }
            scheduleSnapshotPersistLocked()
        }
    }

    // Only keep the key until the UI account is confirmed. Re-read the
    // scoped journal and policy at display time, including after a clear.
    private static var launchBanner: (owner: Int64, peer: Int64, id: Int32, ts: Double)?
    private static func enqueueLaunchBanner(owner: Int64, peer: Int64, id: Int32, ts: Double) {
        DispatchQueue.main.async {
            guard UserDefaults.standard.bool(forKey: "MxDeleteBanner"),
                  ts >= (launchBanner?.ts ?? 0) else { return }
            launchBanner = (owner, peer, id, ts)
            flushLaunchBanner()
        }
    }

    private static func flushLaunchBanner() {
        guard let key = launchBanner else { return }
        let owner = currentAccountId()
        guard owner > 0 else { return }
        launchBanner = nil
        let age = Date().timeIntervalSince1970 - key.ts
        guard key.owner == owner, age >= 0, age <= 300,
              UserDefaults.standard.bool(forKey: "MxDeleteBanner"),
              MxProtectionShouldProtectDelete(owner, key.peer),
              isDeletedScopeAllowed(peer: key.peer), !isPeerSkippedForDeleted(key.peer),
              let row = deletedMessagesLog(forPeer: key.peer).first(where: {
                  ($0["id"] as? NSNumber)?.int32Value == key.id && ($0["status"] as? String) == "resolved"
              }), let text = row["text"] as? String, currentAccountId() == owner else { return }
        let info = cachedPeerInfo(forId: NSNumber(value: key.peer))
        let chat = info?["name"] ?? (isRu ? "Удалённое сообщение" : "Deleted message")
        let author = row["authorName"] as? String ?? ""
        NotificationCenter.default.post(name: NSNotification.Name("MxShowDeleteBanner"), object: nil,
            userInfo: ["accountId": NSNumber(value: owner), "peer": NSNumber(value: key.peer),
                       "peerName": bannerTitle(author, chat), "chatTitle": chat,
                       "authorName": author, "id": NSNumber(value: key.id),
                       "text": text, "username": info?["username"] ?? "",
                       "deferred": NSNumber(value: true)])
        mxLog(logDebug, catAntiDelete, "DeferredBannerRequested", reason: "launch_banner")
    }

    @discardableResult
    private static func recordDeletedLogEntry(id: Int32, peer: Int64, owner ownId: Int64, deletedAt: TimeInterval? = nil, isDeferred: Bool = false,
                                               mediaOperation: MxSavedMediaLifecycle.Operation?) -> DeleteRecordResult {
        guard UserDefaults.standard.bool(forKey: "MxAntiRevoke") ||
              UserDefaults.standard.bool(forKey: "MxAntiAutoDelete") else {
            mxTraceJournal(accountId: ownId, peer: peer, id: id, outcome: "rejected_policy",
                           textSource: "none", status: "none", hasText: false, deferred: isDeferred)
            return .rejectedPolicy
        }
        guard ownId > 0 else {
            mxTraceJournal(accountId: 0, peer: peer, id: id, outcome: "rejected_account",
                           textSource: "none", status: "none", hasText: false, deferred: isDeferred)
            return .rejectedAccount
        }
        var resolvedPeer = peer
        var textSource = "network"
        var cachedText: String? = deletedQueue.sync {
            if ownId > 0, let directAcc = _msgTextSnapshots["\(ownId):\(peer):\(id)"] {
                if let src = _msgTextSources["\(ownId):\(peer):\(id)"] { textSource = src }
                return directAcc
            }
            if let entry = cloudSnapshotLocked(ownId, id) {
                let entryPeer = (entry["peer"] as? NSNumber)?.int64Value ?? 0
                if peer == 0 {
                    if entryPeer != 0 { resolvedPeer = entryPeer }
                    if let t = entry["text"] as? String, !t.isEmpty {
                        if let src = entry["source"] as? String, !src.isEmpty { textSource = src }
                        return t
                    }
                } else if entryPeer == peer {
                    if let t = entry["text"] as? String, !t.isEmpty {
                        if let src = entry["source"] as? String, !src.isEmpty { textSource = src }
                        return t
                    }
                }
            }
            return nil
        }
        if cachedText == nil && resolvedPeer != 0 {
            let key = EditKey(accountId: ownId, peer: resolvedPeer, id: id)
            if let orig = editQueue.sync(execute: { _editHistory[key]?.first }) {
                cachedText = orig
                textSource = "edit_history"
            }
        }
        let info = ownId == currentAccountId() ? cachedPeerInfo(forId: NSNumber(value: resolvedPeer)) : nil
        if !isDeletedScopeAllowed(peer: resolvedPeer) {
            mxLog(logDebug, catAntiDelete, "Deletion skipped", reason: "scope_disabled")
            mxTraceJournal(accountId: ownId, peer: resolvedPeer, id: id, outcome: "rejected_scope",
                           textSource: "none", status: "none", hasText: false, deferred: isDeferred)
            return .rejectedPolicy
        }
        if resolvedPeer != 0 && isPeerSkippedForDeleted(resolvedPeer) {
            mxLog(logDebug, catAntiDelete, "Deletion skipped", reason: "peer_excluded")
            mxTraceJournal(accountId: ownId, peer: resolvedPeer, id: id, outcome: "rejected_peer",
                           textSource: "none", status: "none", hasText: false, deferred: isDeferred)
            return .rejectedPolicy
        }
        if !MxProtectionShouldProtectDelete(ownId, resolvedPeer) {
            mxLog(logDebug, catAntiDelete, "Deletion skipped", reason: "protection_disabled")
            mxLog(logDebug, catUI, "Banner suppressed by chat policy")
            mxTraceJournal(accountId: ownId, peer: resolvedPeer, id: id, outcome: "rejected_protection",
                           textSource: "none", status: "none", hasText: false, deferred: isDeferred)
            return .rejectedPolicy
        }
        // Track whether this deleted message previously had edit history (Bug #4 telemetry).
        let hadEditHistory: Bool = (resolvedPeer != 0) && editQueue.sync {
            let key = EditKey(accountId: ownId, peer: resolvedPeer, id: id)
            return (_editHistory[key]?.count ?? 0) > 1
        }
        if hadEditHistory {
            mxLog(logDebug, catAntiDelete, "Edited message deletion received")
            if cachedText != nil {
                mxLog(logDebug, catAntiDelete, "Edited message snapshot found", reason: textSource)
            }
        }
        let nseEnabled = UserDefaults.standard.bool(forKey: "MxBackgroundNotificationCache")
        let isPending = (cachedText == nil)
        let entryStatus: String
        if !isPending {
            entryStatus = "resolved"
            mxLog(logDebug, catAntiDelete, "Network snapshot available", reason: textSource)
            mxCorrLog(logDebug, catAntiDelete, "Network snapshot available", reason: textSource,
                      accountResolved: ownId > 0, namespaceResolved: ownId > 0, accountMatches: ownId > 0,
                      peerResolved: resolvedPeer != 0, peerMatches: resolvedPeer != 0, messageMatches: true,
                      snapshotAvailable: true, notificationPreviewAvailable: textSource == "notification",
                      reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                      localPreviewDisplayed: false)
        } else {
            textSource = "unavailable"
            entryStatus = nseEnabled ? "pending" : "unavailable"
            mxLog(logDebug, catAntiDelete, "Snapshot unavailable", reason: nseEnabled ? "pending_nse_retry" : "not_cached")
            mxCorrLog(logDebug, catAntiDelete, "Native history entry missing", reason: nseEnabled ? "pending_nse_retry" : "not_cached",
                      accountResolved: ownId > 0, namespaceResolved: ownId > 0, accountMatches: ownId > 0,
                      peerResolved: resolvedPeer != 0, peerMatches: false, messageMatches: true,
                      snapshotAvailable: false, notificationPreviewAvailable: false,
                      reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                      localPreviewDisplayed: false)
            if nseEnabled && deletedAt == nil {
                // Retry NSE import asynchronously on nseImportQueue without blocking
                // the caller or holding deletedQueue.
                MxDebugLogRecordNSEStat(nseStatImportRetries, 1)
                importBackgroundNotificationCache(mediaOperation: mediaOperation)
            }
        }
        let baseName = info?["name"] ?? (resolvedPeer != 0 ? "ID \(resolvedPeer)" : (isRu ? "Личный чат" : "Private chat"))
        let uname = info?["username"] ?? ""
        let peerName: String
        if !uname.isEmpty {
            peerName = "\(baseName) (@\(uname))"
        } else {
            peerName = baseName
        }
        let peerType: String
        if resolvedPeer < -1_000_000_000_000 {
            peerType = "channel"
        } else if resolvedPeer < 0 {
            peerType = "group"
        } else {
            peerType = "private"
        }
        let textValue: String
        if let t = cachedText {
            textValue = t
        } else if nseEnabled {
            textValue = isRu ? "(ожидание текста из кеша уведомлений…)" : "(waiting for notification cache…)"
        } else {
            textValue = isRu ? "(медиа или текст не успел кэшироваться)" : "(media or text was not cached)"
        }
        let author = groupAuthor(account: ownId, peer: resolvedPeer, id: id)
        let now = deletedAt ?? Date().timeIntervalSince1970
        var entry: [String: Any] = [
            "accountId": ownId,
            "id": id,
            "peer": resolvedPeer,
            "peerType": peerType,
            "peerName": peerName,
            "authorName": author.name,
            "authorId": author.id,
            "username": uname,
            "text": textValue,
            "textSource": textSource,
            "status": entryStatus,
            "pendingText": isPending,
            "ts": now,
            "deletionTimestamp": now,
            "timestampSource": deletedAt == nil ? "deletion" : "notification_delete"
        ]
        var inserted = false
        var dupReason: String?
        var deferredPreviewRef: [String: Any]?
        var deferredMediaRef: [String: Any]?
        var mediaAttachmentRecord: [String: Any]?
        let photoKey = EditKey(accountId: ownId, peer: resolvedPeer, id: id).storageKey
        let photoPreviewsEnabled = UserDefaults.standard.bool(forKey: photoPreviewsKey)
        let previewEpoch = deletedQueue.sync { currentPhotoPreviewEpoch() }
        let mediaTicket = deletedQueue.sync { savedMediaTicket(account: ownId, peer: resolvedPeer, id: id, operation: mediaOperation) }
        // Copy the Postbox file before taking the barrier: this is file I/O and
        // must never run while holding deletedQueue's barrier.
        var precomputedPreview: String?
        var precomputedMedia: [String: Any]?
        if photoPreviewsEnabled {
            let peekRef = deletedQueue.sync { pendingPhotoRefs[photoKey] }
            if let ref = peekRef {
                precomputedPreview = persistPhotoPreviewFromPostbox(ref: ref, accountId: ownId, peer: resolvedPeer, id: id, epoch: previewEpoch)
            }
        }
        if let mediaTicket = mediaTicket {
            let peekMediaRef = deletedQueue.sync { pendingMediaRefs[photoKey] }
            if let ref = peekMediaRef {
                precomputedMedia = persistProtectedMediaFromPostbox(ref: ref, accountId: ownId, peer: resolvedPeer, id: id, ticket: mediaTicket)
            }
        }
        deletedQueue.sync(flags: .barrier) {
            let memPreview = pendingPhotoPreviews.removeValue(forKey: photoKey)
            let savedRef = pendingPhotoRefs.removeValue(forKey: photoKey)
            if savedRef != nil {
                mxScheduleJSONSave(pendingPhotoRefs, name: "pending_photo_refs.json")
            }
            let savedMediaRef = pendingMediaRefs.removeValue(forKey: photoKey)
            if savedMediaRef != nil {
                mxScheduleJSONSave(pendingMediaRefs, name: "pending_media_refs.json")
            }
            if photoPreviewsEnabled && photoPreviewEpochIsCurrent(previewEpoch) {
                var preview: String? = precomputedPreview
                if preview == nil { preview = memPreview }
                if preview == nil, let ref = savedRef {
                    deferredPreviewRef = ref
                }
                if let preview = preview {
                    entry["photoPreview"] = preview
                }
            }
            if savedMediaTicketIsCurrent(mediaTicket) {
                if let precomputedMedia = precomputedMedia {
                    for (key, value) in precomputedMedia { entry[key] = value }
                } else if let ref = savedMediaRef {
                    deferredMediaRef = ref
                }
            }
            let isCloudScope = (resolvedPeer > -1_000_000_000_000)
            for idx in _deletedLogCache.indices {
                let existing = _deletedLogCache[idx]
                let exAcc = (existing["accountId"] as? NSNumber)?.int64Value ?? 0
                let exId = (existing["id"] as? NSNumber)?.int32Value ?? 0
                let exPeer = (existing["peer"] as? NSNumber)?.int64Value ?? 0
                let exTs = (existing["ts"] as? NSNumber)?.doubleValue ?? 0
                let exStatus = (existing["status"] as? String) ?? ""
                guard exAcc == ownId && exId == id else { continue }
                if exPeer != resolvedPeer && abs(now - exTs) >= 30.0 { continue }

                if exPeer == resolvedPeer {
                    if !isPending && exStatus == "pending" {
                        var upgraded = entry
                        if photoPreviewEpochIsCurrent(previewEpoch), upgraded["photoPreview"] == nil {
                            upgraded["photoPreview"] = existing["photoPreview"]
                        }
                        if savedMediaTicketIsCurrent(mediaTicket) {
                            for key in ["mediaFile", "mediaKind", "mediaMime", "mediaSize", "mediaTTL"] where upgraded[key] == nil {
                                if let value = existing[key] { upgraded[key] = value }
                            }
                        }
                        upgraded["ts"] = exTs
                        upgraded["deletionTimestamp"] = exTs
                        _deletedLogCache[idx] = upgraded
                        mediaAttachmentRecord = upgraded
                        mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
                        dupReason = "upgraded_pending"
                        return
                    }
                    dupReason = "exact_match"
                    return
                }
                // Bug #3 fix: cloud-scope (private/basic group) IDs are unique per account.
                // Never create a second pending entry when a resolved entry already exists.
                if isCloudScope && exPeer > -1_000_000_000_000 {
                    if resolvedPeer == 0 && exStatus == "resolved" {
                        dupReason = "pending_over_resolved"
                        return
                    }
                    if exPeer == 0 && !isPending && exStatus != "resolved" {
                        var upgraded = entry
                        if upgraded["photoPreview"] == nil,
                           photoPreviewsEnabled && photoPreviewEpochIsCurrent(previewEpoch) {
                            upgraded["photoPreview"] = existing["photoPreview"]
                        }
                        if savedMediaTicketIsCurrent(mediaTicket) {
                            for key in ["mediaFile", "mediaKind", "mediaMime", "mediaSize", "mediaTTL"] where upgraded[key] == nil {
                                if let value = existing[key] { upgraded[key] = value }
                            }
                        }
                        _deletedLogCache[idx] = upgraded
                        mediaAttachmentRecord = upgraded
                        mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
                        dupReason = "upgraded_pending"
                        return
                    }
                }
            }
            _deletedLogCache.insert(entry, at: 0)
            mediaAttachmentRecord = entry
            journalActivity[ownId, default: (0, 0)].deleted += 1
            if _deletedLogCache.count > 200 {
                let dropped = Array(_deletedLogCache.suffix(from: 200))
                _deletedLogCache = Array(_deletedLogCache.prefix(200))
                invalidateSavedMediaRecordsLocked(dropped)
                removeMediaFiles(forEntries: dropped)
                cleanupPhotoPreviewsLocked()
            }
            mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
            inserted = true
        }
        if !inserted && dupReason != "upgraded_pending" {
            deletedQueue.async(flags: .barrier) {
                if precomputedPreview != nil { cleanupPhotoPreviewsLocked() }
            }
        }
        // Reference-aware cleanup also covers a copy invalidated before attach.
        // Each operation owns a distinct filename, so a stale cleanup cannot
        // remove a later copy of the same message/asset after OFF -> ON.
        if let saved = precomputedMedia {
            deletedQueue.async(flags: .barrier) { removeMediaFiles(forEntries: [saved]) }
        }
        // Rare race: the pending ref appeared between the pre-read and the
        // barrier. Resolve it now, outside the barrier, and attach it afterwards.
        if photoPreviewsEnabled && photoPreviewEpochIsCurrent(previewEpoch), let ref = deferredPreviewRef, inserted || dupReason == "upgraded_pending" {
            if let preview = persistPhotoPreviewFromPostbox(ref: ref, accountId: ownId, peer: resolvedPeer, id: id, epoch: previewEpoch) {
                deletedQueue.sync(flags: .barrier) {
                    guard photoPreviewEpochIsCurrent(previewEpoch) else { return }
                    if let idx = _deletedLogCache.firstIndex(where: {
                        let exAcc = ($0["accountId"] as? NSNumber)?.int64Value ?? 0
                        let exId = ($0["id"] as? NSNumber)?.int32Value ?? 0
                        let exPeer = ($0["peer"] as? NSNumber)?.int64Value ?? 0
                        return exAcc == ownId && exId == id && exPeer == resolvedPeer
                    }), _deletedLogCache[idx]["photoPreview"] == nil {
                        _deletedLogCache[idx]["photoPreview"] = preview
                        mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
                    }
                }
            }
        }
        if let mediaTicket = mediaTicket, savedMediaTicketIsCurrent(mediaTicket),
           let ref = deferredMediaRef, inserted || dupReason == "upgraded_pending" {
            if let saved = persistProtectedMediaFromPostbox(ref: ref, accountId: ownId, peer: resolvedPeer, id: id, ticket: mediaTicket) {
                deletedQueue.sync(flags: .barrier) {
                    if savedMediaTicketIsCurrent(mediaTicket), let expected = mediaAttachmentRecord,
                       let idx = _deletedLogCache.firstIndex(where: { sameJournalRecord($0, expected) }),
                       _deletedLogCache[idx]["mediaFile"] == nil {
                        for (key, value) in saved { _deletedLogCache[idx][key] = value }
                        mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
                    } else {
                        // A selected row can disappear while Postbox file I/O is in flight.
                        removeMediaFiles(forEntries: [saved])
                    }
                }
            }
        }
        if inserted || dupReason == "upgraded_pending" {
            let logCount = deletedQueue.sync { _deletedLogCache.count }
            mxLog(logInfo, catAntiDelete, "Local history entry created", count: Int64(logCount))
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: NSNotification.Name("MxDeletedLogUpdated"),
                    object: nil,
                    userInfo: ["peer": NSNumber(value: resolvedPeer), "accountId": NSNumber(value: ownId)]
                )
                if deletedAt != nil && currentAccountId() == ownId {
                    NotificationCenter.default.post(name: NSNotification.Name("MxMessageDeletedRealtime"),
                        object: nil, userInfo: ["ids": [NSNumber(value: id)]])
                }
            }
        } else {
            if dupReason == "pending_over_resolved" {
                mxLog(logDebug, catAntiDelete, "Pending duplicate prevented")
                mxLog(logDebug, catAntiDelete, "Resolved entry preserved")
            } else {
                mxLog(logDebug, catAntiDelete, "Duplicate deletion prevented", reason: dupReason ?? "same_account_peer_msg")
            }
            mxLog(logDebug, catAntiDelete, "Deletion deduped")
            mxCorrLog(logDebug, catAntiDelete, "Duplicate prevented", reason: dupReason ?? "same_account_peer_msg",
                      accountResolved: ownId > 0, namespaceResolved: ownId > 0, accountMatches: ownId > 0,
                      peerResolved: resolvedPeer != 0, peerMatches: resolvedPeer != 0, messageMatches: true,
                      snapshotAvailable: !isPending, notificationPreviewAvailable: textSource == "notification",
                      reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                      localPreviewDisplayed: false)
        }
        if (inserted || dupReason == "upgraded_pending"), let ts = deletedAt, !isPending {
            if ownId == confirmedActiveAccountId() && UserDefaults.standard.bool(forKey: "MxDeleteBanner") {
                enqueueLaunchBanner(owner: ownId, peer: resolvedPeer, id: id, ts: ts)
                if isDeferred {
                    mxLog(logDebug, catUI, "DeferredBannerQueued", reason: "active_account_match")
                }
            } else if isDeferred {
                mxLog(logDebug, catUI, "DeferredBannerSuppressed", reason: ownId == confirmedActiveAccountId() ? "banner_disabled" : "other_account")
            }
        }
        if inserted && deletedAt == nil && UserDefaults.standard.bool(forKey: "MxDeleteBanner") {
            let bName = bannerTitle(author.name, baseName)
            let bText = textValue
            let bPeer = resolvedPeer
            let bUser = uname
            let bannerAccountVersion = accountStateVersion()
            DispatchQueue.main.async {
                guard confirmedActiveAccountId() == ownId,
                      accountStateVersion() == bannerAccountVersion else { return }
                NotificationCenter.default.post(
                    name: NSNotification.Name("MxShowDeleteBanner"),
                    object: nil,
                    userInfo: [
                        "accountId": NSNumber(value: ownId),
                        "peerName": bName,
                        "chatTitle": baseName,
                        "authorName": author.name,
                        "id": NSNumber(value: id),
                        "text": bText,
                        "peer": NSNumber(value: bPeer),
                        "username": bUser
                    ]
                )
            }
        }
        if inserted {
            let traceOutcome = isPending ? "pending" : "inserted"
            mxTraceJournal(accountId: ownId, peer: resolvedPeer, id: id, outcome: traceOutcome,
                           textSource: textSource, status: entryStatus, hasText: !isPending, deferred: isDeferred)
            return isPending ? .pendingText : .inserted
        }
        if dupReason == "upgraded_pending" {
            mxTraceJournal(accountId: ownId, peer: resolvedPeer, id: id, outcome: "upgraded",
                           textSource: textSource, status: entryStatus, hasText: !isPending, deferred: isDeferred)
            return .upgradedPending
        }
        mxTraceJournal(accountId: ownId, peer: resolvedPeer, id: id,
                       outcome: dupReason == "pending_over_resolved" ? "duplicate_pending_over_resolved" : "duplicate",
                       textSource: textSource, status: entryStatus, hasText: !isPending, deferred: isDeferred)
        return .duplicate
    }

    /// Strict composite-identity reconciliation: requires confirmed accountId,
    /// non-zero peer, and positive messageId. Never matches bare msgId when
    /// peer or account is unknown/ambiguous, never overwrites a reliable network
    /// original with a notification preview, preserves original deletion `ts`,
    /// and respects manual log clear.
    private static func reconcileDeletedLogEntry(accountId: Int64, id: Int32, peer: Int64, text: String, source: String) -> Bool {
        guard accountId > 0, id > 0, peer != 0, !text.isEmpty else {
            mxCorrLog(logDebug, catNSE, "Pending entry ambiguous", reason: "incomplete_composite_key",
                      accountResolved: accountId > 0, namespaceResolved: accountId > 0, accountMatches: false,
                      peerResolved: peer != 0, peerMatches: false, messageMatches: id > 0,
                      snapshotAvailable: false, notificationPreviewAvailable: source == "notification",
                      reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                      localPreviewDisplayed: false)
            return false
        }
        var reconciled = false
        var markerTime: Double?
        var ambiguous = false
        deletedQueue.sync(flags: .barrier) {
            for idx in _deletedLogCache.indices {
                var item = _deletedLogCache[idx]
                let exId = (item["id"] as? NSNumber)?.int32Value ?? 0
                guard exId == id else { continue }
                let exAcc = (item["accountId"] as? NSNumber)?.int64Value ?? 0
                let exPeer = (item["peer"] as? NSNumber)?.int64Value ?? 0
                // Never guess when account or peer is missing or belongs to another account.
                if exAcc <= 0 || exPeer == 0 {
                    ambiguous = true
                    continue
                }
                guard exAcc == accountId && exPeer == peer else { continue }
                let existingSource = (item["textSource"] as? String) ?? ""
                let isPending = (item["pendingText"] as? NSNumber)?.boolValue ?? (existingSource == "unavailable" || existingSource.isEmpty)
                // Never overwrite a reliable network original with a notification preview.
                if existingSource == "network" && source != "network" {
                    continue
                }
                guard isPending || existingSource == "unavailable" else { continue }
                item["text"] = text
                item["textSource"] = source
                item["status"] = "resolved"
                item["pendingText"] = false
                _deletedLogCache[idx] = item
                mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
                if item["timestampSource"] as? String == "notification_delete" {
                    markerTime = (item["deletionTimestamp"] as? NSNumber)?.doubleValue
                }
                reconciled = true
                break
            }
        }
        if reconciled {
            mxTracePreview(accountId: accountId, peer: peer, id: id,
                           source: source, state: "reconciled", reconciled: true)
            if let ts = markerTime { enqueueLaunchBanner(owner: accountId, peer: peer, id: id, ts: ts) }
            MxDebugLogRecordNSEStat(nseStatLateReconciliations, 1)
            mxLog(logInfo, catAntiDelete, "Local history entry restored", reason: source)
            mxLog(logInfo, catNSE, "Reconciliation completed", reason: source)
            mxCorrLog(logInfo, catNSE, "Pending entry reconciled", reason: source,
                      accountResolved: true, namespaceResolved: true, accountMatches: true,
                      peerResolved: true, peerMatches: true, messageMatches: true,
                      snapshotAvailable: true, notificationPreviewAvailable: source == "notification",
                      reconciliationSucceeded: true, chatHistoryEntryAvailable: false,
                      localPreviewDisplayed: false)
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: NSNotification.Name("MxDeletedLogUpdated"),
                    object: nil,
                    userInfo: ["peer": NSNumber(value: peer), "accountId": NSNumber(value: accountId)]
                )
            }
        } else if ambiguous {
            mxCorrLog(logDebug, catNSE, "Pending entry ambiguous", reason: "missing_account_or_peer",
                      accountResolved: true, namespaceResolved: true, accountMatches: false,
                      peerResolved: true, peerMatches: false, messageMatches: true,
                      snapshotAvailable: false, notificationPreviewAvailable: source == "notification",
                      reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                      localPreviewDisplayed: false)
        }
        return reconciled
    }

    /// Account-scoped deleted log for the currently confirmed active account.
    /// Legacy records without accountId remain safely preserved on disk in
    /// `deleted_log.json` and are NEVER mixed into another account's view.
    /// If the active account is unknown (<= 0), returns [] rather than leaking all accounts.
    @objc static func allDeletedMessagesLog() -> [[String: Any]] {
        let ownId = currentAccountId()
        return deletedMessagesLog(forAccountId: ownId)
    }

    @objc static func deletedMessagesLog(forAccountId accountId: Int64) -> [[String: Any]] {
        guard accountId > 0 else { return [] }
        let cutoff = messageJournalCutoff(for: accountId)
        return deletedQueue.sync {
            let scoped = _deletedLogCache.filter { scopedJournalRecord($0, accountId: accountId) }
            let visible = cutoff.map { date in scoped.filter { !journalRecordExpired($0, cutoff: date) } } ?? scoped
            let excluded = _deletedLogCache.count - scoped.count
            if excluded > 0 {
                MxDebugLogRecordAccountStat(accStatCrossAccountExcluded, Int64(excluded))
                mxLog(logDebug, catAntiDelete, "Cross-account entry blocked", reason: "deleted_log_scope", count: Int64(excluded))
            }
            MxDebugLogSetAccountStatValue(accStatScopedDeleted, Int64(scoped.count))
            return visible
        }
    }

    /// Strictly isolated per-chat deleted log: requires confirmed active accountId.
    /// Legacy records without accountId remain safely persisted in `deleted_log.json`
    /// but are NEVER shown inside a specific account's dialog.
    @objc static func deletedMessagesLog(forPeer peer: Int64) -> [[String: Any]] {
        let ownId = currentAccountId()
        guard peer != 0, ownId > 0 else { return [] }
        return deletedQueue.sync {
            return _deletedLogCache.filter { entry in
                let p = (entry["peer"] as? NSNumber)?.int64Value ?? 0
                let acc = (entry["accountId"] as? NSNumber)?.int64Value ?? 0
                return acc == ownId && p == peer
            }
        }
    }

    @objc static func clearDeletedMessagesLog() {
        let ownId = currentAccountId()
        if ownId > 0 {
            clearDeletedMessagesLog(forAccountId: ownId)
            return
        }
        // Refuse to globally wipe other accounts when active account is unknown.
        mxLog(logWarn, catAntiDelete, "Account-scoped journal clear skipped", reason: "account_unresolved")
    }

    @objc static func clearDeletedMessagesLog(forAccountId accountId: Int64) {
        guard accountId > 0 else { return }
        clearPendingDeletions(forAccountId: accountId)
        deletedQueue.async(flags: .barrier) {
            _deletedLogCache = _deletedLogCache.filter { entry in
                let acc = (entry["accountId"] as? NSNumber)?.int64Value ?? 0
                return acc != accountId
            }
            dropPendingPhotoRefsLocked(accountId: accountId)
            cleanupPhotoPreviewsLocked()
            dropPendingMediaRefs(accountId: accountId)
            removeMediaFiles(accountId: accountId)
            mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
            MxDebugLogRecordAccountStat(accStatScopedClearOps, 1)
            mxLog(logInfo, catAntiDelete, "Account-scoped journal cleared", count: Int64(_deletedLogCache.count))
            notifyMessageJournalChanged(accountId)
        }
    }

    private static func sameJournalRecord(_ stored: [String: Any], _ selected: [String: Any]) -> Bool {
        // Media/name enrichment may finish after a row is shown. Its identity stays stable.
        let fields: Set<String> = ["accountId", "peer", "id", "ts", "oldText", "newText", "detail"]
        let identity = stored.filter { fields.contains($0.key) }
        let expected = selected.filter { fields.contains($0.key) }
        return NSDictionary(dictionary: identity).isEqual(to: expected)
    }

    /// Foreground-only mutations capture the account generation, including A -> B -> A.
    /// Stable snapshots distinguish repeated edits without deleting siblings.
    @objc static func removeJournalEntry(_ entry: [String: Any], kind: String, accountId: Int64) {
        guard accountId > 0, accountId == confirmedActiveAccountId(),
              (entry["accountId"] as? NSNumber)?.int64Value == accountId,
              ((entry["id"] as? NSNumber)?.int64Value ?? 0) != 0,
              ((entry["ts"] as? NSNumber)?.doubleValue ?? 0) > 0 else { return }
        let version = accountStateVersion()
        if kind == "profile" {
            profileLogQueue.async {
                guard accountId == confirmedActiveAccountId(), version == accountStateVersion() else { return }
                ensureProfileCacheLocked()
                guard let index = _profileChangesCache.firstIndex(where: { sameJournalRecord($0, entry) }) else { return }
                _profileChangesCache.remove(at: index)
                UserDefaults.standard.set(_profileChangesCache, forKey: kProfileChangesKey)
                notifyMessageJournalChanged(accountId)
            }
            return
        }
        guard kind == "deleted" || kind == "edited" else { return }
        deletedQueue.async(flags: .barrier) {
            guard accountId == confirmedActiveAccountId(), version == accountStateVersion() else { return }
            if kind == "deleted" {
                guard let index = _deletedLogCache.firstIndex(where: { sameJournalRecord($0, entry) }) else { return }
                let removed = _deletedLogCache.remove(at: index)
                invalidateSavedMediaRecordsLocked([removed])
                removeMediaFiles(forEntries: [removed])
                cleanupPhotoPreviewsLocked()
                mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
            } else {
                guard let index = _editedLogCache.firstIndex(where: { sameJournalRecord($0, entry) }) else { return }
                _editedLogCache.remove(at: index)
                mxScheduleJSONSave(_editedLogCache, name: "edited_log.json")
            }
            notifyMessageJournalChanged(accountId)
        }
    }

    /// A local export is deliberately separate from settings backup. Never export local file refs.
    @objc static func messageJournalEntries(forPeer peer: Int64, accountId: Int64) -> [[String: Any]] {
        guard peer != 0, accountId > 0, accountId == confirmedActiveAccountId() else { return [] }
        let version = accountStateVersion()
        let cutoff = messageJournalCutoff(for: accountId)
        let result: [[String: Any]] = deletedQueue.sync {
            var output = [[String: Any]]()
            let fields = ["accountId", "peer", "id", "ts", "peerName", "authorName", "text", "oldText", "newText"]
            for (kind, records) in [("deleted", _deletedLogCache), ("edited", _editedLogCache)] {
                for entry in records where scopedJournalRecord(entry, accountId: accountId, peer: peer) {
                    if let cutoff = cutoff, journalRecordExpired(entry, cutoff: cutoff) { continue }
                    var safe: [String: Any] = ["event": kind]
                    for key in fields { safe[key] = entry[key] }
                    output.append(safe)
                }
            }
            return output.sorted { (($0["ts"] as? NSNumber)?.doubleValue ?? 0) < (($1["ts"] as? NSNumber)?.doubleValue ?? 0) }
        }
        guard accountId == confirmedActiveAccountId(), version == accountStateVersion() else { return [] }
        return result
    }

    private static let journalRetentionKey = "MxMessageJournalRetentionDays"

    @objc static func messageJournalRetentionDays(forAccountId accountId: Int64) -> Int {
        guard accountId > 0 else { return 0 }
        let values = UserDefaults.standard.dictionary(forKey: journalRetentionKey)
        let days = (values?[String(accountId)] as? NSNumber)?.intValue ?? 0
        return days == 7 || days == 30 ? days : 0
    }

    private static func messageJournalCutoff(for accountId: Int64) -> TimeInterval? {
        let days = messageJournalRetentionDays(forAccountId: accountId)
        guard days > 0 else { return nil }
        return Date().timeIntervalSince1970 - Double(days) * 86_400
    }

    private static func scopedJournalRecord(_ entry: [String: Any], accountId: Int64, peer: Int64 = 0) -> Bool {
        guard (entry["accountId"] as? NSNumber)?.int64Value == accountId else { return false }
        return peer == 0 || (entry["peer"] as? NSNumber)?.int64Value == peer
    }

    private static func journalRecordExpired(_ entry: [String: Any], cutoff: TimeInterval) -> Bool {
        guard let date = (entry["ts"] as? NSNumber)?.doubleValue, date > 0 else { return false }
        return date < cutoff
    }

    // Runs only at account confirmation, on opening the journal, or on an explicit
    // setting change. Access to both journal arrays stays on their existing queue.
    @objc static func pruneMessageJournal(forAccountId accountId: Int64) {
        guard accountId > 0, messageJournalRetentionDays(forAccountId: accountId) > 0 else { return }
        deletedQueue.async(flags: .barrier) {
            guard let cutoff = messageJournalCutoff(for: accountId) else { return }
            let expired: ([String: Any]) -> Bool = { entry in
                scopedJournalRecord(entry, accountId: accountId) && journalRecordExpired(entry, cutoff: cutoff)
            }
            if removeMessageJournalRecords(where: expired) {
                notifyMessageJournalChanged(accountId)
            }
        }
    }

    @objc static func setMessageJournalRetentionDays(_ days: Int, forAccountId accountId: Int64) {
        guard accountId > 0, accountId == confirmedActiveAccountId(), [0, 7, 30].contains(days) else { return }
        deletedQueue.async(flags: .barrier) {
            let defaults = UserDefaults.standard
            var values = defaults.dictionary(forKey: journalRetentionKey) ?? [:]
            if days == 0 { values.removeValue(forKey: String(accountId)) }
            else { values[String(accountId)] = NSNumber(value: days) }
            defaults.set(values, forKey: journalRetentionKey)
            pruneMessageJournal(forAccountId: accountId)
            notifyMessageJournalChanged(accountId)
        }
    }

    @objc static func clearMessageJournal(forPeer peer: Int64, accountId: Int64) {
        guard peer != 0, accountId > 0, accountId == confirmedActiveAccountId() else { return }
        deletedQueue.async(flags: .barrier) {
            dropPendingMediaRefs(accountId: accountId, peer: peer)
            if removeMessageJournalRecords(where: { scopedJournalRecord($0, accountId: accountId, peer: peer) }) {
                notifyMessageJournalChanged(accountId)
            }
            removeMediaFiles(accountId: accountId, peer: peer)
        }
    }

    private static func removeMessageJournalRecords(where matches: ([String: Any]) -> Bool) -> Bool {
        let beforeDeleted = _deletedLogCache.count
        let beforeEdited = _editedLogCache.count
        let removedDeleted = _deletedLogCache.filter(matches)
        _deletedLogCache.removeAll(where: matches)
        _editedLogCache.removeAll(where: matches)
        if !removedDeleted.isEmpty {
            invalidateSavedMediaRecordsLocked(removedDeleted)
            removeMediaFiles(forEntries: removedDeleted)
            cleanupPhotoPreviewsLocked()
        }
        if beforeDeleted != _deletedLogCache.count { mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json") }
        if beforeEdited != _editedLogCache.count { mxScheduleJSONSave(_editedLogCache, name: "edited_log.json") }
        return beforeDeleted != _deletedLogCache.count || beforeEdited != _editedLogCache.count
    }

    private static func notifyMessageJournalChanged(_ accountId: Int64) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NSNotification.Name("MxDeletedLogUpdated"), object: nil,
                                            userInfo: ["accountId": NSNumber(value: accountId)])
        }
    }

    @objc static func clearDeletedMessagesLog(forPeer peer: Int64, accountId: Int64) {
        guard peer != 0, accountId > 0 else { return }
        deletedQueue.async(flags: .barrier) {
            _deletedLogCache = _deletedLogCache.filter { entry in
                let acc = (entry["accountId"] as? NSNumber)?.int64Value ?? 0
                let p = (entry["peer"] as? NSNumber)?.int64Value ?? 0
                return !(acc == accountId && p == peer)
            }
            dropPendingPhotoRefsLocked(accountId: accountId, peer: peer)
            cleanupPhotoPreviewsLocked()
            dropPendingMediaRefs(accountId: accountId, peer: peer)
            removeMediaFiles(accountId: accountId, peer: peer)
            mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
            MxDebugLogRecordAccountStat(accStatScopedClearOps, 1)
            notifyMessageJournalChanged(accountId)
        }
    }

    /// Account-scoped edited log for the currently confirmed active account.
    /// Legacy records without accountId remain safely preserved on disk and are
    /// NEVER mixed into another account's view.
    @objc static func allEditedMessagesLog() -> [[String: Any]] {
        let ownId = currentAccountId()
        return editedMessagesLog(forAccountId: ownId)
    }

    @objc static func editedMessagesLog(forAccountId accountId: Int64) -> [[String: Any]] {
        guard accountId > 0 else { return [] }
        let cutoff = messageJournalCutoff(for: accountId)
        return deletedQueue.sync {
            let scoped = _editedLogCache.filter { scopedJournalRecord($0, accountId: accountId) }
            let visible = cutoff.map { date in scoped.filter { !journalRecordExpired($0, cutoff: date) } } ?? scoped
            let excluded = _editedLogCache.count - scoped.count
            if excluded > 0 {
                MxDebugLogRecordAccountStat(accStatCrossAccountExcluded, Int64(excluded))
                mxLog(logDebug, catAntiEdit, "Cross-account entry blocked", reason: "edited_log_scope", count: Int64(excluded))
            }
            MxDebugLogSetAccountStatValue(accStatScopedEdited, Int64(scoped.count))
            return visible
        }
    }

    @objc static func clearEditedMessagesLog() {
        let ownId = currentAccountId()
        if ownId > 0 {
            clearEditedMessagesLog(forAccountId: ownId)
            return
        }
        mxLog(logWarn, catAntiEdit, "Account-scoped history clear skipped", reason: "account_unresolved")
    }

    @objc static func clearEditedMessagesLog(forAccountId accountId: Int64) {
        guard accountId > 0 else { return }
        deletedQueue.async(flags: .barrier) {
            _editedLogCache = _editedLogCache.filter { entry in
                let acc = (entry["accountId"] as? NSNumber)?.int64Value ?? 0
                return acc != accountId
            }
            mxScheduleJSONSave(_editedLogCache, name: "edited_log.json")
            MxDebugLogRecordAccountStat(accStatScopedClearOps, 1)
            mxLog(logInfo, catAntiEdit, "Account-scoped history cleared", count: Int64(_editedLogCache.count))
        }
        editQueue.async(flags: .barrier) {
            let toDrop = _editHistory.keys.filter { $0.accountId == accountId }
            if !toDrop.isEmpty {
                for k in toDrop {
                    _editHistory.removeValue(forKey: k)
                    _editLastDate.removeValue(forKey: k)
                }
                _editOrder.removeAll { $0.accountId == accountId }
                writeEditHistoryLocked()
            }
        }
    }

    /// Whether a message was revoked — the id must have been deleted from *this*
    /// conversation, not merely from somewhere.
    private static func isDeletedMessage(id: Int32, peer: Int64) -> Bool {
        let owner = currentAccountId()
        guard owner > 0 else { return false }
        deletedIdsLock.lock()
        defer { deletedIdsLock.unlock() }
        guard let scopes = _deletedIds["\(owner):\(id)"] else { return false }
        if scopes.contains(peer) { return true }
        // Anything that is not a channel shares the account-wide range, so a
        // cloudScope entry answers for all of them.
        return scopes.contains(cloudScope) && peer > -1_000_000_000_000
    }

    /// Load persisted deleted IDs from UserDefaults into memory (call once at startup).
    @objc static func loadPersistedIds() {
        deletedIdsPersistQueue.async {
            deletedIdsLock.lock()
            if _loaded {
                deletedIdsLock.unlock()
                return
            }
            deletedIdsLock.unlock()

            // Bare legacy ids have no owner. Restore only from scoped log entries.
            var loaded = [String: Set<Int64>]()
            if let stored = UserDefaults.standard.dictionary(forKey: udKey) {
                for (key, value) in stored {
                    guard let scopes = value as? [NSNumber] else { continue }
                    loaded[key] = Set(scopes.map { $0.int64Value })
                }
            } else {
                let entries = deletedQueue.sync { _deletedLogCache }
                for entry in entries {
                    guard let acc = (entry["accountId"] as? NSNumber)?.int64Value, acc > 0,
                          let peer = (entry["peer"] as? NSNumber)?.int64Value, peer != 0,
                          let id = (entry["id"] as? NSNumber)?.int32Value, id > 0 else { continue }
                    loaded["\(acc):\(id)", default: []].insert(peer)
                }
            }
            deletedIdsLock.lock()
            if _loaded {
                deletedIdsLock.unlock()
                return
            }
            var merged = false
            for (key, scopes) in loaded {
                let before = _deletedIds[key]?.count ?? 0
                _deletedIds[key, default: []].formUnion(scopes)
                if (_deletedIds[key]?.count ?? 0) != before { merged = true }
            }
            _loaded = true
            var persistGen: UInt64 = 0
            var persistSnapshot: [String: Set<Int64>]?
            if merged {
                _deletedIdsGeneration &+= 1
                persistGen = _deletedIdsGeneration
                persistSnapshot = _deletedIds
            }
            let count = _deletedIds.count
            deletedIdsLock.unlock()
            if let snap = persistSnapshot {
                scheduleDeletedIdsPersist(snap, generation: persistGen)
            }
            mxLog(logInfo, catAntiDelete, "Deleted ids loaded", count: Int64(count))
            if diagEnabled { diag("anti-revoke loaded \(count) deleted ids") }
        }
        loadEditHistory()
        installApiLogger()
        // Warm the lazy peer-name/avatar JSON caches off the main thread so the
        // first journal/protection screen does not parse them on the UI thread.
        peerNameQueue.async {
            _ = _peerNames
            _ = peerAvatars
        }
    }

    // MARK: - Background Notification Cache Import (from NotificationServiceExtension)

    // Minimal local-only mapping: confirmed AccountRecordId -> Telegram User ID.
    // AccountRecordId in Telegram/Postbox is a signed Int64 (can be negative!).
    // Never stores tokens, auth keys, names, or phone numbers.
    private static let kAccountMappingKey = "MxAccountMappingTable"
    private static let accountMapQueue = DispatchQueue(label: "com.mx.accountMap")
    private static var _accountRecordToUserId: [Int64: Int64] = {
        guard let raw = UserDefaults.standard.dictionary(forKey: "MxAccountMappingTable") as? [String: NSNumber] else {
            return [:]
        }
        var out = [Int64: Int64]()
        for (k, v) in raw {
            if let recId = Int64(k), recId != 0, v.int64Value > 0 {
                out[recId] = v.int64Value
            }
        }
        return out
    }()

    private static func persistAccountMappingLocked() {
        var out = [String: NSNumber]()
        for (recId, uid) in _accountRecordToUserId where recId != 0 && uid > 0 {
            out["\(recId)"] = NSNumber(value: uid)
        }
        UserDefaults.standard.set(out, forKey: kAccountMappingKey)
        MxDebugLogSetNSEStatValue(nseStatMappingsAvailable, Int64(out.count))
    }

    private static func mappedUserId(forAccountRecordId recordId: Int64) -> Int64? {
        guard recordId != 0 else { return nil }
        return accountMapQueue.sync {
            if !_mappingsRestoredLogged && !_accountRecordToUserId.isEmpty {
                _mappingsRestoredLogged = true
                MxDebugLogRecordNSEStat(nseStatMappingsRestored, Int64(_accountRecordToUserId.count))
                MxDebugLogSetNSEStatValue(nseStatMappingsAvailable, Int64(_accountRecordToUserId.count))
                mxLog(logInfo, catNSE, "Mapping restored", count: Int64(_accountRecordToUserId.count))
            }
            return _accountRecordToUserId[recordId]
        }
    }

    // MARK: - Per-account response context gate

    private static let responseAccountGateKey = "MxTLParserResponseAccountAllowed"
    private static let currentNetworkContextKey = "MxTLParserCurrentNetworkContext"
    private static let responseParsingKey = "MxTLParserResponseParsing"
    private static let savedMediaOperationKey = "MxTLParserSavedMediaOperation"
    private static let contentReceiptSourceKey = "MxTLParserNormalCloudReceiptSource"

    private static func currentSavedMediaOperation() -> MxSavedMediaLifecycle.Operation? {
        return Thread.current.threadDictionary[savedMediaOperationKey] as? MxSavedMediaLifecycle.Operation
    }

    private static func currentNormalCloudReceiptSource() -> Bool {
        return (Thread.current.threadDictionary[contentReceiptSourceKey] as? NSNumber)?.boolValue ?? false
    }

    // Storage follows the transport owner, including background B while A is visible.
    // An absent/retired transport must never borrow the foreground identity.
    private static func responseStorageAccountId() -> Int64 {
        let owner = accountIdForNetworkContext(currentParsingNetworkContext())
        return owner > 0 ? owner : 0
    }
    private static let networkContextLock = NSLock()
    private static let networkContextToUserId = NSMapTable<AnyObject, NSNumber>.weakToStrongObjects()

    // Swiftgram builds usageInfo from the same account directory as Postbox.
    // Bind only a known record, never a user inferred from the current screen.
    @objc static func bindNetworkContext(_ context: Any?, usagePath: String) {
        guard let recordId = networkAccountRecordId(usagePath),
              let owner = mappedUserId(forAccountRecordId: recordId) else { return }
        registerNetworkContext(context, userId: owner)
    }

    private static func networkAccountRecordId(_ usagePath: String) -> Int64? {
        guard usagePath.hasPrefix("/") else { return nil }
        let path = URL(fileURLWithPath: usagePath)
        let directory = path.deletingLastPathComponent()
        let name = directory.lastPathComponent
        guard path.lastPathComponent == "network-stats",
              directory.deletingLastPathComponent().lastPathComponent == "telegram-data",
              name.hasPrefix("account-"),
              let raw = UInt64(name.dropFirst("account-".count)), raw != 0 else { return nil }
        return Int64(bitPattern: raw)
    }

    private static func invalidateNetworkContexts(for userId: Int64) {
        networkContextLock.lock()
        defer { networkContextLock.unlock() }
        for key in networkContextToUserId.keyEnumerator().allObjects {
            let context = key as AnyObject
            if networkContextToUserId.object(forKey: context)?.int64Value == userId {
                networkContextToUserId.setObject(NSNumber(value: -1), forKey: context)
            }
        }
        contentReceiptPolicy.clear(account: userId)
    }

    private static func registerNetworkContext(_ networkContext: Any?, userId: Int64) {
        guard let networkContext = networkContext, userId > 0 else { return }
        let key = networkContext as AnyObject
        networkContextLock.lock()
        defer { networkContextLock.unlock() }
        if let previous = networkContextToUserId.object(forKey: key), previous.int64Value != userId {
            // A conflicting or retired context is never reused for protection.
            networkContextToUserId.setObject(NSNumber(value: -1), forKey: key)
        } else {
            networkContextToUserId.setObject(NSNumber(value: userId), forKey: key)
        }
    }

    @objc static func accountIdForNetworkContext(_ networkContext: Any?) -> Int64 {
        guard let networkContext = networkContext else { return 0 }
        let key = networkContext as AnyObject
        networkContextLock.lock()
        defer { networkContextLock.unlock() }
        return networkContextToUserId.object(forKey: key)?.int64Value ?? 0
    }

    private static func currentParsingNetworkContext() -> Any? {
        Thread.current.threadDictionary[currentNetworkContextKey]
    }

    /// Resolves the MTContext of the currently visible AccountContext so a
    /// response arriving on another account's MTProto can be told apart from
    /// the foreground account. Returns nil when the shape is unknown.
    private static func findActiveNetworkContext(in value: Any, depth: Int) -> AnyObject? {
        guard depth < 6 else { return nil }
        let u = unwrapOptional(value)
        if String(describing: type(of: u)) == "MTContext" {
            return u as AnyObject
        }
        let mirror = Mirror(reflecting: u)
        for child in mirror.children {
            let lbl = child.label ?? ""
            let followable = lbl == "network" || lbl == "context" || lbl == "_context"
                || lbl == "some" || lbl.isEmpty || mirror.displayStyle == .optional
            guard followable else { continue }
            if let found = findActiveNetworkContext(in: child.value, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private static func isForeignResponseContext(_ networkContext: Any?) -> Bool {
        guard let response = networkContext else { return false }
        let owner = accountIdForNetworkContext(response)
        if owner != 0 { return owner != confirmedActiveAccountId() }
        guard let shared = sharedContext,
              let account = findAccountObject(shared, depth: 0),
              let active = findActiveNetworkContext(in: account, depth: 0) else { return false }
        return active !== (response as AnyObject)
    }

    private static func pushResponseAccountGate(_ networkContext: Any?, normalCloudReceiptSource: Bool = false)
        -> (gate: Any?, context: Any?, parsing: Any?, media: Any?, receipt: Any?) {
        // First operation at this entry: no owner lookup or async work may mint
        // a post-clear message ticket for an already running response.
        let mediaOperation = savedMediaLifecycle.beginOperation(enabled: UserDefaults.standard.bool(forKey: savedMediaKey))
        let dict = Thread.current.threadDictionary
        let prev = (dict[responseAccountGateKey], dict[currentNetworkContextKey], dict[responseParsingKey],
                    dict[savedMediaOperationKey], dict[contentReceiptSourceKey])
        if let mediaOperation = mediaOperation { dict[savedMediaOperationKey] = mediaOperation }
        else { dict.removeObject(forKey: savedMediaOperationKey) }
        // Raw/reentrant entries start unknown. Only a pinned normal-cloud RPC
        // or an explicitly recognized normal update may grant receipt facts.
        dict[contentReceiptSourceKey] = NSNumber(value: normalCloudReceiptSource)
        dict[responseParsingKey] = NSNumber(value: true)
        if isForeignResponseContext(networkContext) {
            dict[responseAccountGateKey] = NSNumber(value: false)
        }
        if let networkContext = networkContext {
            dict[currentNetworkContextKey] = networkContext
        } else {
            dict.removeObject(forKey: currentNetworkContextKey)
        }
        return prev
    }

    private static func popResponseAccountGate(_ previous: (gate: Any?, context: Any?, parsing: Any?, media: Any?, receipt: Any?)) {
        let dict = Thread.current.threadDictionary
        if let prev = previous.gate {
            dict[responseAccountGateKey] = prev
        } else {
            dict.removeObject(forKey: responseAccountGateKey)
        }
        if let context = previous.context {
            dict[currentNetworkContextKey] = context
        } else {
            dict.removeObject(forKey: currentNetworkContextKey)
        }
        if let parsing = previous.parsing {
            dict[responseParsingKey] = parsing
        } else {
            dict.removeObject(forKey: responseParsingKey)
        }
        if let media = previous.media { dict[savedMediaOperationKey] = media }
        else { dict.removeObject(forKey: savedMediaOperationKey) }
        if let receipt = previous.receipt { dict[contentReceiptSourceKey] = receipt }
        else { dict.removeObject(forKey: contentReceiptSourceKey) }
    }

    private static func responseAccountContextAllowed() -> Bool {
        if let v = Thread.current.threadDictionary[responseAccountGateKey] as? NSNumber {
            return v.boolValue
        }
        return true
    }

    private static func findAccountObject(_ value: Any, depth: Int) -> Any? {
        guard depth < 6 else { return nil }
        let u = unwrapOptional(value)
        let mirror = Mirror(reflecting: u)
        for child in mirror.children where child.label == "account" {
            let acc = unwrapOptional(child.value)
            let accMirror = Mirror(reflecting: acc)
            if !accMirror.children.isEmpty {
                return acc
            }
        }
        for child in mirror.children {
            let lbl = child.label ?? ""
            let followable = lbl == "context" || lbl == "_context" || lbl == "sharedContext" || lbl == "some" || lbl.isEmpty
            guard followable || mirror.displayStyle == .optional else { continue }
            if let found = findAccountObject(child.value, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private static func extractSignedRecordId(fromAccount account: Any) -> Int64? {
        let accMirror = Mirror(reflecting: unwrapOptional(account))
        for ac in accMirror.children where ac.label == "id" {
            let idObj = unwrapOptional(ac.value)
            if let n = rawNumber(idObj), n != 0 { return n }
            for inner in Mirror(reflecting: idObj).children {
                if inner.label == "int64" || inner.label == "rawValue" || inner.label == "_value" || inner.label == "value" {
                    let v = unwrapOptional(inner.value)
                    if let n = rawNumber(v), n != 0 { return n }
                }
            }
        }
        return nil
    }

    private static func findAccountRecordId(_ value: Any, depth: Int) -> Int64? {
        guard let acc = findAccountObject(value, depth: depth) else { return nil }
        return extractSignedRecordId(fromAccount: acc)
    }

    // A settings/profile controller can have its own peerId. Only the
    // account inside its context identifies the user of the visible screen.
    @objc(confirmVisibleAccountFromHost:) static func confirmVisibleAccount(fromHost host: Any) -> Bool {
        guard Thread.isMainThread, let context = findAccountContextByMirror(host),
              let account = findAccountObject(context, depth: 0),
              let uid = findOwnPeerId(account, depth: 0)?.int64Value, uid > 0 else { return false }
        if confirmedActiveAccountId() != uid {
            sharedContext = context
            registerAccountContext(context)
            mxLog(logDebug, catNSE, "Visible account context resolved")
        }
        return confirmedActiveAccountId() == uid
    }

    @objc static func inspectAndRegisterAccountContext(_ host: Any?) {
        guard let host = host else { return }
        if let ctx = findAccountContextByMirror(host) {
            sharedContext = ctx
            registerAccountContext(ctx)
        } else {
            registerAccountContext(host)
        }
    }

    private static func findAccountContextByMirror(_ host: Any) -> Any? {
        var cur: Mirror? = Mirror(reflecting: unwrapOptional(host))
        var depth = 0
        while let m = cur, depth < 4 {
            for child in m.children {
                if child.label == "context" || child.label == "_context" {
                    return unwrapOptional(child.value)
                }
            }
            cur = m.superclassMirror
            depth += 1
        }
        return nil
    }

    @objc static func registerAccountContext(_ context: Any?) {
        guard let ctx = context else { return }
        MxDebugLogRecordNSEStat(nseStatAccountContextReceived, 1)
        mxLog(logDebug, catNSE, "Account context received")

        guard let account = findAccountObject(ctx, depth: 0) else {
            mxLog(logDebug, catNSE, "Account object unavailable")
            return
        }
        MxDebugLogRecordNSEStat(nseStatAccountObjectResolved, 1)
        mxLog(logDebug, catNSE, "Account object resolved")

        guard let userIdNum = findOwnPeerId(account, depth: 0), userIdNum.int64Value > 0 else {
            mxLog(logDebug, catNSE, "User ID extraction failed")
            return
        }
        let userId = userIdNum.int64Value
        MxDebugLogRecordNSEStat(nseStatAccountUserIdResolved, 1)
        mxLog(logDebug, catNSE, "User ID extraction succeeded")
        if let netCtx = findActiveNetworkContext(in: account, depth: 0) {
            registerNetworkContext(netCtx, userId: userId)
        }

        let prevOwn = confirmedActiveAccountId()
        if prevOwn != userId {
            sharedContext = ctx
            setConfirmedActiveAccountId(userId, reason: prevOwn == 0 ? "context_initial" : "context_switched")
            mxCorrLog(logInfo, catNSE, "Account identity resolved", reason: prevOwn == 0 ? "context_initial" : "context_switched",
                      accountResolved: true, namespaceResolved: true, accountMatches: true,
                      peerResolved: false, peerMatches: false, messageMatches: false,
                      snapshotAvailable: false, notificationPreviewAvailable: false,
                      reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                      localPreviewDisplayed: false)
        }

        mxLog(logDebug, catNSE, "Record ID extraction started")
        guard let recordId = extractSignedRecordId(fromAccount: account), recordId != 0 else {
            mxLog(logDebug, catNSE, "Record ID extraction failed")
            return
        }
        MxDebugLogRecordNSEStat(nseStatAccountRecordIdResolved, 1)
        mxLog(logDebug, catNSE, "Record ID extraction succeeded")

        var created = false
        var updated = false
        accountMapQueue.sync {
            if let existing = _accountRecordToUserId[recordId] {
                if existing != userId {
                    _accountRecordToUserId[recordId] = userId
                    persistAccountMappingLocked()
                    clearPostboxMediaDirsCacheLocked()
                    updated = true
                }
            } else {
                _accountRecordToUserId[recordId] = userId
                persistAccountMappingLocked()
                clearPostboxMediaDirsCacheLocked()
                created = true
            }
        }
        if created {
            MxDebugLogRecordNSEStat(nseStatMappingsCreated, 1)
            mxLog(logInfo, catNSE, "Mapping created")
            mxCorrLog(logInfo, catNSE, "Account mapping created", reason: "account_context",
                      accountResolved: true, namespaceResolved: true, accountMatches: true,
                      peerResolved: false, peerMatches: false, messageMatches: false,
                      snapshotAvailable: false, notificationPreviewAvailable: false,
                      reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                      localPreviewDisplayed: false)
            importBackgroundNotificationCache()
        } else if updated {
            MxDebugLogRecordNSEStat(nseStatMappingsUpdated, 1)
            mxLog(logInfo, catNSE, "Mapping updated")
            mxCorrLog(logInfo, catNSE, "Account mapping updated", reason: "account_switched",
                      accountResolved: true, namespaceResolved: true, accountMatches: true,
                      peerResolved: false, peerMatches: false, messageMatches: false,
                      snapshotAvailable: false, notificationPreviewAvailable: false,
                      reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                      localPreviewDisplayed: false)
            importBackgroundNotificationCache()
        } else if prevOwn != userId {
            importBackgroundNotificationCache()
        }
    }

    @objc static func clearAccountMapping(forUserId userId: Int64) {
        guard userId > 0 else { return }
        invalidatePostboxAvatarCache()
        invalidateNetworkContexts(for: userId)
        MxProtectionRemoveKnownAccountId(userId)
        clearSelfDestructIds(forAccountId: userId)
        peerNameQueue.async(flags: .barrier) {
            let prefix = "\(userId):"
            peerAvatars = peerAvatars.filter { !$0.key.hasPrefix(prefix) }
            _peerNames = _peerNames.filter { !$0.key.hasPrefix(prefix) }
            avatarsDirty = true
            schedulePeerNamesPersistLocked()
        }
        deletedQueue.async(flags: .barrier) {
            let prefix = "\(userId):"
            groupAuthors = groupAuthors.filter { !$0.key.hasPrefix(prefix) }
            pendingPhotoPreviews = pendingPhotoPreviews.filter { !$0.key.hasPrefix(prefix) }
            let beforeRefs = pendingPhotoRefs.count
            pendingPhotoRefs = pendingPhotoRefs.filter { !$0.key.hasPrefix(prefix) }
            if pendingPhotoRefs.count != beforeRefs {
                mxScheduleJSONSave(pendingPhotoRefs, name: "pending_photo_refs.json")
            }
            for index in _deletedLogCache.indices {
                if (_deletedLogCache[index]["accountId"] as? NSNumber)?.int64Value == userId {
                    _deletedLogCache[index].removeValue(forKey: "photoPreview")
                    for key in ["mediaFile", "mediaKind", "mediaMime", "mediaSize", "mediaTTL"] {
                        _deletedLogCache[index].removeValue(forKey: key)
                    }
                }
            }
            mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
            cleanupPhotoPreviewsLocked()
            dropPendingMediaRefs(accountId: userId)
            removeMediaFiles(accountId: userId)
            groupAuthorsDirty = true
            scheduleSnapshotPersistLocked()
        }
        accountMapQueue.sync {
            let keys = _accountRecordToUserId.filter { $0.value == userId }.map { $0.key }
            if !keys.isEmpty {
                for k in keys { _accountRecordToUserId.removeValue(forKey: k) }
                persistAccountMappingLocked()
                clearPostboxMediaDirsCacheLocked()
            }
        }
        if confirmedActiveAccountId() == userId {
            invalidateConfirmedActiveAccount(reason: "account_removed")
        }
    }

    // MARK: - Live account reconciliation (logout / cold start)

    private static func telegramDataRoots() -> [URL] {
        let fm = FileManager.default
        var roots = [URL]()
        let bundleId = Bundle.main.bundleIdentifier ?? "app.swiftgram.ios"
        if let grp = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.\(bundleId)") {
            roots.append(grp)
        }
        if let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            roots.append(appSup)
        }
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots.append(docs)
        }
        return roots
    }

    /// Returns record IDs for which a real `telegram-data/account-<id>` directory
    /// exists on disk. Returns nil when no telegram-data directory is visible at
    /// all, so callers can fall back to the historical registry instead of
    /// treating every account as logged out.
    private static func existingAccountRecordIdsOnDisk() -> Set<Int64>? {
        let fm = FileManager.default
        var foundTelegramData = false
        var ids = Set<Int64>()
        for root in telegramDataRoots() {
            let tgData = root.appendingPathComponent("telegram-data", isDirectory: true)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: tgData.path, isDirectory: &isDir), isDir.boolValue else { continue }
            foundTelegramData = true
            guard let names = try? fm.contentsOfDirectory(atPath: tgData.path) else { continue }
            for name in names where name.hasPrefix("account-") {
                let suffix = String(name.dropFirst("account-".count))
                if let signed = Int64(suffix) {
                    ids.insert(signed)
                } else if let unsigned = UInt64(suffix) {
                    ids.insert(Int64(bitPattern: unsigned))
                }
            }
        }
        return foundTelegramData ? ids : nil
    }

    /// Only accounts whose on-disk account directory still exists count as live.
    /// Falls back to nil when directories or mappings are not observable.
    private static func liveAccountIdsOnDisk() -> Set<Int64>? {
        guard let existing = existingAccountRecordIdsOnDisk() else { return nil }
        var live = Set<Int64>()
        accountMapQueue.sync {
            for (recId, uid) in _accountRecordToUserId where uid > 0 && existing.contains(recId) {
                live.insert(uid)
            }
        }
        return live.isEmpty ? nil : live
    }

    @objc static func reconcileLiveAccountsFromDisk() {
        // Only reconcile when at least one live account directory is visible;
        // an empty/missing telegram-data root must never wipe every mapping.
        guard let existing = existingAccountRecordIdsOnDisk(), !existing.isEmpty else { return }
        var removedUserIds = Set<Int64>()
        accountMapQueue.sync {
            let stale = _accountRecordToUserId.filter { !existing.contains($0.key) }
            if stale.isEmpty { return }
            for (recId, uid) in stale {
                _accountRecordToUserId.removeValue(forKey: recId)
                if uid > 0 { removedUserIds.insert(uid) }
            }
            persistAccountMappingLocked()
            clearPostboxMediaDirsCacheLocked()
        }
        guard !removedUserIds.isEmpty else { return }
        for uid in removedUserIds {
            invalidateNetworkContexts(for: uid)
            MxProtectionRemoveKnownAccountId(uid)
            clearSelfDestructIds(forAccountId: uid)
            mxLog(logInfo, catCore, "Logged-out account reconciled", reason: "directory_missing")
        }
    }

    /// Called from MTRequestMessageService -addRequest: where the request's own
    /// MTContext is available. Never guesses from the foreground account.
    @objc static func handleLogoutForNetworkContext(_ networkContext: Any?) -> Bool {
        let uid = accountIdForNetworkContext(networkContext)
        scheduleLiveAccountReconcile()
        guard uid > 0 else {
            mxLog(logWarn, catCore, "Logout cleanup deferred", reason: "unknown_network_context")
            return false
        }
        clearAccountMapping(forUserId: uid)
        mxLog(logInfo, catCore, "Logout cleanup completed", reason: "network_context")
        return true
    }

    private static func scheduleLiveAccountReconcile() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            reconcileLiveAccountsFromDisk()
        }
    }

    @inline(__always)
    private static func mxCorrLog(_ level: Int32,
                                  _ category: UInt32,
                                  _ event: StaticString,
                                  reason: String,
                                  accountResolved: Bool,
                                  namespaceResolved: Bool,
                                  accountMatches: Bool,
                                  peerResolved: Bool,
                                  peerMatches: Bool,
                                  messageMatches: Bool,
                                  snapshotAvailable: Bool,
                                  notificationPreviewAvailable: Bool,
                                  reconciliationSucceeded: Bool,
                                  chatHistoryEntryAvailable: Bool,
                                  localPreviewDisplayed: Bool) {
        guard MxDebugLogShouldLog(level, category) else { return }
        event.withUTF8Buffer { buf in
            let s = String(decoding: buf, as: UTF8.self)
            s.withCString { eC in
                reason.withCString { rC in
                    MxDebugLogNSECorrelationEvent(level, category, eC, rC,
                                                  accountResolved, namespaceResolved, accountMatches,
                                                  peerResolved, peerMatches, messageMatches,
                                                  snapshotAvailable, notificationPreviewAvailable,
                                                  reconciliationSucceeded, chatHistoryEntryAvailable,
                                                  localPreviewDisplayed)
                }
            }
        }
    }

    private static let nseImportQueue = DispatchQueue(label: "com.mx.nse.import", qos: .utility)

    private static func importNSEDiagEntries(from dir: URL) {
        let diagURL = dir.appendingPathComponent("nse_diag.json")
        guard FileManager.default.fileExists(atPath: diagURL.path) else { return }
        var loaded: [[String: Any]] = []
        let coord = NSFileCoordinator(filePresenter: nil)
        var coordErr: NSError?
        coord.coordinate(writingItemAt: diagURL, options: .forDeleting, error: &coordErr) { url in
            if let data = try? Data(contentsOf: url),
               let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                loaded = arr
            }
            try? FileManager.default.removeItem(at: url)
        }
        guard !loaded.isEmpty else { return }
        for item in loaded {
            let lvl = (item["level"] as? NSNumber)?.int32Value ?? logDebug
            let evt = (item["event"] as? String) ?? "nse_event"
            let rsn = (item["reason"] as? String)
            let dur = (item["durMs"] as? NSNumber)?.doubleValue ?? -1.0
            let cnt = (item["count"] as? NSNumber)?.int64Value ?? Int64.min
            let tsMs = (item["ts"] as? NSNumber)?.int64Value ?? 0
            let op = (item["op"] as? String)

            if evt == "Notification received" {
                MxDebugLogRecordNSEStat(nseStatNotificationsReceived, 1)
            } else if evt == "Cache write completed" || evt == "nse_cached" {
                MxDebugLogRecordNSEStat(nseStatCacheWritesCompleted, 1)
            } else if evt == "nse_skipped_duplicate" {
                MxDebugLogRecordNSEStat(nseStatDuplicatesSkipped, 1)
            } else if evt == "nse_skipped_unscoped_account" || evt == "nse_skipped_no_ids" {
                MxDebugLogRecordNSEStat(nseStatRejectedEntries, 1)
            }

            if MxTestRecorderIsActive() {
                let traceOp = (op?.count == 8) ? "nse_\(op!)" : ""
                mxTraceNSEEvent(op: traceOp, event: evt, reason: rsn ?? "none", count: cnt)
            }

            guard MxDebugLogShouldLog(lvl, catNSE) else { continue }
            evt.withCString { eC in
                let callEvent: (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = { rC, oC in
                    MxDebugLogNSEEvent(lvl, eC, rC, dur, cnt, tsMs, oC)
                }
                if let r = rsn, !r.isEmpty, let o = op, !o.isEmpty {
                    r.withCString { rC in o.withCString { oC in callEvent(rC, oC) } }
                } else if let r = rsn, !r.isEmpty {
                    r.withCString { rC in callEvent(rC, nil) }
                } else if let o = op, !o.isEmpty {
                    o.withCString { oC in callEvent(nil, oC) }
                } else {
                    callEvent(nil, nil)
                }
            }
        }
    }

    private static func mxTraceProbeToken(_ fields: [String: Any], _ key: String, _ fallback: String) -> String {
        if let s = fields[key] as? String, !s.isEmpty, s.count <= 48 { return s }
        return fallback
    }

    private static func importNSEProbeEntries(from dir: URL) {
        let probeURL = dir.appendingPathComponent("nse_probe.json")
        guard FileManager.default.fileExists(atPath: probeURL.path) else { return }
        var records: [[String: Any]] = []
        let coord = NSFileCoordinator(filePresenter: nil)
        var coordErr: NSError?
        coord.coordinate(writingItemAt: probeURL, options: .forDeleting, error: &coordErr) { url in
            if let data = try? Data(contentsOf: url),
               let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                records = arr
            }
            try? FileManager.default.removeItem(at: url)
        }
        guard !records.isEmpty else { return }

        // Map NSE corrId -> message only when the preview cache entry has a
        // confirmed account mapping; otherwise leave the probe under nse_<corr>.
        var corrMap: [String: (uid: Int64, peer: Int64, msgId: Int32)] = [:]
        let cacheURL = dir.appendingPathComponent("pending_cache.json")
        if let data = try? Data(contentsOf: cacheURL),
           let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            for el in arr {
                guard let corr = el["corrId"] as? String, corr.count == 8,
                      let accId = (el["accountId"] as? NSNumber)?.int64Value, accId != 0,
                      let peer = (el["peer"] as? NSNumber)?.int64Value, peer != 0,
                      let msgId = (el["msgId"] as? NSNumber)?.int32Value, msgId > 0 else { continue }
                let ns = (el["accountNamespace"] as? String) ?? "unknown"
                let uid: Int64
                if ns == "tg_user_id" && accId > 0 {
                    uid = accId
                } else if let mapped = mappedUserId(forAccountRecordId: accId) {
                    uid = mapped
                } else {
                    continue
                }
                corrMap[corr] = (uid, peer, msgId)
            }
        }

        for rec in records {
            let phase = (rec["phase"] as? String) ?? "unknown"
            let fields = (rec["fields"] as? [String: Any]) ?? [:]
            let corr = (rec["op"] as? String) ?? ""
            let op: String
            let extraOp: String
            if corr.count == 8, let target = corrMap[corr],
               let mappedOp = mxTraceOp(accountId: target.uid, peer: target.peer, id: target.msgId) {
                op = mappedOp
                extraOp = "nse_\(corr)"
            } else if corr.count == 8 {
                op = "nse_\(corr)"
                extraOp = ""
            } else {
                op = "nse_unknown"
                extraOp = ""
            }
            mxTraceNSEProbe(op: op,
                            phase: phase,
                            locKey: mxTraceProbeToken(fields, "loc_key", "absent"),
                            msgId: mxTraceProbeToken(fields, "msg_id", "absent"),
                            accountId: mxTraceProbeToken(fields, "account_id", "absent"),
                            peerId: mxTraceProbeToken(fields, "peer_id", "absent"),
                            messagesField: mxTraceProbeToken(fields, "messages", "absent"),
                            payload: mxTraceProbeToken(fields, "payload", "none"),
                            body: mxTraceProbeToken(fields, "body", "empty"),
                            accountMap: mxTraceProbeToken(fields, "account_map", "unknown"),
                            accountNs: mxTraceProbeToken(fields, "account_ns", "unknown"),
                            policy: mxTraceProbeToken(fields, "policy", "unknown"),
                            deleteType: mxTraceProbeToken(fields, "delete_type", "none"),
                            ids: mxTraceProbeToken(fields, "ids", "absent"),
                            extraOp: extraOp)
        }
    }

    private static func cacheMessageSnapshotIfMissing(id: Int32, peer: Int64, text: String, source: String = "notification", accountId: Int64 = 0) -> Bool {
        guard id != 0, peer != 0, !text.isEmpty else { return false }
        let resolvedAcc = accountId > 0 ? accountId : currentAccountId()
        guard MxProtectionShouldProtectDelete(resolvedAcc, peer) else { return false }
        var stored = false
        deletedQueue.sync(flags: .barrier) {
            let key = "\(resolvedAcc):\(peer):\(id)"
            if _msgTextSnapshots[key] == nil {
                _msgTextSnapshots[key] = text
                _msgTextSources[key] = source
                stored = true
                if _msgTextSnapshots.count > 3000 {
                    for k in _msgTextSnapshots.keys.prefix(600) {
                        _msgTextSnapshots.removeValue(forKey: k)
                        _msgTextSources.removeValue(forKey: k)
                    }
                }
            }
            if peer >= -1_000_000_000_000 && cloudSnapshotLocked(resolvedAcc, id) == nil {
                _msgTextById["\(resolvedAcc):\(id)"] = ["peer": peer, "text": text, "source": source, "accountId": resolvedAcc]
                if _msgTextById.count > 2000 {
                    for k in _msgTextById.keys.prefix(400) {
                        _msgTextById.removeValue(forKey: k)
                    }
                }
            }
            if stored {
                scheduleSnapshotPersistLocked()
            }
        }
        if stored && resolvedAcc > 0 && peer != 0 {
            mxTracePreview(accountId: resolvedAcc, peer: peer, id: id,
                           source: source, state: "cached", reconciled: false)
        }
        return stored
    }

    // Called on nseImportQueue with no storage barrier held. Force the delayed
    // producers now, then acknowledge only generations actually written to disk.
    private static func persistNSEImportCheckpoint() -> Bool {
        var required = [String: UInt64]()
        deletedQueue.sync(flags: .barrier) {
            required["msg_snapshots_v2.json"] = mxScheduleJSONSave(_msgTextSnapshots, name: "msg_snapshots_v2.json")
            required["msg_snapshots.json"] = mxScheduleJSONSave(_msgTextById, name: "msg_snapshots.json")
            required["msg_authors.json"] = mxScheduleJSONSave(groupAuthors, name: "msg_authors.json")
            required["deleted_log.json"] = mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
            required["edited_log.json"] = mxScheduleJSONSave(_editedLogCache, name: "edited_log.json")
        }
        var editSaved = false
        editQueue.sync(flags: .barrier) {
            var versions = [String: [String]]()
            var dates = [String: NSNumber]()
            for key in _editOrder {
                if let value = _editHistory[key] { versions[key.storageKey] = value }
                if let date = _editLastDate[key] { dates[key.storageKey] = NSNumber(value: date) }
            }
            let payload: [String: Any] = ["versions": versions, "dates": dates]
            // Enqueue while holding editQueue, preserving order with normal edit writes.
            mxIOQueue.async {
                guard mxWriteJSONNow(payload, name: editHistoryFileName) else { return }
                UserDefaults.standard.set(versions, forKey: editUdKey)
                UserDefaults.standard.set(dates, forKey: editDateUdKey)
                // The loader prefers legacy defaults when different (rollback contract).
                editSaved = UserDefaults.standard.synchronize()
            }
        }
        let markersSaved = deletedIdsPersistQueue.sync { UserDefaults.standard.synchronize() }
        return mxIOQueue.sync {
            mxDrainIOWrites()
            mxIOLock.lock()
            let saved = required.allSatisfy { name, generation in
                (mxIOWrittenGeneration[name] ?? 0) >= generation
            }
            mxIOLock.unlock()
            return saved && editSaved && markersSaved
        }
    }

    @objc static func importBackgroundNotificationCache() {
        // A retry started by a response inherits its age (including nil when
        // saving was OFF at entry); it must not mint a fresh post-clear token.
        let mediaOperation = Thread.current.threadDictionary[responseParsingKey] != nil
            ? currentSavedMediaOperation()
            : savedMediaLifecycle.beginOperation(enabled: UserDefaults.standard.bool(forKey: savedMediaKey))
        importBackgroundNotificationCache(mediaOperation: mediaOperation)
    }

    private static func importBackgroundNotificationCache(mediaOperation: MxSavedMediaLifecycle.Operation?) {
        nseImportQueue.async {
            guard let groupURL = mxSharedAppGroupContainerURL() else {
                mxLog(logWarn, catNSE, "NSE import skipped", reason: "appgroup_nil")
                return
            }
            let dir = groupURL.appendingPathComponent("mx_nse_cache", isDirectory: true)
            importNSEDiagEntries(from: dir)
            importNSEProbeEntries(from: dir)

            let cacheURL = dir.appendingPathComponent("pending_cache.json")
            guard FileManager.default.fileExists(atPath: cacheURL.path) else { return }

            mxLog(logDebug, catNSE, "Cache read started")

            let defaults = UserDefaults.standard
            let cacheEnabled = defaults.bool(forKey: "MxBackgroundNotificationCache")
            let antiRevoke = defaults.bool(forKey: "MxAntiRevoke") || defaults.bool(forKey: "MxAntiAutoDelete")
            let antiEdit = defaults.bool(forKey: "MxAntiEdit")
            let ownId = currentAccountId()
            let cutoff = Date().timeIntervalSince1970 - (48.0 * 3600.0)

            var toImport: [(item: [String: Any], accountId: Int64, peer: Int64, msgId: Int32, text: String)] = []
            var deferredOwnUnknown: Int64 = 0
            var deferredNamespaceMismatch: Int64 = 0
            var deferredOtherAccount: Int64 = 0
            var unscopedCount: Int64 = 0
            var expiredCount: Int64 = 0
            var skippedScopeCount: Int64 = 0
            var rejectedCount: Int64 = 0

            // Phase 1: Read pending queue without deleting entries before main-store save.
            var readItems: [[String: Any]]?
            let coord = NSFileCoordinator(filePresenter: nil)
            var coordErr: NSError?
            coord.coordinate(readingItemAt: cacheURL, options: [], error: &coordErr) { url in
                guard let data = try? Data(contentsOf: url),
                      let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                    return
                }
                readItems = items
            }

            if !cacheEnabled {
                var delErr: NSError?
                coord.coordinate(writingItemAt: cacheURL, options: .forDeleting, error: &delErr) { url in
                    try? FileManager.default.removeItem(at: url)
                }
                mxLog(logDebug, catNSE, "NSE cache cleared", reason: "toggle_off")
                return
            }

            MxDebugLogRecordNSEStat(nseStatImportAttempts, 1)
            mxLog(logDebug, catNSE, "Import started")

            // Expire any stale `pending` deleted-log entries older than 48h so
            // entries never remain stuck in "waiting" forever.
            let staleCutoff = Date().timeIntervalSince1970 - (48.0 * 3600.0)
            deletedQueue.async(flags: .barrier) {
                var changed = false
                for idx in _deletedLogCache.indices {
                    var item = _deletedLogCache[idx]
                    let status = (item["status"] as? String) ?? ""
                    let isPending = (item["pendingText"] as? NSNumber)?.boolValue ?? false
                    let ts = (item["ts"] as? NSNumber)?.doubleValue ?? 0
                    if (isPending || status == "pending") && ts > 0 && ts < staleCutoff {
                        item["status"] = "expired"
                        item["pendingText"] = false
                        item["textSource"] = "unavailable"
                        item["text"] = isRu ? "(срок ожидания истёк)" : "(waiting period expired)"
                        _deletedLogCache[idx] = item
                        changed = true
                    }
                }
                if changed {
                    mxScheduleJSONSave(_deletedLogCache, name: "deleted_log.json")
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: NSNotification.Name("MxDeletedLogUpdated"), object: nil)
                    }
                }
            }

            guard let items = readItems else { return }
            MxDebugLogSetNSEStatValue(nseStatPendingCacheEntries, Int64(items.count))

            var keysToRemove = Set<String>()
            var keysAwaitingCommit = Set<String>()
            var remainingKeys = Set<String>()
            for el in items {
                let entryKey = (el["key"] as? String) ?? ""
                let ts = (el["ts"] as? NSNumber)?.doubleValue ?? 0
                if ts > 0 && ts < cutoff {
                    expiredCount += 1
                    if !entryKey.isEmpty { keysToRemove.insert(entryKey) }
                    continue
                }
                let accId = (el["accountId"] as? NSNumber)?.int64Value ?? 0
                let accNamespace = (el["accountNamespace"] as? String) ?? "unknown"
                let peer = (el["peer"] as? NSNumber)?.int64Value ?? 0
                let msgId = (el["msgId"] as? NSNumber)?.int32Value ?? 0
                let text = (el["text"] as? String) ?? ""
                let isMarker = entryKey.hasPrefix("delete:") && el["deletedIds"] is [NSNumber]
                guard peer != 0, msgId > 0, isMarker || !text.isEmpty else {
                    rejectedCount += 1
                    if !entryKey.isEmpty { keysToRemove.insert(entryKey) }
                    continue
                }
                // Strict account isolation: NEVER attach an unknown-account entry
                // (accId == 0) to an arbitrary active account.
                // Note: AccountRecordId is a signed Int64 and can be negative.
                if accId == 0 {
                    unscopedCount += 1
                    if !entryKey.isEmpty { keysToRemove.insert(entryKey) }
                    continue
                }
                if ownId == 0 && accNamespace != "tg_user_id" && mappedUserId(forAccountRecordId: accId) == nil {
                    deferredOwnUnknown += 1
                    mxTracePreview(accountId: 0, peer: peer, id: msgId,
                                   source: "notification", state: "deferred_owner", reconciled: false)
                    if !entryKey.isEmpty { remainingKeys.insert(entryKey) }
                    continue
                }
                let resolvedTargetUid: Int64
                if accNamespace == "tg_user_id" && accId > 0 {
                    resolvedTargetUid = accId
                } else {
                    // `account_id` / `unknown` (including legacy mx43/mx44 entries): resolve
                    // ONLY through the confirmed AccountRecordId -> Telegram User ID map.
                    guard let mappedUid = mappedUserId(forAccountRecordId: accId) else {
                        MxDebugLogRecordNSEStat(nseStatMappingLookupFailure, 1)
                        mxLog(logDebug, catNSE, "Mapping lookup failed", reason: accNamespace)
                        deferredNamespaceMismatch += 1
                        mxTracePreview(accountId: 0, peer: peer, id: msgId,
                                       source: "notification", state: "deferred_mapping", reconciled: false)
                        if !entryKey.isEmpty { remainingKeys.insert(entryKey) }
                        continue
                    }
                    MxDebugLogRecordNSEStat(nseStatMappingLookupSuccess, 1)
                    mxLog(logDebug, catNSE, "Mapping lookup succeeded", reason: accNamespace)
                    mxCorrLog(logDebug, catNSE, "Account mapping resolved", reason: accNamespace,
                              accountResolved: true, namespaceResolved: true, accountMatches: mappedUid == ownId,
                              peerResolved: peer != 0, peerMatches: peer != 0, messageMatches: msgId > 0,
                              snapshotAvailable: false, notificationPreviewAvailable: true,
                              reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                              localPreviewDisplayed: false)
                    resolvedTargetUid = mappedUid
                }
                toImport.append((item: el, accountId: resolvedTargetUid, peer: peer, msgId: msgId, text: text))
            }

            // Phase 2: Save confirmed snapshots & reconcile pending deleted log entries
            // for each entry's OWN confirmed account (even if another account is open in UI).
            var importedCount: Int64 = 0
            // Install previews first, even if the notification service wrote
            // the deletion before the corresponding preview.
            var markers: [(uid: Int64, peer: Int64, ids: [NSNumber], ts: Double)] = []
            for entry in toImport {
                let itemKey = (entry.item["key"] as? String) ?? ""
                var used = false
                let targetAcc = entry.accountId
                if itemKey.hasPrefix("delete:") {
                    keysToRemove.insert(itemKey)
                    guard defaults.bool(forKey: "MxAntiRevoke") ||
                          defaults.bool(forKey: "MxAntiAutoDelete"),
                          let ids = entry.item["deletedIds"] as? [NSNumber],
                          !ids.isEmpty, ids.count <= 200,
                          let ts = (entry.item["ts"] as? NSNumber)?.doubleValue, ts >= cutoff,
                          MxProtectionShouldProtectDelete(targetAcc, entry.peer),
                          isDeletedScopeAllowed(peer: entry.peer), !isPeerSkippedForDeleted(entry.peer) else { continue }
                    keysToRemove.remove(itemKey)
                    keysAwaitingCommit.insert(itemKey)
                    markers.append((targetAcc, entry.peer, ids, ts))
                    continue
                }
                if antiRevoke && MxProtectionShouldProtectDelete(targetAcc, entry.peer) {
                    if isDeletedScopeAllowed(peer: entry.peer) && !isPeerSkippedForDeleted(entry.peer) {
                        let stored = cacheMessageSnapshotIfMissing(id: entry.msgId, peer: entry.peer, text: entry.text, source: "notification", accountId: targetAcc)
                        let reconciled = reconcileDeletedLogEntry(accountId: targetAcc, id: entry.msgId, peer: entry.peer, text: entry.text, source: "notification")
                        if stored && !reconciled {
                            mxLog(logDebug, catNSE, "Preview cached without pending deletion", reason: "no_pending_match")
                        }
                        if stored || reconciled {
                            used = true
                        }
                        if used {
                            mxTracePreview(accountId: targetAcc, peer: entry.peer, id: entry.msgId,
                                           source: "notification", state: "imported", reconciled: reconciled)
                        }
                    } else {
                        skippedScopeCount += 1
                    }
                }
                if antiEdit && MxProtectionShouldProtectEdit(targetAcc, entry.peer) {
                    // Never overwrites an already-recorded network original.
                    recordOriginalText(entry.text, forId: entry.msgId, peer: entry.peer, accountId: targetAcc)
                    used = true
                }
                if used {
                    importedCount += 1
                }
                if !itemKey.isEmpty {
                    keysAwaitingCommit.insert(itemKey)
                }
            }

            for marker in markers {
                for number in marker.ids {
                    guard let id = Int32(exactly: number.int64Value), id > 0 else { continue }
                    rememberDeletion(accountId: marker.uid, peer: marker.peer, id: id)
                    recordDeletedLogEntry(id: id, peer: marker.peer, owner: marker.uid, deletedAt: marker.ts, mediaOperation: mediaOperation)
                    mxLog(logDebug, catNSE, "Deletion marker processed", reason: "explicit_notification")
                }
            }

            if importedCount > 0 {
                flushPendingDeletions(reason: "preview_imported")
            }

            if !keysAwaitingCommit.isEmpty {
                if persistNSEImportCheckpoint() {
                    keysToRemove.formUnion(keysAwaitingCommit)
                } else {
                    importedCount = 0
                    remainingKeys.formUnion(keysAwaitingCommit)
                    mxLog(logWarn, catNSE, "NSE import deferred", reason: "checkpoint_write_failed")
                }
            }

            // Phase 3: Remove ONLY entries that were expired, rejected, or confirmed saved.
            // Preserve deferred entries and any brand-new entries written concurrently by NSE.
            if !keysToRemove.isEmpty {
                var writeErr: NSError?
                coord.coordinate(writingItemAt: cacheURL, options: .forReplacing, error: &writeErr) { url in
                    guard let data = try? Data(contentsOf: url),
                          let latest = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                        return
                    }
                    let kept = latest.filter { el in
                        let k = (el["key"] as? String) ?? ""
                        return !keysToRemove.contains(k)
                    }
                    MxDebugLogSetNSEStatValue(nseStatPendingCacheEntries, Int64(kept.count))
                    if kept.isEmpty {
                        try? FileManager.default.removeItem(at: url)
                    } else if let out = try? JSONSerialization.data(withJSONObject: kept, options: []) {
                        try? out.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                        var rv = URLResourceValues()
                        rv.isExcludedFromBackup = true
                        var mutURL = url
                        try? mutURL.setResourceValues(rv)
                    }
                }
            }

            for k in remainingKeys { _uniqueDeferredKeys.insert(k) }
            for k in keysToRemove { _uniqueDeferredKeys.remove(k) }
            MxDebugLogSetNSEStatValue(nseStatUniqueDeferredEntries, Int64(_uniqueDeferredKeys.count))

            if importedCount > 0 {
                MxDebugLogRecordNSEStat(nseStatImportSuccess, 1)
                MxDebugLogRecordNSEStat(nseStatCacheEntriesImported, importedCount)
                "lastImportFailureReason".withCString { kC in "none".withCString { vC in MxDebugLogSetNSEStringStat(kC, vC) } }
                mxLog(logInfo, catNSE, "Import completed", count: importedCount)
                mxLog(logInfo, catNSE, "Cache entry imported", count: importedCount)
            }
            if deferredOwnUnknown > 0 {
                "lastImportFailureReason".withCString { kC in "own_account_unknown".withCString { vC in MxDebugLogSetNSEStringStat(kC, vC) } }
            } else if deferredNamespaceMismatch > 0 {
                "lastImportFailureReason".withCString { kC in "unsupported_account_namespace".withCString { vC in MxDebugLogSetNSEStringStat(kC, vC) } }
            } else if deferredOtherAccount > 0 {
                "lastImportFailureReason".withCString { kC in "different_account".withCString { vC in MxDebugLogSetNSEStringStat(kC, vC) } }
            }
            if deferredOwnUnknown > 0 {
                MxDebugLogRecordNSEStat(nseStatOwnAccountUnavailable, deferredOwnUnknown)
                MxDebugLogRecordNSEStat(nseStatImportDeferred, deferredOwnUnknown)
                mxLog(logDebug, catNSE, "Account identity unavailable", reason: "own_account_unknown", count: deferredOwnUnknown)
                mxLog(logDebug, catNSE, "Import deferred", reason: "account_not_ready", count: deferredOwnUnknown)
            }
            if deferredNamespaceMismatch > 0 {
                MxDebugLogRecordNSEStat(nseStatNamespaceMismatches, deferredNamespaceMismatch)
                MxDebugLogRecordNSEStat(nseStatImportDeferred, deferredNamespaceMismatch)
                mxCorrLog(logWarn, catNSE, "Account mapping unavailable", reason: "unsupported_account_namespace",
                          accountResolved: ownId > 0, namespaceResolved: false, accountMatches: false,
                          peerResolved: false, peerMatches: false, messageMatches: false,
                          snapshotAvailable: false, notificationPreviewAvailable: true,
                          reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                          localPreviewDisplayed: false)
                mxLog(logWarn, catNSE, "Account namespace mismatch", reason: "unsupported_account_namespace", count: deferredNamespaceMismatch)
            }
            if deferredOtherAccount > 0 {
                MxDebugLogRecordNSEStat(nseStatAccountMismatches, deferredOtherAccount)
                MxDebugLogRecordNSEStat(nseStatImportDeferred, deferredOtherAccount)
                mxCorrLog(logDebug, catNSE, "Account isolation rejected", reason: "different_account",
                          accountResolved: ownId > 0, namespaceResolved: true, accountMatches: false,
                          peerResolved: false, peerMatches: false, messageMatches: false,
                          snapshotAvailable: false, notificationPreviewAvailable: true,
                          reconciliationSucceeded: false, chatHistoryEntryAvailable: false,
                          localPreviewDisplayed: false)
                mxLog(logDebug, catNSE, "Account mismatch", reason: "different_account", count: deferredOtherAccount)
            }
            if unscopedCount > 0 {
                MxDebugLogRecordNSEStat(nseStatRejectedEntries, unscopedCount)
                mxLog(logDebug, catNSE, "Cache entry rejected", reason: "missing_account_id", count: unscopedCount)
            }
            if rejectedCount > 0 {
                MxDebugLogRecordNSEStat(nseStatRejectedEntries, rejectedCount)
                mxLog(logDebug, catNSE, "Cache entry rejected", reason: "missing_ids", count: rejectedCount)
            }
            if expiredCount > 0 {
                MxDebugLogRecordNSEStat(nseStatExpiredDropped, expiredCount)
                mxLog(logDebug, catNSE, "Cache entry expired", reason: "cache_expired", count: expiredCount)
            }
            if skippedScopeCount > 0 {
                mxLog(logDebug, catNSE, "Cache entry rejected", reason: "scope_disabled", count: skippedScopeCount)
            }
            _ = remainingKeys
        }
    }

    // MARK: - Anti-Edit

    /// Every text version of a message we have seen, oldest first. Element 0 is
    /// the original, which is what Anti-Edit restores.
    ///
    /// Writes take a barrier synchronously rather than asynchronously: a single
    /// pass over a response records an original and then reads it back, so the
    /// ordering has to be deterministic.
    private static let editQueue = DispatchQueue(label: "com.mx.editHistory",
                                                 attributes: .concurrent)

    /// What identifies a message: the conversation together with the number.
    ///
    /// A message id on its own does not. Channel and supergroup numbering
    /// restarts at 1 for every peer, so id 7 exists in every channel you are in.
    ///
    /// 1.4.3 fixed the *lookup* by remembering one peer per id and refusing a
    /// hit from anywhere else. That stopped the false pencils and started
    /// disappearing ones: the store still held a single slot per bare id, so the
    /// moment another chat produced a message with the same number it took the
    /// slot over, resetting the versions and reassigning the peer. Coming back
    /// to the first chat, the lookup then failed its own peer check and the
    /// pencil was gone — measured as id=9 in one channel answering 2 versions
    /// and 0 versions on different passes.
    ///
    /// Both chats can be tracked at once now, because the peer is part of the
    /// key rather than a note beside it.
    private struct EditKey: Hashable {
        let accountId: Int64
        let peer: Int64
        let id: Int32

        /// Format v2 (mx48+): "accountId:peer:id". Backward-compatible reader
        /// accepts legacy v1 "peer:id" as accountId=0 (preserved safely as
        /// unscoped, never merged into an arbitrary active account).
        var storageKey: String {
            return accountId > 0 ? "\(accountId):\(peer):\(id)" : "\(peer):\(id)"
        }

        init(accountId: Int64, peer: Int64, id: Int32) {
            self.accountId = accountId
            self.peer = peer
            self.id = id
        }

        init?(storageKey: String) {
            let parts = storageKey.split(separator: ":", maxSplits: 3)
            if parts.count == 3,
               let acc = Int64(parts[0]),
               let peer = Int64(parts[1]),
               let id = Int32(parts[2]) {
                self.accountId = acc
                self.peer = peer
                self.id = id
            } else if parts.count == 2,
                      let peer = Int64(parts[0]),
                      let id = Int32(parts[1]) {
                self.accountId = 0
                self.peer = peer
                self.id = id
            } else {
                return nil
            }
        }
    }

    private static var _editHistory = [EditKey: [String]]()
    private static var _editLastDate = [EditKey: Int32]()
    private static var _editOrder = [EditKey]()   // insertion order, for trimming
    private static var _editLoaded = false
    private static var _editPersistScheduled = false

    /// New key: the old one held the id-keyed layout this replaces, and reading
    /// it back under the new shape would misfile every entry.
    /// Companion map storing last accepted edit_date per "peer:id" so stale
    /// out-of-order updates are rejected even across app restarts while keeping
    /// MxEditHistoryByPeer backward-compatible as [String: [String]].
    private static let editUdKey = "MxEditHistoryByPeer"
    private static let editDateUdKey = "MxEditLastDateByPeer"

    /// The 1.4.3 pair, read once to carry existing history across and never
    /// written again.
    private static let legacyEditUdKey = "MxEditHistory"
    private static let legacyEditPeersUdKey = "MxEditHistoryPeers"

    private static let maxTrackedMessages = 2000
    private static let maxVersionsPerMessage = 20

    // MARK: - Hot-path feature flag snapshot

    private struct MxFeatureFlags {
        var antiRevoke = false
        var antiAutoDelete = false
        var antiSelfDestruct = false
        var keepVoiceUnplayed = false
        var disableForwardRestriction = false
        var antiEdit = false
        var showSensitiveContent = false
        var showBlockedChats = false
        var profileChangesLog = false
        var hideDisappearingLabel = false
        var showPeerInfo = false
        var ownIdKnown = false
        var loaded = false
    }

    // Refreshed on every NSUserDefaultsDidChangeNotification (Hooks.xm) and on
    // foreground. One locked snapshot read per response/batch replaces ~12
    // UserDefaults lookups per response; values match a direct read.
    private static let featureFlagsLock = NSLock()
    private static var _featureFlags = MxFeatureFlags()

    private static func readFeatureFlagsFromDefaults() -> MxFeatureFlags {
        let d = UserDefaults.standard
        var f = MxFeatureFlags()
        f.antiRevoke = d.bool(forKey: "MxAntiRevoke")
        f.antiAutoDelete = d.bool(forKey: "MxAntiAutoDelete")
        f.antiSelfDestruct = d.bool(forKey: "MxAntiSelfDestruct")
        f.keepVoiceUnplayed = d.bool(forKey: "MxKeepVoiceUnplayed")
        f.disableForwardRestriction = d.bool(forKey: "disableForwardRestriction")
        f.antiEdit = d.bool(forKey: "MxAntiEdit")
        f.showSensitiveContent = d.bool(forKey: "MxShowSensitiveContent")
        f.showBlockedChats = d.bool(forKey: "MxShowBlockedChats")
        f.profileChangesLog = d.bool(forKey: "MxProfileChangesLog")
        f.hideDisappearingLabel = d.bool(forKey: "MxHideDisappearingLabel")
        f.showPeerInfo = d.bool(forKey: "MxShowPeerInfo")
        f.ownIdKnown = d.integer(forKey: "MxLastKnownUserId") != 0
        f.loaded = true
        return f
    }

    @objc static func refreshFeatureFlags() {
        let fresh = readFeatureFlagsFromDefaults()
        featureFlagsLock.lock()
        _featureFlags = fresh
        featureFlagsLock.unlock()
    }

    private static func featureFlags() -> MxFeatureFlags {
        featureFlagsLock.lock()
        let current = _featureFlags
        featureFlagsLock.unlock()
        if current.loaded { return current }
        let fresh = readFeatureFlagsFromDefaults()
        featureFlagsLock.lock()
        if !_featureFlags.loaded { _featureFlags = fresh }
        let result = _featureFlags
        featureFlagsLock.unlock()
        return result
    }

    private static var isAntiRevokeOrAutoDeleteEnabled: Bool {
        let f = featureFlags()
        return f.antiRevoke || f.antiAutoDelete
    }

    private static var isStripForwardsEnabled: Bool {
        let f = featureFlags()
        return f.disableForwardRestriction
    }

    private static var isAntiEditEnabled: Bool {
        return featureFlags().antiEdit
    }

    // MARK: - Custom Stars balance (display only)

    /// The number the user typed in the Mx menu, or nil when the feature is
    /// off. Purely cosmetic: the server keeps its own count, so anything that
    /// actually spends stars still fails exactly as it would have.
    private static var customStarsBalance: Int64? {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "MxCustomStarsEnabled") else { return nil }
        let value = defaults.object(forKey: "MxCustomStarsValue") as? NSNumber
        guard let amount = value?.int64Value, amount >= 0 else { return nil }
        return amount
    }

    private static var isCustomStarsEnabled: Bool {
        return customStarsBalance != nil
    }

    private static var isSensitiveContentEnabled: Bool {
        return featureFlags().showSensitiveContent
    }

    private static var isBlockedChatsEnabled: Bool {
        return featureFlags().showBlockedChats
    }

    /// Replaces the balance in a starsStatus, keeping every other field.
    /// Returns nil when the feature is off or the value already matches, so the
    /// caller can skip re-serialising an unchanged reply.
    private static func fakeStarsStatus(_ status: Api.payments.StarsStatus) -> Api.payments.StarsStatus? {
        guard let amount = customStarsBalance else { return nil }
        guard case let .starsStatus(data) = status else { return nil }
        if case let .starsAmount(current) = data.balance,
           current.amount == amount, current.nanos == 0 {
            return nil
        }
        let balance = Api.StarsAmount.starsAmount(Api.StarsAmount.Cons_starsAmount(amount: amount, nanos: 0))
        mxLog(logDebug, catUI, "Stars balance overridden")
        return Api.payments.StarsStatus.starsStatus(Api.payments.StarsStatus.Cons_starsStatus(
            flags: data.flags,
            balance: balance,
            subscriptions: data.subscriptions,
            subscriptionsNextOffset: data.subscriptionsNextOffset,
            subscriptionsMissingBalance: data.subscriptionsMissingBalance,
            history: data.history,
            nextOffset: data.nextOffset,
            chats: data.chats,
            users: data.users))
    }

    /// The push counterpart of the above. Without it the faked number survives
    /// only until the next balance update lands and overwrites it.
    private static func fakeStarsBalanceUpdate(_ update: Api.Update) -> (Api.Update, Bool) {
        guard let amount = customStarsBalance else { return (update, false) }
        guard case let .updateStarsBalance(data) = update else { return (update, false) }
        if case let .starsAmount(current) = data.balance,
           current.amount == amount, current.nanos == 0 {
            return (update, false)
        }
        let balance = Api.StarsAmount.starsAmount(Api.StarsAmount.Cons_starsAmount(amount: amount, nanos: 0))
        return (Api.Update.updateStarsBalance(Api.Update.Cons_updateStarsBalance(balance: balance)), true)
    }

    /// Legacy diag() is retired in favor of structured, privacy-safe mxLog().
    private static let diagEnabled = false

    private static func diag(_ message: String) {
        // Intentionally no-op: old free-form diag strings carried real IDs/dumps.
        _ = message
    }

    /// Reports each distinct TL constructor reaching the rewriter, once each and
    /// capped, so a device log shows what actually flows through without
    /// drowning in per-message noise. Diagnostic only.
    private static var seenSignatures = Set<Int32>()
    private static let signatureQueue = DispatchQueue(label: "com.mx.diagSignatures")

    private static func diagSignature(_ signature: Int32) {
        guard diagEnabled else { return }
        signatureQueue.sync {
            guard seenSignatures.count < 60, seenSignatures.insert(signature).inserted else { return }
            diag(String(format: "tl-in 0x%08X", UInt32(bitPattern: signature)))
        }
    }

    /// Known MTProto transport/service constructors that belong to the wire
    /// protocol layer rather than Telegram's `Api.*` schema.
    private static let knownTransportConstructors: [UInt32: String] = [
        0x73F1F8DC: "msg_container",
        0x3072CFA1: "gzip_packed",
        0xF35C6D01: "rpc_result",
        0x62D6B459: "msgs_ack",
        0x347773C5: "pong",
        0x9EC20908: "new_session_created",
        0xEDAB447B: "bad_server_salt",
    ]

    /// Standard TL containers whose element type is determined by the RPC
    /// request schema rather than encoded inside the container header itself.
    /// `users.getUsers` parses `0x1CB5C415` directly inside `harvestPeerNames`;
    /// other RPC replies cannot be guessed safely without request type info.
    private static let knownContainerConstructors: [UInt32: String] = [
        0x1CB5C415: "vector",
    ]

    /// Known Telegram API objects intentionally absent from the slim Layer 236
    /// subset generated for MxGram (all confirmed unused by any rewriting feature
    /// against official Telegram / MTProto TL schemas).
    private static let knownUnsupportedApiConstructors: [UInt32: String] = [
        // Previously verified in mx41-test2 / mx42-test3:
        0x8DCA6AA5: "photos.photos",
        0xCC1A241E: "config",
        // Confirmed from mx42-test3 (09fe3cb) real iPhone diagnostic report:
        0x0E1F6896: "wallet.tonConnectSessions",
        0x114FF30D: "contacts.contactBirthdays",
        0x17D7F87B: "account.connectedBots",
        0x2AD93719: "messages.dialogFilters",
        0x2BA1F5CE: "help.peerColorsNotModified",
        0x2CB51097: "messages.favedStickers",
        0x30A6EC7E: "messages.stickers",
        0x34A2F297: "users.savedMusic",
        0x3C4301C0: "attachMenuBots",
        0x43B46B20: "defaultHistoryTTL",
        0x4BFF8EA0: "account.authorizations",
        0x4D22FF98: "webViewResultUrl",
        0x4FCBA9C8: "messages.archivedStickers",
        0x5334759C: "help.premiumPromo",
        0x63CACF26: "account.autoDownloadSettings",
        0x6FB4AD87: "messages.emojiGroupsNotModified",
        0x7A1E11D1: "emojiList",
        0x7A3F6DFF: "shareThemeBackdropsNotModified",
        0x84A02A0D: "messages.savedGifs",
        0x84D19185: "messages.affectedMessages",
        0x88D37C56: "messages.recentStickers",
        0x8A2932F3: "payments.starGiftCollections",
        0x90C467D1: "account.emojiStatuses",
        0x93CC1F32: "help.countriesListNotModified",
        0x957B50FB: "account.password",
        0x998D6636: "account.savedMusicIds",
        0x9F071957: "messages.availableReactionsNotModified",
        0xB74BA9D2: "contacts.contactsNotModified",
        0xB8D0AFDF: "accountDaysTTL",
        0xBE382906: "messages.featuredStickers",
        0xC1F46103: "aicompose.tonesNotModified",
        0xC31C8F4E: "account.webBrowserSettingsNotModified",
        0xC3987A3A: "stories.albums",
        0xC45A6536: "help.noAppUpdate",
        0xC6DC0C66: "messages.featuredStickersNotModified",
        0xCDBBCEBB: "messages.allStickers",
        0xD1ED9A5B: "messages.availableEffectsNotModified",
        0xDD18782E: "help.appConfig",
        0xE021F2F6: "messages.botResults",
        0xE3309F7F: "help.termsOfServiceUpdateEmpty",
        0xE86602C3: "messages.allStickersNotModified",
        0xEAFDF716: "messages.reactions",
        0xED56C9FC: "account.webAuthorizations",
        0xF41EB622: "account.themesNotModified",
        0xFBF6E8B1: "account.savedRingtonesNotModified",
        0xFE41B34F: "globalPrivacySettings",
    ]

    private static var tlConstructorCounts = [String: Int64]()
    private static let maxTrackedTLCtorKeys = 128
    private static var apiLoggerInstalled = false

    private static func callTLStat(outcome: Int32, ctor: UInt32, typeName: String?, reason: String, source: String) {
        reason.withCString { rC in
            source.withCString { sC in
                if let tn = typeName {
                    tn.withCString { tC in
                        MxDebugLogRecordTLStat(outcome, ctor, tC, rC, sC)
                    }
                } else {
                    MxDebugLogRecordTLStat(outcome, ctor, nil, rC, sC)
                }
            }
        }
    }

    private static func callTLEvent(level: Int32, ctor: UInt32, typeName: String?, reason: String, source: String, occurrences: Int64) {
        reason.withCString { rC in
            source.withCString { sC in
                if let tn = typeName {
                    tn.withCString { tC in
                        MxDebugLogTLParserEvent(level, ctor, tC, rC, sC, occurrences)
                    }
                } else {
                    MxDebugLogTLParserEvent(level, ctor, nil, rC, sC, occurrences)
                }
            }
        }
    }

    private static func recordTLIssue(ctor: UInt32,
                                      typeName: String?,
                                      reason: String,
                                      source: String,
                                      outcome: Int32,
                                      level: Int32) {
        guard MxDebugLogIsEnabled() else { return }
        callTLStat(outcome: outcome, ctor: ctor, typeName: typeName, reason: reason, source: source)
        guard MxDebugLogShouldLog(level, catTLParser) else { return }
        signatureQueue.async {
            let key = String(format: "%08X", ctor) + "|" + reason + "|" + source
            let nextCount: Int64
            if let prev = tlConstructorCounts[key] {
                nextCount = prev + 1
                tlConstructorCounts[key] = nextCount
            } else {
                if tlConstructorCounts.count >= maxTrackedTLCtorKeys {
                    tlConstructorCounts.removeAll(keepingCapacity: true)
                }
                nextCount = 1
                tlConstructorCounts[key] = 1
            }
            callTLEvent(level: level, ctor: ctor, typeName: typeName, reason: reason, source: source, occurrences: nextCount)
        }
    }

    private static func classifyAndRecordUnparsed(_ signature: Int32, source: String) {
        guard MxDebugLogIsEnabled() else { return }
        let ctor = UInt32(bitPattern: signature)
        if let transportName = knownTransportConstructors[ctor] {
            recordTLIssue(ctor: ctor,
                          typeName: transportName,
                          reason: "unsupported_transport_object",
                          source: source,
                          outcome: tlOutcomeTransportSkipped,
                          level: logDebug)
        } else if let containerName = knownContainerConstructors[ctor] {
            recordTLIssue(ctor: ctor,
                          typeName: containerName,
                          reason: "unsupported_container",
                          source: source,
                          outcome: tlOutcomeTransportSkipped,
                          level: logDebug)
        } else if let apiName = knownUnsupportedApiConstructors[ctor] {
            recordTLIssue(ctor: ctor,
                          typeName: apiName,
                          reason: "unsupported_constructor",
                          source: source,
                          outcome: tlOutcomeUnsupportedSkipped,
                          level: logDebug)
        } else {
            recordTLIssue(ctor: ctor,
                          typeName: nil,
                          reason: "parser_not_registered",
                          source: source,
                          outcome: tlOutcomeUnknownCtor,
                          level: logWarn)
        }
    }

    private static func parseMissingConstructorHex(from message: String) -> UInt32? {
        let prefix = "Type constructor "
        let suffix = " not found"
        guard message.hasPrefix(prefix), message.hasSuffix(suffix) else { return nil }
        let start = message.index(message.startIndex, offsetBy: prefix.count)
        let end = message.index(message.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        return UInt32(message[start..<end], radix: 16)
    }

    /// Routes the generated API layer's own "type constructor not found"
    /// reports into structured `TL_PARSER` diagnostics (never logging raw
    /// message strings or collapsing distinct constructors together).
    private static func installApiLogger() {
        guard !apiLoggerInstalled else { return }
        apiLoggerInstalled = true
        setTelegramApiLogger { message in
            guard MxDebugLogIsEnabled() else { return }
            if let hexVal = parseMissingConstructorHex(from: message) {
                classifyAndRecordUnparsed(Int32(bitPattern: hexVal), source: "nested_api_parse")
            } else {
                recordTLIssue(ctor: 0,
                              typeName: nil,
                              reason: "parse_failed",
                              source: "api_logger",
                              outcome: tlOutcomeParseError,
                              level: logWarn)
            }
        }
    }

    private static let editHistoryFileName = "edit_history.json"

    private static func applyLoadedEditHistory(_ saved: [String: [String]], dates: [String: NSNumber]) {
        for (key, versions) in saved {
            guard let editKey = EditKey(storageKey: key), !versions.isEmpty else { continue }
            _editHistory[editKey] = versions
            if let d = dates[key] {
                _editLastDate[editKey] = d.int32Value
            }
            _editOrder.append(editKey)
        }
    }

    private static func loadEditHistory() {
        editQueue.async(flags: .barrier) {
            guard !_editLoaded else { return }
            _editLoaded = true
            // 1) Read both sources. The legacy defaults keys are also written by
            // older builds after a rollback (and by clear operations), so when
            // they exist and differ from the JSON file they are the newer state.
            let filePayload = mxLoadJSON(editHistoryFileName, udKey: "", as: [String: Any].self, fallback: [String: Any]())
            let fileVersions = filePayload["versions"] as? [String: [String]]
            let fileDates = (filePayload["dates"] as? [String: NSNumber]) ?? [:]
            let hasDefaults = UserDefaults.standard.object(forKey: editUdKey) != nil
            let defaultsVersions = UserDefaults.standard.dictionary(forKey: editUdKey) as? [String: [String]]
            let defaultsDates = (UserDefaults.standard.dictionary(forKey: editDateUdKey) as? [String: NSNumber]) ?? [:]

            if hasDefaults, let saved = defaultsVersions {
                applyLoadedEditHistory(saved, dates: defaultsDates)
                let differs = (saved != (fileVersions ?? [:])) || (defaultsDates != fileDates)
                if differs {
                    mxLog(logInfo, catAntiEdit, "Edit history loaded from defaults", count: Int64(_editOrder.count))
                    writeEditHistoryLocked()
                } else {
                    mxLog(logInfo, catAntiEdit, "Edit history loaded", count: Int64(_editOrder.count))
                }
                return
            }
            if let saved = fileVersions {
                applyLoadedEditHistory(saved, dates: fileDates)
                mxLog(logInfo, catAntiEdit, "Edit history loaded", count: Int64(_editOrder.count))
                return
            }

            // 2) Nothing under the new keys: carry across whatever 1.4.3 left, then
            // let the next flush write it in the new shape. An entry with no
            // peer came from a build that tracked bare ids and cannot be placed
            // in any conversation, so it is dropped rather than guessed at.
            var dropped = 0
            let savedPeers = (UserDefaults.standard.dictionary(forKey: legacyEditPeersUdKey) as? [String: NSNumber]) ?? [:]
            guard let legacy = UserDefaults.standard.dictionary(forKey: legacyEditUdKey) as? [String: [String]] else { return }
            for (key, versions) in legacy {
                guard let id = Int32(key), !versions.isEmpty else { continue }
                guard let peer = savedPeers[key]?.int64Value, peer != 0 else {
                    dropped += 1
                    continue
                }
                let editKey = EditKey(accountId: 0, peer: peer, id: id)
                _editHistory[editKey] = versions
                _editOrder.append(editKey)
            }
            mxLog(logInfo, catAntiEdit, "Edit history migrated", count: Int64(_editOrder.count))
            if diagEnabled { diag("anti-edit migrated \(_editOrder.count) entries from 1.4.3, dropped \(dropped) without a peer") }
        }
    }

    // Accessed only on mxIOQueue.
    private static var _editHistoryPersistPending: ([String: [String]], [String: NSNumber])?
    private static var _editHistoryPersistInFlight = false

    /// Builds both version history and companion last-edit dates under the
    /// editQueue barrier, then hands the COW snapshots to mxIOQueue so the
    /// UserDefaults writes never hold the barrier. Serial queue + coalescing
    /// keep FIFO order; the newest snapshot always wins.
    private static func writeEditHistoryLocked() {
        var out = [String: [String]]()
        var outDates = [String: NSNumber]()
        for key in _editOrder {
            if let versions = _editHistory[key] {
                out[key.storageKey] = versions
                if let d = _editLastDate[key] {
                    outDates[key.storageKey] = NSNumber(value: d)
                }
            }
        }
        mxIOQueue.async {
            _editHistoryPersistPending = (out, outDates)
            if _editHistoryPersistInFlight { return }
            _editHistoryPersistInFlight = true
            while let pending = _editHistoryPersistPending {
                _editHistoryPersistPending = nil
                let payload: [String: Any] = ["versions": pending.0, "dates": pending.1]
                _ = mxWriteJSONNow(payload, name: editHistoryFileName)
                // Dual-write the legacy UserDefaults keys: rolling back to the
                // previous build still sees every edit made by this build.
                UserDefaults.standard.set(pending.0, forKey: editUdKey)
                UserDefaults.standard.set(pending.1, forKey: editDateUdKey)
            }
            _editHistoryPersistInFlight = false
        }
        mxLog(logDebug, catAntiEdit, "Edit history persisted", count: Int64(out.count))
    }

    /// Coalesced write-back, for recording originals. Must be called with the
    /// barrier held.
    ///
    /// An original is recorded for *every* message that passes through, so
    /// persisting each one eagerly would mean a UserDefaults write per message.
    /// Losing a few of those to a kill costs nothing: the message is still on
    /// the server and will be recorded again next time it is seen.
    private static func scheduleEditPersistLocked() {
        guard !_editPersistScheduled else { return }
        _editPersistScheduled = true
        editQueue.asyncAfter(deadline: .now() + 5.0, flags: .barrier) {
            _editPersistScheduled = false
            writeEditHistoryLocked()
        }
    }

    /// Remember a message's text the first time we see it. Later sightings are
    /// ignored, so the stored element 0 always stays the pre-edit original.
    ///
    /// A sighting from a *different* conversation under the same id is simply a
    /// different message, and now gets an entry of its own — the two no longer
    /// compete for one slot.
    ///
    /// Nothing is tracked without a peer. An entry that cannot say which chat it
    /// belongs to cannot be checked against the next message of the same number,
    /// which is the whole point.
    private static func recordOriginalText(_ text: String, forId id: Int32, peer: Int64, accountId: Int64 = 0) {
        guard id != 0, peer != 0, !text.isEmpty else { return }
        let acc = accountId > 0 ? accountId : currentAccountId()
        guard MxProtectionShouldProtectEdit(acc, peer) else {
            mxLog(logDebug, catAntiEdit, "Edit skipped by chat policy", reason: "record_original")
            return
        }
        let key = EditKey(accountId: acc, peer: peer, id: id)
        var recorded = false
        editQueue.sync(flags: .barrier) {
            guard _editHistory[key] == nil else { return }
            _editHistory[key] = [text]
            _editOrder.append(key)
            while _editOrder.count > maxTrackedMessages {
                let oldest = _editOrder.removeFirst()
                _editHistory.removeValue(forKey: oldest)
                _editLastDate.removeValue(forKey: oldest)
            }
            scheduleEditPersistLocked()
            recorded = true
        }
        if recorded {
            mxLog(logDebug, catAntiEdit, "Original recorded")
        }
    }

    /// The conversation a message belongs to, as one number.
    ///
    /// Bot-API encoding: users stay positive, basic groups go negative, and
    /// channels are pushed past the group range, so the three id namespaces
    /// cannot collide with one another.
    private static func peerKey(_ peer: Api.Peer) -> Int64 {
        switch peer {
        case let .peerUser(data): return data.userId
        case let .peerChat(data): return -data.chatId
        case let .peerChannel(data): return -(1_000_000_000_000 + data.channelId)
        }
    }

    // Accessed only on deletedQueue. These counts survive journal trimming and clearing.
    private static var journalActivity: [Int64: (deleted: Int, edited: Int)] = [:]

    @objc static func journalActivityForAccountId(_ accountId: Int64) -> [String: NSNumber] {
        return deletedQueue.sync {
            let counts = journalActivity[accountId] ?? (deleted: 0, edited: 0)
            return ["deleted": NSNumber(value: counts.deleted), "edited": NSNumber(value: counts.edited)]
        }
    }

    private static func recordEditedLogEntry(id: Int32, peer: Int64, oldText: String, newText: String, accountId: Int64 = 0) {
        let acc = accountId > 0 ? accountId : currentAccountId()
        guard MxProtectionShouldProtectEdit(acc, peer) else {
            mxLog(logDebug, catAntiEdit, "Edit skipped by chat policy", reason: "record_edit_log")
            return
        }
        let info = cachedPeerInfo(forId: NSNumber(value: peer))
        let baseName = info?["name"] ?? "ID \(peer)"
        let uname = info?["username"] ?? ""
        let peerName = uname.isEmpty ? baseName : "\(baseName) (@\(uname))"
        let peerType: String
        if peer < -1_000_000_000_000 {
            peerType = "channel"
        } else if peer < 0 {
            peerType = "group"
        } else {
            peerType = "private"
        }
        let author = groupAuthor(account: acc, peer: peer, id: id)
        let entry: [String: Any] = [
            "accountId": acc,
            "id": id,
            "peer": peer,
            "peerType": peerType,
            "peerName": peerName,
            "authorName": author.name,
            "authorId": author.id,
            "username": uname,
            "oldText": oldText,
            "newText": newText,
            "ts": Date().timeIntervalSince1970
        ]
        deletedQueue.async(flags: .barrier) {
            _editedLogCache.insert(entry, at: 0)
            journalActivity[acc, default: (0, 0)].edited += 1
            if _editedLogCache.count > 200 { _editedLogCache = Array(_editedLogCache.prefix(200)) }
            mxScheduleJSONSave(_editedLogCache, name: "edited_log.json")
            mxLog(logDebug, catAntiEdit, "Edit log updated", count: Int64(_editedLogCache.count))
        }
    }

    private static func appendEditedText(_ text: String, forId id: Int32, peer: Int64, editDate: Int32? = nil, accountId: Int64 = 0) -> (saved: Bool, count: Int, prevText: String?, skipReason: String?) {
        guard id != 0, peer != 0 else { return (false, 0, nil, "invalid_key") }
        let acc = accountId > 0 ? accountId : currentAccountId()
        let key = EditKey(accountId: acc, peer: peer, id: id)
        var prevText: String?
        var newCount = 0
        var skipReason: String?
        editQueue.sync(flags: .barrier) {
            guard var versions = _editHistory[key] else {
                skipReason = "no_original"
                return
            }
            if let ed = editDate, let prevDate = _editLastDate[key], ed < prevDate {
                skipReason = "stale_edit_date"
                newCount = versions.count
                return
            }
            guard versions.last != text else {
                skipReason = "duplicate_version"
                newCount = versions.count
                return
            }
            prevText = versions.last
            versions.append(text)
            if versions.count > maxVersionsPerMessage {
                // Drop the middle, never element 0 — that is the original.
                versions.removeSubrange(1..<(versions.count - maxVersionsPerMessage + 1))
            }
            _editHistory[key] = versions
            if let ed = editDate {
                _editLastDate[key] = ed
            }
            newCount = versions.count
            writeEditHistoryLocked()
        }
        guard let oldText = prevText else {
            return (false, newCount, nil, skipReason)
        }
        recordEditedLogEntry(id: id, peer: peer, oldText: oldText, newText: text, accountId: acc)
        return (true, newCount, oldText, nil)
    }

    /// The recorded original for this message in this conversation. Another
    /// chat's or account's message of the same number lives under its own key.
    private static func originalText(forId id: Int32, peer: Int64) -> String? {
        guard peer != 0 else { return nil }
        let acc = currentAccountId()
        let key = EditKey(accountId: acc, peer: peer, id: id)
        return editQueue.sync { _editHistory[key]?.first }
    }

    @objc static func hasEditHistory(forId id: NSNumber, peer: NSNumber?) -> Bool {
        guard let peer = peer, peer.int64Value != 0 else { return false }
        let acc = currentAccountId()
        guard acc > 0 else { return false }
        let key = EditKey(accountId: acc, peer: peer.int64Value, id: id.int32Value)
        return editQueue.sync { (_editHistory[key]?.count ?? 0) > 1 }
    }

    @objc static func editHistory(forId id: NSNumber, peer: NSNumber?) -> [String]? {
        guard let peer = peer, peer.int64Value != 0 else { return nil }
        let acc = currentAccountId()
        guard acc > 0 else { return nil }
        let key = EditKey(accountId: acc, peer: peer.int64Value, id: id.int32Value)
        let versions = editQueue.sync { _editHistory[key] }
        guard let versions = versions, versions.count > 1 else { return nil }
        return versions
    }

    /// Records the text of a message arriving live, before anyone can edit it.
    ///
    /// Without this Anti-Edit only ever worked for messages that happened to be
    /// pulled from history *before* being edited. A message received and then
    /// edited in the same session had no stored original, so the edit tracker
    /// filed the already-edited text as the original and had nothing to restore.
    ///
    /// Outgoing messages are skipped for the same reason the tracker skips
    /// them: rewriting your own edits breaks editing your own messages.
    private static func mediaLabel(for media: Api.MessageMedia?) -> String? {
        guard let media = media else { return nil }
        switch media {
        case .messageMediaPhoto: return isRu ? "[Фото]" : "[Photo]"
        case .messageMediaDocument: return isRu ? "[Медиа / Файл]" : "[Media / File]"
        case .messageMediaContact: return isRu ? "[Контакт]" : "[Contact]"
        case .messageMediaGeo, .messageMediaGeoLive, .messageMediaVenue: return isRu ? "[Геолокация]" : "[Location]"
        case .messageMediaPoll: return isRu ? "[Опрос]" : "[Poll]"
        default: return nil
        }
    }

    private static func rememberGroupAuthor(for apiMsg: Api.Message) {
        guard case let .message(data) = apiMsg, case let .peerUser(user)? = data.fromId else { return }
        rememberGroupAuthor(account: currentAccountId(), peer: peerKey(data.peerId), id: data.id, sender: user.userId)
    }

    private static let contentReceiptPolicy = MxContentReceiptPolicy()

    @objc static func filteredContentReceiptPayload(_ payload: NSData, networkContext: Any?) -> NSData? {
        let defaults = UserDefaults.standard
        let voice = defaults.bool(forKey: "MxKeepVoiceUnplayed")
        let timed = defaults.bool(forKey: "MxAntiSelfDestruct")
        if !voice && !timed { return payload }
        let owner = accountIdForNetworkContext(networkContext)
        guard owner > 0 else { return nil }
        let filtered = contentReceiptPolicy.filteredPayload(payload as Data, account: owner,
                                                            keepVoice: voice, antiTimed: timed)
        // A retired/rebound transport cannot send a decision for its former owner.
        guard accountIdForNetworkContext(networkContext) == owner else { return nil }
        return filtered.map { $0 as NSData }
    }

    private static func contentReceiptMediaFacts(_ media: Api.MessageMedia?, depth: Int = 0) -> (voice: Bool, timed: Bool)? {
        guard depth < 4 else { return nil }
        guard let media = media else { return (false, false) }
        switch media {
        case let .messageMediaDocument(item):
            guard case let .document(document)? = item.document else { return nil }
            var voice = false
            for attribute in document.attributes {
                switch attribute {
                case let .documentAttributeAudio(audio): voice = voice || (audio.flags & (1 << 10)) != 0
                case let .documentAttributeVideo(video): voice = voice || (video.flags & 1) != 0
                default: break
                }
            }
            return (voice, item.ttlSeconds != nil)
        case let .messageMediaPhoto(item):
            if let video = item.video {
                guard case .document = video else { return nil }
            }
            return (false, item.ttlSeconds != nil)
        case let .messageMediaPoll(item):
            return contentReceiptMediaFacts(item.attachedMedia, depth: depth + 1)
        case .messageMediaUnsupported, .messageMediaPaidMedia, .messageMediaInvoice:
            // An unsupported or locked nested payload is not proof of ordinary content.
            return nil
        default:
            return (false, false)
        }
    }

    private static func rememberContentReceiptFacts(_ message: Api.Message, normalCloudSource: Bool) {
        let flags = featureFlags()
        guard flags.keepVoiceUnplayed || flags.antiSelfDestruct,
              case let .message(data) = message else { return }
        let namespace = MxContentReceiptPolicy.messageNamespace(normalCloudSource: normalCloudSource,
            flags2: data.flags2, quickReplyShortcutId: data.quickReplyShortcutId)
        guard case .normalCloud = namespace else { return }
        let media = contentReceiptMediaFacts(data.media)
        // Unknown full metadata revokes an earlier ordinary permission. Keep it
        // sticky so a later compact/stale response cannot re-enable that receipt.
        rememberContentReceipt(id: data.id, peer: peerKey(data.peerId), voice: media?.voice ?? false,
                               timed: (media?.timed ?? false) || data.ttlPeriod != nil || (data.flags & (1 << 25)) != 0,
                               unknown: media == nil, namespace: namespace)
    }

    private static func rememberContentReceipt(id: Int32, peer: Int64, voice: Bool, timed: Bool, unknown: Bool = false,
                                               namespace: MxContentReceiptPolicy.MessageNamespace) {
        guard let context = currentParsingNetworkContext() else { return }
        // Same lock/order as transport retirement + cache clear: a response
        // paused before logout cannot repopulate this account afterwards.
        networkContextLock.lock()
        defer { networkContextLock.unlock() }
        guard let owner = networkContextToUserId.object(forKey: context as AnyObject)?.int64Value,
              owner > 0 else { return }
        contentReceiptPolicy.remember(account: owner, peer: peer, id: id, voice: voice, timed: timed, unknown: unknown, namespace: namespace)
    }

    private static func rememberCompactContentReceipt(id: Int32, peer: Int64, flags: Int32, ttl: Int32?) {
        // Only compact text updates use this path; full media messages must not
        // inherit ordinary classification from recordShortFormOriginal.
        rememberContentReceipt(id: id, peer: peer, voice: false,
                               timed: ttl != nil || (flags & (1 << 25)) != 0, namespace: .normalCloud)
    }

    private static func cacheSnapshotIfNeeded(for apiMsg: Api.Message) {
        let mediaOperation = currentSavedMediaOperation()
        guard isAntiRevokeOrAutoDeleteEnabled else { return }
        guard case let .message(data) = apiMsg, data.id != 0 else { return }
        let peer = peerKey(data.peerId)
        let account = responseStorageAccountId()
        guard account > 0 else { return }
        if !data.message.isEmpty {
            cacheMessageSnapshot(id: data.id, peer: peer, text: data.message, accountId: account)
        } else if let label = mediaLabel(for: data.media) {
            cacheMessageSnapshot(id: data.id, peer: peer, text: label, accountId: account)
        }
        if account > 0, peer != 0 {
            mxTracePreview(accountId: account, peer: peer, id: data.id,
                           source: "network", state: "cached", reconciled: false)
        }
        let key = EditKey(accountId: account, peer: peer, id: data.id).storageKey
        let previewsEnabled = UserDefaults.standard.bool(forKey: photoPreviewsKey)
        let mediaContext = currentParsingNetworkContext()
        let mediaTicket = deletedQueue.sync { () -> MxSavedMediaLifecycle.Ticket? in
            // Logout may have completed between owner resolution and capture.
            // Validate inside storage ordering so it cannot mint a fresh ticket
            // for a retired response. Retirement releases its lock before cleanup.
            guard accountIdForNetworkContext(mediaContext) == account else { return nil }
            return savedMediaTicket(account: account, peer: peer, id: data.id, operation: mediaOperation)
        }
        let inScope = account > 0 && peer != 0 && isDeletedScopeAllowed(peer: peer) &&
            !isPeerSkippedForDeleted(peer) && MxProtectionShouldProtectDelete(account, peer)
        if previewsEnabled && inScope, case .messageMediaPhoto(_)? = data.media {
            let preview = photoPreview(data.media)
            let ref = photoRef(data.media)
            if preview != nil || ref != nil {
                deletedQueue.async(flags: .barrier) {
                    guard UserDefaults.standard.bool(forKey: photoPreviewsKey) else { return }
                    if let preview = preview {
                        pendingPhotoPreviews[key] = preview
                        if pendingPhotoPreviews.count > 200 {
                            for old in pendingPhotoPreviews.keys.prefix(40) where old != key {
                                pendingPhotoPreviews.removeValue(forKey: old)
                            }
                        }
                    }
                    if let ref = ref {
                        pendingPhotoRefs[key] = ref
                        if pendingPhotoRefs.count > 300 {
                            for old in pendingPhotoRefs.keys.prefix(60) where old != key {
                                pendingPhotoRefs.removeValue(forKey: old)
                            }
                        }
                        mxScheduleJSONSave(pendingPhotoRefs, name: "pending_photo_refs.json")
                    }
                }
            }
        }
        if inScope, let mediaTicket = mediaTicket, let mediaRef = protectedMediaRef(for: data.media) {
            deletedQueue.async(flags: .barrier) {
                guard savedMediaTicketIsCurrent(mediaTicket) else { return }
                pendingMediaRefs[key] = mediaRef
                if pendingMediaRefs.count > 300 {
                    for old in pendingMediaRefs.keys.prefix(60) where old != key {
                        pendingMediaRefs.removeValue(forKey: old)
                    }
                }
                mxScheduleJSONSave(pendingMediaRefs, name: "pending_media_refs.json")
            }
        }
    }

    private static func recordIncomingOriginal(_ apiMsg: Api.Message) {
        rememberGroupAuthor(for: apiMsg)
        cacheSnapshotIfNeeded(for: apiMsg)
        guard case let .message(data) = apiMsg else { return }
        recordShortFormOriginal(id: data.id, flags: data.flags, text: data.message,
                                peer: peerKey(data.peerId))
    }

    /// Same job for the compact update forms. Telegram does not wrap a plain
    /// one-to-one or group text message in a full Message object — it sends
    /// updateShortMessage / updateShortChatMessage, which carry the text inline.
    /// Those are the ones an ordinary conversation actually arrives as, so
    /// missing them meant Anti-Edit never recorded anything in the very case it
    /// exists for. `out` sits at flags bit 1 in every one of these forms.
    private static func recordShortFormOriginal(id: Int32, flags: Int32, text: String, peer: Int64) {
        let acc = currentAccountId()
        if acc > 0 && peer != 0 && id > 0 && (Int(flags) & Int(1 << 1)) == 0 {
            MxTestRecorderNoteIncomingMessage(acc, peer, id)
        }
        let allowCache = MxProtectionShouldCacheMessage(acc, peer)
        if allowCache && isAntiRevokeOrAutoDeleteEnabled {
            cacheMessageSnapshot(id: id, peer: peer, text: text, source: "network", accountId: acc)
        } else if !allowCache {
            mxLog(logDebug, catCore, "Snapshot skipped by chat policy")
        }
        guard isAntiEditEnabled else { return }
        guard id != 0, !text.isEmpty else { return }
        guard (Int(flags) & Int(1 << 1)) == 0 else { return }
        guard MxProtectionShouldProtectEdit(acc, peer) else {
            mxLog(logDebug, catAntiEdit, "Edit skipped by chat policy", reason: "short_form_original")
            return
        }
        if diagEnabled { diag("anti-edit RECORD id=\(id) peer=\(peer) \(text.count) chars") }
        recordOriginalText(text, forId: id, peer: peer, accountId: acc)
    }

    /// Files what a message currently says. First sighting becomes the original;
    /// any later text that differs is appended as another version.
    ///
    /// The message is never rewritten. The bubble goes on showing exactly what
    /// the server sent — the edited text — and the earlier versions stay
    /// reachable through the pencil badge. Substituting the original into the
    /// bubble instead, as this used to, meant the reader could see that an edit
    /// had happened but never what it said.
    private static func trackMessageVersions(_ apiMsg: Api.Message) {
        guard isAntiEditEnabled else { return }
        guard case let .message(data) = apiMsg else { return }
        guard data.id != 0, !data.message.isEmpty else { return }

        // Your own messages are your own edits; there is no earlier version
        // worth keeping, and touching them risks breaking your ability to edit.
        guard (Int(data.flags) & Int(1 << 1)) == 0 else { return }

        let peer = peerKey(data.peerId)
        let acc = responseStorageAccountId()
        guard acc > 0 else { return }
        guard MxProtectionShouldProtectEdit(acc, peer) else { return }
        let key = EditKey(accountId: acc, peer: peer, id: data.id)

        // Compare against the latest recorded version (NOT the original) so
        // A -> B -> A is recorded properly, while duplicate re-deliveries and
        // strictly older edit_date updates are skipped atomically.
        var recordedOriginal = false
        var savedCount = 0
        var prevText: String?
        var skipReason: String?

        editQueue.sync(flags: .barrier) {
            guard var versions = _editHistory[key] else {
                _editHistory[key] = [data.message]
                _editOrder.append(key)
                while _editOrder.count > maxTrackedMessages {
                    let oldest = _editOrder.removeFirst()
                    _editHistory.removeValue(forKey: oldest)
                    _editLastDate.removeValue(forKey: oldest)
                }
                scheduleEditPersistLocked()
                recordedOriginal = true
                return
            }

            // An edit always carries edit_date. Everything else that re-delivers
            // a whole Message (reactions, view count, history refetch) leaves it nil.
            guard let editDate = data.editDate else {
                skipReason = (versions.last == data.message) ? "unchanged_no_edit_date" : "no_edit_date"
                return
            }

            if let prevDate = _editLastDate[key], editDate < prevDate {
                skipReason = "stale_edit_date"
                return
            }

            guard versions.last != data.message else {
                skipReason = "duplicate_version"
                return
            }

            prevText = versions.last
            versions.append(data.message)
            if versions.count > maxVersionsPerMessage {
                // Drop the middle, never element 0 — that is the original.
                versions.removeSubrange(1..<(versions.count - maxVersionsPerMessage + 1))
            }
            _editHistory[key] = versions
            _editLastDate[key] = editDate
            savedCount = versions.count
            writeEditHistoryLocked()
        }

        if recordedOriginal {
            mxLog(logDebug, catAntiEdit, "Original recorded")
            return
        }

        if let reason = skipReason {
            if reason == "no_edit_date" {
                mxLog(logWarn, catAntiEdit, "Edit skipped", reason: reason)
            } else if reason == "stale_edit_date" {
                // Out-of-order / older edit_date ignored by design; not an error.
                mxLog(logDebug, catAntiEdit, "Edit skipped", reason: reason)
            } else {
                mxLog(logVerbose, catAntiEdit, "Edit skipped", reason: reason)
            }
            return
        }

        guard let oldText = prevText, savedCount > 1 else { return }
        recordEditedLogEntry(id: data.id, peer: peer, oldText: oldText, newText: data.message, accountId: acc)
        mxLog(logInfo, catAntiEdit, "Version saved", count: Int64(savedCount))

        // Only nudge the UI when a new version was actually persisted.
        // This method runs on the network parsing thread; UI observers touch
        // ASDisplayNode/UIView, so the notification must be delivered on main.
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: NSNotification.Name("MxMessageEditedRealtime"),
                object: nil,
                userInfo: ["ids": [NSNumber(value: data.id)]]
            )
        }
    }

    /// Applied to every batch of loaded messages. Records only; the batch is
    /// handed back untouched, so this never marks the response as modified.
    private static func cacheSnapshots(in msgs: [Api.Message]) {
        guard isAntiRevokeOrAutoDeleteEnabled else { return }
        msgs.forEach(cacheSnapshotIfNeeded)
    }

    private static func trackVersions(in msgs: [Api.Message]) {
        guard responseStorageAccountId() > 0 else { return }
        if isAntiEditEnabled || isAntiRevokeOrAutoDeleteEnabled {
            msgs.forEach(rememberGroupAuthor)
        }
        cacheSnapshots(in: msgs)
        guard isAntiEditEnabled else { return }
        msgs.forEach(trackMessageVersions)
    }

    /// Applies every message-level rewrite to a batch arriving from the network,
    /// along with the chat list it came with.
    ///
    /// stripTTLMessage's own change flag used to be discarded at each call site:
    /// a batch was rebuilt only when Anti-Edit, the deleted indicator or the
    /// chat rewrite had fired, so a history load whose *only* change was TTL
    /// stripping was computed and then thrown away.
    private static func patchMessageBatch(_ msgs: [Api.Message], chats: [Api.Chat])
            -> (messages: [Api.Message], chats: [Api.Chat], changed: Bool) {
        trackVersions(in: msgs)

        let (newChats, changedChats) = stripNoForwardsFromChats(chats)

        var changedTTL = false
        let final = msgs.map { msg -> Api.Message in
            let (stripped, didStrip) = stripTTLMessage(msg)
            if didStrip { changedTTL = true }
            return stripped
        }
        return (final, newChats, changedChats || changedTTL)
    }

    // Compiled once. Previously each call built up to five NSRegularExpression
    // objects on the layout hot path.
    private static let msgIdDescRegex = try? NSRegularExpression(pattern: "MessageId\\(peerId: [^,]+, namespace: [^,]+, id: (\\d+)\\)", options: [])
    private static let rawValueIdRegex = try? NSRegularExpression(pattern: "rawValue: \\d+\\):\\d+_(\\d+)", options: [])
    private static let messageIdFallbackRegex = try? NSRegularExpression(pattern: "messageId: (\\d+)", options: [])
    private static let dumpMessageIdRegex = try? NSRegularExpression(pattern: "MessageId.*?id: (\\d+)", options: [.dotMatchesLineSeparators])

    private static func firstInt32Group(_ regex: NSRegularExpression?, in text: String) -> Int32? {
        guard let regex = regex, !text.isEmpty else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange),
              match.numberOfRanges > 1,
              let idRange = Range(match.range(at: 1), in: text),
              let id = Int32(text[idRange]) else { return nil }
        return id
    }

    /// Dynamically extracts message.id.id from a ChatMessageItem.
    /// Mirror reflection runs first (cheap); description/dump regex fallbacks are
    /// kept for shapes Mirror cannot see and are only reached when Mirror fails.
    @objc static func getMessageId(from item: Any) -> NSNumber? {
        let mirror = Mirror(reflecting: item)
        for child in mirror.children {
            if child.label == "message" || child.label == "firstMessage" || child.label == "content" {
                if child.label == "content" {
                    let contentMirror = Mirror(reflecting: child.value)
                    for cChild in contentMirror.children {
                        if cChild.label == "firstMessage" || cChild.label == "message" {
                            if let id = extractId(fromMessage: cChild.value) { return id }
                        }
                    }
                }
                if let id = extractId(fromMessage: child.value) { return id }
            }
        }

        // Fallback: string description parsing for shapes Mirror cannot see.
        let description = String(describing: item)
        if let id = firstInt32Group(msgIdDescRegex, in: description) { return NSNumber(value: id) }
        // Matches "id: 0:id(rawValue: 8310923053):0_11639"
        if let id = firstInt32Group(rawValueIdRegex, in: description) { return NSNumber(value: id) }
        if let id = firstInt32Group(messageIdFallbackRegex, in: description) { return NSNumber(value: id) }

        // Last resort: bounded dump (depth 5 / 200 items).
        var dumpStr = ""
        dump(item, to: &dumpStr, maxDepth: 5, maxItems: 200)
        if let id = firstInt32Group(dumpMessageIdRegex, in: dumpStr) { return NSNumber(value: id) }
        if let id = firstInt32Group(rawValueIdRegex, in: dumpStr) { return NSNumber(value: id) }
        return nil
    }

    private static func extractId(fromMessage msg: Any) -> NSNumber? {
        let msgMirror = Mirror(reflecting: msg)
        for msgChild in msgMirror.children {
            if msgChild.label == "id" {
                let idMirror = Mirror(reflecting: msgChild.value)
                for idChild in idMirror.children {
                    if idChild.label == "id", let idVal = idChild.value as? Int32 {
                        return NSNumber(value: idVal)
                    }
                }
            }
        }
        return nil
    }

    /// The conversation a rendered message belongs to, in the same encoding
    /// peerKey(_:) produces from the wire.
    ///
    /// Recording the peer alongside each tracked id was only half the fix: the
    /// badge asked for history by message id alone, so a message in one chat
    /// still lit up for an entry belonging to another, and tapping it showed
    /// that other chat's text.
    ///
    /// A first attempt read the peer out of the node's printed description and
    /// missed forty times out of forty. A one-shot structural probe settled it:
    /// the node's `item` is an `Optional<ChatMessageItemImpl>`, and nothing on
    /// it prints a MessageId at all. Everything below works off the declared
    /// shape in release-12.9.2 instead of a guess at the printed form.

    /// Unwraps a Postbox PeerId.Namespace / PeerId.Id, which each wrap a single
    /// stored `rawValue`. Older builds stored the numbers directly, so a plain
    /// integer is accepted as well.
    private static func rawNumber(_ value: Any) -> Int64? {
        if let v = value as? Int64 { return v }
        if let v = value as? Int32 { return Int64(v) }
        if let v = value as? UInt32 { return Int64(v) }
        for child in Mirror(reflecting: value).children where child.label == "rawValue" {
            if let v = child.value as? Int64 { return v }
            if let v = child.value as? Int32 { return Int64(v) }
            if let v = child.value as? UInt32 { return Int64(v) }
        }
        return nil
    }

    /// Reflection stops dead at an Optional: its only child is labelled "some".
    /// The node's `item` is an `Optional<ChatMessageItem>`, so every lookup that
    /// went straight for "message" saw nothing and gave up.
    private static func unwrapOptional(_ value: Any) -> Any {
        var current = value
        while true {
            let mirror = Mirror(reflecting: current)
            guard mirror.displayStyle == .optional,
                  let inner = mirror.children.first?.value else { return current }
            current = inner
        }
    }

    /// A Postbox PeerId, as the key peerKey(_:) produces from the wire.
    ///
    /// A MessageId also has `namespace` and `id` children, so a value carrying a
    /// `peerId` is descended into rather than read directly — otherwise a
    /// MessageId would be misread as the peer it belongs to.
    private static func peerKey(fromPeerId value: Any) -> Int64? {
        var namespace: Int64?
        var identifier: Int64?
        for child in Mirror(reflecting: unwrapOptional(value)).children {
            switch child.label {
            case "peerId": return peerKey(fromPeerId: child.value)
            case "namespace": namespace = rawNumber(child.value)
            case "id": identifier = rawNumber(child.value)
            default: break
            }
        }
        guard let namespace = namespace, let identifier = identifier else { return nil }
        // TelegramCore SyncCore_Namespaces.swift: 0 user, 1 group, 2 channel.
        switch namespace {
        case 0: return identifier
        case 1: return -identifier
        case 2: return -(1_000_000_000_000 + identifier)
        default: return nil
        }
    }

    /// Depth-limited walk down to the first MessageId, following only the labels
    /// that lead to one. Left unbounded this would reflect over the whole item —
    /// context, controller interaction, closures and all.
    private static func findPeerKey(in value: Any, depth: Int) -> Int64? {
        guard depth <= 6 else { return nil }
        let mirror = Mirror(reflecting: unwrapOptional(value))
        var children = [(label: String, value: Any)]()
        var peerIdValue: Any?
        var hasNamespace = false
        var hasId = false
        for child in mirror.children {
            let label = child.label ?? ""
            switch label {
            case "peerId": peerIdValue = child.value
            case "namespace": hasNamespace = true
            case "id": hasId = true
            default: break
            }
            children.append((label, child.value))
        }
        // The signature of a MessageId: a peer, a namespace and a number.
        if let peerIdValue = peerIdValue, hasNamespace, hasId {
            return peerKey(fromPeerId: peerIdValue)
        }
        let followable: Set<String> = ["content", "message", "firstMessage", "some", "id", ""]
        for child in children where followable.contains(child.label) || child.label.hasPrefix(".") {
            if let key = findPeerKey(in: child.value, depth: depth + 1) { return key }
        }
        return nil
    }

    /// ChatMessageItemImpl carries the chat it is being drawn in as
    /// `chatLocation`, a ChatLocation whose .peer case holds the PeerId
    /// (AccountContext.swift). That is the shortest honest answer to "which
    /// conversation is this message in"; the MessageId walk is the fallback for
    /// item shapes that do not have it.
    private static func peerKey(fromItem wrapped: Any) -> Int64? {
        let item = unwrapOptional(wrapped)
        for child in Mirror(reflecting: item).children where child.label == "chatLocation" {
            for inner in Mirror(reflecting: unwrapOptional(child.value)).children
            where inner.label == "peer" {
                if let key = peerKey(fromPeerId: inner.value) { return key }
            }
        }
        return findPeerKey(in: item, depth: 0)
    }

    /// Capped so a failing extraction cannot flood the log from -layout.
    private static var peerKeyReports = 0

    // Per-node cache for msgId / peerKey. The entry keeps a WEAK reference to
    // the node's `item`, so reusing an ASDisplayNode for another message
    // invalidates the cache automatically and a freed item address can never
    // alias a new object (ObjectIdentifier reuse). No strong reference is kept.
    private final class MxNodeCacheEntry: NSObject {
        weak var item: AnyObject?
        let value: NSNumber
        init(item: AnyObject, value: NSNumber) {
            self.item = item
            self.value = value
        }
    }

    private static let msgIdNodeCacheKey = NSObject()
    private static let peerKeyNodeCacheKey = NSObject()

    private static func referenceObject(_ value: Any) -> AnyObject? {
        let unwrapped = unwrapOptional(value)
        guard Mirror(reflecting: unwrapped).displayStyle == .class else { return nil }
        return unwrapped as AnyObject
    }

    private static func nodeCacheKeyPointer(_ key: NSObject) -> UnsafeRawPointer {
        return UnsafeRawPointer(Unmanaged.passUnretained(key).toOpaque())
    }

    private static func cachedNodeNumber(_ node: Any, key: NSObject, item: AnyObject) -> NSNumber? {
        let obj = node as AnyObject
        guard let entry = objc_getAssociatedObject(obj, nodeCacheKeyPointer(key)) as? MxNodeCacheEntry,
              entry.item === item else { return nil }
        return entry.value
    }

    private static func storeNodeNumber(_ node: Any, key: NSObject, item: AnyObject, value: NSNumber) {
        let obj = node as AnyObject
        let entry = MxNodeCacheEntry(item: item, value: value)
        objc_setAssociatedObject(obj, nodeCacheKeyPointer(key), entry, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    @objc static func getMessagePeerKeyFromNode(_ node: Any) -> NSNumber? {
        var currentMirror: Mirror? = Mirror(reflecting: node)
        var foundItem: Any?
        while let mirror = currentMirror {
            for child in mirror.children where child.label == "item" {
                let itemRef = referenceObject(child.value)
                if let itemRef = itemRef,
                   let cached = cachedNodeNumber(node, key: peerKeyNodeCacheKey, item: itemRef) {
                    return cached
                }
                if let key = peerKey(fromItem: child.value) {
                    let value = NSNumber(value: key)
                    if let itemRef = itemRef {
                        storeNodeNumber(node, key: peerKeyNodeCacheKey, item: itemRef, value: value)
                    }
                    reportPeerKey(key)
                    return value
                }
                if foundItem == nil { foundItem = child.value }
            }
            currentMirror = mirror.superclassMirror
        }
        // No dump() anywhere on this path. The previous attempt fell back to
        // dumping the item when reflection missed, and the probe measured that
        // dump at 103 KB — produced per message node, on the main thread,
        // during layout. That is what made the app hang on opening a chat.
        probePeerShape(item: foundItem, node: node)
        reportPeerKey(nil, node: node)
        return nil
    }

    private static var peerShapeProbed = false

    /// One-shot structural probe: the labels reflection can see. Cheap by
    /// construction — labels only, no dump, diagnostic builds only.
    private static func probePeerShape(item: Any?, node: Any) {
        guard diagEnabled else { return }
        var shouldRun = false
        signatureQueue.sync {
            if !peerShapeProbed { peerShapeProbed = true; shouldRun = true }
        }
        guard shouldRun else { return }

        guard let wrapped = item else {
            diag("peer-probe: no 'item' child on \(type(of: node))")
            return
        }
        let item = unwrapOptional(wrapped)
        let labels = Mirror(reflecting: item).children.compactMap { $0.label }
        diag("peer-probe: item is \(type(of: item)); children = \(labels.prefix(24).joined(separator: ","))")
        for child in Mirror(reflecting: item).children
        where child.label == "chatLocation" || child.label == "content" {
            let inner = Mirror(reflecting: unwrapOptional(child.value))
            let innerLabels = inner.children.compactMap { $0.label }
            diag("peer-probe: \(child.label ?? "?") is \(type(of: child.value)); cases = \(innerLabels.prefix(8).joined(separator: ","))")
        }
    }

    /// Successes were capped at eight, which is enough to prove extraction works
    /// at all and useless for a symptom that comes and goes. Failures are what
    /// matter now — a nil key makes the edit-history lookup answer nil, which is
    /// indistinguishable from a message that was never edited — so they are
    /// counted separately, allowed further, and say which node they came from.
    private static func reportPeerKey(_ key: Int64?, node: Any? = nil) {
        guard diagEnabled else { return }
        signatureQueue.sync {
            if let key = key {
                guard peerKeyReports < 8 else { return }
                peerKeyReports += 1
                diag("node peer-key \(key)")
            } else {
                guard peerKeyFailureReports < 40 else { return }
                peerKeyFailureReports += 1
                mxLog(logDebug, catUI, "Node peer key missing")
            }
        }
    }

    private static var peerKeyFailureReports = 0

    /// Dynamically extracts message ID from a ChatMessageBubbleItemNode.
    /// Successful results are cached on the node keyed by the identity of its
    /// `item`; the regex fallbacks use the statically compiled patterns.
    @objc static func getMessageIdFromNode(_ node: Any) -> NSNumber? {
        var currentMirror: Mirror? = Mirror(reflecting: node)
        while let mirror = currentMirror {
            for child in mirror.children {
                if child.label == "item" {
                    let itemRef = referenceObject(child.value)
                    if let itemRef = itemRef,
                       let cached = cachedNodeNumber(node, key: msgIdNodeCacheKey, item: itemRef) {
                        return cached
                    }
                    if let id = getMessageId(from: child.value) {
                        if let itemRef = itemRef {
                            storeNodeNumber(node, key: msgIdNodeCacheKey, item: itemRef, value: id)
                        }
                        return id
                    }
                }
            }
            currentMirror = mirror.superclassMirror
        }

        // If reflection completely fails to find 'item', try parsing the node's string description.
        // This is 100% safe (unlike dump) and might reveal the message ID if the node implements CustomStringConvertible.
        let nodeDesc = String(describing: node)
        if let id = firstInt32Group(msgIdDescRegex, in: nodeDesc) { return NSNumber(value: id) }
        if let id = firstInt32Group(messageIdFallbackRegex, in: nodeDesc) { return NSNumber(value: id) }
        return nil
    }

    // A media album is one visible row, but each item can be deleted separately.
    // Only inspect its contents when the user explicitly requests a snapshot.
    @objc static func messageIdsForSnapshot(_ node: Any) -> [NSNumber] {
        var current: Mirror? = Mirror(reflecting: node)
        while let mirror = current {
            if let item = mirror.children.first(where: { $0.label == "item" }) {
                let messageItem = Mirror(reflecting: unwrapOptional(item.value))
                if let content = messageItem.children.first(where: { $0.label == "content" }),
                   let group = Mirror(reflecting: content.value).children.first(where: { $0.label == "group" }) {
                    let tuple = Mirror(reflecting: group.value)
                    let messages = tuple.children.first(where: { $0.label == "messages" })?.value ?? group.value
                    var ids: [NSNumber] = []
                    for entry in Mirror(reflecting: messages).children {
                        guard let message = Mirror(reflecting: entry.value).children.first,
                              let id = extractId(fromMessage: message.value) else { return [] }
                        ids.append(id)
                    }
                    return ids
                }
                break
            }
            current = mirror.superclassMirror
        }
        guard let id = getMessageIdFromNode(node) else { return [] }
        return [id]
    }

    @objc static func getDebugDumpFromNode(_ node: Any) -> NSString {
        var currentMirror: Mirror? = Mirror(reflecting: node)
        while let mirror = currentMirror {
            for child in mirror.children {
                if child.label == "item" {
                    let item = child.value
                    var dumpStr = ""
                    dump(item, to: &dumpStr, maxDepth: 5, maxItems: 200)
                    return NSString(string: dumpStr)
                }
            }
            currentMirror = mirror.superclassMirror
        }
        return NSString(string: "ITEM NOT FOUND IN MIRROR")
    }

    /// Diagnostic only — reports what a node actually exposes that might carry a
    /// peer, so a failing profile lookup can be read off a device log instead of
    /// guessed at. No feature depends on this.
    @objc static func debugPeerCandidates(_ node: Any) -> NSString {
        var out = [String]()

        var currentMirror: Mirror? = Mirror(reflecting: node)
        var depth = 0
        while let mirror = currentMirror, depth < 3 {
            let labels = mirror.children.compactMap { $0.label }
            if !labels.isEmpty {
                out.append("L\(depth):[\(labels.joined(separator: ","))]")
            }
            for child in mirror.children {
                guard let label = child.label,
                      label.lowercased().contains("peer") else { continue }
                out.append("\(label)=\(String(describing: child.value).prefix(140))")
            }
            currentMirror = mirror.superclassMirror
            depth += 1
        }

        if let obj = node as? NSObject {
            for key in ["peer", "peerId"] where obj.responds(to: NSSelectorFromString(key)) {
                let value = obj.value(forKey: key)
                out.append("kvc.\(key)=\(String(describing: value).prefix(140))")
            }
        }

        return NSString(string: out.isEmpty ? "(no peer-ish members)" : out.joined(separator: " | "))
    }

    /// Extracts the normalized Bot-API peer key directly from a Swift
    /// `ChatControllerImpl` without relying on fragile `@objc` KVC selectors.
    /// Checks `chatLocation` (.peer), `presentationInterfaceState.renderedPeer`,
    /// and `chatDisplayNode.historyNode` in a single depth-limited Mirror walk.
    @objc static func getChatPeerKey(fromController controller: Any) -> NSNumber? {
        if let key = findChatPeerKeyDeep(controller, depth: 0) {
            return NSNumber(value: key)
        }
        return nil
    }

    /// 25c6e3b6 ChatControllerImpl stores its own navigation avatar in
    /// `avatarNode`. UIKit can reparent that node without an ASDisplayNode layout.
    /// Read only this controller's declared property, never a global visible node.
    @objc(getChatAvatarNavigationNodeFromController:)
    static func getChatAvatarNavigationNode(fromController controller: Any) -> NSObject? {
        guard Thread.isMainThread else { return nil }
        var currentMirror: Mirror? = Mirror(reflecting: controller)
        var depth = 0
        while let mirror = currentMirror, depth < 4 {
            if let child = mirror.children.first(where: { $0.label == "avatarNode" }) {
                let value = unwrapOptional(child.value)
                guard String(reflecting: type(of: value)).hasSuffix(".ChatAvatarNavigationNode") else { return nil }
                return value as? NSObject
            }
            currentMirror = mirror.superclassMirror
            depth += 1
        }
        return nil
    }

    private static func findChatPeerKeyDeep(_ value: Any, depth: Int) -> Int64? {
        guard depth <= 5 else { return nil }
        let u = unwrapOptional(value)
        let mirror = Mirror(reflecting: u)
        var followQueue = [(String, Any)]()
        for child in mirror.children {
            let lbl = child.label ?? ""
            if lbl == "chatLocation" || lbl == "location" {
                let loc = unwrapOptional(child.value)
                for inner in Mirror(reflecting: loc).children {
                    if inner.label == "peer" {
                        if let k = peerKey(fromPeerId: inner.value) { return k }
                        if let idNum = findIdByReflection(inner.value, depth: 0) { return idNum.int64Value }
                    }
                    if inner.label == "replyThread" {
                        for rt in Mirror(reflecting: unwrapOptional(inner.value)).children where rt.label == "peerId" {
                            if let k = peerKey(fromPeerId: rt.value) { return k }
                        }
                    }
                }
            } else if lbl == "peerId" {
                if let k = peerKey(fromPeerId: child.value) { return k }
            } else if lbl == "renderedPeer" || lbl == "presentationInterfaceState" || lbl == "chatDisplayNode" || lbl == "historyNode" || lbl == "state" || lbl == "content" || lbl == "some" || lbl == "interfaceState" || lbl == "chatLocationContextHolder" {
                followQueue.append((lbl, child.value))
            }
        }
        for (_, nextVal) in followQueue {
            if let k = findChatPeerKeyDeep(nextVal, depth: depth + 1) { return k }
        }
        if let superM = mirror.superclassMirror, depth < 2 {
            for child in superM.children {
                let lbl = child.label ?? ""
                if lbl == "chatLocation" || lbl == "location" || lbl == "presentationInterfaceState" || lbl == "chatDisplayNode" {
                    if let k = findChatPeerKeyDeep(child.value, depth: depth + 1) { return k }
                }
            }
        }
        return nil
    }

    @objc static func getPeerIdFromNode(_ node: Any) -> NSNumber? {
        // Try to sniff sharedContext from any node that might have it
        if sharedContext == nil, let obj = node as? NSObject {
            if obj.responds(to: NSSelectorFromString("context")), let ctx = obj.value(forKey: "context") {
                sharedContext = ctx
            }
        }

        // Try KVC first
        if let obj = node as? NSObject {
            for key in ["peer", "peerId", "_peer", "_peerId", "id"] {
                if obj.responds(to: NSSelectorFromString(key)), let val = obj.value(forKey: key) {
                    if let pid = extractId(fromPeer: val) { return pid }
                    if let pid = extractId(fromPeerId: val) { return pid }
                }
            }
        }

        // Try Mirror
        var currentMirror: Mirror? = Mirror(reflecting: node)
        while let mirror = currentMirror {
            for child in mirror.children {
                let label = child.label ?? ""
                if ["peer", "_peer", "peerId", "_peerId", "id"].contains(label) {
                    if let pid = extractId(fromPeer: child.value) { return pid }
                    if let pid = extractId(fromPeerId: child.value) { return pid }
                } else if label == "state" {
                    let stateMirror = Mirror(reflecting: child.value)
                    for stateChild in stateMirror.children {
                        if stateChild.label == "peer" || stateChild.label == "peerId" {
                            if let pid = extractId(fromPeer: stateChild.value) { return pid }
                        }
                    }
                }
            }
            currentMirror = mirror.superclassMirror
        }
        
        // NUCLEAR FALLBACK: Regex on full object description
        let fullDesc = String(describing: node)
        if let pid = extractId(fromPeer: fullDesc) { return pid }
        
        return nil
    }

    private static func extractId(fromPeer peer: Any) -> NSNumber? {
        // Reflection first: it addresses the peer's actual `id`, whereas the
        // description regex below can just as easily latch onto some unrelated
        // number that happens to sit after an "id:" in the dumped text.
        if let pid = findIdByReflection(peer, depth: 0) { return pid }

        if let obj = peer as? NSObject {
            if obj.responds(to: NSSelectorFromString("id")), let pid = obj.value(forKey: "id") {
                return extractId(fromPeerId: pid)
            }
        }

        let desc = String(describing: peer)
        if let range = desc.range(of: "(id|userId|channelId):\\s*(-?\\d+)", options: .regularExpression) {
            let match = desc[range]
            if let idRange = match.range(of: "-?\\d+", options: .regularExpression) {
                if let idVal = Int64(match[idRange]) { return NSNumber(value: idVal) }
            }
        }

        return nil
    }

    /// Walks a peer value down to its `id`, unwrapping containers on the way.
    ///
    /// PeerInfoHeaderNode holds `peer: EnginePeer?` — an Optional around an enum
    /// around the concrete TelegramUser. Reflecting that yields a child labelled
    /// after the enum case ("user"), never "id", so a single-level search comes
    /// back empty and the caller reads the peer as absent. Unwrap Optionals and
    /// enum payloads until the value carrying `id: PeerId` surfaces.
    private static func findIdByReflection(_ value: Any, depth: Int) -> NSNumber? {
        guard depth < 6 else { return nil }

        let mirror = Mirror(reflecting: value)

        for child in mirror.children where child.label == "id" {
            if let pid = extractId(fromPeerId: child.value) { return pid }
        }

        switch mirror.displayStyle {
        case .optional, .enum:
            for child in mirror.children {
                if let pid = findIdByReflection(child.value, depth: depth + 1) { return pid }
            }
        default:
            break
        }

        return nil
    }

    private static func extractId(fromPeerId pid: Any) -> NSNumber? {
        if let idVal = pid as? Int64 { return NSNumber(value: idVal) }
        if let idVal = pid as? Int32 { return NSNumber(value: Int64(idVal)) }

        // Postbox's PeerId reflects as `namespace` + `id`, where `id` is an Id
        // struct wrapping `rawValue: Int64`. Walk to that Int64 first; the
        // description forms below are only fallbacks.
        let pidMirror = Mirror(reflecting: pid)
        for pidChild in pidMirror.children {
            guard pidChild.label == "id" || pidChild.label == "_value" || pidChild.label == "value" else { continue }
            if let idVal = pidChild.value as? Int64 { return NSNumber(value: idVal) }
            if let idVal = pidChild.value as? Int32 { return NSNumber(value: Int64(idVal)) }
            for inner in Mirror(reflecting: pidChild.value).children where inner.label == "rawValue" {
                if let idVal = inner.value as? Int64 { return NSNumber(value: idVal) }
                if let idVal = inner.value as? Int32 { return NSNumber(value: Int64(idVal)) }
            }
        }

        let desc = String(describing: pid)

        // PeerId.description is "<namespace>:<id>" (Postbox/Sources/Peer.swift).
        // Grabbing the first number would return the namespace — and CloudUser's
        // namespace is 0, so every user peer would read as "no peer at all".
        if let idPart = firstCapture(in: desc, pattern: "^\\s*(?:PeerId\\()?\\d+:(-?\\d+)\\)?\\s*$"),
           let idVal = Int64(idPart) {
            return NSNumber(value: idVal)
        }

        if let range = desc.range(of: "-?\\d+", options: .regularExpression) {
            if let idVal = Int64(desc[range]) {
                return NSNumber(value: idVal)
            }
        }

        return nil
    }

    /// Best-effort name and username for a profile header, used when adding a
    /// Ghost Exception so the list has something readable to show.
    ///
    /// Reads the node's textual description rather than typed properties:
    /// PeerInfoScreen's internals are Swift-only and shift between Telegram
    /// builds. Building a description is expensive, so this is only ever called
    /// on a tap — never from layout.
    @objc static func getPeerDisplayInfoFromNode(_ node: Any) -> [String: String] {
        var result = [String: String]()

        // Always attempt DC extraction independently of name/username reflection
        var dcFound = findDcIdByReflection(node, depth: 0, targetPeerId: nil)
        if dcFound == nil, let desc = (node as? NSObject)?.description {
            dcFound = extractDcIdFromText(desc)
        }
        if let dc = dcFound, dc > 0 {
            result["dcId"] = "\(dc)"
            result["dcRegion"] = regionForDC(dc)
        }

        // TelegramUser is a plain Swift class, so String(describing:) prints
        // nothing but its type name — scraping text for "firstName:" finds
        // nothing at all. Reflect over the real stored properties instead.
        guard let fields = findPeerFieldsByReflection(node, depth: 0) else { return result }

        if let username = fields["username"], !username.isEmpty {
            result["username"] = username
        }

        let name = ["firstName", "lastName"]
            .compactMap { fields[$0] }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        if !name.isEmpty {
            result["name"] = name
        } else if let title = fields["title"], !title.isEmpty {
            result["name"] = title
        }

        return result
    }

    @objc static func findDcId(inObject obj: Any, forPeerId peerId: NSNumber) -> NSNumber? {
        var visited = Set<ObjectIdentifier>()
        if let dc = findDcIdDeep(obj, depth: 0, visited: &visited, targetPeerId: peerId.int64Value) {
            mergePeerBatch([peerId.int64Value: ["dcId": "\(dc)"]])
            return NSNumber(value: dc)
        }
        if let desc = (obj as? NSObject)?.description, let dc = extractDcIdFromText(desc) {
            mergePeerBatch([peerId.int64Value: ["dcId": "\(dc)"]])
            return NSNumber(value: dc)
        }
        return nil
    }

    private static func extractDcIdFromText(_ text: String) -> Int? {
        let patterns = [
            "datacenterId[\"\\s:=]+([1-5])",
            "dcId[\"\\s:=]+([1-5])",
            "dc_id[\"\\s:=]+([1-5])"
        ]
        for pat in patterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]),
               let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               m.numberOfRanges > 1,
               let r = Range(m.range(at: 1), in: text),
               let dc = Int(text[r]), dc >= 1, dc <= 5 {
                return dc
            }
        }
        return nil
    }

    private static func findDcIdByReflection(_ value: Any, depth: Int, targetPeerId: Int64?) -> Int? {
        var visited = Set<ObjectIdentifier>()
        return findDcIdDeep(value, depth: depth, visited: &visited, targetPeerId: targetPeerId)
    }

    private static func parseDcNumber(_ raw: Any) -> Int? {
        let u = unwrapOptional(raw)
        if let n = u as? Int32, n >= 1, n <= 5 { return Int(n) }
        if let n = u as? Int, n >= 1, n <= 5 { return n }
        if let n = u as? Int64, n >= 1, n <= 5 { return Int(n) }
        if let n = u as? UInt32, n >= 1, n <= 5 { return Int(n) }
        if let n = u as? NSNumber, n.intValue >= 1, n.intValue <= 5 { return n.intValue }
        if let s = u as? String, let n = Int(s), n >= 1, n <= 5 { return n }
        return nil
    }

    private static func findDcIdDeep(_ value: Any, depth: Int, visited: inout Set<ObjectIdentifier>, targetPeerId: Int64?) -> Int? {
        guard depth < 8 else { return nil }
        let u = unwrapOptional(value)
        if type(of: u) is AnyClass {
            let oid = ObjectIdentifier(u as AnyObject)
            if visited.contains(oid) { return nil }
            visited.insert(oid)
        }
        let mirror = Mirror(reflecting: u)
        // Skip UIKit / AsyncDisplayKit / SwiftSignalKit heavy subtrees
        let typeName = String(describing: type(of: u))
        if typeName.hasPrefix("UI") || typeName.hasPrefix("CA") || typeName.hasPrefix("NS") ||
           typeName.contains("Signal") || typeName.contains("Disposable") || typeName.contains("Context") ||
           typeName.contains("NavigationBar") || typeName.contains("TableView") {
            return nil
        }

        // Direct dcId / datacenterId match on this object
        for child in mirror.children {
            guard let lbl = child.label else { continue }
            if lbl == "dcId" || lbl == "datacenterId" || lbl == "dc_id" {
                if let dc = parseDcNumber(child.value) { return dc }
            }
        }

        let skipLabels: Set<String> = [
            "superview", "subviews", "layer", "window", "delegate", "nextResponder",
            "context", "account", "subnodes", "supernode", "view", "viewController",
            "presentationData", "strings", "theme", "font", "color", "textNode", "titleNode",
            "disposable", "promise", "queue", "lock"
        ]
        for child in mirror.children {
            let lbl = child.label ?? ""
            if skipLabels.contains(lbl) { continue }
            if let dc = findDcIdDeep(child.value, depth: depth + 1, visited: &visited, targetPeerId: targetPeerId) {
                return dc
            }
        }
        return nil
    }

    /// Finds the concrete peer under a node and returns its name-ish fields.
    ///
    /// Mirrors the unwrapping in findIdByReflection: the peer sits behind an
    /// Optional and an enum case before its stored properties are reachable.
    private static func findPeerFieldsByReflection(_ value: Any, depth: Int) -> [String: String]? {
        guard depth < 6 else { return nil }

        let wanted: Set<String> = ["firstName", "lastName", "username", "title"]
        let mirror = Mirror(reflecting: value)

        var found = [String: String]()
        var hasId = false

        for child in mirror.children {
            guard let label = child.label else { continue }
            if label == "id" { hasId = true }
            guard wanted.contains(label) else { continue }
            // Values are Optional<String>; unwrap before stringifying, or every
            // one of them reads back as "Optional(\"…\")".
            if let text = unwrapString(child.value) {
                found[label] = text
            }
        }

        // `id` alongside a name field means this really is the peer, not some
        // outer container that happens to expose a "title".
        if hasId && !found.isEmpty {
            return found
        }

        // Descend only along the peer path. Following every member instead would
        // walk the whole display-node tree — thousands of objects deep.
        switch mirror.displayStyle {
        case .optional, .enum:
            for child in mirror.children {
                if let nested = findPeerFieldsByReflection(child.value, depth: depth + 1) {
                    return nested
                }
            }
        default:
            for child in mirror.children {
                guard let label = child.label,
                      label == "peer" || label == "_peer" else { continue }
                if let nested = findPeerFieldsByReflection(child.value, depth: depth + 1) {
                    return nested
                }
            }
        }

        return nil
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let captured = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[captured])
    }

    private static func unwrapString(_ value: Any) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional, let child = mirror.children.first else { return nil }
        return unwrapString(child.value)
    }

    @objc static func getCurrentUserId() -> NSNumber? {
        if let context = sharedContext, let account = findAccountObject(context, depth: 0),
           let id = findOwnPeerId(account, depth: 0), id.int64Value > 0 {
            let prev = confirmedActiveAccountId()
            if prev != id.int64Value {
                setConfirmedActiveAccountId(id.int64Value, reason: prev == 0 ? "context_initial" : "context_switched")
                importBackgroundNotificationCache()
            }
            return id
        }
        let confirmed = confirmedActiveAccountId()
        if confirmed > 0 { return NSNumber(value: confirmed) }
        // Once, not on every profile node that asks — this is called from
        // -layout, which runs often enough to bury the rest of the log.
        if !warnedUnresolvedOwnId {
            warnedUnresolvedOwnId = true
            mxLog(logDebug, catCore, "Own account state pending")
        }
        return nil
    }

    private static var warnedUnresolvedOwnId = false

    /// Learns your own user id from the wire ONLY when no active AccountContext
    /// has been confirmed yet and no saved ID is present. Background responses
    /// from another account must NEVER overwrite the active UI account.
    private static func noteOwnUser(in users: [Api.User]) {
        let confirmed = confirmedActiveAccountId()
        let saved = Int64(UserDefaults.standard.integer(forKey: "MxLastKnownUserId"))
        guard deletionOwner(in: users) != .conflicting else { return }
        for user in users {
            guard case let .user(data) = user else { continue }
            guard (Int(data.flags) & Int(1 << 10)) != 0 else { continue }
            if data.id > 0, let netCtx = currentParsingNetworkContext() {
                registerNetworkContext(netCtx, userId: data.id)
            }
            if confirmed > 0 {
                if data.id != confirmed {
                    mxLog(logDebug, catCore, "Stale account rejected", reason: "background_response_mismatch")
                    mxLog(logDebug, catCore, "Cross-account entry blocked", reason: "note_own_user_rejected")
                }
                return
            }
            if saved == 0 {
                UserDefaults.standard.set(data.id, forKey: "MxLastKnownUserId")
                mxLog(logInfo, catNSE, "Account identity resolved", reason: "wire_initial")
                importBackgroundNotificationCache()
            } else if data.id != saved {
                mxLog(logDebug, catCore, "Stale account rejected", reason: "unconfirmed_overwrite_blocked")
            }
            return
        }
    }

    private static func registerSelfUserMapping(in users: [Api.User]) {
        guard let netCtx = currentParsingNetworkContext(),
              case let .identified(uid) = deletionOwner(in: users) else { return }
        registerNetworkContext(netCtx, userId: uid)
    }

    private static func registerSelfUserMappingAnywhere(_ result: Any) {
        if let users = result as? [Api.User] {
            registerSelfUserMapping(in: users)
            return
        }
        if let uf = result as? Api.users.UserFull,
           case let .userFull(outer) = uf {
            registerSelfUserMapping(in: outer.users)
            return
        }
        for child in Mirror(reflecting: result).children {
            if let users = child.value as? [Api.User] {
                registerSelfUserMapping(in: users)
            }
            for sub in Mirror(reflecting: child.value).children {
                if let users = sub.value as? [Api.User] {
                    registerSelfUserMapping(in: users)
                }
            }
        }
    }

    /// True once the id above is on file. Used to keep the response parser
    /// running until it has been learned, and no longer after that.
    private static var isOwnIdKnown: Bool {
        return featureFlags().ownIdKnown
    }

    /// Pulls the users vector out of whatever just parsed, without having to
    /// name every container that carries one. Api types are enums wrapping a
    /// Cons_ object, so the array sits exactly two levels down.
    private static func noteUsersAnywhere(_ result: Any) {
        // A response parsed on another account's network must not write names,
        // avatars or profile changes into the foreground account's caches.
        // Still record its self user for this network context so a later
        // auth.logOut can be attributed to the right account.
        guard responseAccountContextAllowed() else {
            registerSelfUserMappingAnywhere(result)
            return
        }
        if let users = result as? [Api.User] {
            noteOwnUser(in: users)
            notePeerNames(in: users)
            return
        }
        if let chats = result as? [Api.Chat] {
            noteChatNames(in: chats)
            return
        }
        if let uf = result as? Api.users.UserFull,
           case let .userFull(outer) = uf,
           case let .userFull(full) = outer.fullUser {
            for candidate in [full.profilePhoto, full.personalPhoto, full.fallbackPhoto] {
                if case let .photo(p)? = candidate, p.dcId > 0 {
                    mergePeerBatch([full.id: ["dcId": "\(p.dcId)"]])
                    break
                }
            }
            noteOwnUser(in: outer.users)
            notePeerNames(in: outer.users)
            noteChatNames(in: outer.chats)
            return
        }
        for child in Mirror(reflecting: result).children {
            if let users = child.value as? [Api.User] {
                noteOwnUser(in: users)
                notePeerNames(in: users)
            } else if let chats = child.value as? [Api.Chat] {
                noteChatNames(in: chats)
            }
            for sub in Mirror(reflecting: child.value).children {
                if let users = sub.value as? [Api.User] {
                    noteOwnUser(in: users)
                    notePeerNames(in: users)
                } else if let chats = sub.value as? [Api.Chat] {
                    noteChatNames(in: chats)
                }
            }
        }
    }

    // MARK: - Peer names

    /// id -> ["name": …, "username": …, "dcId": …], learned from any users/chats
    /// vector that passes through.
    private static let peerNameQueue = DispatchQueue(label: "com.mx.peerNames",
                                                     attributes: .concurrent)
    private static var _peerNamesPersistScheduled = false
    private static var peerAvatars = mxLoadJSON("peer_avatars.json", udKey: "", as: [String: [String: String]].self, fallback: [:])
    private static var avatarsDirty = false

    private static var avatarPostboxPathCache = [String: String]()
    private static var avatarPostboxCacheEpoch: UInt64 = 0

    private static func invalidatePostboxAvatarCache() {
        peerNameQueue.async(flags: .barrier) {
            avatarPostboxCacheEpoch &+= 1
            avatarPostboxPathCache.removeAll()
        }
    }

    private static func resolvePostboxAvatarPath(accountId: Int64, photoId: Int64, dcId: Int32) -> String? {
        guard accountId > 0, photoId != 0, dcId > 0 else { return nil }
        let cacheKey = "\(accountId):\(photoId):\(dcId)"
        let state = peerNameQueue.sync { (avatarPostboxPathCache[cacheKey], avatarPostboxCacheEpoch) }
        let fm = FileManager.default
        if let cached = state.0 {
            if fm.fileExists(atPath: cached) { return cached }
            peerNameQueue.async(flags: .barrier) {
                if avatarPostboxCacheEpoch == state.1, avatarPostboxPathCache[cacheKey] == cached {
                    avatarPostboxPathCache.removeValue(forKey: cacheKey)
                }
            }
        }
        let maxBytes = 4 * 1024 * 1024
        let candidates = [
            // Prefer the large Postbox resource; a stripped thumbnail is never
            // promoted to a settings avatar.
            "telegram-peer-photo-size-\(dcId)-\(photoId)-1-0-0",
            "telegram-peer-photo-size-\(dcId)-\(photoId)-0-0-0",
        ]
        var found: String?
        let mediaDirs = postboxMediaDirs(forAccountId: accountId)
        for fname in candidates {
            for mediaDir in mediaDirs {
                let basePath = mediaDir.standardizedFileURL.path + "/"
                let candidate = mediaDir.appendingPathComponent(fname)
                let stdPath = candidate.standardizedFileURL.path
                guard stdPath.hasPrefix(basePath),
                      let attrs = try? fm.attributesOfItem(atPath: stdPath),
                      let fsize = (attrs[.size] as? NSNumber)?.intValue,
                      fsize > 32, fsize <= maxBytes,
                      (attrs[.type] as? FileAttributeType) == .typeRegular else { continue }
                found = stdPath
                break
            }
            if found != nil { break }
        }
        // Do not cache misses: Postbox may download the image after this lookup.
        // Only cache the large resource. A small hit must be retried so a
        // subsequently downloaded large avatar can replace it immediately.
        if let path = found, path.hasSuffix("-1-0-0") {
            peerNameQueue.async(flags: .barrier) {
                guard avatarPostboxCacheEpoch == state.1 else { return }
                if avatarPostboxPathCache.count >= 500 { avatarPostboxPathCache.removeAll() }
                avatarPostboxPathCache[cacheKey] = path
            }
        }
        return found
    }

    @objc static func cachedAvatar(forId id: Int64, accountId: Int64) -> String? {
        guard accountId > 0, id != 0 else { return nil }
        if let full = cachedSettingsAvatar(forId: id, accountId: accountId) { return full }
        return peerNameQueue.sync { peerAvatars["\(accountId):\(id)"]?["preview"] }
    }

    /// Settings lists use a real account-scoped Postbox resource or initials.
    /// A miss is not cached: a later local download can satisfy the same lookup.
    @objc static func cachedSettingsAvatar(forId id: Int64, accountId: Int64) -> String? {
        guard accountId > 0, id != 0 else { return nil }
        let info = peerNameQueue.sync { peerAvatars["\(accountId):\(id)"] }
        guard let info = info,
              let photoIdStr = info["id"], let photoId = Int64(photoIdStr), photoId != 0,
              let dcStr = info["dc"], let dcId = Int32(dcStr), dcId > 0,
              let path = resolvePostboxAvatarPath(accountId: accountId, photoId: photoId, dcId: dcId) else { return nil }
        return "postbox:\(path)"
    }

    private static func updateAvatar(_ batch: inout [Int64: [String: String]], peer: Int64, photoId: Int64, dcId: Int32 = 0, thumbnail: Buffer?) {
        guard peer != 0 else { return }
        var info = ["id": String(photoId)]
        if dcId > 0 { info["dc"] = String(dcId) }
        if let preview = tinyPreview(thumbnail) { info["preview"] = preview }
        batch[peer] = info
    }

    private static func mergeAvatars(_ batch: [Int64: [String: String]], account: Int64) {
        guard account > 0, !batch.isEmpty else { return }
        peerNameQueue.async(flags: .barrier) {
            var changed = false
            for (peer, info) in batch {
                let key = "\(account):\(peer)"
                // Photo metadata is useful even when Telegram omits strippedThumb:
                // the sharp resource may already exist in this owner's Postbox.
                if info["id"] != "0" {
                    var merged = info
                    if let previous = peerAvatars[key], previous["id"] == info["id"] {
                        if merged["dc"] == nil { merged["dc"] = previous["dc"] }
                        if merged["preview"] == nil { merged["preview"] = previous["preview"] }
                    }
                    if peerAvatars[key] != merged { peerAvatars[key] = merged; changed = true }
                } else if peerAvatars.removeValue(forKey: key) != nil {
                    changed = true
                }
            }
            guard changed else { return }
            if peerAvatars.count > 500 {
                for key in peerAvatars.keys.prefix(peerAvatars.count - 500) { peerAvatars.removeValue(forKey: key) }
            }
            avatarsDirty = true
            schedulePeerNamesPersistLocked()
        }
    }
    private static var _peerNames: [String: [String: String]] = {
        let raw = mxLoadJSON("peer_names.json", udKey: "MxPeerNamesCache", as: [String: [String: String]].self, fallback: [:])
        return raw.filter { key, _ in
            let parts = key.split(separator: ":")
            return parts.count == 2 && (Int64(parts[0]) ?? 0) > 0 && (Int64(parts[1]) ?? 0) != 0
        }
    }()

    private static func schedulePeerNamesPersistLocked() {
        guard !_peerNamesPersistScheduled else { return }
        _peerNamesPersistScheduled = true
        peerNameQueue.asyncAfter(deadline: .now() + 5.0, flags: .barrier) {
            _peerNamesPersistScheduled = false
            var out = [String: [String: String]]()
            for (k, v) in _peerNames.prefix(500) {
                out["\(k)"] = v
            }
            mxScheduleJSONSave(out, name: "peer_names.json")
            if avatarsDirty {
                mxScheduleJSONSave(peerAvatars, name: "peer_avatars.json")
                avatarsDirty = false
            }
        }
    }

    private static func mergePeerBatch(_ batch: [Int64: [String: String]]) {
        let account = responseStorageAccountId()
        guard account > 0, !batch.isEmpty else { return }
        peerNameQueue.async(flags: .barrier) {
            for (id, info) in batch {
                let key = "\(account):\(id)"
                var merged = _peerNames[key] ?? [String: String]()
                for (k, v) in info { merged[k] = v }
                _peerNames[key] = merged
            }
            if _peerNames.count > 2000 {
                for k in _peerNames.keys.prefix(500) {
                    _peerNames.removeValue(forKey: k)
                }
            }
            schedulePeerNamesPersistLocked()
        }
    }

    private static func noteChatNames(in chats: [Api.Chat]) {
        let account = responseStorageAccountId()
        guard account > 0 else { return }
        var avatars = [Int64: [String: String]]()
        var batch = [Int64: [String: String]]()
        for chat in chats {
            switch chat {
            case let .channel(data):
                // Supergroups share the channel ID namespace but belong in the Groups tab.
                let isGroup = (data.flags & (1 << 8)) != 0
                var info = ["chatType": isGroup ? "group" : "channel"]
                if !data.title.isEmpty { info["name"] = data.title }
                if let username = data.username, !username.isEmpty {
                    info["username"] = username
                } else if let extra = data.usernames {
                    for case let .username(entry) in extra where !entry.username.isEmpty {
                        info["username"] = entry.username
                        break
                    }
                }
                if case let .chatPhoto(photoData) = data.photo {
                    updateAvatar(&avatars, peer: -(1_000_000_000_000 + data.id), photoId: photoData.photoId, dcId: photoData.dcId, thumbnail: photoData.strippedThumb)
                } else {
                    updateAvatar(&avatars, peer: -(1_000_000_000_000 + data.id), photoId: 0, thumbnail: nil)
                }
                if case let .chatPhoto(photoData) = data.photo, photoData.dcId > 0 {
                    info["dcId"] = "\(photoData.dcId)"
                }
                if !info.isEmpty {
                    batch[-(1_000_000_000_000 + data.id)] = info
                }
            case let .chat(data):
                var info = [String: String]()
                if !data.title.isEmpty { info["name"] = data.title }
                if case let .chatPhoto(photoData) = data.photo {
                    updateAvatar(&avatars, peer: -data.id, photoId: photoData.photoId, dcId: photoData.dcId, thumbnail: photoData.strippedThumb)
                } else {
                    updateAvatar(&avatars, peer: -data.id, photoId: 0, thumbnail: nil)
                }
                if case let .chatPhoto(photoData) = data.photo, photoData.dcId > 0 {
                    info["dcId"] = "\(photoData.dcId)"
                }
                if !info.isEmpty {
                    batch[-data.id] = info
                }
            default:
                break
            }
        }
        mergePeerBatch(batch)
        mergeAvatars(avatars, account: account)
    }

    private static func notePeerNames(in users: [Api.User]) {
        let account = responseStorageAccountId()
        guard account > 0 else { return }
        var avatars = [Int64: [String: String]]()
        var batch = [Int64: [String: String]]()
        for user in users {
            guard case let .user(data) = user else { continue }
            var info = [String: String]()
            let name = [data.firstName, data.lastName]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !name.isEmpty { info["name"] = name }
            if let username = data.username, !username.isEmpty {
                info["username"] = username
            } else if let extra = data.usernames {
                // Accounts that moved to collectible usernames leave the plain
                // field empty and list them here instead.
                for case let .username(entry) in extra where !entry.username.isEmpty {
                    info["username"] = entry.username
                    break
                }
            }
            if case let .userProfilePhoto(photoData)? = data.photo, (data.flags & (1 << 20)) == 0 {
                updateAvatar(&avatars, peer: data.id, photoId: photoData.photoId, dcId: photoData.dcId, thumbnail: photoData.strippedThumb)
            } else if case .userProfilePhotoEmpty? = data.photo, (data.flags & (1 << 20)) == 0 {
                updateAvatar(&avatars, peer: data.id, photoId: 0, thumbnail: nil)
            }
            if case let .userProfilePhoto(photoData) = data.photo, photoData.dcId > 0 {
                info["dcId"] = "\(photoData.dcId)"
            }
            guard !info.isEmpty else { continue }
            batch[data.id] = info
        }
        // Per-account mode is authoritative (off for unconfigured accounts); do
        // not let a global legacy flag enable or disable another account.
        recordProfileChanges(in: users)
        mergePeerBatch(batch)
        mergeAvatars(avatars, account: account)
    }

    // MARK: - Registration Estimate & Profile Change Log

    private static let regMilestones: [(Int64, String)] = [
        (27_684_096,    "2013"),
        (100_000_000,   "2014"),
        (200_000_000,   "2015"),
        (330_000_000,   "2016"),
        (500_000_000,   "2017"),
        (750_000_000,   "2018"),
        (1_050_000_000, "2019"),
        (1_550_000_000, "2020"),
        (2_150_000_000, "2021"),
        (5_800_000_000, "2022"),
        (6_800_000_000, "2023"),
        (7_600_000_000, "2024"),
        (8_250_000_000, "2025"),
        (8_900_000_000, "2026")
    ]

    private static func estimateRegistrationDate(forUserId id: Int64) -> String? {
        guard id > 0 else { return nil }
        for (upper, year) in regMilestones {
            if id <= upper { return "~\(year)" }
        }
        return "~2026+"
    }

    private static func regionForDC(_ dc: Int) -> String {
        switch dc {
        case 1, 3: return isRu ? "DC \(dc) · Америка (Майами)" : "DC \(dc) · Americas (Miami)"
        case 2, 4: return isRu ? "DC \(dc) · Европа / СНГ (Амстердам)" : "DC \(dc) · Europe (Amsterdam)"
        case 5: return isRu ? "DC 5 · Азия (Сингапур)" : "DC 5 · Asia (Singapore)"
        default: return "DC \(dc)"
        }
    }

    @objc static func peerInfoSummary(forId id: NSNumber) -> [String: String] {
        let rawId = id.int64Value
        var out = cachedPeerInfo(forId: id) ?? [String: String]()
        out["id"] = "\(rawId)"
        if let est = estimateRegistrationDate(forUserId: rawId) {
            out["regEstimate"] = est
        }
        if let dcStr = out["dcId"], let dc = Int(dcStr) {
            out["dcRegion"] = regionForDC(dc)
        }
        return out
    }

    private static let profileLogQueue = DispatchQueue(label: "com.mx.profileLog")
    private static let kProfileSnapshotsKey = "MxProfileSnapshots"
    private static let kProfileChangesKey = "MxProfileChanges"
    private static let kProfileModeByAccountKey = "MxProfileChangesModeByAccount"
    private static let kProfileSelectedByAccountKey = "MxProfileChangesSelectedUsersByAccount"
    private static var _profileCacheLoaded = false
    private static var _profileSnapshotsCache: [String: [String: String]] = [:]
    private static var _profileChangesCache: [[String: Any]] = []

    private static let profileSettingsLock = NSLock()

    // Caller holds profileSettingsLock. Legacy settings can be attributed only
    // to the confirmed foreground owner, once, before a per-account map exists.
    private static func profileModeMapLocked(_ defaults: UserDefaults) -> [String: NSNumber] {
        if defaults.object(forKey: kProfileModeByAccountKey) != nil {
            return (defaults.dictionary(forKey: kProfileModeByAccountKey) as? [String: NSNumber]) ?? [:]
        }
        let owner = confirmedActiveAccountId()
        guard owner > 0 else { return [:] }
        var map: [String: NSNumber] = [:]
        if defaults.object(forKey: "MxProfileChangesLog") != nil {
            var legacy = defaults.bool(forKey: "MxProfileChangesLog") ? 0 : 3
            if legacy != 3, defaults.object(forKey: "MxProfileChangesMode") != nil {
                let value = defaults.integer(forKey: "MxProfileChangesMode")
                if (0...3).contains(value) { legacy = value }
            }
            map["\(owner)"] = NSNumber(value: legacy)
        }
        defaults.set(map, forKey: kProfileModeByAccountKey)
        updateProfileTrackingGateLocked(map, defaults: defaults)
        return map
    }

    private static func updateProfileTrackingGateLocked(_ map: [String: NSNumber], defaults: UserDefaults) {
        let enabled = map.values.contains { (0...2).contains($0.intValue) }
        if defaults.bool(forKey: "MxProfileChangesLog") != enabled {
            defaults.set(enabled, forKey: "MxProfileChangesLog")
        }
    }

    /// Per-account profile tracking mode:
    ///   0 = all users, 1 = contacts only, 2 = selected users, 3 = off.
    /// An absent entry in an established map always means off.
    @objc static func profileTrackingMode(forAccountId accountId: Int64) -> Int {
        guard accountId > 0 else { return 3 }
        profileSettingsLock.lock()
        defer { profileSettingsLock.unlock() }
        let map = profileModeMapLocked(UserDefaults.standard)
        guard let value = map["\(accountId)"]?.intValue, (0...3).contains(value) else { return 3 }
        return value
    }

    @objc static func setProfileTrackingMode(_ mode: Int, forAccountId accountId: Int64) {
        guard accountId > 0, (0...3).contains(mode) else { return }
        let defaults = UserDefaults.standard
        profileSettingsLock.lock()
        var map = profileModeMapLocked(defaults)
        map["\(accountId)"] = NSNumber(value: mode)
        defaults.set(map, forKey: kProfileModeByAccountKey)
        // This compatibility gate is derived from the map, never a second switch.
        updateProfileTrackingGateLocked(map, defaults: defaults)
        profileSettingsLock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NSNotification.Name("MxProfileTrackingDidChange"), object: nil)
        }
    }

    @objc static func reconcileProfileTrackingSettings() {
        let defaults = UserDefaults.standard
        profileSettingsLock.lock()
        defer { profileSettingsLock.unlock() }
        let map = profileModeMapLocked(defaults)
        // Keep legacy state intact until a foreground owner can be established.
        guard defaults.object(forKey: kProfileModeByAccountKey) != nil else { return }
        updateProfileTrackingGateLocked(map, defaults: defaults)
    }

    @objc static func profileSelectedUsers(forAccountId accountId: Int64) -> [NSNumber] {
        guard accountId > 0 else { return [] }
        let defaults = UserDefaults.standard
        if let map = defaults.dictionary(forKey: kProfileSelectedByAccountKey) as? [String: [NSNumber]],
           let arr = map["\(accountId)"] {
            return arr
        }
        return []
    }

    @objc static func addProfileSelectedUser(_ userId: Int64, forAccountId accountId: Int64) {
        guard accountId > 0, userId > 0 else { return }
        let defaults = UserDefaults.standard
        var map = (defaults.dictionary(forKey: kProfileSelectedByAccountKey) as? [String: [NSNumber]]) ?? [:]
        var arr = map["\(accountId)"] ?? []
        if !arr.contains(where: { $0.int64Value == userId }) {
            arr.append(NSNumber(value: userId))
            map["\(accountId)"] = arr
            defaults.set(map, forKey: kProfileSelectedByAccountKey)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: NSNotification.Name("MxProfileTrackingDidChange"), object: nil)
            }
        }
    }

    @objc static func removeProfileSelectedUser(_ userId: Int64, forAccountId accountId: Int64) {
        guard accountId > 0, userId > 0 else { return }
        let defaults = UserDefaults.standard
        var map = (defaults.dictionary(forKey: kProfileSelectedByAccountKey) as? [String: [NSNumber]]) ?? [:]
        var arr = map["\(accountId)"] ?? []
        let prevCount = arr.count
        arr.removeAll { $0.int64Value == userId }
        if arr.count != prevCount {
            map["\(accountId)"] = arr
            defaults.set(map, forKey: kProfileSelectedByAccountKey)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: NSNotification.Name("MxProfileTrackingDidChange"), object: nil)
            }
        }
    }

    private static func ensureProfileCacheLocked() {
        guard !_profileCacheLoaded else { return }
        let defaults = UserDefaults.standard
        _profileSnapshotsCache = (defaults.dictionary(forKey: kProfileSnapshotsKey) as? [String: [String: String]]) ?? [:]
        _profileChangesCache = (defaults.array(forKey: kProfileChangesKey) as? [[String: Any]]) ?? []
        _profileCacheLoaded = true
    }

    // Returns nil when photo field is absent (unknown), "" when explicitly empty/removed,
    // or the stringified photoId when present.
    private static func extractPhotoId(_ photo: Api.UserProfilePhoto?) -> String? {
        guard let photo = photo else { return nil }
        switch photo {
        case let .userProfilePhoto(data):
            return "\(data.photoId)"
        case .userProfilePhotoEmpty:
            return ""
        }
    }

    private static func recordProfileChanges(in users: [Api.User]) {
        let ownAcc = responseStorageAccountId()
        guard ownAcc > 0 else { return }

        struct ParsedProfile {
            let id: Int64
            let name: String?
            let username: String?
            let hasExplicitUsernameField: Bool
            let photoId: String?
        }

        // Official Telegram TL `user` constructor flags (API Layer 236 / core.telegram.org/constructor/user):
        //   flags.10 = self
        //   flags.11 = contact
        //   flags.12 = mutual_contact
        //   flags.13 = deleted
        //   flags.20 = min (partial object — missing fields must NOT trigger changes)
        //   flags.25 = apply_min_photo
        let kUserFlagContact: Int = 1 << 11
        let kUserFlagDeleted: Int = 1 << 13
        let kUserFlagMin: Int     = 1 << 20

        let profileMode = profileTrackingMode(forAccountId: ownAcc)
        // 0 = all users, 1 = contacts only, 2 = selected users, 3 = off
        guard profileMode != 3 else { return }
        let selectedUsers: Set<Int64>
        if profileMode == 2 {
            selectedUsers = Set(profileSelectedUsers(forAccountId: ownAcc).map { $0.int64Value })
            guard !selectedUsers.isEmpty else { return }
        } else {
            selectedUsers = []
        }

        var entries: [ParsedProfile] = []
        for user in users {
            guard case let .user(data) = user else { continue }
            let flags = Int(data.flags)
            // Skip `deleted` (bit 13) accounts and `min` (bit 20) partial objects.
            // Do NOT skip `contact` (bit 11), `mutual_contact` (bit 12), or `apply_min_photo` (bit 25).
            if (flags & kUserFlagDeleted) != 0 || (flags & kUserFlagMin) != 0 {
                continue
            }
            if profileMode == 1 && (flags & kUserFlagContact) == 0 {
                continue
            }
            if profileMode == 2 && !selectedUsers.contains(data.id) {
                continue
            }
            let hasName = (data.firstName != nil || data.lastName != nil)
            let name: String? = hasName
                ? [data.firstName, data.lastName]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                : nil

            // Because `min` (bit 20) was already filtered out above, a full user object
            // with neither `username` (flags.3) nor `usernames` (flags2.0) genuinely has no username.
            var username: String = ""
            if let u = data.username, !u.isEmpty {
                username = u
            } else if let extra = data.usernames {
                for case let .username(entry) in extra where !entry.username.isEmpty {
                    username = entry.username
                    break
                }
            }
            let photoId = extractPhotoId(data.photo) ?? ""
            entries.append(ParsedProfile(
                id: data.id,
                name: name,
                username: username,
                hasExplicitUsernameField: true,
                photoId: photoId
            ))
        }
        guard !entries.isEmpty else { return }

        profileLogQueue.async {
            ensureProfileCacheLocked()
            var snapshotsDirty = false
            var changesDirty = false
            let now = Date().timeIntervalSince1970
            let nowStr = String(format: "%.0f", now)

            for item in entries {
                let key = "\(ownAcc):\(item.id)"
                if var prev = _profileSnapshotsCache[key] {
                    let oldName = prev["name"]
                    let oldUser = prev["username"]
                    let oldPhoto = prev["photoId"]
                    var diffs = [String]()
                    var updated = false

                    if let newName = item.name {
                        if let oN = oldName, oN != newName, !oN.isEmpty || !newName.isEmpty {
                            if isRu {
                                diffs.append("Изменил имя: \(oN.isEmpty ? "—" : oN) → \(newName.isEmpty ? "—" : newName)")
                            } else {
                                diffs.append("Changed name: \(oN.isEmpty ? "—" : oN) → \(newName.isEmpty ? "—" : newName)")
                            }
                            updated = true
                        }
                        if prev["name"] != newName {
                            prev["name"] = newName
                            snapshotsDirty = true
                        }
                    }

                    if item.hasExplicitUsernameField, let newUser = item.username {
                        if let oU = oldUser, oU != newUser {
                            if oU.isEmpty && !newUser.isEmpty {
                                diffs.append(isRu
                                    ? "Установил имя пользователя: @\(newUser)"
                                    : "Set username: @\(newUser)")
                            } else if !oU.isEmpty && newUser.isEmpty {
                                diffs.append(isRu
                                    ? "Удалил имя пользователя: @\(oU)"
                                    : "Removed username: @\(oU)")
                            } else {
                                diffs.append(isRu
                                    ? "Изменил имя пользователя: @\(oU) → @\(newUser)"
                                    : "Changed username: @\(oU) → @\(newUser)")
                            }
                            updated = true
                        }
                        if prev["username"] != newUser {
                            prev["username"] = newUser
                            snapshotsDirty = true
                        }
                    }

                    if let newPhoto = item.photoId {
                        if let oP = oldPhoto, oP != newPhoto {
                            if newPhoto.isEmpty {
                                diffs.append(isRu ? "Удалил фотографию профиля" : "Removed profile photo")
                            } else {
                                diffs.append(isRu ? "Обновил фотографию профиля" : "Updated profile photo")
                            }
                            updated = true
                        }
                        if prev["photoId"] != newPhoto {
                            prev["photoId"] = newPhoto
                            snapshotsDirty = true
                        }
                    }

                    prev["ts"] = nowStr
                    _profileSnapshotsCache[key] = prev

                    if updated && !diffs.isEmpty {
                        let detail = diffs.joined(separator: "\n")
                        // Compare ONLY against the most recent change for this (account, user)
                        // so real sequences A -> B -> A -> B are ALL recorded while exact
                        // duplicate redeliveries are suppressed.
                        let lastForUser = _profileChangesCache.first { ex in
                            let exAcc = (ex["accountId"] as? NSNumber)?.int64Value ?? 0
                            let exId = (ex["id"] as? NSNumber)?.int64Value ?? 0
                            return exAcc == ownAcc && exId == item.id
                        }
                        let isDup = lastForUser.map { ex in
                            let exDet = (ex["detail"] as? String) ?? ""
                            let exTs = (ex["ts"] as? NSNumber)?.doubleValue ?? 0
                            return exDet == detail && (now - exTs) < 60.0
                        } ?? false
                        if !isDup {
                            let dispName = prev["name"] ?? ""
                            let dispUser = prev["username"] ?? ""
                            _profileChangesCache.insert([
                                "accountId": ownAcc,
                                "id": item.id,
                                "name": dispName.isEmpty ? "\(item.id)" : dispName,
                                "username": dispUser,
                                "detail": detail,
                                "ts": now
                            ], at: 0)
                            recordActivity("profiles")
                            changesDirty = true
                        }
                    }
                } else {
                    var initial: [String: String] = ["ts": nowStr]
                    if let n = item.name { initial["name"] = n }
                    if item.hasExplicitUsernameField, let u = item.username { initial["username"] = u }
                    if let p = item.photoId { initial["photoId"] = p }
                    _profileSnapshotsCache[key] = initial
                    snapshotsDirty = true
                }
            }

            let defaults = UserDefaults.standard
            if snapshotsDirty {
                if _profileSnapshotsCache.count > 500 {
                    // Deterministic oldest-first eviction (never random Dictionary.keys order!)
                    let sorted = _profileSnapshotsCache.sorted {
                        (Double($0.value["ts"] ?? "0") ?? 0) > (Double($1.value["ts"] ?? "0") ?? 0)
                    }
                    var trimmed = [String: [String: String]]()
                    trimmed.reserveCapacity(400)
                    for (k, v) in sorted.prefix(400) { trimmed[k] = v }
                    _profileSnapshotsCache = trimmed
                }
                defaults.set(_profileSnapshotsCache, forKey: kProfileSnapshotsKey)
            }
            if changesDirty {
                if _profileChangesCache.count > 300 {
                    _profileChangesCache = Array(_profileChangesCache.prefix(300))
                }
                defaults.set(_profileChangesCache, forKey: kProfileChangesKey)
            }
        }
    }

    @objc static func profileChanges(forPeerId peerId: NSNumber) -> [[String: Any]] {
        let target = peerId.int64Value
        let ownId = confirmedActiveAccountId()
        guard ownId > 0 else { return [] }
        return profileLogQueue.sync {
            ensureProfileCacheLocked()
            return _profileChangesCache.filter {
                let acc = ($0["accountId"] as? NSNumber)?.int64Value ?? 0
                let pid = ($0["id"] as? NSNumber)?.int64Value ?? 0
                return acc == ownId && pid == target
            }
        }
    }

    @objc static func allProfileChanges() -> [[String: Any]] {
        let ownId = confirmedActiveAccountId()
        return profileChanges(forAccountId: ownId)
    }

    @objc static func profileChanges(forAccountId accountId: Int64) -> [[String: Any]] {
        guard accountId > 0 else { return [] }
        return profileLogQueue.sync {
            ensureProfileCacheLocked()
            return _profileChangesCache.filter { entry in
                let acc = (entry["accountId"] as? NSNumber)?.int64Value ?? 0
                return acc == accountId
            }
        }
    }

    @objc static func clearProfileChanges() {
        let ownId = confirmedActiveAccountId()
        if ownId > 0 {
            clearProfileChanges(forAccountId: ownId)
            return
        }
        mxLog(logWarn, catCore, "Account-scoped profile clear skipped", reason: "account_unresolved")
    }

    @objc static func clearProfileChanges(forAccountId accountId: Int64) {
        guard accountId > 0 else { return }
        profileLogQueue.async {
            ensureProfileCacheLocked()
            _profileChangesCache = _profileChangesCache.filter { entry in
                let acc = (entry["accountId"] as? NSNumber)?.int64Value ?? 0
                return acc != accountId
            }
            UserDefaults.standard.set(_profileChangesCache, forKey: kProfileChangesKey)
            MxDebugLogRecordAccountStat(accStatScopedClearOps, 1)
        }
    }

    @objc static func cachedPeerInfo(forId id: NSNumber) -> [String: String]? {
        return cachedPeerInfo(forId: id, accountId: currentAccountId())
    }

    @objc static func cachedPeerInfo(forId id: NSNumber, accountId: Int64) -> [String: String]? {
        guard accountId > 0 else { return nil }
        var result: [String: String]?
        peerNameQueue.sync { result = _peerNames["\(accountId):\(id.int64Value)"] }
        return result
    }

    @objc static func cachedPeersList() -> [[String: Any]] {
        return cachedPeersList(forAccountId: currentAccountId())
    }

    @objc static func cachedPeersList(forAccountId accountId: Int64) -> [[String: Any]] {
        guard accountId > 0 else { return [] }
        let prefix = "\(accountId):"
        var out = [[String: Any]]()
        peerNameQueue.sync {
            out.reserveCapacity(_peerNames.count)
            for (key, info) in _peerNames where key.hasPrefix(prefix) {
                guard let pid = Int64(key.dropFirst(prefix.count)), pid != 0 else { continue }
                let ptype: String
                if pid < -1_000_000_000_000 { ptype = info["chatType"] ?? "channel" }
                else if pid < 0 { ptype = "group" }
                else { ptype = "private" }
                out.append([
                    "peerId": NSNumber(value: pid),
                    "name": info["name"] ?? "\(pid)",
                    "username": info["username"] ?? "",
                    "type": ptype,
                ])
            }
        }
        out.sort { (($0["name"] as? String) ?? "") < (($1["name"] as? String) ?? "") }
        return out
    }

    /// Finds account.peerId inside the shared context.
    ///
    /// The previous version stepped exactly two levels, context.account then
    /// .peerId, and gave up the moment either was wrapped — in an Optional, or
    /// behind one more holder object. Returning nil there meant the tweak could
    /// not tell your own profile from anyone else's, which is how the Ghost
    /// Exception eye ended up offered on yourself.
    private static func findOwnPeerId(_ value: Any, depth: Int) -> NSNumber? {
        guard depth < 5 else { return nil }
        let mirror = Mirror(reflecting: value)

        for child in mirror.children where child.label == "peerId" {
            if let id = extractId(fromPeerId: child.value) { return id }
        }

        for child in mirror.children {
            // Only follow the account chain, plus the wrappers that can sit in
            // the middle of it. Descending everywhere would happily return some
            // unrelated peerId from elsewhere in the context.
            let followable = (child.label == "account") || (child.label == "context")
                || (child.label == "some") || (child.label == nil)
            guard followable || mirror.displayStyle == .optional else { continue }
            if let id = findOwnPeerId(child.value, depth: depth + 1) { return id }
        }
        return nil
    }

    /// A caller with no peer gets `false`: showing the marker on the wrong
    /// message is worse than not showing it on the right one.
    @objc static func isDeleted(_ msgId: NSNumber, peer: NSNumber?) -> Bool {
        guard let peer = peer, peer.int64Value != 0 else { return false }
        return isDeletedMessage(id: msgId.int32Value, peer: peer.int64Value)
    }

    // A revoked message used to get a 🗑️ glued onto the front of its text. That
    // rewrite is gone: the bubble already carries a red trash icon drawn next to
    // the timestamp, so the prefix was a second marker for the same fact — and a
    // costly one. It never shifted the entity offsets that came with the message,
    // so every bold run, link, mention and custom emoji on a revoked message
    // landed three UTF-16 units to the left of where it belonged.
    //
    // `_deletedIds` is still recorded; it is what the icon asks about.
    // IDs of messages that originally had a self-destruct timer (one-time media ttlSeconds)
    // IDs of messages that originally had a self-destruct timer (one-time media ttlSeconds).
    // Guarded by selfDestructLock. Stored per account so logout/account removal can
    // release only that account's entries without any artificial size cap.
    private static let selfDestructLock = NSLock()
    private static var selfDestructIdsByAccount = [Int64: [Int64: Set<Int32>]]()
    private static let selfDestructUnknownAccountKey: Int64 = 0

    private static func rememberSelfDestructingMessage(_ id: Int32, peer: Int64 = 0) {
        guard id != 0 else { return }
        let account = currentAccountId()
        // An unknown response owner must not create legacy markers later
        // adopted by whichever UI account happens to become active first.
        if account <= 0 && Thread.current.threadDictionary[responseParsingKey] != nil { return }
        selfDestructLock.lock()
        selfDestructIdsByAccount[account, default: [:]][peer, default: []].insert(id)
        selfDestructLock.unlock()
    }

    private static func isSelfDestructingMessageId(_ id: Int32, peer: Int64? = nil, owner: Int64? = nil) -> Bool {
        guard id != 0 else { return false }
        let account = owner ?? currentAccountId()
        selfDestructLock.lock()
        defer { selfDestructLock.unlock() }
        if account > 0 {
            guard let byPeer = selfDestructIdsByAccount[account] else { return false }
            if let peer = peer, peer != 0 {
                return byPeer[peer]?.contains(id) ?? false
            }
            return byPeer.values.contains { $0.contains(id) }
        }
        guard let byPeer = selfDestructIdsByAccount[selfDestructUnknownAccountKey] else { return false }
        if let peer = peer, peer != 0 {
            return byPeer[peer]?.contains(id) ?? false
        }
        return byPeer.values.contains { $0.contains(id) }
    }

    /// Ids parsed before the active account is confirmed are filed under the
    /// unknown-account key; adopt them once the account becomes known so they
    /// keep behaving like the previous process-wide set.
    private static func adoptUnscopedSelfDestructIds(for accountId: Int64) {
        guard accountId > 0 else { return }
        selfDestructLock.lock()
        if let pending = selfDestructIdsByAccount.removeValue(forKey: selfDestructUnknownAccountKey), !pending.isEmpty {
            for (peer, ids) in pending {
                selfDestructIdsByAccount[accountId, default: [:]][peer, default: []].formUnion(ids)
            }
        }
        selfDestructLock.unlock()
    }

    private static func clearSelfDestructIds(forAccountId accountId: Int64) {
        guard accountId > 0 else { return }
        selfDestructLock.lock()
        selfDestructIdsByAccount.removeValue(forKey: accountId)
        selfDestructLock.unlock()
    }

    // UI markers require the exact visible identity. Unknown peers/accounts must
    // not use the parser's peerless lookup, which is retained for wire handling.
    @objc static func isMessageSelfDestructing(_ msgId: NSNumber, peer: NSNumber?, accountId: Int64) -> Bool {
        guard accountId > 0, accountId == confirmedActiveAccountId(),
              let peer = peer, peer.int64Value != 0 else { return false }
        return isSelfDestructingMessageId(msgId.int32Value, peer: peer.int64Value, owner: accountId)
    }

    // IDs of messages in chats with auto-delete (ttlPeriod)
    private static var autoDeleteMessageIds = Set<Int32>()

    @objc static func isMessageAutoDelete(_ msgId: NSNumber) -> Bool {
        return autoDeleteMessageIds.contains(msgId.int32Value)
    }

    /// Bounded so an ordinary photo-heavy chat cannot flood the log.
    private static var ttlMediaReports = 0

    /// Reports what the server actually said about a piece of media, which is
    /// the one thing that decides whether the marker can be restored on a later
    /// load. Diagnostic only.
    private static func diagTTLMedia(_ kind: String, id: Int32, ttlSeconds: Int32?, flags: Int32) {
        guard MxDebugLogShouldLog(logDebug, catAntiDelete) else { return }
        signatureQueue.async {
            guard ttlMediaReports < 24 else { return }
            ttlMediaReports += 1
            mxLog(logDebug, catAntiDelete, "TTL media detected", reason: kind)
        }
    }

    // Counts describe parser actions, not unique messages or successful playback.
    private static let activityLock = NSLock()
    private static var activity: [String: Int] = [:]

    private static func recordActivity(_ key: String) {
        activityLock.lock()
        defer { activityLock.unlock() }
        activity[key, default: 0] += 1
    }

    @objc static func parserActivity() -> [String: NSNumber] {
        activityLock.lock()
        defer { activityLock.unlock() }
        return activity.mapValues { NSNumber(value: $0) }
    }

    private static func stripTTLMedia(_ media: Api.MessageMedia, messageId: Int32, peer: Int64 = 0) -> (Api.MessageMedia, Bool) {
        guard featureFlags().antiSelfDestruct else { return (media, false) }
        switch media {
        case let .messageMediaPhoto(data):
            diagTTLMedia("photo", id: messageId, ttlSeconds: data.ttlSeconds, flags: data.flags)
            guard data.ttlSeconds != nil || (Int(data.flags) & Int(1 << 2)) != 0 else { return (media, false) }
            recordActivity("photo")
            rememberSelfDestructingMessage(messageId, peer: peer)
            // Clear only ttlSeconds (bit 2); preserve photo/video flags and unrelated bits.
            let newFlags = data.flags & ~(1 << 2)
            return (.messageMediaPhoto(Api.MessageMedia.Cons_messageMediaPhoto(flags: newFlags, photo: data.photo, ttlSeconds: nil, video: data.video)), true)
        case let .messageMediaDocument(data):
            diagTTLMedia("document", id: messageId, ttlSeconds: data.ttlSeconds, flags: data.flags)
            guard data.ttlSeconds != nil || (Int(data.flags) & Int(1 << 2)) != 0 else { return (media, false) }
            recordActivity("document")
            rememberSelfDestructingMessage(messageId, peer: peer)
            // Clear only ttlSeconds (bit 2); preserve altDocuments (bit 5), videoCover (bit 9), videoTimestamp (bit 10).
            let newFlags = data.flags & ~(1 << 2)
            return (.messageMediaDocument(Api.MessageMedia.Cons_messageMediaDocument(flags: newFlags, document: data.document, altDocuments: data.altDocuments, videoCover: data.videoCover, videoTimestamp: data.videoTimestamp, ttlSeconds: nil)), true)
        default:
            return (media, false)
        }
    }

    private static func stripNoForwards(_ chat: Api.Chat) -> (Api.Chat, Bool) {
        let flags = featureFlags()
        let stripForwards = flags.disableForwardRestriction
        let stripBlocked = flags.showBlockedChats
        guard stripForwards || stripBlocked else { return (chat, false) }
              
        switch chat {
        case let .channel(data):
            var newFlags = data.flags
            let newFlags2 = data.flags2
            if stripForwards {
                // channel noforwards is flags.27 in the embedded layer; preserve
                // restriction (bit 9) and unrelated channel flags (5/16 etc.).
                newFlags &= ~(1 << 27)
            }
            let shouldClearRestriction = stripBlocked && ((Int(newFlags) & Int(1 << 9)) != 0 || data.restrictionReason != nil)
            if shouldClearRestriction {
                newFlags &= ~(1 << 9)
            }
            let newRestrictions = shouldClearRestriction ? nil : data.restrictionReason
            
            if newFlags == data.flags && newFlags2 == data.flags2 && !shouldClearRestriction {
                return (chat, false)
            }

            if shouldClearRestriction { recordActivity("restricted") }
            if stripForwards && ((data.flags ^ newFlags) & (1 << 27)) != 0 {
                recordActivity("forward")
            }
            return (.channel(Api.Chat.Cons_channel(
                flags: newFlags,
                flags2: newFlags2,
                id: data.id, accessHash: data.accessHash, title: data.title,
                username: data.username, photo: data.photo, date: data.date,
                restrictionReason: newRestrictions, adminRights: data.adminRights,
                bannedRights: data.bannedRights, defaultBannedRights: data.defaultBannedRights,
                participantsCount: data.participantsCount, usernames: data.usernames,
                storiesMaxId: data.storiesMaxId, color: data.color, profileColor: data.profileColor,
                emojiStatus: data.emojiStatus, level: data.level, subscriptionUntilDate: data.subscriptionUntilDate,
                botVerificationIcon: data.botVerificationIcon, sendPaidMessagesStars: data.sendPaidMessagesStars,
                linkedMonoforumId: data.linkedMonoforumId,
                linkedCommunityId: data.linkedCommunityId,
                pinnedMsgId: data.pinnedMsgId
            )), true)
        case let .chat(data):
            // Layer 236 chat#41cbf256: only noforwards is flags.25.
            let newFlags = stripForwards ? data.flags & ~(1 << 25) : data.flags
            guard newFlags != data.flags else { return (chat, false) }
            recordActivity("forward")
            return (.chat(Api.Chat.Cons_chat(
                flags: newFlags, id: data.id, title: data.title, photo: data.photo,
                participantsCount: data.participantsCount, date: data.date,
                version: data.version, migratedTo: data.migratedTo,
                adminRights: data.adminRights, defaultBannedRights: data.defaultBannedRights
            )), true)
        default:
            return (chat, false)
        }
    }

    private static func stripNoForwardsFromChats(_ chats: [Api.Chat]) -> ([Api.Chat], Bool) {
        var modified = false
        let newChats = chats.map { chat -> Api.Chat in
            let (stripped, changed) = stripNoForwards(chat)
            if changed {
                modified = true
            }
            return stripped
        }
        return (newChats, modified)
    }
    
    private static func stripNoForwardsFromFullChat(_ chatFull: Api.ChatFull) -> (Api.ChatFull, Bool) {
        // channelFull/chatFull carry no noforwards field in the embedded schema.
        // The previous generic flags/flags2 mask cleared independent fields
        // (groupcallDefaultJoinAs, themeEmoticon, emojiset, admin rights), so
        // leave full-chat objects untouched.
        return (chatFull, false)
    }

    private static func shiftEntities(_ entities: [Api.MessageEntity]?, by offset: Int32) -> [Api.MessageEntity] {
        guard let entities = entities else { return [] }
        return entities.map { entity in
            switch entity {
            case let .messageEntityUnknown(d): return .messageEntityUnknown(Api.MessageEntity.Cons_messageEntityUnknown(offset: d.offset + offset, length: d.length))
            case let .messageEntityMention(d): return .messageEntityMention(Api.MessageEntity.Cons_messageEntityMention(offset: d.offset + offset, length: d.length))
            case let .messageEntityHashtag(d): return .messageEntityHashtag(Api.MessageEntity.Cons_messageEntityHashtag(offset: d.offset + offset, length: d.length))
            case let .messageEntityBotCommand(d): return .messageEntityBotCommand(Api.MessageEntity.Cons_messageEntityBotCommand(offset: d.offset + offset, length: d.length))
            case let .messageEntityUrl(d): return .messageEntityUrl(Api.MessageEntity.Cons_messageEntityUrl(offset: d.offset + offset, length: d.length))
            case let .messageEntityEmail(d): return .messageEntityEmail(Api.MessageEntity.Cons_messageEntityEmail(offset: d.offset + offset, length: d.length))
            case let .messageEntityBold(d): return .messageEntityBold(Api.MessageEntity.Cons_messageEntityBold(offset: d.offset + offset, length: d.length))
            case let .messageEntityItalic(d): return .messageEntityItalic(Api.MessageEntity.Cons_messageEntityItalic(offset: d.offset + offset, length: d.length))
            case let .messageEntityCode(d): return .messageEntityCode(Api.MessageEntity.Cons_messageEntityCode(offset: d.offset + offset, length: d.length))
            case let .messageEntityPre(d): return .messageEntityPre(Api.MessageEntity.Cons_messageEntityPre(offset: d.offset + offset, length: d.length, language: d.language))
            case let .messageEntityTextUrl(d): return .messageEntityTextUrl(Api.MessageEntity.Cons_messageEntityTextUrl(offset: d.offset + offset, length: d.length, url: d.url))
            case let .messageEntityMentionName(d): return .messageEntityMentionName(Api.MessageEntity.Cons_messageEntityMentionName(offset: d.offset + offset, length: d.length, userId: d.userId))
            case let .messageEntityPhone(d): return .messageEntityPhone(Api.MessageEntity.Cons_messageEntityPhone(offset: d.offset + offset, length: d.length))
            case let .messageEntityCashtag(d): return .messageEntityCashtag(Api.MessageEntity.Cons_messageEntityCashtag(offset: d.offset + offset, length: d.length))
            case let .messageEntityUnderline(d): return .messageEntityUnderline(Api.MessageEntity.Cons_messageEntityUnderline(offset: d.offset + offset, length: d.length))
            case let .messageEntityStrike(d): return .messageEntityStrike(Api.MessageEntity.Cons_messageEntityStrike(offset: d.offset + offset, length: d.length))
            case let .messageEntityBlockquote(d): return .messageEntityBlockquote(Api.MessageEntity.Cons_messageEntityBlockquote(flags: d.flags, offset: d.offset + offset, length: d.length))
            case let .messageEntityBankCard(d): return .messageEntityBankCard(Api.MessageEntity.Cons_messageEntityBankCard(offset: d.offset + offset, length: d.length))
            case let .messageEntitySpoiler(d): return .messageEntitySpoiler(Api.MessageEntity.Cons_messageEntitySpoiler(offset: d.offset + offset, length: d.length))
            case let .messageEntityCustomEmoji(d): return .messageEntityCustomEmoji(Api.MessageEntity.Cons_messageEntityCustomEmoji(offset: d.offset + offset, length: d.length, documentId: d.documentId))
            default: return entity
            }
        }
    }

    private static func applyTTLIndicator(message: String, entities: [Api.MessageEntity]?, shouldApply: Bool) -> (String, [Api.MessageEntity]?) {
        // Nothing to apply: return the original values verbatim, including a nil
        // entities array. Returning an empty non-nil array here used to make
        // stripTTLMessage treat every plain message as modified (0 != nil),
        // forcing a full re-serialization and re-parse for every response.
        guard shouldApply else { return (message, entities) }

        var newMessageText = message
        var newEntities = entities ?? []

        // Hide Disappearing Label: keep intercepting the media, just don't
        // prepend the marker text to it.
        if featureFlags().hideDisappearingLabel {
            return (message, entities)
        }

        if shouldApply {
            let marker = "dissapearing message "
            if !newMessageText.contains("dissapearing message") {
                 // Remove ⏱️ emoji if it was added in previous turns
                 if newMessageText.hasPrefix("⏱️ ") {
                     newMessageText.removeFirst(3)
                 }

                 let markerLen = Int32(marker.count)
                 newEntities = shiftEntities(newEntities, by: markerLen)
                 
                 // Add italic and spoiler entities for the marker
                 let markerTextLen = Int32(marker.count - 1)
                 newEntities.insert(.messageEntityItalic(Api.MessageEntity.Cons_messageEntityItalic(offset: 0, length: markerTextLen)), at: 0)
                 newEntities.insert(.messageEntitySpoiler(Api.MessageEntity.Cons_messageEntitySpoiler(offset: 0, length: markerTextLen)), at: 0)
                 
                 newMessageText = marker + newMessageText
            }
        }
        return (newMessageText, newEntities)
    }

    private static func stripTTLMessage(_ apiMsg: Api.Message, normalCloudReceiptSource: Bool? = nil) -> (Api.Message, Bool) {
        rememberContentReceiptFacts(apiMsg, normalCloudSource: normalCloudReceiptSource ?? currentNormalCloudReceiptSource())
        let flags = featureFlags()
        let stripNoForwards = flags.disableForwardRestriction
        let stripTTL = flags.antiSelfDestruct
        let stripBlocked = flags.showBlockedChats
        guard stripNoForwards || stripTTL || stripBlocked else { return (apiMsg, false) }
        guard case let .message(data) = apiMsg else {
            return (apiMsg, false)
        }
        
        let messagePeer = peerKey(data.peerId)
        var isDestructing = false
        if stripTTL && (data.ttlPeriod != nil || (Int(data.flags) & Int(1 << 25)) != 0) {
            isDestructing = true
            rememberSelfDestructingMessage(data.id, peer: messagePeer)
        }

        var mediaChanged = false
        let newMedia: Api.MessageMedia?
        if stripTTL {
            newMedia = data.media.map { media in
                let (stripped, changed) = stripTTLMedia(media, messageId: data.id, peer: messagePeer)
                if changed { mediaChanged = true }
                return stripped
            }
        } else {
            newMedia = data.media
        }
        
        let isMediaDestructing = stripTTL && (mediaChanged || isSelfDestructingMessageId(data.id, peer: messagePeer))
        let shouldStripFlags = isDestructing || isMediaDestructing
        
        let (newMessageText, newEntities) = stripTTL
            ? applyTTLIndicator(message: data.message, entities: data.entities, shouldApply: shouldStripFlags)
            : (data.message, data.entities)

        if shouldStripFlags {
            mxLog(logDebug, catAntiDelete, "TTL message handled", reason: isDestructing ? "ttl_period" : "media_ttl")
        }

        // Only ttlPeriod (bit 25) is the disappearing-message flag; bit 5 is
        // media_unread and must not be cleared on ordinary messages.
        var newFlags = shouldStripFlags ? (data.flags & ~(1 << 25)) : data.flags
        let newFlags2 = data.flags2
        
        // Strip noforwards only when kDisableForwardRestriction is enabled (message flags.26).
        if stripNoForwards {
            newFlags &= ~(1 << 26)
        }

        let shouldClearRestriction = stripBlocked && ((Int(newFlags) & Int(1 << 22)) != 0 || data.restrictionReason != nil)
        if shouldClearRestriction {
            newFlags &= ~(1 << 22)
        }
        let newRestrictions = shouldClearRestriction ? nil : data.restrictionReason
        
        // Set entities flag (bit 7) if we have entities
        if stripTTL && (newEntities?.count ?? 0) > 0 {
            newFlags |= (1 << 7)
        }
        
        let resultMsg = Api.Message.message(Api.Message.Cons_message(
            flags: newFlags, flags2: newFlags2, id: data.id, fromId: data.fromId,
            fromBoostsApplied: data.fromBoostsApplied, fromRank: data.fromRank, peerId: data.peerId,
            savedPeerId: data.savedPeerId, fwdFrom: data.fwdFrom,
            viaBotId: data.viaBotId, viaBusinessBotId: data.viaBusinessBotId,
            guestchatViaFrom: data.guestchatViaFrom,
            replyTo: data.replyTo, date: data.date,
            message: newMessageText,
            media: newMedia, replyMarkup: data.replyMarkup, entities: newEntities,
            views: data.views, forwards: data.forwards, replies: data.replies,
            editDate: data.editDate, postAuthor: data.postAuthor, groupedId: data.groupedId,
            reactions: data.reactions, restrictionReason: newRestrictions,
            ttlPeriod: shouldStripFlags ? nil : data.ttlPeriod, quickReplyShortcutId: data.quickReplyShortcutId,
            effect: data.effect, factcheck: data.factcheck,
            reportDeliveryUntilDate: data.reportDeliveryUntilDate,
            paidMessageStars: data.paidMessageStars,
            suggestedPost: data.suggestedPost, scheduleRepeatPeriod: data.scheduleRepeatPeriod,
            summaryFromLanguage: data.summaryFromLanguage,
            richMessage: data.richMessage
        ))
        
        let oldEntityCount = data.entities?.count ?? 0
        let newEntityCount = newEntities?.count ?? 0
        let modified = (newFlags != data.flags) || (newMessageText != data.message) || (newEntityCount != oldEntityCount) || (newFlags2 != data.flags2) || shouldClearRestriction || mediaChanged
        
        if shouldClearRestriction { recordActivity("restricted") }
        if stripNoForwards && ((data.flags ^ newFlags) & (1 << 26)) != 0 {
            recordActivity("forward")
        }
        if shouldStripFlags && data.ttlPeriod != nil { recordActivity("ttlPeriod") }
        return (resultMsg, modified)
    }

    // Only the users vector attached to THIS batch can supply its self identity.
    // The transport can independently identify the owner. Never infer it from a message id or the visible account.
    private enum BatchOwner: Equatable {
        case missing, conflicting, identified(Int64)
    }

    private static func deletionOwner(in users: [Api.User]) -> BatchOwner {
        var result = BatchOwner.missing
        for case let .user(data) in users where (data.flags & (1 << 10)) != 0 {
            guard data.id > 0 else { return .conflicting }
            if case let .identified(previous) = result, previous != data.id {
                return .conflicting
            }
            result = .identified(data.id)
        }
        return result
    }

    private static func stripTTLUpdates(_ updates: [Api.Update], users: [Api.User], source: String = "unknown") -> ([Api.Update], Bool) {
        let owner = deletionOwner(in: users)
        var modified = false
        let result = updates.map { update -> Api.Update in
            let (stripped, changed) = stripTTLUpdate(update, owner: owner, source: source)
            if changed {
                modified = true
            }
            return stripped
        }
        return (result, modified)
    }

    private static func stripTTLUpdate(_ update: Api.Update, owner: BatchOwner = .missing, source: String = "unknown") -> (Api.Update, Bool) {
        switch update {
        case let .updateNewMessage(data):
            recordIncomingOriginal(data.message)
            let (strippedMsg, changed) = stripTTLMessage(data.message, normalCloudReceiptSource: true)
            if !changed {
                return (update, false)
            }
            return (.updateNewMessage(Api.Update.Cons_updateNewMessage(message: strippedMsg, pts: data.pts, ptsCount: data.ptsCount)), true)
        case let .updateNewChannelMessage(data):
            recordIncomingOriginal(data.message)
            let (strippedMsg, changed) = stripTTLMessage(data.message, normalCloudReceiptSource: true)
            if !changed {
                return (update, false)
            }
            return (.updateNewChannelMessage(Api.Update.Cons_updateNewChannelMessage(message: strippedMsg, pts: data.pts, ptsCount: data.ptsCount)), true)
        // Edits are recorded and then passed through untouched. The reader sees
        // the edit as Telegram intended; the pencil badge is what surfaces the
        // versions that came before it.
        case let .updateEditMessage(data):
            rememberContentReceiptFacts(data.message, normalCloudSource: true)
            mxLog(logDebug, catAntiEdit, "Edit received", reason: isAntiEditEnabled ? "enabled" : "disabled")
            if isAntiEditEnabled { rememberGroupAuthor(for: data.message) }
            trackMessageVersions(data.message)
            return (update, false)
        case let .updateEditChannelMessage(data):
            rememberContentReceiptFacts(data.message, normalCloudSource: true)
            mxLog(logDebug, catAntiEdit, "Edit received", reason: isAntiEditEnabled ? "channel_enabled" : "channel_disabled")
            if isAntiEditEnabled { rememberGroupAuthor(for: data.message) }
            trackMessageVersions(data.message)
            return (update, false)
        case let .updateDeleteMessages(data):
            let keptOpt = neutralizeDeletions(data.messages, peer: cloudScope, owner: owner, source: source)
            mxTraceHook(stage: "tl_update", source: source, path: "parsed", container: "updateDeleteMessages",
                        didParse: true, modified: keptOpt != nil)
            guard let kept = keptOpt else { return (update, false) }
            mxLog(logDebug, catAntiDelete, "Deletion update rewritten", reason: "cloud", count: Int64(kept.count))
            return (.updateDeleteMessages(Api.Update.Cons_updateDeleteMessages(
                messages: kept, pts: data.pts, ptsCount: data.ptsCount)), true)
        case let .updateDeleteChannelMessages(data):
            let channelPeer = -(1_000_000_000_000 + data.channelId)
            let keptOpt = neutralizeDeletions(data.messages, peer: channelPeer, owner: owner, source: source)
            mxTraceHook(stage: "tl_update", source: source, path: "parsed", container: "updateDeleteChannelMessages",
                        didParse: true, modified: keptOpt != nil)
            guard let kept = keptOpt else { return (update, false) }
            mxLog(logDebug, catAntiDelete, "Deletion update rewritten", reason: "channel", count: Int64(kept.count))
            return (.updateDeleteChannelMessages(Api.Update.Cons_updateDeleteChannelMessages(
                channelId: data.channelId, messages: kept,
                pts: data.pts, ptsCount: data.ptsCount)), true)
        case .updateStarsBalance:
            return fakeStarsBalanceUpdate(update)
        default:
            return (update, false)
        }
    }

    /// Anti-Revoke, applied to a parsed deletion instead of raw bytes.
    ///
    /// The byte scanner in Hooks.xm only ever sees the push stream. A deletion
    /// in a channel or supergroup normally reaches the client inside
    /// updates.getChannelDifference — an RPC reply, gzipped, so the scanner
    /// sweeps compressed bytes and finds nothing. That is the whole reason
    /// Anti-Revoke held in private chats and not in groups or channels.
    ///
    private static func deletionOwner(_ batch: BatchOwner, contextOwner: Int64) -> BatchOwner {
        guard contextOwner >= 0 else { return .conflicting }
        switch batch {
        case .missing:
            return contextOwner > 0 ? .identified(contextOwner) : .missing
        case let .identified(uid):
            return contextOwner == 0 || contextOwner == uid ? batch : .conflicting
        case .conflicting:
            return .conflicting
        }
    }

    /// Keep the server's pts and pts_count. Only protected ids leave the vector.
    private static func neutralizeDeletions(_ ids: [Int32], peer: Int64, owner: BatchOwner, source: String = "unknown") -> [Int32]? {
        let live = ids.filter { $0 != 0 }
        let container = (peer < -1_000_000_000_000) ? "channel" : "cloud"
        let contextOwner = accountIdForNetworkContext(currentParsingNetworkContext())
        let resolvedOwner = deletionOwner(owner, contextOwner: contextOwner)
        let ownerDecision: String
        let ownerAccount: Int64
        switch resolvedOwner {
        case .conflicting:
            ownerDecision = "conflicting"
            ownerAccount = 0
        case .missing:
            ownerDecision = "no_self"
            ownerAccount = 0
        case let .identified(uid):
            ownerAccount = uid
            ownerDecision = owner == .missing ? "network_context" : "explicit_self"
        }
        let flags = featureFlags()
        let antiRevoke = flags.antiRevoke || flags.antiAutoDelete
        let antiSelfDestruct = flags.antiSelfDestruct
        guard antiRevoke || antiSelfDestruct else {
            for id in live {
                mxTraceDelete(accountId: ownerAccount, peer: peer, id: id, source: source,
                              container: container, owner: ownerDecision, policy: "feature_off",
                              hookOut: "kept", modified: false, didParse: true)
            }
            return nil
        }

        guard !live.isEmpty else {
            mxTraceHook(stage: "delete_empty", source: source, path: "parsed", container: container,
                        didParse: true, modified: false)
            return nil
        }
        switch resolvedOwner {
        case .conflicting:
            mxLog(logDebug, catAntiDelete, "DeletionBatchOwner", reason: "conflicting_self")
            for id in live {
                mxTraceDelete(accountId: 0, peer: peer, id: id, source: source,
                              container: container, owner: ownerDecision, policy: "not_evaluated",
                              hookOut: "kept", modified: false, didParse: true)
            }
            return nil
        case .missing:
            mxLog(logDebug, catAntiDelete, "DeletionBatchOwner", reason: "no_self_in_batch")
            guard antiRevoke else { return nil }
            for id in live {
                enqueuePendingDeletion(id: id, peer: peer, accountId: 0, source: "sync_or_update")
                mxTraceDelete(accountId: 0, peer: peer, id: id, source: source,
                              container: container, owner: ownerDecision, policy: "account_unconfirmed",
                              hookOut: "kept", modified: false, didParse: true)
            }
            flushPendingDeletions(reason: "sync_or_update")
            return nil
        case .identified:
            mxLog(logDebug, catAntiDelete, "DeletionBatchOwner", reason: ownerDecision)
        }

        var keptIds = [Int32]()
        var kept = [Int32]()
        kept.reserveCapacity(ids.count)
        var decisions: [(id: Int32, policy: String, hookOut: String)] = []
        for id in ids {
            if id == 0 { continue }
            let isTTL = antiSelfDestruct && isSelfDestructingMessageId(id, peer: peer, owner: ownerAccount)
            let allow = (antiRevoke || isTTL) && protectDeletion(id: id, peer: peer, owner: ownerAccount)
            let policy = allow ? "allow" : "deny"
            if antiRevoke && allow {
                keptIds.append(id)
                decisions.append((id, policy, "removed"))
                continue
            }
            if isTTL && allow {
                decisions.append((id, policy, "removed_ttl"))
                continue
            }
            kept.append(id)
            decisions.append((id, policy, "kept"))
        }
        let changed = (kept != ids)
        for decision in decisions {
            mxTraceDelete(accountId: ownerAccount, peer: peer, id: decision.id, source: source,
                          container: container, owner: ownerDecision, policy: decision.policy,
                          hookOut: decision.hookOut, modified: changed, didParse: true)
        }
        guard kept != ids else { return nil }

        if antiRevoke && !keptIds.isEmpty {
            mxLog(logInfo, catAntiDelete, "Deletion neutralized", count: Int64(keptIds.count))
            let saved = keptIds.map { NSNumber(value: $0) }
            DispatchQueue.main.async {
                guard confirmedActiveAccountId() == ownerAccount else { return }
                NotificationCenter.default.post(
                    name: NSNotification.Name("MxMessageDeletedRealtime"),
                    object: nil, userInfo: ["ids": saved])
            }
        }
        if diagEnabled { diag("anti-revoke: neutralised \(ids.count - kept.count) deletion(s) in the parsed path") }
        return kept
    }

    @objc static func stripAntiSelfDestruct(_ data: NSData) -> NSData? {
        return stripAntiSelfDestruct(data, didParse: nil, networkContext: nil)
    }

    @objc static func stripAntiSelfDestruct(_ data: NSData, didParse: UnsafeMutablePointer<ObjCBool>?) -> NSData? {
        return stripAntiSelfDestruct(data, didParse: didParse, networkContext: nil)
    }

    @objc static func stripAntiSelfDestruct(_ data: NSData,
                                            didParse: UnsafeMutablePointer<ObjCBool>?,
                                            networkContext: Any?) -> NSData? {
        let gate = pushResponseAccountGate(networkContext)
        defer { popResponseAccountGate(gate) }
        var parsed = false
        let result = stripAntiSelfDestruct(data, source: "parse_message", depth: 0, recordTLStats: true, parsedFlag: &parsed)
        didParse?.pointee = ObjCBool(parsed)
        return result
    }

    private static func stripAntiSelfDestruct(_ data: NSData, source: String, depth: Int, recordTLStats: Bool = true, parsedFlag: UnsafeMutablePointer<Bool>? = nil) -> NSData? {
        let flags = featureFlags()
        let isAntiSelfDestruct = flags.antiSelfDestruct
        let isNoForwardsBypass = flags.disableForwardRestriction
        
        // The last clause keeps the parser running while your own user id is
        // still unknown, so it can be picked off a users vector. It stops
        // applying the moment the id is learned, which takes a few seconds.
        let isAntiRevoke = flags.antiRevoke || flags.antiAutoDelete
        let isShowPeerInfo = flags.showPeerInfo
        guard isAntiSelfDestruct || isNoForwardsBypass || flags.antiEdit
                || isCustomStarsEnabled || isAntiRevoke || !flags.ownIdKnown
                || flags.showSensitiveContent || flags.showBlockedChats
                || flags.profileChangesLog || flags.keepVoiceUnplayed || isShowPeerInfo else { return nil }
        guard depth <= 4 else {
            if recordTLStats {
                recordTLIssue(ctor: 0, typeName: nil, reason: "invalid_object_format", source: source, outcome: tlOutcomeMalformed, level: logWarn)
            }
            return nil
        }
        let buffer = Buffer(data: data as Data)
        let reader = BufferReader(buffer)
        guard let signature = reader.readInt32() else {
            if recordTLStats && data.length > 0 {
                recordTLIssue(ctor: 0, typeName: nil, reason: "truncated_data", source: source, outcome: tlOutcomeMalformed, level: logWarn)
            }
            return nil
        }

        let sigU32 = UInt32(bitPattern: signature)
        diagSignature(signature)

        // Sensitive Content (18+): account.contentSettings#57d0a630 (flags:int)
        if signature == 1474462241, flags.showSensitiveContent {
            parsedFlag?.pointee = true
            if let flags = reader.readInt32() {
                if recordTLStats && MxDebugLogIsEnabled() {
                    callTLStat(outcome: tlOutcomeParsedOK, ctor: sigU32, typeName: nil, reason: "ok", source: source)
                }
                let newFlags = flags | (1 << 0) | (1 << 1)
                if newFlags != flags {
                    let outBuf = Buffer()
                    recordActivity("sensitive")
                    outBuf.appendInt32(1474462241)
                    outBuf.appendInt32(newFlags)
                    return outBuf.makeData() as NSData
                }
            } else if recordTLStats {
                recordTLIssue(ctor: sigU32, typeName: nil, reason: "truncated_data", source: source, outcome: tlOutcomeMalformed, level: logWarn)
            }
            return nil
        }

        if sigU32 == 0x73F1F8DC { // msg_container
            guard let count = reader.readInt32(), count >= 0, count <= 1024 else {
                if recordTLStats {
                    recordTLIssue(ctor: sigU32, typeName: "msg_container", reason: "invalid_object_format", source: source, outcome: tlOutcomeMalformed, level: logWarn)
                }
                return nil
            }
            let outBuf = Buffer()
            outBuf.appendInt32(signature)
            outBuf.appendInt32(count)
            
            var modifiedContainer = false
            for _ in 0..<count {
                guard let msg_id = reader.readInt64(),
                      let seqno = reader.readInt32(),
                      let bytes = reader.readInt32(),
                      bytes >= 0 else {
                    if recordTLStats {
                        recordTLIssue(ctor: sigU32, typeName: "msg_container", reason: "truncated_data", source: source, outcome: tlOutcomeMalformed, level: logWarn)
                    }
                    return nil
                }
                
                guard let bodyBuffer = reader.readBuffer(Int(bytes)) else {
                    if recordTLStats {
                        recordTLIssue(ctor: sigU32, typeName: "msg_container", reason: "truncated_data", source: source, outcome: tlOutcomeMalformed, level: logWarn)
                    }
                    return nil
                }
                let bodyData = bodyBuffer.makeData() as NSData
                
                var newBodyData = bodyData
                if let stripped = stripAntiSelfDestruct(newBodyData, source: "msg_container", depth: depth + 1, recordTLStats: true) {
                    newBodyData = stripped
                    modifiedContainer = true
                }
                
                outBuf.appendInt64(msg_id)
                outBuf.appendInt32(seqno)
                outBuf.appendInt32(Int32(newBodyData.length))
                outBuf.appendBytes(newBodyData.bytes, length: UInt(newBodyData.length))
            }

            if recordTLStats && MxDebugLogIsEnabled() {
                recordTLIssue(ctor: sigU32, typeName: "msg_container", reason: "unsupported_transport_object", source: source, outcome: tlOutcomeTransportSkipped, level: logVerbose)
            }
            return modifiedContainer ? (outBuf.makeData() as NSData) : nil
        }

        if sigU32 == 0x3072CFA1 { // gzip_packed (e.g. nested inside msg_container)
            guard let packed = parseBytes(reader), let ptr = packed.data, packed.size > 0 else {
                if recordTLStats {
                    recordTLIssue(ctor: sigU32, typeName: "gzip_packed", reason: "truncated_data", source: source, outcome: tlOutcomeMalformed, level: logWarn)
                }
                return nil
            }
            guard let decompressed = decompressGzip(ptr, packed.size) else {
                if recordTLStats {
                    recordTLIssue(ctor: sigU32, typeName: "gzip_packed", reason: "decompression_failed", source: source, outcome: tlOutcomeMalformed, level: logWarn)
                }
                return nil
            }
            if recordTLStats && MxDebugLogIsEnabled() {
                recordTLIssue(ctor: sigU32, typeName: "gzip_packed", reason: "unsupported_transport_object", source: source, outcome: tlOutcomeTransportSkipped, level: logVerbose)
            }
            return stripAntiSelfDestruct(decompressed as NSData, source: "gzip_packed", depth: depth + 1, recordTLStats: true)
        }

        // Skip MTProto transport/service frames, standard untyped containers, and
        // confirmed unused API objects cleanly before entering Api.parse.
        if knownTransportConstructors[sigU32] != nil ||
           knownContainerConstructors[sigU32] != nil ||
           knownUnsupportedApiConstructors[sigU32] != nil {
            if recordTLStats {
                classifyAndRecordUnparsed(signature, source: source)
            }
            return nil
        }

        if !Api.knowsSignature(signature) {
            if recordTLStats {
                classifyAndRecordUnparsed(signature, source: source)
            }
            return nil
        }

        // Do not reset the reader, because Api.parse(reader, signature:) expects the reader to be at offset 4
        guard let result = Api.parse(reader, signature: signature) else {
            if recordTLStats {
                recordTLIssue(ctor: sigU32, typeName: nil, reason: "parse_failed", source: source, outcome: tlOutcomeParseError, level: logWarn)
            }
            return nil
        }
        parsedFlag?.pointee = true
        if recordTLStats && MxDebugLogIsEnabled() {
            callTLStat(outcome: tlOutcomeParsedOK, ctor: sigU32, typeName: nil, reason: "ok", source: source)
        }
        
        noteUsersAnywhere(result)

        var modified = false
        var newResult: Any = result

        // Stars balance. Handled by type rather than by request, so every reply
        // that carries one — the balance screen, the transaction list, the gift
        // sheets — reads back the same number.
        if let status = result as? Api.payments.StarsStatus,
           let faked = fakeStarsStatus(status) {
            return serializeBoxed(faked)
        }

        if let updates = result as? Api.Updates {
            switch updates {
            case let .updates(data):
                let (stripped, anyStripped) = stripTTLUpdates(data.updates, users: data.users, source: source)
                let (newChats, anyChatsChanged) = stripNoForwardsFromChats(data.chats)
                if anyStripped || anyChatsChanged {
                    newResult = Api.Updates.updates(Api.Updates.Cons_updates(updates: stripped, users: data.users, chats: newChats, date: data.date, seq: data.seq))
                    modified = true
                }
            case let .updateShort(data):
                let (stripped, changed) = stripTTLUpdate(data.update, source: source)
                if changed {
                    mxLog(logDebug, catAntiDelete, "Stripped wrapper", reason: "updateShort")
                    newResult = Api.Updates.updateShort(Api.Updates.Cons_updateShort(update: stripped, date: data.date))
                    modified = true
                }
            case let .updateShortMessage(data):
                rememberCompactContentReceipt(id: data.id, peer: data.userId, flags: data.flags, ttl: data.ttlPeriod)
                // A private chat is identified by the other user, which is what
                // userId holds here and what peerUser carries in the full form.
                recordShortFormOriginal(id: data.id, flags: data.flags, text: data.message,
                                        peer: data.userId)
                let antiSelfDestruct = featureFlags().antiSelfDestruct
                var isDestructing = false
                if antiSelfDestruct && (data.ttlPeriod != nil || (Int(data.flags) & Int(1 << 25)) != 0) {
                    isDestructing = true
                    rememberSelfDestructingMessage(data.id, peer: data.userId)
                }
                var newFlags = data.flags
                if isDestructing {
                    newFlags &= ~(1 << 25)
                }

                // Only clear noforwards flags if they are actually set —
                // unconditionally clearing them on every message caused
                // pересериализацию обычных сообщений и ломало rich notifications.
                let hasNoForwards = (Int(data.flags) & (1 << 26)) != 0
                if hasNoForwards && isStripForwardsEnabled {
                    newFlags &= ~(1 << 26)
                }

                let (newMessageText, newEntities) = applyTTLIndicator(message: data.message, entities: data.entities, shouldApply: isDestructing)

                if newFlags != data.flags || newMessageText != data.message || (newEntities?.count ?? 0) != (data.entities?.count ?? 0) {
                    if (newEntities?.count ?? 0) > 0 {
                        newFlags |= (1 << 7)
                    }
                    if data.ttlPeriod != nil { recordActivity("ttlPeriod") }
                    if ((data.flags ^ newFlags) & (1 << 26)) != 0 { recordActivity("forward") }
                    newResult = Api.Updates.updateShortMessage(Api.Updates.Cons_updateShortMessage(flags: newFlags, id: data.id, userId: data.userId, message: newMessageText, pts: data.pts, ptsCount: data.ptsCount, date: data.date, fwdFrom: data.fwdFrom, viaBotId: data.viaBotId, replyTo: data.replyTo, entities: newEntities, ttlPeriod: isDestructing ? nil : data.ttlPeriod))
                    modified = true
                }
            case let .updateShortChatMessage(data):
                rememberCompactContentReceipt(id: data.id, peer: -data.chatId, flags: data.flags, ttl: data.ttlPeriod)
                rememberGroupAuthor(account: currentAccountId(), peer: -data.chatId, id: data.id, sender: data.fromId)
                recordShortFormOriginal(id: data.id, flags: data.flags, text: data.message,
                                        peer: -data.chatId)
                let antiSelfDestruct = featureFlags().antiSelfDestruct
                var isDestructing = false
                if antiSelfDestruct && (data.ttlPeriod != nil || (Int(data.flags) & Int(1 << 25)) != 0) {
                    isDestructing = true
                    rememberSelfDestructingMessage(data.id, peer: -data.chatId)
                }
                var newFlags = data.flags
                if isDestructing {
                    newFlags &= ~(1 << 25)
                }

                // Only clear noforwards flags if they are actually set
                let hasNoForwardsChatMsg = (Int(data.flags) & (1 << 26)) != 0
                if hasNoForwardsChatMsg && isStripForwardsEnabled {
                    newFlags &= ~(1 << 26)
                }
                
                let (newMessageText, newEntities) = applyTTLIndicator(message: data.message, entities: data.entities, shouldApply: isDestructing)
                
                if newFlags != data.flags || newMessageText != data.message || (newEntities?.count ?? 0) != (data.entities?.count ?? 0) {
                    if (newEntities?.count ?? 0) > 0 {
                        newFlags |= (1 << 7)
                    }
                    if data.ttlPeriod != nil { recordActivity("ttlPeriod") }
                    if ((data.flags ^ newFlags) & (1 << 26)) != 0 { recordActivity("forward") }
                    newResult = Api.Updates.updateShortChatMessage(Api.Updates.Cons_updateShortChatMessage(flags: newFlags, id: data.id, fromId: data.fromId, chatId: data.chatId, message: newMessageText, pts: data.pts, ptsCount: data.ptsCount, date: data.date, fwdFrom: data.fwdFrom, viaBotId: data.viaBotId, replyTo: data.replyTo, entities: newEntities, ttlPeriod: isDestructing ? nil : data.ttlPeriod))
                    modified = true
                }
            case let .updateShortSentMessage(data):
                let antiSelfDestruct = featureFlags().antiSelfDestruct
                var mediaChanged = false
                let newMedia = data.media.map { media -> Api.MessageMedia in
                    let (stripped, changed) = stripTTLMedia(media, messageId: data.id, peer: 0)
                    if changed { mediaChanged = true }
                    return stripped
                }
                let isMediaDestructing = antiSelfDestruct && (mediaChanged || isSelfDestructingMessageId(data.id, peer: 0) || data.ttlPeriod != nil || (Int(data.flags) & Int(1 << 25)) != 0)
                let newFlags = isMediaDestructing ? (data.flags & ~(1 << 25)) : data.flags
                
                if newFlags != data.flags || isMediaDestructing || mediaChanged {
                    newResult = Api.Updates.updateShortSentMessage(Api.Updates.Cons_updateShortSentMessage(flags: newFlags, id: data.id, pts: data.pts, ptsCount: data.ptsCount, date: data.date, media: newMedia, entities: data.entities, ttlPeriod: isMediaDestructing ? nil : data.ttlPeriod))
                    modified = true
                }
            case let .updatesCombined(data):
                let (stripped, anyStripped) = stripTTLUpdates(data.updates, users: data.users, source: source)
                let (newChats, anyChatsChanged) = stripNoForwardsFromChats(data.chats)
                if anyStripped || anyChatsChanged {
                    newResult = Api.Updates.updatesCombined(Api.Updates.Cons_updatesCombined(updates: stripped, users: data.users, chats: newChats, date: data.date, seqStart: data.seqStart, seq: data.seq))
                    modified = true
                }
            default:
                break
            }
        } else if let msgs = result as? Api.messages.Messages {
            switch msgs {
            case let .messages(data):
                let p = patchMessageBatch(data.messages, chats: data.chats)
                if p.changed {
                    newResult = Api.messages.Messages.messages(Api.messages.Messages.Cons_messages(messages: p.messages, topics: data.topics, chats: p.chats, users: data.users))
                    modified = true
                }
            case let .messagesSlice(data):
                let p = patchMessageBatch(data.messages, chats: data.chats)
                if p.changed {
                    newResult = Api.messages.Messages.messagesSlice(Api.messages.Messages.Cons_messagesSlice(flags: data.flags, count: data.count, nextRate: data.nextRate, offsetIdOffset: data.offsetIdOffset, searchFlood: data.searchFlood, messages: p.messages, topics: data.topics, chats: p.chats, users: data.users))
                    modified = true
                }
            case let .channelMessages(data):
                let p = patchMessageBatch(data.messages, chats: data.chats)
                if p.changed {
                    newResult = Api.messages.Messages.channelMessages(Api.messages.Messages.Cons_channelMessages(flags: data.flags, pts: data.pts, count: data.count, offsetIdOffset: data.offsetIdOffset, messages: p.messages, topics: data.topics, chats: p.chats, users: data.users))
                    modified = true
                }
            default:
                break
            }
        } else if let difference = result as? Api.updates.Difference {
            // updates.getDifference is how the client catches up after a cold
            // start or a spell in the background, and the server answers it with
            // the *current* state: edited text, TTL flags intact. Leaving it
            // unpatched let it overwrite everything the live-update path had
            // already fixed, which is why the pencil and the intercepted
            // one-time media only survived until the app was reopened.
            switch difference {
            case let .difference(data):
                let p = patchMessageBatch(data.newMessages, chats: data.chats)
                let (otherUpdates, changedUpdates) = stripTTLUpdates(data.otherUpdates, users: data.users, source: source)
                if p.changed || changedUpdates {
                    newResult = Api.updates.Difference.difference(Api.updates.Difference.Cons_difference(flags: data.flags, topics: data.topics, newMessages: p.messages, newEncryptedMessages: data.newEncryptedMessages, otherUpdates: otherUpdates, chats: p.chats, users: data.users, state: data.state))
                    modified = true
                }
            case let .differenceSlice(data):
                let p = patchMessageBatch(data.newMessages, chats: data.chats)
                let (otherUpdates, changedUpdates) = stripTTLUpdates(data.otherUpdates, users: data.users, source: source)
                if p.changed || changedUpdates {
                    newResult = Api.updates.Difference.differenceSlice(Api.updates.Difference.Cons_differenceSlice(flags: data.flags, topics: data.topics, newMessages: p.messages, newEncryptedMessages: data.newEncryptedMessages, otherUpdates: otherUpdates, chats: p.chats, users: data.users, intermediateState: data.intermediateState))
                    modified = true
                }
            default:
                break
            }
        } else if let difference = result as? Api.updates.ChannelDifference {
            // The channel-level counterpart of the block above, and the one that
            // actually carries traffic for channels and supergroups: opening one
            // fetches its difference rather than replaying the account update
            // stream. Without a case here, a channel's new messages arrived
            // unpatched and its deletions went through untouched — which is why
            // the one-time marker vanished on re-entering a chat and Anti-Revoke
            // looked like it only worked in private chats.
            switch difference {
            case let .channelDifference(data):
                let p = patchMessageBatch(data.newMessages, chats: data.chats)
                let (otherUpdates, changedUpdates) = stripTTLUpdates(data.otherUpdates, users: data.users, source: source)
                if p.changed || changedUpdates {
                    mxLog(logDebug, catAntiDelete, "Channel difference patched", count: Int64(p.messages.count))
                    newResult = Api.updates.ChannelDifference.channelDifference(Api.updates.ChannelDifference.Cons_channelDifference(flags: data.flags, pts: data.pts, timeout: data.timeout, topics: data.topics, newMessages: p.messages, otherUpdates: otherUpdates, chats: p.chats, users: data.users))
                    modified = true
                }
            case let .channelDifferenceTooLong(data):
                // Sent when the client has fallen too far behind to be caught up
                // update by update; it carries the tail of the history instead.
                let p = patchMessageBatch(data.messages, chats: data.chats)
                if p.changed {
                    mxLog(logDebug, catAntiDelete, "Channel difference long patched", count: Int64(p.messages.count))
                    newResult = Api.updates.ChannelDifference.channelDifferenceTooLong(Api.updates.ChannelDifference.Cons_channelDifferenceTooLong(flags: data.flags, timeout: data.timeout, topics: data.topics, dialog: data.dialog, messages: p.messages, chats: p.chats, users: data.users))
                    modified = true
                }
            default:
                break
            }
        } else if let uf = result as? Api.users.UserFull {
            switch uf {
            case let .userFull(outer):
                var changedUser = false
                let stripForwards = UserDefaults.standard.bool(forKey: "disableForwardRestriction") ||
                                    UserDefaults.standard.bool(forKey: "MxAntiSelfDestruct") ||
                                    UserDefaults.standard.bool(forKey: "MxAntiAutoDelete")
                if stripForwards, case let .userFull(full) = outer.fullUser {
                    // Layer 236 userFull#12c774ad: noforwards_my_enabled = flags2.23,
                    // noforwards_peer_enabled = flags2.24 (private chat copy/save protection).
                    let mask: Int32 = (1 << 23) | (1 << 24)
                    if (full.flags2 & mask) != 0 {
                        full.flags2 &= ~mask
                        recordActivity("forward")
                        changedUser = true
                    }
                }
                let (newChats, changedChats) = stripNoForwardsFromChats(outer.chats)
                if changedUser || changedChats {
                    newResult = Api.users.UserFull.userFull(Api.users.UserFull.Cons_userFull(fullUser: outer.fullUser, chats: newChats, users: outer.users))
                    modified = true
                }
            }
        } else if let chatFull = result as? Api.messages.ChatFull {
            switch chatFull {
            case let .chatFull(data):
                let (newFullChat, changedFull) = stripNoForwardsFromFullChat(data.fullChat)
                let (newChats, changedChats) = stripNoForwardsFromChats(data.chats)
                if changedFull || changedChats {
                    newResult = Api.messages.ChatFull.chatFull(Api.messages.ChatFull.Cons_chatFull(fullChat: newFullChat, chats: newChats, users: data.users))
                    modified = true
                }
            }
        } else if let chats = result as? Api.messages.Chats {
            switch chats {
            case let .chats(data):
                let (newChats, changed) = stripNoForwardsFromChats(data.chats)
                if changed {
                    newResult = Api.messages.Chats.chats(Api.messages.Chats.Cons_chats(chats: newChats))
                    modified = true
                }
            case let .chatsSlice(data):
                let (newChats, changed) = stripNoForwardsFromChats(data.chats)
                if changed {
                    newResult = Api.messages.Chats.chatsSlice(Api.messages.Chats.Cons_chatsSlice(count: data.count, chats: newChats))
                    modified = true
                }
            }
        } else if let update = result as? Api.Update {
            let (stripped, changed) = stripTTLUpdate(update, source: source)
            if changed {
                newResult = stripped
                modified = true
            }
        } else if let message = result as? Api.Message {
            let (stripped, changed) = stripTTLMessage(message)
            if changed {
                newResult = stripped
                modified = true
            }
        } else if let discussion = result as? Api.messages.DiscussionMessage {
            switch discussion {
            case let .discussionMessage(data):
                let (newChats, changedChats) = stripNoForwardsFromChats(data.chats)
                var changedMsgs = false
                let newMessages = data.messages.map { msg -> Api.Message in
                    let (stripped, changed) = stripTTLMessage(msg)
                    if changed { changedMsgs = true }
                    return stripped
                }
                if changedChats || changedMsgs {
                    newResult = Api.messages.DiscussionMessage.discussionMessage(Api.messages.DiscussionMessage.Cons_discussionMessage(flags: data.flags, messages: newMessages, maxId: data.maxId, readInboxMaxId: data.readInboxMaxId, readOutboxMaxId: data.readOutboxMaxId, unreadCount: data.unreadCount, chats: newChats, users: data.users))
                    modified = true
                }
            }
        } else if let peerDialogs = result as? Api.messages.PeerDialogs {
            switch peerDialogs {
            case let .peerDialogs(data):
                cacheSnapshots(in: data.messages)
                let (newChats, changedChats) = stripNoForwardsFromChats(data.chats)
                var changedMsgs = false
                let newMessages = data.messages.map { msg -> Api.Message in
                    let (stripped, changed) = stripTTLMessage(msg)
                    if changed { changedMsgs = true }
                    return stripped
                }
                if changedChats || changedMsgs {
                    newResult = Api.messages.PeerDialogs.peerDialogs(Api.messages.PeerDialogs.Cons_peerDialogs(flags: data.flags, topics: data.topics, dialogs: data.dialogs, messages: newMessages, chats: newChats, users: data.users, state: data.state))
                    modified = true
                }
            }
        } else if let resolved = result as? Api.contacts.ResolvedPeer {
            switch resolved {
            case let .resolvedPeer(data):
                let (newChats, changed) = stripNoForwardsFromChats(data.chats)
                if changed {
                    newResult = Api.contacts.ResolvedPeer.resolvedPeer(Api.contacts.ResolvedPeer.Cons_resolvedPeer(peer: data.peer, chats: newChats, users: data.users))
                    modified = true
                }
            }
        } else if let found = result as? Api.contacts.Found {
            switch found {
            case let .found(data):
                let (newChats, changed) = stripNoForwardsFromChats(data.chats)
                if changed {
                    newResult = Api.contacts.Found.found(Api.contacts.Found.Cons_found(myResults: data.myResults, results: data.results, chats: newChats, users: data.users))
                    modified = true
                }
            }
        } else if let dialogs = result as? Api.messages.Dialogs {
            switch dialogs {
            case let .dialogs(data):
                let p = patchMessageBatch(data.messages, chats: data.chats)
                if p.changed {
                    newResult = Api.messages.Dialogs.dialogs(Api.messages.Dialogs.Cons_dialogs(flags: data.flags, topics: data.topics, dialogs: data.dialogs, messages: p.messages, chats: p.chats, users: data.users))
                    modified = true
                }
            case let .dialogsSlice(data):
                let p = patchMessageBatch(data.messages, chats: data.chats)
                if p.changed {
                    newResult = Api.messages.Dialogs.dialogsSlice(Api.messages.Dialogs.Cons_dialogsSlice(flags: data.flags, count: data.count, topics: data.topics, dialogs: data.dialogs, messages: p.messages, chats: p.chats, users: data.users))
                    modified = true
                }
            default:
                break
            }
        } else if let allStories = result as? Api.stories.AllStories,
                  UserDefaults.standard.bool(forKey: "MxHideStories") {
            if case let .allStories(data) = allStories {
                newResult = Api.stories.AllStories.allStories(Api.stories.AllStories.Cons_allStories(flags: data.flags & ~(1 << 0), count: 0, state: data.state, peerStories: [], chats: [], users: [], stealthMode: data.stealthMode))
                modified = true
            }
        } else if let peerStories = result as? Api.stories.PeerStories {
            if case let .peerStories(data) = peerStories {
                let (newChats, changed) = stripNoForwardsFromChats(data.chats)
                if changed {
                    newResult = Api.stories.PeerStories.peerStories(Api.stories.PeerStories.Cons_peerStories(stories: data.stories, chats: newChats, users: data.users))
                    modified = true
                }
            }
        } else if let storiesRes = result as? Api.stories.Stories {
            if case let .stories(data) = storiesRes {
                let (newChats, changed) = stripNoForwardsFromChats(data.chats)
                if changed {
                    newResult = Api.stories.Stories.stories(Api.stories.Stories.Cons_stories(flags: data.flags, count: data.count, stories: data.stories, pinnedToTop: data.pinnedToTop, chats: newChats, users: data.users))
                    modified = true
                }
            }
        } else if let participants = result as? Api.channels.ChannelParticipants {
            if case let .channelParticipants(data) = participants {
                let (newChats, changed) = stripNoForwardsFromChats(data.chats)
                if changed {
                    newResult = Api.channels.ChannelParticipants.channelParticipants(Api.channels.ChannelParticipants.Cons_channelParticipants(count: data.count, participants: data.participants, chats: newChats, users: data.users))
                    modified = true
                }
            }
        }
        
        if modified {
            let outBuf = Buffer()
            Api.serializeObject(newResult, buffer: outBuf, boxed: true)
            let outData = outBuf.makeData() as NSData
            let containerToken = mxTLContainerToken(newResult)
            if mxTraceRelevantContainer(containerToken) {
                mxTraceHook(stage: "tl_output", source: source, path: "parsed", container: containerToken,
                            didParse: true, modified: true)
            }
            return outData
        }
        let containerToken = mxTLContainerToken(newResult)
        if mxTraceRelevantContainer(containerToken) {
            mxTraceHook(stage: "tl_parse", source: source, path: "parsed", container: containerToken,
                        didParse: true, modified: false)
        }
        return nil
    }

    /// users.getFullUser, users.getUsers, contacts.resolveUsername — the three
    /// replies that carry a name for a peer you just opened.
    private static let peerLookupFunctions: Set<Int32> = [-1240508136, 227648840, 1918565308]

    private enum PeerHarvestResult {
        case notParsed
        case parsedObject
        case handledWithoutStrip
    }

    /// Parses a reply purely to file the names in it.
    ///
    /// stripAntiSelfDestruct refuses to parse at all unless a rewriting feature
    /// is on, which is the right default — it runs on every response. These
    /// three replies are rare enough to always be worth reading, and without
    /// them a Ghost Exception added while every rewrite feature is off would
    /// still be filed nameless.
    ///
    /// Returns how the top-level TL object was handled so `handleResponse`
    /// never double-counts or double-classifies it in `stripAntiSelfDestruct`.
    private static func harvestPeerNames(_ data: NSData) -> PeerHarvestResult {
        let reader = BufferReader(Buffer(data: data as Data))
        guard let signature = reader.readInt32() else {
            if data.length > 0 {
                recordTLIssue(ctor: 0, typeName: nil, reason: "truncated_data", source: "peer_lookup", outcome: tlOutcomeMalformed, level: logWarn)
                return .handledWithoutStrip
            }
            return .notParsed
        }

        let sigU32 = UInt32(bitPattern: signature)

        // users.getUsers answers with a bare Vector<User>, which Api.parse has
        // no entry for — it only knows named constructors. Read the vector
        // directly instead of losing every name that arrives this way, and skip
        // stripAntiSelfDestruct so 0x1CB5C415 (vector) is not misreported.
        if signature == 481674261 {
            guard let users = Api.parseVector(reader, elementSignature: 0,
                                              elementType: Api.User.self) else {
                recordTLIssue(ctor: sigU32, typeName: nil, reason: "parse_failed", source: "peer_lookup", outcome: tlOutcomeParseError, level: logWarn)
                return .handledWithoutStrip
            }
            if MxDebugLogIsEnabled() {
                callTLStat(outcome: tlOutcomeParsedOK, ctor: sigU32, typeName: nil, reason: "ok", source: "peer_lookup")
            }
            noteUsersAnywhere(users)
            return .handledWithoutStrip
        }

        if knownTransportConstructors[sigU32] != nil || knownUnsupportedApiConstructors[sigU32] != nil {
            classifyAndRecordUnparsed(signature, source: "peer_lookup")
            return .handledWithoutStrip
        }

        if !Api.knowsSignature(signature) {
            classifyAndRecordUnparsed(signature, source: "peer_lookup")
            return .handledWithoutStrip
        }
        guard let result = Api.parse(reader, signature: signature) else {
            recordTLIssue(ctor: sigU32, typeName: nil, reason: "parse_failed", source: "peer_lookup", outcome: tlOutcomeParseError, level: logWarn)
            return .handledWithoutStrip
        }
        if MxDebugLogIsEnabled() {
            callTLStat(outcome: tlOutcomeParsedOK, ctor: sigU32, typeName: nil, reason: "ok", source: "peer_lookup")
        }
        noteUsersAnywhere(result)
        return .parsedObject
    }

    /// One-shot so the log opens with the layer already in force, rather than
    /// leaving it to be inferred from what did or did not get patched.
    private static var reportedLayer = false

    @objc static func handleResponse(_ data: NSData, functionID: NSNumber) -> NSData? {
        return handleResponseInternal(data, functionID: functionID, parsedFlag: nil)
    }

    @objc static func handleResponse(_ data: NSData, functionID: NSNumber, didParse: UnsafeMutablePointer<ObjCBool>?) -> NSData? {
        return handleResponse(data, functionID: functionID, didParse: didParse, networkContext: nil)
    }

    @objc static func handleResponse(_ data: NSData,
                                     functionID: NSNumber,
                                     didParse: UnsafeMutablePointer<ObjCBool>?,
                                     networkContext: Any?) -> NSData? {
        var parsed = false
        let result = handleResponseInternal(data, functionID: functionID, parsedFlag: &parsed, networkContext: networkContext)
        didParse?.pointee = ObjCBool(parsed)
        return result
    }

    private static func handleResponseInternal(_ data: NSData,
                                               functionID: NSNumber,
                                               parsedFlag: UnsafeMutablePointer<Bool>?,
                                               networkContext: Any? = nil) -> NSData? {
        let gate = pushResponseAccountGate(networkContext,
            normalCloudReceiptSource: MxContentReceiptPolicy.permitsNormalCloudFacts(functionID: functionID.int32Value))
        defer { popResponseAccountGate(gate) }
        if diagEnabled, !reportedLayer {
            reportedLayer = true
            MxApiCompat.diagReportCurrentLayer()
        }
        var recordTopLevelTLStats = true
        if peerLookupFunctions.contains(functionID.int32Value) {
            switch harvestPeerNames(data) {
            case .handledWithoutStrip:
                return nil
            case .parsedObject:
                // Already parsed & accounted for once in harvestPeerNames; allow
                // stripAntiSelfDestruct to rewrite if needed without re-counting.
                parsedFlag?.pointee = true
                recordTopLevelTLStats = false
            case .notParsed:
                break
            }
        }
        // Returns patched data only if something was actually modified.
        // Returning nil means "no change" — caller uses original data as-is.
        return stripAntiSelfDestruct(data, source: "api_response", depth: 0, recordTLStats: recordTopLevelTLStats, parsedFlag: parsedFlag)
    }
    // MARK: - Forward Cloning (Universal Forwarding)

    private struct ForwardRequest {
        let fromPeer: Api.InputPeer
        let ids: [Int32]
        let toPeer: Api.InputPeer
    }

    private static func parseForwardRequest(_ data: NSData) -> ForwardRequest? {
        let buffer = Buffer(data: data as Data)
        let reader = BufferReader(buffer)
        guard let signature = reader.readInt32() else { 
            NSLog("[Mx] parseForwardRequest: Failed to read signature")
            return nil 
        }
        
        if signature != 326126204 {
            // NSLog("[Mx] parseForwardRequest: Unexpected signature %d", signature)
            return nil
        }
        
        NSLog("[Mx] parseForwardRequest: Detected forwardMessages")
        
        let _ = reader.readInt32() ?? 0
        
        // fromPeer (boxed)
        guard let fromSig = reader.readInt32(),
              let fromPeer = Api.parse(reader, signature: fromSig) as? Api.InputPeer else { return nil }
              
        // id: [Int32] (Vector)
        guard let vecSig1 = reader.readInt32(), vecSig1 == 481674261,
              let countIds = reader.readInt32() else { return nil }
        var ids: [Int32] = []
        for _ in 0..<countIds {
            if let val = reader.readInt32() { ids.append(val) }
        }
        
        // randomId: [Int64] (Vector)
        guard let vecSig2 = reader.readInt32(), vecSig2 == 481674261,
              let countRand = reader.readInt32() else { return nil }
        for _ in 0..<countRand { reader.skip(8) }
        
        // toPeer (boxed)
        guard let toSig = reader.readInt32(),
              let toPeer = Api.parse(reader, signature: toSig) as? Api.InputPeer else { return nil }
        
        switch toPeer {
        case let .inputPeerUser(data): NSLog("[Mx]   Target User: id=%lld, hash=%lld", data.userId, data.accessHash)
        case let .inputPeerChannel(data): NSLog("[Mx]   Target Channel: id=%lld, hash=%lld", data.channelId, data.accessHash)
        default: break
        }
              
        return ForwardRequest(fromPeer: fromPeer, ids: ids, toPeer: toPeer)
    }

    @objc(handleForwardRequest:)
    static func handleForwardRequest(_ data: NSData) -> Bool {
        NSLog("[Mx] handleForwardRequest called")
        guard let request = parseForwardRequest(data) else { 
            NSLog("[Mx] handleForwardRequest: Failed to parse forward request")
            return false 
        }
        
        let fromId: Int64
        switch request.fromPeer {
        case let .inputPeerChannel(data): fromId = data.channelId
        case let .inputPeerChat(data): fromId = data.chatId
        case let .inputPeerUser(data): fromId = data.userId
        default: fromId = 0
        }
        
        NSLog("[Mx] handleForwardRequest: fromId = \(fromId)")
        // For now, if the setting is ON, we hijack ALL forwards from channels or chats to be safe.
        return fromId != 0
    }

    @objc(createGetMessagesRequest:)
    static func createGetMessagesRequest(fromForward data: NSData) -> NSData? {
        guard let request = parseForwardRequest(data) else { return nil }
        
        let msgIds = request.ids.map { Api.InputMessage.inputMessageID(Api.InputMessage.Cons_inputMessageID(id: $0)) }
        
        switch request.fromPeer {
        case let .inputPeerChannel(data):
            let getMsgs = Api.functions.channels.getMessages(channel: .inputChannel(Api.InputChannel.Cons_inputChannel(channelId: data.channelId, accessHash: data.accessHash)), id: msgIds)
            return getMsgs.1.makeData() as NSData
        default:
            let getMsgs = Api.functions.messages.getMessages(id: msgIds)
            return getMsgs.1.makeData() as NSData
        }
    }

    @objc(createSendMediaRequests:originalForwardData:)
    static func createSendMediaRequests(_ response: Any, originalForwardData: NSData) -> [NSData] {
        guard let messagesResponse = response as? Api.messages.Messages else { 
            NSLog("[Mx] Failed to cast response to Api.messages.Messages")
            return [] 
        }
        
        guard let originalRequest = parseForwardRequest(originalForwardData) else { return [] }
        
        var messages: [Api.Message] = []
        switch messagesResponse {
        case let .messages(data): messages = data.messages
        case let .messagesSlice(data): messages = data.messages
        case let .channelMessages(data): messages = data.messages
        default: break
        }
        
        NSLog("[Mx] Cloning %d messages", messages.count)
        
        return messages.compactMap { msg -> NSData? in
            guard case let .message(data) = msg else { return nil }
            
            var inputMedia: Api.InputMedia?
            if let media = data.media {
                switch media {
                case let .messageMediaPhoto(m):
                    if let photo = m.photo, case let .photo(p) = photo {
                        NSLog("[Mx]   Detected Photo: id=%lld, accessHash=%lld, refLen=%d", p.id, p.accessHash, p.fileReference.size)
                        inputMedia = .inputMediaPhoto(Api.InputMedia.Cons_inputMediaPhoto(flags: 0, id: .inputPhoto(Api.InputPhoto.Cons_inputPhoto(id: p.id, accessHash: p.accessHash, fileReference: p.fileReference)), ttlSeconds: nil, video: nil))
                    } else {
                        NSLog("[Mx]   Photo media but photo is empty")
                    }
                case let .messageMediaDocument(m):
                    if let document = m.document, case let .document(d) = document {
                        NSLog("[Mx]   Detected Document: id=%lld, accessHash=%lld, refLen=%d", d.id, d.accessHash, d.fileReference.size)
                        inputMedia = .inputMediaDocument(Api.InputMedia.Cons_inputMediaDocument(flags: 0, id: .inputDocument(Api.InputDocument.Cons_inputDocument(id: d.id, accessHash: d.accessHash, fileReference: d.fileReference)), videoCover: nil, videoTimestamp: nil, ttlSeconds: nil, query: nil))
                    } else {
                        NSLog("[Mx]   Document media but document is empty")
                    }
                case let .messageMediaGeo(m):
                    if case let .geoPoint(gp) = m.geo {
                        inputMedia = .inputMediaGeoPoint(Api.InputMedia.Cons_inputMediaGeoPoint(geoPoint: .inputGeoPoint(Api.InputGeoPoint.Cons_inputGeoPoint(flags: 0, lat: gp.lat, long: gp.long, accuracyRadius: nil))))
                    }
                case let .messageMediaContact(m):
                    inputMedia = .inputMediaContact(Api.InputMedia.Cons_inputMediaContact(phoneNumber: m.phoneNumber, firstName: m.firstName, lastName: m.lastName, vcard: m.vcard))
                case let .messageMediaVenue(m):
                    if case let .geoPoint(gp) = m.geo {
                        inputMedia = .inputMediaVenue(Api.InputMedia.Cons_inputMediaVenue(geoPoint: .inputGeoPoint(Api.InputGeoPoint.Cons_inputGeoPoint(flags: 0, lat: gp.lat, long: gp.long, accuracyRadius: nil)), title: m.title, address: m.address, provider: m.provider, venueId: m.venueId, venueType: m.venueType))
                    }
                case .messageMediaWebPage(_):
                    NSLog("[Mx]   Detected WebPage, sending as text fallback")
                    inputMedia = nil
                default:
                    NSLog("[Mx]   Unsupported media type: \(String(describing: media))")
                    inputMedia = nil
                }
            } else {
                NSLog("[Mx]   No media in message")
            }
            
            var flags: Int32 = 0x80
            if data.entities != nil && !data.entities!.isEmpty {
                flags |= (1 << 3)
            }
            
            let randomId = Int64.random(in: 1...Int64.max)
            
            if let im = inputMedia {
                // MATCHING NATIVE LOG: ID -> flags -> peer -> random_id -> media
                let buffer = Buffer()
                buffer.appendInt32(53536639) // 0x0330E77F (7F E7 30 03)
                buffer.appendInt32(flags)     // 0x80
                
                // 1. Peer
                originalRequest.toPeer.serialize(buffer, true)
                
                // 2. Random ID (8 bytes) - Native log shows it BEFORE media
                buffer.appendInt64(randomId)
                
                // 3. Media
                im.serialize(buffer, true)
                
                NSLog("[Mx]   Created NATIVE-ALIGNED sendMedia payload (len: %d)", buffer.size)
                return buffer.makeData() as NSData
            } else {
                // Send as text only if no media or media not supported
                let sendMessage = Api.functions.messages.sendMessage(
                    flags: flags, 
                    peer: originalRequest.toPeer, 
                    replyTo: nil, 
                    message: data.message, 
                    randomId: randomId, 
                    replyMarkup: nil, 
                    entities: data.entities, 
                    scheduleDate: nil, 
                    scheduleRepeatPeriod: nil, 
                    sendAs: nil, 
                    quickReplyShortcut: nil, 
                    effect: nil, 
                    allowPaidStars: nil,
                    suggestedPost: nil,
                    richMessage: nil
                )
                NSLog("[Mx]   Created sendMessage payload (len: %d)", sendMessage.1.size)
                return sendMessage.1.makeData() as NSData
            }
        }
    }

    @objc(parseMessagesResponse:)
    static func parseMessagesResponse(_ data: NSData) -> Any? {
        var workingData = data as Data
        if workingData.count >= 4 {
            let signature = workingData.withUnsafeBytes { $0.load(as: UInt32.self) }
            if signature == 0x3072CFA1 { // gzip_packed
                NSLog("[Mx] parseMessagesResponse: Detected GZIP, decompressing...")
                if let decompressed = decompressGzip(workingData.withUnsafeBytes { $0.baseAddress?.advanced(by: 4) }, workingData.count - 4) {
                    workingData = decompressed as Data
                    NSLog("[Mx] parseMessagesResponse: GZIP decompressed success (new len: \(workingData.count))")
                } else {
                    NSLog("[Mx] parseMessagesResponse: GZIP decompression FAILED")
                }
            }
        }

        let buffer = Buffer(data: workingData)
        let reader = BufferReader(buffer)
        guard let signature = reader.readInt32() else { 
            NSLog("[Mx] parseMessagesResponse: Failed to read signature")
            return nil 
        }
        return Api.parse(reader, signature: signature)
    }

    @objc static func fakeUpdatesResponse() -> NSData {
        let outBuf = Buffer()
        let updates = Api.Updates.updates(Api.Updates.Cons_updates(updates: [], users: [], chats: [], date: Int32(Date().timeIntervalSince1970), seq: 0))
        Api.serializeObject(updates, buffer: outBuf, boxed: true)
        return outBuf.makeData() as NSData
    }

    static func serializeBoxed(_ obj: Any) -> NSData {
        let outBuf = Buffer()
        Api.serializeObject(obj, buffer: outBuf, boxed: true)
        return outBuf.makeData() as NSData
    }

    // MARK: - Video to Voice, wire side
    //
    // Telegram's `.file` path attaches nothing but a filename, so the extracted
    // audio arrives as a document. Turning it into a voice message means giving
    // the document a documentAttributeAudio with the voice flag, a duration and
    // a waveform, and the only place left to do that is the outgoing request.
    //
    // Everything here is keyed off the file name the extractor invented, so a
    // request that was not produced by Video to Voice is never touched.

    private struct VoiceUpload {
        let duration: Int32
        let waveform: Data?
    }

    private static let voiceQueue = DispatchQueue(label: "com.mx.voiceUploads",
                                                  attributes: .concurrent)
    private static var _voiceUploads = [String: VoiceUpload]()
    private static var _voiceOrder = [String]()

    @objc static func registerVoiceUpload(withFileName fileName: String,
                                          duration: Int,
                                          waveform: NSData?) {
        guard !fileName.isEmpty else { return }
        let entry = VoiceUpload(duration: Int32(max(1, duration)),
                                waveform: waveform as Data?)
        voiceQueue.async(flags: .barrier) {
            if _voiceUploads[fileName] == nil { _voiceOrder.append(fileName) }
            _voiceUploads[fileName] = entry
            // A send can be retried long after it was queued, so entries are
            // kept for a while rather than consumed on first use.
            while _voiceOrder.count > 32 {
                _voiceUploads.removeValue(forKey: _voiceOrder.removeFirst())
            }
        }
    }

    private static func voiceUpload(forFileName name: String) -> VoiceUpload? {
        var result: VoiceUpload?
        voiceQueue.sync { result = _voiceUploads[name] }
        return result
    }

    /// Packs 0…31 amplitudes into the five-bits-per-sample bitstream Telegram
    /// expects. Mirrors AudioWaveform.makeBitstream in the app.
    private static func packWaveform(_ bars: Data) -> Data {
        let count = bars.count
        guard count > 0 else { return Data() }
        let byteLength = (count * 5 + 7) / 8
        // Four bytes of slack: each sample is written with an unaligned 32-bit
        // OR, which can reach past the last byte on the final sample.
        var out = Data(count: byteLength + 4)
        out.withUnsafeMutableBytes { rawOut in
            guard let base = rawOut.baseAddress else { return }
            for i in 0 ..< count {
                let value = UInt32(bars[bars.startIndex + i] & 0x1f)
                let bitOffset = i * 5
                let pointer = base.advanced(by: bitOffset / 8)
                var current: UInt32 = 0
                memcpy(&current, pointer, 4)
                current |= value << UInt32(bitOffset % 8)
                memcpy(pointer, &current, 4)
            }
        }
        return out.prefix(byteLength)
    }

    /// documentAttributeAudio with voice set, plus the waveform when we have one.
    private static func voiceAttribute(_ upload: VoiceUpload) -> Api.DocumentAttribute {
        var flags: Int32 = 1 << 10          // voice
        var waveform: Buffer?
        if let bars = upload.waveform, !bars.isEmpty {
            flags |= 1 << 2                 // waveform present
            waveform = Buffer(data: packWaveform(bars))
        }
        return Api.DocumentAttribute.documentAttributeAudio(
            Api.DocumentAttribute.Cons_documentAttributeAudio(
                flags: flags, duration: upload.duration,
                title: nil, performer: nil, waveform: waveform))
    }

    /// Swaps the attributes of an upload that should go out as a voice message.
    /// Returns nil for anything else, which means "leave it alone".
    private static func voiceMedia(from media: Api.InputMedia) -> Api.InputMedia? {
        guard case let .inputMediaUploadedDocument(data) = media else { return nil }

        var fileName: String?
        var existingAudio: Api.DocumentAttribute.Cons_documentAttributeAudio?
        for attribute in data.attributes {
            switch attribute {
            case let .documentAttributeFilename(nameData):
                fileName = nameData.fileName
            case let .documentAttributeAudio(audioData):
                existingAudio = audioData
            default:
                break
            }
        }

        var newAttributes: [Api.DocumentAttribute]?

        if let name = fileName, let upload = voiceUpload(forFileName: name) {
            // Video to Voice: we extracted this file ourselves, so we know both
            // how long it runs and what it looks like.
            mxLog(logInfo, catMedia, "VideoToVoice upload rewritten", count: Int64(upload.duration))
            newAttributes = [voiceAttribute(upload)]
        } else if UserDefaults.standard.bool(forKey: "MxSendAsVoice"),
                  let audio = existingAudio,
                  (Int(audio.flags) & (1 << 10)) == 0 {
            // Send as Voice: an audio file Telegram already described, with a
            // duration read from the file itself. Only the voice bit is added —
            // inventing a waveform for a file we never decoded would draw a
            // shape that has nothing to do with the sound.
            mxLog(logInfo, catMedia, "SendAsVoice upload rewritten", count: Int64(audio.duration))
            newAttributes = data.attributes.map { attribute in
                guard case let .documentAttributeAudio(audioData) = attribute else { return attribute }
                return Api.DocumentAttribute.documentAttributeAudio(
                    Api.DocumentAttribute.Cons_documentAttributeAudio(
                        flags: audioData.flags | (1 << 10),
                        duration: audioData.duration,
                        title: audioData.title,
                        performer: audioData.performer,
                        waveform: audioData.waveform))
            }
        }

        guard let attributes = newAttributes else { return nil }

        return Api.InputMedia.inputMediaUploadedDocument(
            Api.InputMedia.Cons_inputMediaUploadedDocument(
                flags: data.flags,
                file: data.file,
                thumb: data.thumb,
                mimeType: data.mimeType,
                attributes: attributes,
                stickers: data.stickers,
                videoCover: data.videoCover,
                videoTimestamp: data.videoTimestamp,
                ttlSeconds: data.ttlSeconds))
    }

    /// Reads one boxed object and throws the value away — used to step over the
    /// fields that sit before the media without having to know their shape.
    private static func skipBoxed(_ reader: BufferReader) -> Bool {
        guard let signature = reader.readInt32() else { return false }
        return Api.parse(reader, signature: signature) != nil
    }

    /// The album case: every item in the vector is offered to voiceMedia, and
    /// the whole vector is re-emitted only if at least one of them was ours.
    private static func rewriteMultiMedia(_ payload: Data, reader: BufferReader) -> NSData? {
        let vectorStart = Int(reader.offset)
        guard reader.readInt32() == 481674261 else { return nil }   // Vector
        guard let items = Api.parseVector(reader, elementSignature: 0,
                                          elementType: Api.InputSingleMedia.self) else { return nil }
        let vectorEnd = Int(reader.offset)

        var changed = false
        let rewritten: [Api.InputSingleMedia] = items.map { item in
            guard case let .inputSingleMedia(data) = item,
                  let media = voiceMedia(from: data.media) else { return item }
            changed = true
            return Api.InputSingleMedia.inputSingleMedia(
                Api.InputSingleMedia.Cons_inputSingleMedia(
                    flags: data.flags, media: media, randomId: data.randomId,
                    message: data.message, entities: data.entities))
        }
        guard changed else { return nil }

        let vectorBuffer = Buffer()
        vectorBuffer.appendInt32(481674261)
        vectorBuffer.appendInt32(Int32(rewritten.count))
        for item in rewritten { item.serialize(vectorBuffer, true) }

        var out = Data()
        out.append(payload.subdata(in: 0 ..< vectorStart))
        out.append(vectorBuffer.makeData())
        out.append(payload.subdata(in: vectorEnd ..< payload.count))
        return out as NSData
    }

    /// Rewrites the media inside an outgoing send request.
    ///
    /// Only the fields ahead of the media are decoded; everything after it is
    /// copied through byte for byte. That keeps the rewrite honest about what it
    /// understands — a constructor that changed shape after the media field
    /// cannot be corrupted by it.
    @objc static func rewriteVoiceUpload(_ data: NSData) -> NSData? {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "MxVideoToVoice") ||
              defaults.bool(forKey: "MxSendAsVoice") else { return nil }

        let payload = data as Data
        let reader = BufferReader(Buffer(data: payload))
        guard let functionId = reader.readInt32() else { return nil }

        switch functionId {
        case 53536639:   // messages.sendMedia
            guard let flags = reader.readInt32() else { return nil }
            guard skipBoxed(reader) else { return nil }                  // peer
            if (Int(flags) & (1 << 0)) != 0 {
                guard skipBoxed(reader) else { return nil }              // reply_to
            }
        case 345405816:  // messages.uploadMedia
            guard let flags = reader.readInt32() else { return nil }
            if (Int(flags) & (1 << 0)) != 0 {
                guard parseString(reader) != nil else { return nil }     // business_connection_id
            }
            guard skipBoxed(reader) else { return nil }                  // peer
        case 469278068:  // messages.sendMultiMedia — several clips picked at once
            guard let flags = reader.readInt32() else { return nil }
            guard skipBoxed(reader) else { return nil }                  // peer
            if (Int(flags) & (1 << 0)) != 0 {
                guard skipBoxed(reader) else { return nil }              // reply_to
            }
            return rewriteMultiMedia(payload, reader: reader)
        default:
            return nil
        }

        let mediaStart = Int(reader.offset)
        guard let signature = reader.readInt32(), signature == 58495792 else { return nil }
        guard let media = Api.parse(reader, signature: signature) as? Api.InputMedia else { return nil }
        let mediaEnd = Int(reader.offset)
        guard let rewritten = voiceMedia(from: media) else { return nil }

        let mediaBuffer = Buffer()
        rewritten.serialize(mediaBuffer, true)

        var out = Data()
        out.append(payload.subdata(in: 0 ..< mediaStart))
        out.append(mediaBuffer.makeData())
        out.append(payload.subdata(in: mediaEnd ..< payload.count))
        return out as NSData
    }
}
