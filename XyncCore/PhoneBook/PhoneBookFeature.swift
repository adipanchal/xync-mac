import Foundation

public struct PhoneBookState: Equatable {
    /// Recent calls, newest first.
    public var recents: [CallLogEntry] = []
    public var recentsHasMore = false
    public var recentsLoaded = false
    public var loadingRecents = false
    public var recentsError: String?
    /// Contacts sorted by name (all pages), kept in memory only.
    public var contacts: [Contact] = []
    public var contactsLoaded = false
    public var loadingContacts = false
    public var contactsError: String?
    /// Ask the phone (again): never loaded, failed, or empty. The phone answers an empty list
    /// while Contacts access is off, so an empty list is tried again once access is allowed.
    public var contactsNeeded: Bool { contacts.isEmpty || contactsError != nil }

    public init() {}
}

/// Recent calls (PROTOCOL.md §6.7) and contacts (§6.10), fetched from the phone on demand.
/// Register it before CallsFeature: it peeks at `call.state ended` to refresh the recents.
public final class PhoneBookFeature: XyncFeature {
    private enum Request { case recents(older: Bool), contacts(offset: Int) }
    static let contactsPage = 500
    private weak var server: XyncServer?
    private var pending: [String: Request] = [:]
    private var state = PhoneBookState()
    /// Contacts received so far in the current (multi-page) load; published when the last page arrives.
    private var contactsBuffer: [Contact] = []
    /// Photos (§6.10): ids asked for or received ("s:<id>" / "l:<id>"), ids waiting for the next batch.
    private var photosAsked: Set<String> = []
    /// Newest missed call already reported as seen (§6.7 calls.read).
    private var missedSeen: Int64 = 0
    private var photoQueue: [Bool: [String]] = [false: [], true: []]
    private var photoFlushScheduled = false
    /// Shown for this phone, so they're kept up to date (see peerSnapshot).
    private var recentsWanted = false, contactsWanted = false

    /// Photos arrived (contactId → JPEG data), `large` or small. Called on the server queue; photos are
    /// not in XyncState so the big blobs aren't compared on every state change.
    public var onPhotos: ((_ photos: [String: Data], _ large: Bool) -> Void)?

    public init() {}

    public func selectionChanged() {
        pending.removeAll()
        state = PhoneBookState()
        contactsBuffer = []
        photosAsked = []
        photosReceived = []
        photoQueue = [false: [], true: []]
        missedSeen = 0
        recentsWanted = false; contactsWanted = false
        publish()
    }

    public func attach(to server: XyncServer) { self.server = server }

    // MARK: UI (any thread)

    public func refreshRecents(older: Bool = false) {
        server?.forSelection { [self] in loadRecents(older: older) }
    }

    private func loadRecents(older: Bool = false) {
        recentsWanted = true
        let before = older ? state.recents.last?.date : nil
        request(CallsLogGet(limit: 50, before: before), .recents(older: older)) {
            $0.loadingRecents = true; $0.recentsError = nil
        } fail: {
            $0.loadingRecents = false; $0.recentsError = $1
        }
    }

    /// A new session, or the user switched something on or off in the phone app (§5.4): get the lists again, so
    /// nothing stays here that the phone no longer shares, and what it shares again comes back by itself.
    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        if recentsWanted { loadRecents() }
        if contactsWanted { loadContacts() }
    }

    /// The user is looking at the recent calls: missed calls count as seen on the phone too.
    public func markCallsSeen() {
        server?.forSelection { [self] in
            guard let newest = state.recents.first(where: { $0.kind == "missed" })?.date, newest > missedSeen,
                  let phone = server?.selectedDeviceId else { return }
            missedSeen = newest
            server?.sendAction(CallsRead(upTo: newest), to: phone)
        }
    }

    public func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        // e.g. permission_denied: try again the next time the page is opened
        if let r = message as? CallsRead, !ok, missedSeen == r.upTo { missedSeen = 0 }
    }

    public func refreshContacts() {
        server?.forSelection { [self] in
            if !state.loadingContacts { loadContacts() }
        }
    }

    private func loadContacts() {
        contactsWanted = true
        pending = pending.filter { if case .contacts = $0.value { false } else { true } } // start over
        contactsBuffer = []
        photosAsked = []; photosReceived = [] // photos may have changed: fetch again as rows show up
        requestContacts(offset: 0)
    }

    /// Fetch photos for these contacts (only those with `hasPhoto`), batched: small ones 30 per request,
    /// large ones 5. Each photo is asked for once; repeated calls are cheap.
    public func requestPhotos(_ ids: [String], large: Bool) {
        server?.forSelection { [self] in
            let fresh = ids.filter { photosAsked.insert((large ? "l:" : "s:") + $0).inserted }
            guard !fresh.isEmpty else { return }
            photoQueue[large, default: []] += fresh
            guard !photoFlushScheduled else { return }
            photoFlushScheduled = true
            server?.queue.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.flushPhotos() } // gather a scroll's worth
        }
    }

    private func flushPhotos() {
        photoFlushScheduled = false
        guard let server, let phone = server.selectedConnected else {
            for (large, ids) in photoQueue { for id in ids { photosAsked.remove((large ? "l:" : "s:") + id) } }
            photoQueue = [false: [], true: []]
            return
        }
        for large in [false, true] {
            let ids = photoQueue[large] ?? []
            photoQueue[large] = []
            for start in stride(from: 0, to: ids.count, by: large ? 5 : 30) {
                let batch = Array(ids[start..<min(ids.count, start + (large ? 5 : 30))])
                let m = ContactsPhotosGet(contactIds: batch, size: large ? "large" : "small")
                server.send(m, to: phone)
                server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in // no answer: allow asking again
                    guard let self else { return }
                    for id in batch where !self.photosReceived.contains((large ? "l:" : "s:") + id) {
                        self.photosAsked.remove((large ? "l:" : "s:") + id)
                    }
                }
            }
        }
    }

    private var photosReceived: Set<String> = []

    private func requestContacts(offset: Int) {
        request(ContactsGet(limit: Self.contactsPage, offset: offset), .contacts(offset: offset)) {
            $0.loadingContacts = true; $0.contactsError = nil
        } fail: {
            $0.loadingContacts = false; $0.contactsError = $1
        }
    }

    private func request(_ m: any XyncMessage, _ r: Request, mark: (inout PhoneBookState) -> Void,
                         fail: @escaping (inout PhoneBookState, String) -> Void) {
        guard let server, let phone = server.selectedConnected else {
            fail(&state, "Phone not connected")
            publish(); return
        }
        pending[m.id] = r
        mark(&state)
        publish()
        server.send(m, to: phone)
        server.queue.asyncAfter(deadline: .now() + 15) { [weak self] in // requests time out after 15 s
            guard let self, self.pending.removeValue(forKey: m.id) != nil else { return }
            fail(&self.state, "The phone didn't answer")
            self.publish()
        }
    }

    // MARK: phone -> Mac

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        guard server?.selectedDeviceId == deviceId else { return .notMine }
        switch message {
        case let l as CallsLog:
            guard case let .recents(older)? = pending.removeValue(forKey: l.refId) else { return .handled(nil) }
            state.recents = older ? state.recents + l.calls.filter { n in !state.recents.contains { $0.callId == n.callId } } : l.calls
            state.recentsHasMore = l.hasMore
            state.recentsLoaded = true
            state.loadingRecents = false
            Log.write("phonebook: \(l.calls.count) recent calls loaded (more: \(l.hasMore))") // counts only
        case let c as ContactsMsg:
            guard case let .contacts(offset)? = pending.removeValue(forKey: c.refId) else { return .handled(nil) }
            contactsBuffer += c.contacts
            if c.hasMore && !c.contacts.isEmpty {
                requestContacts(offset: offset + c.contacts.count)
                return .handled(nil)
            }
            state.contacts = contactsBuffer
            contactsBuffer = []
            state.contactsLoaded = true
            state.loadingContacts = false
            Log.write("phonebook: \(state.contacts.count) contacts loaded")
        case let p as ContactsPhotos:
            let large = p.size == "large"
            var out: [String: Data] = [:]
            for ph in p.photos { if let d = Data(base64Encoded: ph.jpeg) { out[ph.contactId] = d } }
            for id in out.keys { photosReceived.insert((large ? "l:" : "s:") + id) }
            if !out.isEmpty { onPhotos?(out, large) }
            return .handled(nil)
        case let s as CallState:
            // A call just finished: show it in Recents (the phone writes its log right after hanging up).
            if s.state == "ended" && state.recentsLoaded {
                server?.queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.refreshRecents() }
            }
            return .notMine
        default:
            return .notMine
        }
        publish()
        return .handled(nil)
    }

    private func publish() {
        let s = state
        server?.mutateState { $0.phoneBook = s }
    }
}
