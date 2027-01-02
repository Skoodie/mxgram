import Foundation

/// Facts observed before response rewriting, never message text or persisted data.
/// A missing/evicted fact is deliberately not permission to expose a played receipt.
final class MxContentReceiptPolicy {
    enum MessageNamespace { case normalCloud, excluded, unknown }

    // Layer 236 normal-cloud history/search/difference methods. An untyped
    // Messages response, or a newly introduced RPC, cannot grant permission.
    static func permitsNormalCloudFacts(functionID: Int32) -> Bool {
        switch UInt32(bitPattern: functionID) {
        case 0x63c66506, 0xad8c9a23, 0x4423e6c5, 0x29ee847a, 0x6126a43c,
             0xa0f4cb4f, 0xe470bcfd, 0xf107e790, 0xbd7f90ac, 0x22ddd30c,
             0x446972fd, 0x19c2f763, 0x03173d78:
            return true
        default:
            return false
        }
    }

    static func messageNamespace(normalCloudSource: Bool, flags2: Int32,
                                 quickReplyShortcutId: Int32?) -> MessageNamespace {
        if flags2 & (1 << 4) != 0 || quickReplyShortcutId != nil { return .excluded }
        return normalCloudSource ? .normalCloud : .unknown
    }

    struct Key: Hashable {
        let account: Int64
        let peer: Int64
        let id: Int32
    }
    private struct CloudKey: Hashable {
        let account: Int64
        let id: Int32
    }
    private let lock = NSLock()
    private var facts: [Key: UInt8] = [:]
    // Only private/basic-group ids share a sequence. Channels never enter this index.
    private var cloudKeys: [CloudKey: Set<Key>] = [:]
    private var order: [Key] = []
    private let capacity: Int

    init(capacity: Int = 8192) { self.capacity = max(1, capacity) }

    func remember(account: Int64, peer: Int64, id: Int32, voice: Bool, timed: Bool, unknown: Bool = false,
                  namespace: MessageNamespace = .unknown) {
        // Excluded/unknown namespaces must not mutate any normal-cloud fact,
        // including an existing fact with an identical account/peer/id tuple.
        guard case .normalCloud = namespace else { return }
        guard account > 0, peer != 0, id > 0 else { return }
        let key = Key(account: account, peer: peer, id: id)
        let bits: UInt8 = (voice ? 1 : 0) | (timed ? 2 : 0) | (unknown ? 8 : 0)
        lock.lock()
        defer { lock.unlock() }
        if let old = facts[key] {
            // An older response/compact update must not downgrade protected facts.
            facts[key] = old | bits
            return
        }
        var stored = bits
        if peer >= -1_000_000_000_000,
           let candidates = cloudKeys[CloudKey(account: account, id: id)], !candidates.isEmpty {
            // Detect ambiguity BEFORE eviction can remove the only sibling.
            // Its evidence must survive on the new candidate even at capacity 1.
            stored |= 4
            for candidate in candidates { facts[candidate, default: 0] |= 4 }
        }
        if order.count >= capacity {
            let count = max(1, capacity / 8)
            for old in order.prefix(count) {
                facts.removeValue(forKey: old)
                if old.peer >= -1_000_000_000_000 {
                    let cloud = CloudKey(account: old.account, id: old.id)
                    cloudKeys[cloud]?.remove(old)
                    if cloudKeys[cloud]?.isEmpty == true { cloudKeys.removeValue(forKey: cloud) }
                }
            }
            order.removeFirst(count)
        }
        facts[key] = stored
        order.append(key)
        if peer >= -1_000_000_000_000 {
            cloudKeys[CloudKey(account: account, id: id), default: []].insert(key)
        }
    }

    func clear(account: Int64) {
        lock.lock()
        defer { lock.unlock() }
        facts = facts.filter { $0.key.account != account }
        cloudKeys = cloudKeys.filter { $0.key.account != account }
        order.removeAll { $0.account == account }
    }

    /// nil means all ids must be withheld (or the payload/context is unknown).
    /// Mixed batches preserve the original InputChannel bytes and response schema.
    func filteredPayload(_ data: Data, account: Int64, keepVoice: Bool, antiTimed: Bool) -> Data? {
        guard keepVoice || antiTimed else { return data }
        guard account > 0, data.count <= 400_512 else { return nil }
        var reader = Reader(data)
        guard let constructor = reader.int32() else { return nil }
        let channelPeer: Int64?
        switch constructor {
        case 916930423: // messages.readMessageContents
            channelPeer = nil
        case -357180360: // channels.readMessageContents
            guard let channel = reader.inputChannel(), channel > 0,
                  channel < Int64.max - 1_000_000_000_000 else { return nil }
            channelPeer = -1_000_000_000_000 - channel
        default:
            return nil
        }
        let vectorOffset = reader.offset
        guard reader.int32() == 481674261, let rawCount = reader.int32(),
              rawCount > 0, rawCount <= 100_000,
              Int(rawCount) == (reader.bytes.count - reader.offset) / 4,
              (reader.bytes.count - reader.offset) % 4 == 0 else { return nil }
        var ids: [Int32] = []
        for _ in 0..<rawCount {
            guard let id = reader.int32(), id > 0 else { return nil }
            ids.append(id)
        }
        lock.lock()
        let allowed = ids.filter { id in
            let key: Key
            if let peer = channelPeer {
                key = Key(account: account, peer: peer, id: id)
            } else {
                let keys = cloudKeys[CloudKey(account: account, id: id)]
                guard keys?.count == 1, let only = keys?.first else { return false }
                key = only
            }
            guard let bits = facts[key] else { return false }
            if bits & 8 != 0 { return false } // Unsupported full media stays unknown.
            if channelPeer == nil && bits & 4 != 0 { return false }
            return !(keepVoice && bits & 1 != 0) && !(antiTimed && bits & 2 != 0)
        }
        lock.unlock()
        guard !allowed.isEmpty else { return nil }
        if allowed.count == ids.count { return data }
        var rewritten = Data(reader.bytes.prefix(vectorOffset))
        Self.append(481674261, to: &rewritten)
        Self.append(Int32(allowed.count), to: &rewritten)
        allowed.forEach { Self.append($0, to: &rewritten) }
        return rewritten
    }

    private static func append(_ value: Int32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    // Bounded local TL reader: no unaligned loads or generated recursive parser.
    private struct Reader {
        let bytes: [UInt8]
        var offset = 0
        init(_ data: Data) { bytes = Array(data) }
        mutating func int32() -> Int32? {
            guard offset <= bytes.count, bytes.count - offset >= 4 else { return nil }
            var value: UInt32 = 0
            for i in 0..<4 { value |= UInt32(bytes[offset + i]) << (8 * i) }
            offset += 4
            return Int32(bitPattern: value)
        }
        mutating func int64() -> Int64? {
            guard offset <= bytes.count, bytes.count - offset >= 8 else { return nil }
            var value: UInt64 = 0
            for i in 0..<8 { value |= UInt64(bytes[offset + i]) << (8 * i) }
            offset += 8
            return Int64(bitPattern: value)
        }
        mutating func skipPeer(depth: Int = 0) -> Bool {
            guard depth < 8, let kind = int32() else { return false }
            switch kind {
            case 2134579434, 2107670217: return true
            case 900291769: return int64() != nil
            case -571955892, 666680316: return int64() != nil && int64() != nil
            case -1468331492, -1121318848:
                return skipPeer(depth: depth + 1) && int32() != nil && int64() != nil
            default: return false
            }
        }
        mutating func inputChannel() -> Int64? {
            guard let kind = int32() else { return nil }
            switch kind {
            case -212145112:
                guard let channel = int64(), int64() != nil else { return nil }
                return channel
            case 1536380829:
                guard skipPeer(), int32() != nil else { return nil }
                return int64()
            default: return nil
            }
        }
    }
}
