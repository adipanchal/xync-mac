import Foundation

/// One bubble in the Messages window (oldest first in `SmsState.messages`).
public struct ChatMessage: Equatable, Identifiable {
    public enum Status: Equatable { case received, sending, sent, failed(String) }
    public let id: String
    public let body: String
    public let date: Date
    public let outgoing: Bool
    public var status: Status
}

public struct SmsState: Equatable {
    public var threads: [SmsThread] = []
    public var threadsHasMore = false
    public var messages: [String: [ChatMessage]] = [:]
    public var hasMore: [String: Bool] = [:]
    public var loadingThreads = false
    public var loadingThread: String?
    public var error: String?
}

/// SMS on the Mac (PROTOCOL.md §6.6): thread list and conversations fetched from the phone on demand,
/// sending with optimistic bubbles, live incoming messages.
public final class SmsFeature: XyncFeature {
    private enum Request { case threads(older: Bool), messages(threadId: String, older: Bool) }
    private weak var server: XyncServer?
    private var pending: [String: Request] = [:]
    private var state = SmsState()
    /// Outgoing bubbles by sms.send id -> thread key.
    private var outgoing: [String: String] = [:]
    /// Conversations read on this Mac, up to which date (§6.6 sms.read): they stay read here even if the
    /// phone couldn't mark them.
    private var readUpTo: [String: Int64] = [:]

    public init() {}

    public func selectionChanged() {
        pending.removeAll()
        state = SmsState()
        outgoing.removeAll()
        readUpTo.removeAll()
        publish()
    }

    public func attach(to server: XyncServer) { self.server = server }

    // MARK: UI (any thread)

    public func refreshThreads(older: Bool = false) {
        server?.forSelection { [self] in
            let before = older ? state.threads.last?.date : nil
            request(SmsThreadsGet(limit: 50, before: before), .threads(older: older)) { $0.loadingThreads = true }
        }
    }

    public func loadMessages(_ threadId: String, older: Bool = false, selection: UUID? = nil) {
        server?.forSelection(selection) { [self] in
            let before = older ? state.messages[threadId]?.first.map { Int64($0.date.timeIntervalSince1970 * 1000) } : nil
            request(SmsMessagesGet(threadId: threadId, limit: 50, before: before), .messages(threadId: threadId, older: older)) {
                $0.loadingThread = threadId
            }
        }
    }

    /// Send a text. `threadId` nil = a new conversation (shown under "new:<address>" until refreshed).
    public func send(to address: String, body: String, threadId: String?, selection: UUID? = nil) {
        server?.forSelection(selection) { [self] in
            guard let phone = server?.selectedDeviceId else { return }
            let m = SmsSend(address: address, body: body)
            let key = threadId ?? "new:\(address)"
            outgoing[m.id] = key
            state.messages[key, default: []].append(ChatMessage(id: m.id, body: body, date: Date(), outgoing: true, status: .sending))
            publish()
            server?.sendAction(m, to: phone) // queued for 10 min if the phone is away (§5.2)
        }
    }

    /// The user is looking at this conversation: clear its unread count here and on the phone.
    public func markRead(_ threadId: String, selection: UUID? = nil) {
        server?.forSelection(selection) { [self] in
            guard let i = state.threads.firstIndex(where: { $0.threadId == threadId }), state.threads[i].unreadCount > 0,
                  let phone = server?.selectedDeviceId else { return }
            let upTo = state.threads[i].date
            readUpTo[threadId] = upTo
            state.threads[i].unreadCount = 0
            publish()
            server?.sendAction(SmsRead(threadId: threadId, upTo: upTo), to: phone)
        }
    }

    private func applyRead(_ t: SmsThread) -> SmsThread {
        guard let upTo = readUpTo[t.threadId], t.date <= upTo else { return t }
        var t = t
        t.unreadCount = 0
        return t
    }

    private func request(_ m: any XyncMessage, _ r: Request, mark: (inout SmsState) -> Void) {
        guard let server, let phone = server.selectedConnected else {
            state.error = "Phone not connected"
            publish(); return
        }
        pending[m.id] = r
        state.error = nil
        mark(&state)
        publish()
        server.send(m, to: phone)
        server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in // §6.6: no answer in 15 s
            guard let self, self.pending.removeValue(forKey: m.id) != nil else { return }
            self.state.loadingThreads = false; self.state.loadingThread = nil
            self.state.error = "The phone didn't answer"
            self.publish()
        }
    }

    // MARK: phone -> Mac

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        guard server?.selectedDeviceId == deviceId else { return .notMine }
        switch message {
        case let t as SmsThreads:
            guard case let .threads(older)? = pending.removeValue(forKey: t.refId) else { return .handled(nil) }
            let page = t.threads.map(applyRead)
            state.threads = older ? state.threads + page.filter { n in !state.threads.contains { $0.threadId == n.threadId } } : page
            state.threadsHasMore = t.hasMore
            state.loadingThreads = false
            Log.write("sms: \(t.threads.count) threads loaded (more: \(t.hasMore))") // counts only, never content
        case let m as SmsMessages:
            guard case let .messages(threadId, older)? = pending.removeValue(forKey: m.refId) else { return .handled(nil) }
            let page = m.messages.reversed().map(Self.bubble)
            let existing = state.messages[threadId] ?? []
            if older {
                state.messages[threadId] = page + existing
            } else {
                // keep our not-yet-confirmed bubbles that the phone's list doesn't show yet
                let local = existing.filter { b in b.status != .sent && b.status != .received && !page.contains { $0.body == b.body && $0.outgoing } }
                state.messages[threadId] = page + local
            }
            state.hasMore[threadId] = m.hasMore
            state.loadingThread = nil
            Log.write("sms: \(m.messages.count) messages loaded for a thread (more: \(m.hasMore))")
        case let r as SmsReceived:
            let msg = r.message
            if state.messages[msg.threadId] != nil, !(state.messages[msg.threadId]!.contains { $0.id == msg.msgId }) {
                state.messages[msg.threadId]!.append(Self.bubble(msg))
            }
            var t = state.threads.first { $0.threadId == msg.threadId }
                ?? SmsThread(threadId: msg.threadId, addresses: [msg.address], contactName: msg.contactName, snippet: "", date: 0, unreadCount: 0)
            t.snippet = msg.body; t.date = msg.date; t.unreadCount += 1
            state.threads.removeAll { $0.threadId == msg.threadId }
            state.threads.insert(t, at: 0)
        default:
            return .notMine
        }
        publish()
        return .handled(nil)
    }

    public func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        if let r = message as? SmsRead, !ok, error == "expired", readUpTo[r.threadId] == r.upTo {
            readUpTo[r.threadId] = nil // the phone never got it: try again the next time it's opened
        }
        guard let s = message as? SmsSend, let key = outgoing.removeValue(forKey: s.id),
              let i = state.messages[key]?.firstIndex(where: { $0.id == s.id }) else { return }
        state.messages[key]![i].status = ok ? .sent : .failed(error == "expired" ? "phone not reachable" : error == "permission_denied"
            ? "SMS permission is off on the phone" : "not sent")
        publish()
        if ok { // the phone stored it: re-fetch to get the real message (and a real thread for new chats)
            server?.queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                if key.hasPrefix("new:") { self.refreshThreads() } else { self.loadMessages(key) }
            }
        }
    }

    static func bubble(_ m: SmsMessage) -> ChatMessage {
        let status: ChatMessage.Status = m.box == "inbox" ? .received : m.box == "failed" ? .failed("not sent")
            : (m.box == "outbox" || m.box == "queued") ? .sending : .sent
        return ChatMessage(id: m.msgId, body: m.body, date: Date(timeIntervalSince1970: Double(m.date) / 1000),
                           outgoing: m.box != "inbox", status: status)
    }

    private func publish() {
        let s = state
        server?.mutateState { $0.sms = s }
    }
}
