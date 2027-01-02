import Foundation

// Epochs are independent of the foreground account: background responses carry
// their explicit owner. TLParser binds tickets/invalidates under deletedQueue; this
// short lock also permits validation on mxIOQueue without a reverse queue hop.
final class MxSavedMediaLifecycle {
    fileprivate struct PeerScope: Hashable { let account: Int64; let peer: Int64 }
    fileprivate struct MessageScope: Hashable { let account: Int64; let peer: Int64; let id: Int32 }

    // Registered before owner/peer resolution. A clear records its exact scope
    // here, so a late binder cannot obtain a fresh post-clear Generation.
    final class Operation: NSObject {
        fileprivate let startedAt: TimeInterval
        fileprivate var current = true
        fileprivate var accounts = Set<Int64>()
        fileprivate var peers = Set<PeerScope>()
        fileprivate var messages = Set<MessageScope>()
        fileprivate init(startedAt: TimeInterval) { self.startedAt = startedAt; super.init() }
    }
    private final class WeakOperation {
        weak var value: Operation?
        init(_ value: Operation) { self.value = value }
    }
    // Tickets own their generations. The indexes are weak, so invalidating a
    // discarded journal row needs no permanent per-message epoch tombstone.
    // All reads/writes of current and the weak indexes hold lock.
    fileprivate final class Generation { var current = true }
    private final class WeakGeneration {
        weak var value: Generation?
        init(_ value: Generation) { self.value = value }
    }

    struct Ticket {
        let account: Int64
        let peer: Int64
        let id: Int32
        fileprivate let globalEpoch: Generation
        fileprivate let accountEpoch: Generation
        fileprivate let peerEpoch: Generation
        fileprivate let messageEpoch: Generation
        fileprivate let operation = UUID().uuidString
    }

    private let lock = NSLock()
    private var globalEpoch = Generation()
    private var accounts: [Int64: WeakGeneration] = [:]
    private var peers: [String: WeakGeneration] = [:]
    private var messages: [String: WeakGeneration] = [:]
    private var capturesSincePrune = 0
    private var operations: [WeakOperation] = []
    private let operationLifetime: TimeInterval
    private let uptime: () -> TimeInterval

    init(operationLifetime: TimeInterval = 120,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.operationLifetime = operationLifetime
        self.uptime = uptime
    }

    private func liveOperationsLocked() -> [Operation] {
        let now = uptime()
        let live = operations.compactMap { $0.value }.filter { operation in
            if now - operation.startedAt >= operationLifetime {
                operation.current = false
                operation.accounts.removeAll()
                operation.peers.removeAll()
                operation.messages.removeAll()
            }
            return operation.current
        }
        operations = live.map(WeakOperation.init)
        return live
    }

    func beginOperation(enabled: Bool) -> Operation? {
        guard enabled else { return nil }
        lock.lock()
        defer { lock.unlock() }
        _ = liveOperationsLocked()
        let operation = Operation(startedAt: uptime())
        operations.append(WeakOperation(operation))
        return operation
    }

    private static func generation<Key: Hashable>(_ key: Key, in index: inout [Key: WeakGeneration]) -> Generation {
        if let value = index[key]?.value { return value }
        let value = Generation()
        index[key] = WeakGeneration(value)
        return value
    }

    private func peerKey(_ account: Int64, _ peer: Int64) -> String { "\(account):\(peer):" }
    private func messageKey(_ account: Int64, _ peer: Int64, _ id: Int32) -> String { "\(account):\(peer):\(id)" }

    func capture(account: Int64, peer: Int64, id: Int32, enabled: Bool) -> Ticket? {
        // Convenience for a genuinely new, already resolved synchronous event.
        // TLParser always uses its entry-time Operation overload below.
        return capture(account: account, peer: peer, id: id, enabled: enabled,
                       operation: beginOperation(enabled: enabled))
    }

    func capture(account: Int64, peer: Int64, id: Int32, enabled: Bool, operation: Operation?) -> Ticket? {
        guard enabled, account > 0, peer != 0, id != 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let operation = operation, operation.current,
              uptime() - operation.startedAt < operationLifetime,
              !operation.accounts.contains(account),
              !operation.peers.contains(PeerScope(account: account, peer: peer)),
              !operation.messages.contains(MessageScope(account: account, peer: peer, id: id)) else { return nil }
        capturesSincePrune += 1
        if capturesSincePrune == 256 {
            accounts = accounts.filter { $0.value.value != nil }
            peers = peers.filter { $0.value.value != nil }
            messages = messages.filter { $0.value.value != nil }
            capturesSincePrune = 0
        }
        return Ticket(account: account, peer: peer, id: id, globalEpoch: globalEpoch,
                      accountEpoch: Self.generation(account, in: &accounts),
                      peerEpoch: Self.generation(peerKey(account, peer), in: &peers),
                      messageEpoch: Self.generation(messageKey(account, peer, id), in: &messages))
    }

    func isCurrent(_ ticket: Ticket?, enabled: Bool) -> Bool {
        guard enabled, let ticket = ticket else { return false }
        lock.lock()
        defer { lock.unlock() }
        return ticket.globalEpoch.current && ticket.accountEpoch.current &&
            ticket.peerEpoch.current && ticket.messageEpoch.current
    }

    func invalidateAll() {
        lock.lock()
        defer { lock.unlock() }
        for operation in liveOperationsLocked() {
            operation.current = false
            operation.accounts.removeAll()
            operation.peers.removeAll()
            operation.messages.removeAll()
        }
        operations.removeAll()
        globalEpoch.current = false
        globalEpoch = Generation()
        accounts.removeAll()
        peers.removeAll()
        messages.removeAll()
    }

    func invalidate(account: Int64, peer: Int64? = nil, id: Int32? = nil) {
        guard account > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        for operation in liveOperationsLocked() {
            if let peer = peer, let id = id {
                if !operation.accounts.contains(account) && !operation.peers.contains(PeerScope(account: account, peer: peer)) {
                    operation.messages.insert(MessageScope(account: account, peer: peer, id: id))
                }
            } else if let peer = peer {
                if !operation.accounts.contains(account) {
                    operation.peers.insert(PeerScope(account: account, peer: peer))
                    operation.messages = operation.messages.filter { $0.account != account || $0.peer != peer }
                }
            } else {
                operation.accounts.insert(account)
                operation.peers = operation.peers.filter { $0.account != account }
                operation.messages = operation.messages.filter { $0.account != account }
            }
        }
        if let peer = peer, let id = id {
            let key = messageKey(account, peer, id)
            messages.removeValue(forKey: key)?.value?.current = false
        } else if let peer = peer {
            let key = peerKey(account, peer)
            peers.removeValue(forKey: key)?.value?.current = false
            messages = messages.filter { !$0.key.hasPrefix(key) }
        } else {
            accounts.removeValue(forKey: account)?.value?.current = false
            let prefix = "\(account):"
            peers = peers.filter { !$0.key.hasPrefix(prefix) }
            messages = messages.filter { !$0.key.hasPrefix(prefix) }
        }
    }

    // The caller must be outside deletedQueue. Cleanup uses this same serial
    // queue; it is enqueued before any post-clear ticket can be captured.
    func copy(source: URL, directory: URL, baseName: String, ext: String, ticket: Ticket,
              queue: DispatchQueue, enabled: () -> Bool) -> URL? {
        return queue.sync {
            guard isCurrent(ticket, enabled: enabled()) else { return nil }
            let fm = FileManager.default
            let destination = directory.appendingPathComponent("\(baseName)_\(ticket.operation).\(ext)")
            let temporary = directory.appendingPathComponent(destination.lastPathComponent + ".partial")
            defer { try? fm.removeItem(at: temporary) }
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                try fm.copyItem(at: source, to: temporary)
                guard isCurrent(ticket, enabled: enabled()) else { return nil }
                try fm.moveItem(at: temporary, to: destination)
                guard isCurrent(ticket, enabled: enabled()) else {
                    try? fm.removeItem(at: destination)
                    return nil
                }
                return destination
            } catch {
                return nil
            }
        }
    }
}
