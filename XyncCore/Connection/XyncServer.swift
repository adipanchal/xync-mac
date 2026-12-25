import Foundation
import Network

/// What the menu bar UI shows. Published on the main queue.
public struct XyncState: Equatable {
    public struct Phone: Equatable, Identifiable {
        public let deviceId: String
        public var name: String
        public var connected: Bool
        /// The user disconnected it on this Mac; it stays paired and away until they connect it again.
        public var paused = false
        public var address: String?
        public var battery: BatteryView?
        public var dndOn: Bool?
        public var id: String { deviceId }
    }

    public struct PairingPrompt: Equatable {
        public let connectionId: UUID
        public let phoneName: String
        public let code: String
        public var localConfirmed: Bool
        public var phoneConfirmed: Bool
        /// Other devices that asked to pair while this code was on screen, and were refused (§4.8).
        public var othersTried = 0
    }

    public var port: UInt16?
    public var listening = false
    public var phones: [Phone] = []
    public fileprivate(set) var selectedDeviceId: String?
    public fileprivate(set) var selectionID = UUID()
    public var selectedPhone: Phone? { phones.first { $0.deviceId == selectedDeviceId } }
    public var pairingModeUntil: Date?
    /// While pairing mode is on: the text to show as a QR code (§4.12).
    public var pairingQR: String?
    public var pairing: PairingPrompt?
    /// Set when a phone with a different protocolVersion connected ("Update the other app").
    public var versionMismatch: String?
    public var identityWarning: String?
    public var clipboardEnabled = true
    /// Recently shared text, newest first. Kept in memory only.
    public var clipboardHistory: [ClipboardInfo] = []
    public var clipboard: ClipboardInfo? { clipboardHistory.first }
    public var notifications = NotificationsInfo()
    public var transfers: [TransferInfo] = []
    public var sms = SmsState()
    public var phoneBook = PhoneBookState()
    public var phoneFiles = PhoneFilesState()
    public var call: CallInfo?
    public var mirror = MirrorInfo()
    public var callError: String?

    public init() {}
}

/// Mac server (PROTOCOL.md §2.1): TCP listener on 52100 (or any free port), Bonjour `_xync._tcp`,
/// UDP beacon, restart on network change / wake, pairing mode, one connection per phone.
public final class XyncServer: @unchecked Sendable { // all state is confined to `queue`
    public static let preferredPort: UInt16 = 52100
    static let serviceType = "_xync._tcp"

    public let identity: IdentityStore
    public let pairing: PairingStore
    /// Called on the main queue whenever the state changes.
    public var onState: ((XyncState) -> Void)?

    let queue = DispatchQueue(label: "xync.server", autoreleaseFrequency: .workItem)
    private var features: [XyncFeature] = []
    private var listener: NWListener?
    private lazy var beacon = Beacon(queue: queue)
    private lazy var watcher = NetworkWatcher(queue: queue)
    private var pending: [UUID: PeerConnection] = [:]       // handshaking / pairing
    private var active: [String: PeerConnection] = [:]      // authenticated, by phone deviceId
    private var queues: [String: ActionQueue] = [:]
    private var dedupes: [String: Dedupe] = [:]
    private var phoneViews: [String: XyncState.Phone] = [:]
    private var state = XyncState()
    private var running = false
    private var restartWork: DispatchWorkItem?
    private var qrSecret: Data?   // §4.12: new each time pairing mode starts, forgotten when it ends
    private var ttlTimer: DispatchSourceTimer?
    /// No trial and no license (PROTOCOL.md §4.13): paired phones are turned away with `unlicensed`.
    private var locked = false
    private var qrReservation: UUID?
    private var changingSelection = false
    private let selectionLock = NSLock()
    private var displayed = UUID()
    public var displayedSelection: UUID { selectionLock.withLock { displayed } }
    var selectionID: UUID { state.selectionID }
    var selectedDeviceId: String? { state.selectedDeviceId }
    var selectedConnected: String? { selectedDeviceId.flatMap { connectedPhones.contains($0) ? $0 : nil } }

    // Capture the selection the user saw, even when the server queue has moved on.
    func forSelection(_ expected: UUID? = nil, otherwise cancelled: @escaping () -> Void = {}, _ work: @escaping () -> Void) {
        let target = expected ?? displayedSelection
        queue.async { [self] in
            guard state.selectionID == target else { cancelled(); return }
            work()
        }
    }

    public func selectPhone(_ id: String) {
        queue.async { [self] in
            guard pairing.phones.contains(where: { $0.deviceId == id }), id != selectedDeviceId else { return }
            select(id)
            publish()
        }
    }

    private func select(_ id: String?) {
        changingSelection = true
        state.selectedDeviceId = id
        pairing.selectedId = id
        state.selectionID = UUID()
        for f in features { f.selectionChanged() }
        // Also restore the surviving phone's live session when the selected phone was forgotten.
        if let id, let c = active[id], c.ready, let snapshot = c.lastSnapshot {
            for f in features where !f.handlesAllPhones { f.peerSnapshot(snapshot, from: id) }
        }
        changingSelection = false
    }

    private func accepts(_ feature: XyncFeature, from id: String) -> Bool {
        feature.handlesAllPhones || id == selectedDeviceId
    }

    /// `advertises`: false in tests, or every phone on the network would list their servers as Macs to connect to.
    public init(identity: IdentityStore = IdentityStore(), pairing: PairingStore = PairingStore(), advertises: Bool = true) {
        self.identity = identity
        self.advertises = advertises
        self.pairing = pairing
        state.selectedDeviceId = pairing.selectedId
        displayed = state.selectionID
        state.identityWarning = identity.keychainError
    }

    // MARK: - Features

    /// Plug in a feature module (call before or after start()).
    public func register(_ feature: XyncFeature) {
        queue.async { [self] in
            features.append(feature)
            feature.attach(to: self)
        }
    }

    /// Send a plain message to the selected phone if connected (on queue).
    func broadcast(_ m: any XyncMessage) {
        if let id = selectedConnected { send(m, to: id) }
    }

    /// Send a plain message to one phone if it is connected (on queue).
    func send(_ m: any XyncMessage, payload: Data = Data(), to deviceId: String) {
        if let c = active[deviceId], c.ready { c.send(m, payload: payload) }
    }

    /// A result may finish after disconnection. Keep it for the original sender's retry.
    func sendDeferredAck(_ ack: Ack, to deviceId: String) {
        dedupes[deviceId]?.recordAck(ack.refId, ack)
        send(ack, to: deviceId)
    }

    /// Queue an action for a phone (PROTOCOL.md §5.2): sent now if connected, else after reconnect
    /// (within its TTL). The result arrives in `actionCompleted` of every feature.
    func sendAction(_ m: any XyncMessage, payload: Data = Data(), to deviceId: String) {
        guard !locked, pairing.phones.contains(where: { $0.deviceId == deviceId }) else { return }
        let p = queue(for: deviceId).add(m, payload: payload)
        if let c = active[deviceId], c.ready {
            p.sent = true
            c.send(m, payload: payload)
        }
    }

    private func completed(_ m: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        if !ok { Log.write("action \(type(of: m).type) to \(phoneName(deviceId) ?? deviceId) failed: \(error ?? "?")") }
        for f in features where accepts(f, from: deviceId) { f.actionCompleted(m, ok: ok, error: error, deviceId: deviceId) }
    }

    /// Phones with a live paired session (on queue).
    var connectedPhones: [String] { active.filter { $0.value.ready }.map(\.key) }

    /// Measure the round trip to a phone (result in `rtt(for:)` once the pong arrives).
    func ping(_ deviceId: String) { active[deviceId]?.sendPing() }
    func rtt(for deviceId: String) -> Int? { active[deviceId]?.rttMs }

    func phoneName(_ deviceId: String) -> String? { phoneViews[deviceId]?.name ?? pairing.phones.first { $0.deviceId == deviceId }?.name }

    /// Change the UI state from a feature (on queue).
    func mutateState(_ change: (inout XyncState) -> Void) {
        change(&state)
        publish()
    }

    // MARK: - Lifecycle

    public func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            watcher.onChange = { [weak self] reason in self?.scheduleRestart(reason) }
            watcher.onSleep = { [weak self] in
                self?.restartWork?.cancel()
                self?.stopNetworking(reason: "going to sleep")
            }
            watcher.start()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.expireActions() }
            t.resume()
            ttlTimer = t
            startNetworking(port: Self.preferredPort)
        }
    }

    public func stop() {
        queue.sync {
            running = false
            restartWork?.cancel()
            restartWork = nil
            watcher.stop()
            ttlTimer?.cancel()
            endPairingMode()
            stopNetworking(reason: "quit")
        }
    }

    private func scheduleRestart(_ reason: String) {
        restartWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.stopNetworking(reason: reason)
            self.startNetworking(port: Self.preferredPort)
        }
        restartWork = w
        event("Restarting: \(reason)")
        queue.asyncAfter(deadline: .now() + 1.0, execute: w)
    }

    private var discoveryName: String {
        state.pairingModeUntil == nil ? "Xync Mac " + String(identity.deviceId.prefix(6)) : identity.name
    }

    private let advertises: Bool

    private var service: NWListener.Service? {
        guard advertises else { return nil }
        return NWListener.Service(name: discoveryName, type: Self.serviceType, domain: nil,
                           txtRecord: NWTXTRecord(["id": identity.deviceId, "v": "\(protocolVersion)"]))
    }

    private func startBeacon(_ port: UInt16) {
        if advertises { beacon.start(deviceId: identity.deviceId, tcpPort: port, name: discoveryName) }
    }

    private func refreshAdvertisement() {
        guard state.listening, let port = state.port else { return }
        listener?.service = service
        startBeacon(port)
    }

    private func startNetworking(port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = false
        do {
            let l = port == 0 ? try NWListener(using: params) : try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            l.service = service
            l.stateUpdateHandler = { [weak self, weak l] st in
                guard let self, let l, self.listener === l else { return }
                switch st {
                case .ready:
                    let p = l.port?.rawValue ?? port
                    self.state.port = p
                    self.state.listening = true
                    self.refreshPairingQR()
                    self.startBeacon(p)
                    self.event("Listening on port \(p)")
                case .failed(let err):
                    l.cancel()
                    self.listener = nil
                    self.beacon.stop()
                    self.state.listening = false
                    self.state.port = nil
                    self.state.pairingQR = nil
                    if port != 0, case .posix(let code) = err, code == .EADDRINUSE {
                        self.event("Port \(port) is busy; using a free port")
                        self.startNetworking(port: 0)
                    } else {
                        self.event("Listener failed: \(err); retrying")
                        self.scheduleRestart("listener failed")
                    }
                default: break
                }
            }
            l.newConnectionHandler = { [weak self, weak l] conn in
                guard let self, let l, self.listener === l, self.running, self.pending.count < 32 else {
                    conn.cancel()
                    return
                }
                self.accept(conn)
            }
            listener = l
            l.start(queue: queue)
        } catch {
            if port != 0 { startNetworking(port: 0) } else { event("Cannot listen: \(error)"); scheduleRestart("listen error") }
        }
    }

    private func stopNetworking(reason: String) {
        beacon.stop()
        listener?.cancel()
        listener = nil
        state.listening = false
        state.port = nil
        state.pairingQR = nil
        for c in Array(pending.values) + Array(active.values) { c.close(reason) }
        publish()
    }

    private func accept(_ conn: NWConnection) {
        let c = PeerConnection(connection: conn, queue: queue, server: self, identity: identity)
        pending[c.id] = c
        c.start()
    }

    // MARK: - Called by PeerConnection (on queue)

    enum Classification { case known, paused, pairing, unlicensed, removed, reject }

    func classify(_ hello: Hello) -> Classification {
        if let p = pairing.find(deviceId: hello.deviceId, identityPub: hello.identityPub) {
            if locked { return .unlicensed }
            return pairing.isPaused(p.deviceId) ? .paused : .known
        }
        if !locked, let until = state.pairingModeUntil, until > Date() { return .pairing }
        return pairing.wasRemoved(hello) ? .removed : .reject
    }

    func snapshot(for id: String) -> SyncSnapshot {
        var s = SyncSnapshot(notifications: [], dnd: DndView(on: false)) // Mac Focus state arrives in M7
        for f in features where accepts(f, from: id) { f.contribute(to: &s) }
        return s
    }

    func queue(for deviceId: String) -> ActionQueue {
        if let q = queues[deviceId] { return q }
        let q = ActionQueue(); queues[deviceId] = q; return q
    }

    func dedupe(for deviceId: String) -> Dedupe {
        if let d = dedupes[deviceId] { return d }
        let d = Dedupe(); dedupes[deviceId] = d; return d
    }

    func versionMismatch(peerVersion: Int, phoneName: String) {
        state.versionMismatch = "\(phoneName) uses protocol v\(peerVersion), this Mac v\(protocolVersion). Update the other app."
        publish()
    }

    private func endPairingMode(except accepted: PeerConnection? = nil) {
        qrReservation = nil
        state.pairing = nil
        for c in Array(pending.values) + Array(active.values) where c !== accepted && c.phase == .pairing {
            c.rejectPairing()
        }
        let wasOpen = state.pairingModeUntil != nil
        state.pairingModeUntil = nil
        if wasOpen { refreshAdvertisement() }
        state.pairingQR = nil
        qrSecret = nil
    }

    private func renewQR() {
        var rng = SystemRandomNumberGenerator()
        qrSecret = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &rng) })
        refreshPairingQR()
    }

    private func refreshPairingQR() {
        guard let secret = qrSecret, let pub = Data(base64Encoded: identity.publicKeyBase64) else { return }
        let addrs = state.port.map { port in Beacon.localIPv4().map { "\($0):\(port)" } } ?? []
        state.pairingQR = QRPairing.uri(deviceId: identity.deviceId, name: identity.name, identityPub: pub,
                                        secret: secret, addresses: addrs)
    }

    /// Whether a phone's QR proof matches the code on screen (§4.12). False when pairing mode is off.
    func checkQRProof(_ proof: String, transcript: Data, connectionId: UUID) -> Bool {
        guard let secret = qrSecret, let until = state.pairingModeUntil, until > Date() else { return false }
        guard !locked, qrReservation == nil, QRPairing.verify(proof, secret: secret, transcript: transcript) else { return false }
        qrReservation = connectionId
        qrSecret = nil
        state.pairingQR = nil
        publish()
        return true
    }

    /// Puts `c`'s code on screen. False while another phone's code is showing (§4.8: one code at a time):
    /// a newcomer never replaces the code the user is comparing, or a device on the network could swap
    /// its own code in just as the user clicks Connect.
    func pairingStarted(_ c: PeerConnection) -> Bool {
        guard !locked, qrReservation == nil, let h = c.peerHello, let k = c.keys,
              pairing.find(deviceId: h.deviceId, identityPub: h.identityPub) != nil ||
              (state.pairingModeUntil ?? .distantPast) > Date() else { return false }
        if let p = state.pairing, p.connectionId != c.id, connection(p.connectionId)?.phase == .pairing {
            state.pairing?.othersTried += 1
            event("'\(h.name)' asked to pair while another code was showing; refused")
            return false
        }
        state.pairing = .init(connectionId: c.id, phoneName: h.name, code: k.code, localConfirmed: false, phoneConfirmed: false)
        publish()
        return true
    }

    private func connection(_ id: UUID) -> PeerConnection? { pending[id] ?? active.values.first { $0.id == id } }

    func pairingUpdated(_ c: PeerConnection) {
        guard state.pairing?.connectionId == c.id else { return }
        state.pairing?.localConfirmed = c.localConfirmed
        state.pairing?.phoneConfirmed = c.remoteConfirmed
        publish()
    }

    func paired(_ c: PeerConnection, peer: Hello) -> Bool {
        let known = pairing.find(deviceId: peer.deviceId, identityPub: peer.identityPub) != nil
        let open = (state.pairingModeUntil ?? .distantPast) > Date()
        guard !locked, c.authenticated, known || open,
              qrReservation.map({ $0 == c.id && open }) ?? (state.pairing?.connectionId == c.id) else { return false }
        endPairingMode(except: c)
        revoke(peer.deviceId, except: c)
        pairing.save(peer)
        pairing.setPaused(peer.deviceId, false)
        select(peer.deviceId)
        event("Paired with \(peer.name)")
        return true
    }

    func resumed(_ c: PeerConnection) -> Bool {
        guard !locked, let h = c.peerHello, pending[c.id] === c,
              pairing.find(deviceId: h.deviceId, identityPub: h.identityPub) != nil else { return false }
        pairing.setPaused(h.deviceId, false)
        return true
    }

    func connectionAuthenticated(_ c: PeerConnection) -> Bool {
        guard !locked, c.authenticated, let h = c.peerHello, !pairing.isPaused(h.deviceId),
              pending[c.id] === c || active[h.deviceId] === c,
              pairing.find(deviceId: h.deviceId, identityPub: h.identityPub) != nil else { return false }
        pairing.updateName(h)
        pending[c.id] = nil
        if let old = active[h.deviceId], old !== c {
            detach(h.deviceId)
            old.fail("replaced", reason: "replaced by a newer connection") // §4.10
        }
        active[h.deviceId] = c
        var v = phoneViews[h.deviceId] ?? .init(deviceId: h.deviceId, name: h.name, connected: true)
        v.name = h.name
        v.connected = true
        v.address = c.remoteAddress
        phoneViews[h.deviceId] = v
        state.versionMismatch = nil
        event("Connected to \(h.name) (\(c.remoteAddress))")
        return true
    }

    private func detach(_ id: String) {
        active[id] = nil
        phoneViews[id]?.connected = false
        phoneViews[id]?.address = nil
        for f in features { f.disconnected(id) }
        for p in queue(for: id).dropNonRetry() {
            completed(p.message, ok: false, error: "disconnected", deviceId: id)
        }
    }

    /// The phone has forgotten this Mac and needs approval again (§4.7).
    func pairingRequested(_ c: PeerConnection) {
        guard let id = c.peerHello?.deviceId, active[id] === c else { return }
        pending[c.id] = c
        detach(id)
        publish()
    }

    func connectionClosed(_ c: PeerConnection, reason: String) {
        pending[c.id] = nil
        if state.pairing?.connectionId == c.id { state.pairing = nil }
        if qrReservation == c.id {
            // A disconnect between proof and confirmation must not consume the whole pairing window.
            qrReservation = nil
            if !locked, (state.pairingModeUntil ?? .distantPast) > Date() { renewQR() }
        }
        if let h = c.peerHello, active[h.deviceId] === c {
            detach(h.deviceId)
            event("Disconnected from \(h.name): \(reason)")
        } else {
            publish()
        }
    }

    /// Feature messages from a phone.
    func handle(_ m: any XyncMessage, payload: Data, from c: PeerConnection) -> FeatureResult {
        guard let id = c.peerHello?.deviceId, active[id] === c else { return .notMine }
        switch m {
        case let s as SyncSnapshot:
            phoneViews[id]?.battery = s.battery
            phoneViews[id]?.dndOn = s.dnd.on
            publish()
            c.lastSnapshot = s
            for f in features where accepts(f, from: id) { f.peerSnapshot(s, from: id) }
            return .handled(nil)
        case let b as BatteryMsg:
            phoneViews[id]?.battery = BatteryView(level: b.level, charging: b.charging)
            publish()
            return .handled(nil)
        default:
            for f in features where accepts(f, from: id) {
                let r = f.handle(m, payload: payload, from: id)
                if case .notMine = r { continue }
                return r
            }
            return .notMine
        }
    }

    func acked(_ ack: Ack, pending: ActionQueue.Pending, from c: PeerConnection) {
        guard let id = c.peerHello?.deviceId else { return }
        completed(pending.message, ok: ack.ok, error: ack.error, deviceId: id)
    }

    private func expireActions() {
        for (id, q) in queues { for p in q.expired() { completed(p.message, ok: false, error: "expired", deviceId: id) } }
        if let until = state.pairingModeUntil, until <= Date() {
            endPairingMode()
            publish()
        }
    }

    // MARK: - UI actions (any thread)

    /// Whether any phone is paired, read on the server queue; `done` runs on the main queue.
    public func hasPairedPhones(_ done: @escaping @Sendable (Bool) -> Void) {
        queue.async { [pairing] in
            let any = !pairing.phones.isEmpty
            DispatchQueue.main.async { done(any) }
        }
    }

    public func startPairingMode() {
        queue.async { [self] in
            guard !locked else { Log.write("pairing mode refused: no license"); return }
            endPairingMode()
            state.pairingModeUntil = Date().addingTimeInterval(120)
            refreshAdvertisement()
            renewQR()
            event("Pairing mode on for 2 minutes")
        }
    }

    public func cancelPairingMode() {
        queue.async { [self] in
            endPairingMode()
            publish()
        }
    }

    /// Confirm the code the user looked at: `connectionId` is the prompt's (§4.8). Nothing happens if that
    /// prompt is no longer the one on screen.
    public func confirmPairing(connectionId: UUID) {
        Log.write("UI: Confirm pairing clicked")
        queue.async { [self] in
            guard let p = state.pairing, p.connectionId == connectionId else { Log.write("confirm: that code is no longer on screen"); return }
            connection(p.connectionId)?.confirmPairing()
        }
    }

    public func rejectPairing(connectionId: UUID) {
        Log.write("UI: Reject pairing clicked")
        queue.async { [self] in
            guard let p = state.pairing, p.connectionId == connectionId else { return }
            connection(p.connectionId)?.rejectPairing()
            state.pairing = nil
            publish()
        }
    }

    /// Locks or unlocks syncing for the trial / license (§4.13). Locking closes every session with
    /// `unlicensed`; after unlocking, the phones come back on their own (they keep retrying).
    public func setLocked(_ on: Bool) {
        queue.async { [self] in
            guard on != locked else { return }
            locked = on
            if on {
                endPairingMode()
                for c in pending.values where c.phase == .held || c.phase == .paired {
                    c.fail("unlicensed", "Xync's trial on this Mac has ended", reason: "no license")
                }
                for c in active.values { c.fail("unlicensed", "Xync's trial on this Mac has ended", reason: "no license") }
            }
            event(on ? "Locked: no trial or license" : "Unlocked")
        }
    }

    /// Disconnect without unpairing; lasts until `connect`, or until the user reconnects on the phone (§4.11).
    public func disconnect(deviceId: String) {
        queue.async { [self] in
            for c in Array(pending.values) where c.peerHello?.deviceId == deviceId { c.close("paused") }
            pairing.setPaused(deviceId, true)
            active[deviceId]?.fail("paused", "Disconnected on the Mac", reason: "disconnected by the user")
            event("Disconnect clicked")
        }
    }

    /// Undo `disconnect`: the phone's next try succeeds.
    public func connect(deviceId: String) {
        queue.async { [self] in
            pairing.setPaused(deviceId, false)
            event("Connect clicked")
        }
    }

    /// The user removed the phone. It's told now, or when it next connects (§4.14).
    public func forget(deviceId: String) {
        queue.async { [self] in
            pairing.forget(deviceId, tell: true)
            forgotten(deviceId)
            event("Forgot phone")
        }
    }

    /// The phone's user removed this Mac (§4.14).
    func removedByPhone(_ hello: Hello) {
        guard pairing.find(deviceId: hello.deviceId, identityPub: hello.identityPub) != nil else { return }
        pairing.forget(hello.deviceId)
        forgotten(hello.deviceId)
        event("\(hello.name) removed this Mac: forgotten here too")
    }

    private func forgotten(_ id: String) {
        revoke(id, code: "unpaired")
        if selectedDeviceId == id { select(pairing.selectedId) }
    }

    private func revoke(_ id: String, except accepted: PeerConnection? = nil, code: String = "not_paired") {
        // A feature may publish while clearing its caches. Show only the complete change.
        changingSelection = true
        defer { changingSelection = false }
        for c in Array(pending.values) where c !== accepted && c.peerHello?.deviceId == id {
            c.close("forgotten")
        }
        if let c = active[id], c !== accepted {
            if state.pairing?.connectionId == c.id { state.pairing = nil }
            active[id] = nil
            c.fail(code, "This Mac forgot the phone", reason: "forgotten")
        }
        phoneViews[id] = nil
        queues[id] = nil
        dedupes[id] = nil
        for f in features { f.forgot(id) }
    }

    public func dismissVersionWarning() {
        queue.async { [self] in state.versionMismatch = nil; publish() }
    }

    // MARK: - State

    private func event(_ text: String) {
        Log.write(text)
        publish()
    }

    private func publish() {
        guard !changingSelection else { return }
        var s = state
        s.phones = pairing.phones.map { p in
            var v = phoneViews[p.deviceId] ?? .init(deviceId: p.deviceId, name: p.name, connected: false)
            v.paused = pairing.isPaused(p.deviceId)
            return v
        }
        let cb = onState
        DispatchQueue.main.async { [weak self] in
            self?.selectionLock.withLock { self?.displayed = s.selectionID }
            cb?(s)
        }
    }
}
