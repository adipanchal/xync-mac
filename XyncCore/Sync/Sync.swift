import Foundation

/// Unacked actions (PROTOCOL.md §5.2): ordered, retried after reconnect with the original id,
/// dropped when acked or when the TTL (from msg.ts) passes.
public final class ActionQueue {
    public final class Pending {
        public let message: any XyncMessage
        public let payload: Data
        public let retry: Bool
        public let ttlMs: Int64?
        public var sent = false
        init(_ m: any XyncMessage, _ p: Data, _ policy: Policy) {
            message = m; payload = p; retry = policy.queue; ttlMs = policy.ttlMs
        }

        func expired(at now: Int64) -> Bool {
            guard let ttlMs else { return false }
            let (deadline, overflow) = message.ts.addingReportingOverflow(ttlMs)
            return !overflow && now > deadline
        }
    }

    private var items: [Pending] = []
    private let clock: () -> Int64

    public init(clock: @escaping () -> Int64 = nowMs) { self.clock = clock }

    @discardableResult
    public func add(_ m: any XyncMessage, payload: Data = Data()) -> Pending {
        let p = Pending(m, payload, Policy.of(type(of: m).type))
        items.append(p)
        return p
    }

    public func ack(_ refId: String) -> Pending? {
        guard let i = items.firstIndex(where: { $0.message.id == refId }) else { return nil }
        return items.remove(at: i)
    }

    public func expired() -> [Pending] {
        let now = clock()
        var gone: [Pending] = []
        items.removeAll { p in
            guard p.expired(at: now) else { return false }
            gone.append(p)
            return true
        }
        return gone
    }

    public func forResend() -> [Pending] {
        // Reconnect may run before the next expiry timer, especially just after wake.
        let now = clock()
        return items.filter { $0.retry && !$0.expired(at: now) }
    }

    public func dropNonRetry() -> [Pending] {
        let gone = items.filter { !$0.retry }
        items.removeAll { !$0.retry }
        return gone
    }

    public var count: Int { items.count }
}

/// Receiver-side dedupe of the last `capacity` ids (§5.3); keeps the ack sent for actions.
public final class Dedupe {
    public enum Result { case new, duplicate(Ack?) }
    private var order: [String] = []
    private var acks: [String: Ack?] = [:]
    private let capacity: Int

    public init(capacity: Int = 1000) { self.capacity = capacity }

    public func check(_ id: String) -> Result {
        if let a = acks[id] { return .duplicate(a) }
        acks[id] = .some(nil)
        order.append(id)
        if order.count > capacity { acks.removeValue(forKey: order.removeFirst()) }
        return .new
    }

    public func recordAck(_ id: String, _ ack: Ack) { if acks[id] != nil { acks[id] = .some(ack) } }
}
