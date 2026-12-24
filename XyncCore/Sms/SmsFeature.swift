import Foundation

public extension SmsThread {
    /// The wire format supports one recipient. Never silently reply to one member of a group.
    var directAddress: String? {
        guard addresses.count == 1, let address = addresses.first, !Self.addressKey(address).isEmpty else { return nil }
        return address
    }

    /// Preserve international prefixes, short codes and extensions. A shared suffix doesn't identify a recipient.
    static func addressKey(_ address: String) -> String {
        if address.contains(where: \.isLetter) { return address.lowercased() }
        return address.filter { !$0.isWhitespace && !"().-".contains($0) }
    }

    func matchesRecipient(_ address: String) -> Bool {
        guard let directAddress else { return false }
        return Self.addressKey(directAddress) == Self.addressKey(address)
    }
}

/// One bubble in the Messages window (oldest first in `SmsState.messages`).
public struct ChatMessage: Equatable, Identifiable {
    public enum Status: Equatable { case received, sending, sent, failed(String) }
    public let id: String
    public let body: String
    public let date: Date
    public let outgoing: Bool
    public var status: Status
    var providerDate: Int64?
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
    private enum Request {
        case threads(older: Bool), messages(threadId: String, older: Bool)
        var threadId: String? {
            if case .messages(let id, _) = self { return id }
            return nil
        }
    }
    private weak var server: XyncServer?
    private var pending: [String: Request] = [:]
    private var state = SmsState()
    /// Outgoing bubbles by sms.send id -> thread key.
    private var outgoing: [String: String] = [:]
    private var recentIncoming: [String] = []
    /// Conversations read on this Mac, up to which date (§6.6 sms.read): they stay read here even if the
    /// phone couldn't mark them.
    private var readUpTo: [String: Int64] = [:]
    /// The list was shown for this phone, so it's kept up to date (see peerSnapshot).
    private var threadsWanted = false

    public init() {}

    public func selectionChanged() {
        pending.removeAll()
        state = SmsState()
        outgoing.removeAll()
        recentIncoming.removeAll()
        readUpTo.removeAll()
        threadsWanted = false
        publish()
    }

    public func attach(to server: XyncServer) { self.server = server }

    public func disconnected(_ deviceId: String) {
        guard deviceId == server?.selectedDeviceId, !pending.isEmpty else { return }
        pending.removeAll()
        state.loadingThread = nil
        state.loadingThreads = false
        state.error = "Phone disconnected"
        publish()
    }

    // MARK: UI (any thread)

    public func refreshThreads(older: Bool = false, selection: UUID? = nil) {
        server?.forSelection(selection) { [self] in loadThreads(older: older) }
    }

    private func loadThreads(older: Bool = false) {
        threadsWanted = true
        let before = older ? state.threads.last?.date : nil
        request(SmsThreadsGet(limit: 50, before: before), .threads(older: older)) { $0.loadingThreads = true }
    }

    /// A new session, or the user switched something on or off in the phone app (§5.4): get the list again, so
    /// nothing stays here that the phone no longer shares, and what it shares again comes back by itself.
    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        if threadsWanted { loadThreads() }
    }

    public func loadMessages(_ threadId: String, older: Bool = false, selection: UUID? = nil) {
        server?.forSelection(selection) { [self] in
            let before = older ? state.messages[threadId]?.first(where: { $0.providerDate != nil })?.providerDate : nil
            request(SmsMessagesGet(threadId: threadId, limit: 50, before: before), .messages(threadId: threadId, older: older)) {
                $0.loadingThread = threadId
            }
        }
    }

    /// Send a text. `threadId` nil = a new conversation (shown under "new:<address>" until refreshed).
    public func send(to address: String, body: String, threadId: String?, selection: UUID? = nil) {
        server?.forSelection(selection) { [self] in
            guard let phone = server?.selectedDeviceId else { return }
            if let threadId, let thread = state.threads.first(where: { $0.threadId == threadId }),
               !thread.matchesRecipient(address) { return }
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
        // A refresh supersedes any outstanding page request for the same conversation.
        pending = pending.filter { $0.value.threadId != r.threadId }
        pending[m.id] = r
        state.error = nil
        mark(&state)
        publish()
        server.send(m, to: phone)
        server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in // §6.6: no answer in 15 s
            guard let self, self.pending.removeValue(forKey: m.id) != nil else { return }
            if let id = r.threadId {
                guard self.state.loadingThread == id else { return }
                self.state.loadingThread = nil
            } else {
                self.state.loadingThreads = false
            }
            self.state.error = "The phone didn't answer"
            self.publish()
        }
    }

    // MARK: phone -> Mac

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        guard server?.selectedDeviceId == deviceId else { return .notMine }
        switch message {
        case let t as SmsThreads:
            guard case let .threads(older)? = pending[t.refId] else { return .handled(nil) }
            pending[t.refId] = nil
            var ids = Set(older ? state.threads.map(\.threadId) : [])
            let page = t.threads.filter { ids.insert($0.threadId).inserted }.map(applyRead)
            state.threads = older ? state.threads + page : page
            if state.threads.isEmpty { state.messages = state.messages.filter { $0.key.hasPrefix("new:") } } // Messages is off there
            state.threadsHasMore = t.hasMore && !page.isEmpty
            state.loadingThreads = false
            Log.write("sms: \(t.threads.count) threads loaded (more: \(t.hasMore))") // counts only, never content
        case let m as SmsMessages:
            guard case let .messages(threadId, older)? = pending[m.refId], m.threadId == threadId,
                  m.messages.allSatisfy({ $0.threadId == threadId }) else { return .handled(nil) }
            pending[m.refId] = nil
            let existing = state.messages[threadId] ?? []
            var ids = Set(older ? existing.map(\.id) : [])
            let page = m.messages.reversed().filter { ids.insert($0.msgId).inserted }.map(Self.bubble)
            if older {
                state.messages[threadId] = page + existing
            } else {
                state.messages[threadId] = Self.mergePage(page, into: existing)
            }
            state.hasMore[threadId] = m.hasMore && !page.isEmpty
            if state.loadingThread == threadId { state.loadingThread = nil }
            Log.write("sms: \(m.messages.count) messages loaded for a thread (more: \(m.hasMore))")
        case let r as SmsReceived:
            let msg = r.message
            guard msg.box == "inbox", !recentIncoming.contains(msg.msgId),
                  state.messages[msg.threadId]?.contains(where: { $0.id == msg.msgId }) != true else { return .handled(nil) }
            recentIncoming.append(msg.msgId)
            if recentIncoming.count > 1000 { recentIncoming.removeFirst() }
            if var messages = state.messages[msg.threadId] {
                let bubble = Self.bubble(msg)
                messages.insert(bubble, at: messages.firstIndex { $0.date > bubble.date } ?? messages.endIndex)
                state.messages[msg.threadId] = messages
            }
            var t = state.threads.first { $0.threadId == msg.threadId }
                ?? SmsThread(threadId: msg.threadId, addresses: [msg.address], contactName: msg.contactName, snippet: "", date: 0, unreadCount: 0)
            if msg.date >= t.date { t.snippet = msg.body; t.date = msg.date }
            if !msg.read, msg.date > (readUpTo[msg.threadId] ?? .min), t.unreadCount < Int.max { t.unreadCount += 1 }
            state.threads.removeAll { $0.threadId == msg.threadId }
            state.threads.insert(t, at: state.threads.firstIndex { $0.date <= t.date } ?? state.threads.endIndex)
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
            ? "Messages is off in Xync on the phone" : "not sent")
        publish()
        if ok, let selection = server?.selectionID {
            server?.queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.server?.selectionID == selection, self.server?.selectedConnected == deviceId else { return }
                if key.hasPrefix("new:") { self.refreshThreads(selection: selection) }
                else { self.loadMessages(key, selection: selection) }
            }
        }
    }

    /// Don't discard pending or failed sends just because an older SMS has the same text.
    /// A provider row can replace only one confirmed bubble, and may appear after the first refresh.
    static func mergePage(_ page: [ChatMessage], into existing: [ChatMessage]) -> [ChatMessage] {
        var sent = page.filter { $0.status == .sent }
        let local = existing.filter { bubble in
            guard bubble.providerDate == nil else { return false }
            guard bubble.status == .sent, let i = sent.firstIndex(where: {
                $0.body == bubble.body && abs($0.date.timeIntervalSince(bubble.date)) < 120
            }) else { return true }
            sent.remove(at: i)
            return false
        }
        return (page + local).sorted { $0.date < $1.date }
    }

    static func bubble(_ m: SmsMessage) -> ChatMessage {
        let status: ChatMessage.Status = m.box == "inbox" ? .received : m.box == "failed" ? .failed("not sent")
            : (m.box == "outbox" || m.box == "queued") ? .sending : .sent
        return ChatMessage(id: m.msgId, body: m.body, date: Date(timeIntervalSince1970: Double(m.date) / 1000),
                           outgoing: m.box != "inbox", status: status, providerDate: m.date)
    }

    private func publish() {
        let s = state
        server?.mutateState { $0.sms = s }
    }
}
