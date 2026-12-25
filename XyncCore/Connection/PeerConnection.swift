import CryptoKit
import Foundation
import Network

/// One phone connection on the Mac (server side): handshake (PROTOCOL.md §4.2), then a pairing or
/// paired session with ack/dedupe/liveness (§4.7–§5). Everything runs on the server's queue.
final class PeerConnection {
    enum Phase: Equatable { case awaitingCommit, awaitingHello, pairing, paired, closed
        /// Paired, but the user disconnected this phone on the Mac: waiting for its first frame (§4.11).
        case held
    }

    let id = UUID()
    let connection: NWConnection
    private let queue: DispatchQueue
    private weak var server: XyncServer?
    private let identity: IdentityStore

    private(set) var phase: Phase = .awaitingCommit
    private var frames = FrameBuffer()
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var myHello: Hello!
    private var commit: Data?
    private(set) var peerHello: Hello?
    private(set) var keys: SessionKeys?
    private var tx: DirectionalCipher?
    private var rx: DirectionalCipher?
    private(set) var authenticated = false
    private(set) var localConfirmed = false
    private(set) var remoteConfirmed = false
    private var connectedNotified = false
    private var started = Date()
    private var pairingStarted = Date()
    private var codeShown = false
    /// The phone proved it scanned this Mac's QR code (§4.12): no code to compare.
    private(set) var viaQR = false
    private var lastRx = Date()
    private var lastTx = Date()
    private var timer: DispatchSourceTimer?
    private(set) var closeReason: String?
    /// An error is on its way out; nothing the phone still sends counts.
    var lastSnapshot: SyncSnapshot?
    private var failing = false
    var ready: Bool { phase == .paired && !failing && authenticated }
    private var pingsSent: [String: Date] = [:]
    /// Last measured round trip (ping → pong), ms.
    private(set) var rttMs: Int?

    func sendPing() {
        let p = Ping()
        pingsSent[p.id] = Date()
        if pingsSent.count > 20 { pingsSent.removeAll() }
        send(p)
    }

    var remoteAddress: String {
        if case let .hostPort(host, port) = connection.endpoint {
            var h = "\(host)"
            if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) } // drop interface scope
            return "\(h):\(port)"
        }
        return "\(connection.endpoint)"
    }

    init(connection: NWConnection, queue: DispatchQueue, server: XyncServer, identity: IdentityStore) {
        self.connection = connection
        self.queue = queue
        self.server = server
        self.identity = identity
    }

    func start() {
        myHello = Hello(deviceId: identity.deviceId, name: identity.name, platform: "macos", protocolVersion: protocolVersion,
                        identityPub: identity.publicKeyBase64, ephemeralPub: ephemeral.publicKey.rawRepresentation.base64EncodedString())
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let e): self?.close("connection failed: \(e)")
            case .cancelled: self?.close("cancelled")
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    // MARK: - I/O

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.phase != .closed else { return }
            if let data, !data.isEmpty {
                self.lastRx = Date()
                self.frames.append(data)
                do {
                    while self.phase != .closed,
                          let body = try self.frames.next(limit: self.keys == nil ? Framing.maxHandshakeFrame : Framing.maxFrame) {
                        try self.handleFrame(body)
                    }
                } catch {
                    self.close("\(error)")
                    return
                }
            }
            if isComplete { self.close("connection closed by phone"); return }
            if let error { self.close("receive error: \(error)"); return }
            self.receive()
        }
    }

    private func sendPlain(_ m: any XyncMessage) {
        guard let inner = try? Framing.encodeInner(m) else { return }
        write(Framing.frame(inner))
    }

    /// Encrypted send (after the handshake).
    func send(_ m: any XyncMessage, payload: Data = Data()) {
        guard phase != .closed, !failing, let tx else { return }
        do {
            write(Framing.frame(try tx.seal(try Framing.encodeInner(m, payload: payload))))
        } catch {
            close("encrypt failed: \(error)")
        }
    }

    private func write(_ d: Data) {
        lastTx = Date()
        connection.send(content: d, completion: .contentProcessed { [weak self] error in
            if let error { self?.close("send failed: \(error)") }
        })
    }

    func close(_ reason: String) {
        guard phase != .closed else { return }
        phase = .closed
        closeReason = reason
        Log.write("conn \(remoteAddress): closed: \(reason)")
        timer?.cancel(); timer = nil
        connection.cancel()
        server?.connectionClosed(self, reason: reason)
    }

    /// Send an error (encrypted if keys exist, plaintext otherwise) and close.
    func fail(_ code: String, _ message: String? = nil, reason: String) {
        guard !failing else { return }
        let e = ErrorMsg(code: code, message: message)
        if tx != nil { send(e) } else { sendPlain(e) }
        failing = true
        // let the error go out before cancelling
        queue.asyncAfter(deadline: .now() + 0.2) { [self] in close(reason) }
    }

    // MARK: - Frames

    private func handleFrame(_ body: Data) throws {
        guard !failing else { return }
        switch phase {
        case .awaitingCommit:
            let inb = try Framing.decodeInner(body)
            if let e = inb.message as? ErrorMsg { close("phone error: \(e.code)"); return }
            guard let c = inb.message as? HelloCommit, let d = Data(base64Encoded: c.commit), d.count == 32 else {
                throw ProtocolError("expected hello.commit, got \(inb.type)")
            }
            commit = d
            Log.write("conn \(remoteAddress): hello.commit received")
            sendPlain(myHello)
            phase = .awaitingHello

        case .awaitingHello:
            let inb = try Framing.decodeInner(body)
            if let e = inb.message as? ErrorMsg { close("phone error: \(e.code)"); return }
            guard let h = inb.message as? Hello else { throw ProtocolError("expected hello, got \(inb.type)") }
            peerHello = h
            if h.protocolVersion != protocolVersion {
                server?.versionMismatch(peerVersion: h.protocolVersion, phoneName: h.name)
                fail("version_mismatch", reason: "version mismatch (phone v\(h.protocolVersion))")
                return
            }
            guard SessionKeys.commit(h) == commit else {
                fail("handshake_failed", "hello does not match hello.commit", reason: "commit mismatch")
                return
            }
            guard h.platform == "android", isProtocolId(h.deviceId), h.deviceId != identity.deviceId,
                  Data(base64Encoded: h.identityPub)?.count == 32 else {
                fail("handshake_failed", "invalid hello", reason: "invalid hello")
                return
            }
            let k = try SessionKeys.derive(mine: myHello, peer: h, identity: identity.privateKey, ephemeral: ephemeral)
            keys = k
            tx = DirectionalCipher(key: k.macToPhone)
            rx = DirectionalCipher(key: k.phoneToMac)
            let cls = server?.classify(h) ?? .reject
            Log.write("conn \(remoteAddress): hello from '\(h.name)' \(h.deviceId) -> \(cls)")
            switch cls {
            case .known: startPaired()
            case .pairing: startPairing()
            case .paused: phase = .held
            case .unlicensed:
                fail("unlicensed", "Xync's trial on this Mac has ended", reason: "no license (trial over)")
            case .removed:
                fail("unpaired", "This phone was removed on the Mac", reason: "'\(h.name)' was removed here")
            case .reject:
                fail("not_paired", "This phone is not paired with this Mac. Click \"Connect a phone\" on the Mac.",
                     reason: "unknown phone '\(h.name)' (not in pairing mode)")
            }

        case .held, .pairing, .paired:
            let plain: Data
            do {
                plain = try rx!.open(body)
            } catch {
                if !authenticated, let e = try? Framing.decodeInner(body).message as? ErrorMsg {
                    close("phone error: \(e.code)"); return
                }
                close("decryption failed"); return
            }
            if !authenticated { authenticated = true }
            let inbound = try Framing.decodeInner(plain)
            if let e = inbound.message as? ErrorMsg {
                close("phone error: \(e.code)")
                if e.code == "unpaired", let h = peerHello { server?.removedByPhone(h) }
                return
            }
            // A known phone may have lost its record. Do not promote it or flush queued work
            // before checking for its request to pair again.
            if phase != .pairing, let r = inbound.message as? PairRequest {
                server?.pairingRequested(self)
                startPairing(request: r)
                return
            }
            if phase == .held {
                switch inbound.message {
                case is SessionResume:
                    guard server?.resumed(self) == true else { close("revoked"); return }
                    startPaired()
                    notifyConnected()
                default: fail("paused", "Disconnected on the Mac", reason: "disconnected by the user")
                }
                return
            }
            notifyConnected()
            guard phase != .closed else { return }
            handle(inbound)

        case .closed:
            return
        }
    }

    /// `request`: the phone's pair.request that started it (held / paired phase), if any.
    private func startPairing(request: PairRequest? = nil) {
        connectedNotified = false
        phase = .pairing
        localConfirmed = false
        remoteConfirmed = false
        codeShown = false
        viaQR = false
        pairingStarted = Date()
        send(PairRequest())
        if let request {
            phoneRequested(request)
        } else {
            // the code only once the phone's pair.request says it's not a QR pairing, so it never flashes (§4.12)
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.phase == .pairing, !self.viaQR else { return }
                self.showCode(phoneAsked: false)
            }
        }
    }

    private func phoneRequested(_ r: PairRequest) {
        guard phase == .pairing else { return }
        guard let proof = r.proof else { showCode(phoneAsked: true); return }
        guard let k = keys, server?.checkQRProof(proof, transcript: k.transcript, connectionId: id) == true else {
            Log.write("conn \(remoteAddress): QR proof doesn't match (expired or wrong code)")
            send(PairReject(reason: "qr_invalid"))
            failing = true
            queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.close("qr_invalid") }
            return
        }
        Log.write("conn \(remoteAddress): QR proof ok, pairing without a code")
        viaQR = true
        confirmPairing()
    }

    /// `phoneAsked`: the phone's pair.request (without proof) asked for the code; otherwise the 2 s fallback,
    /// which may still turn out to be a QR pairing and so is never refused.
    private func showCode(phoneAsked: Bool) {
        guard !failing, phase == .pairing, !codeShown else { return }
        guard server?.pairingStarted(self) == true else {
            guard phoneAsked else { return }
            // another phone's code is on screen (§4.8)
            send(PairReject(reason: "busy"))
            failing = true
            queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.close("busy: another code is on screen") }
            return
        }
        codeShown = true
    }

    private func startPaired() {
        phase = .paired
        guard let server, let peer = peerHello else { return }
        send(server.snapshot(for: peer.deviceId))
    }

    private func notifyConnected() {
        guard !connectedNotified, phase == .paired, authenticated else { return }
        guard let server, let peer = peerHello, server.connectionAuthenticated(self) else {
            close("pairing revoked")
            return
        }
        connectedNotified = true
        for p in server.queue(for: peer.deviceId).forResend() {
            p.sent = true
            send(p.message, payload: p.payload)
        }
    }

    func confirmPairing() {
        Log.write("conn \(remoteAddress): local confirm (phase=\(phase), already=\(localConfirmed), phone=\(remoteConfirmed))")
        guard !failing, phase == .pairing, !localConfirmed else { return }
        localConfirmed = true
        send(PairConfirm())
        maybePaired()
        server?.pairingUpdated(self)
    }

    func rejectPairing() {
        guard phase == .pairing else { return }
        send(PairReject(reason: "user_rejected"))
        failing = true
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.close("pairing rejected on the Mac") }
    }

    private func maybePaired() {
        guard phase == .pairing, localConfirmed, remoteConfirmed, let peer = peerHello else { return }
        guard !failing, server?.paired(self, peer: peer) == true else { close("pairing revoked"); return }
        startPaired()
        notifyConnected()
    }

    private func handle(_ inb: Framing.Inbound) {
        if phase == .pairing {
            switch inb.message {
            case is PairConfirm:
                Log.write("conn \(remoteAddress): phone confirmed")
                remoteConfirmed = true
                server?.pairingUpdated(self)
                maybePaired()
            case is PairReject: close("pairing rejected on the phone")
            case let r as PairRequest: phoneRequested(r)
            case let p as Ping: send(Pong(refId: p.id))
            default: break // only pair.*, ping, pong, error while pairing
            }
            return
        }

        guard let m = inb.message, let server, let peer = peerHello else { return } // unknown type: ignore

        let policy = Policy.of(inb.type)
        let dedupe = server.dedupe(for: peer.deviceId)
        if policy.dedupe, case let .duplicate(ack) = dedupe.check(m.id) {
            if var a = ack { a.id = newId(); a.ts = nowMs(); send(a) }
            return
        }
        switch m {
        case let p as Ping: send(Pong(refId: p.id))
        case let p as Pong:
            if let t = pingsSent.removeValue(forKey: p.refId) { rttMs = Int(Date().timeIntervalSince(t) * 1000) }
        case let a as Ack:
            if let pending = server.queue(for: peer.deviceId).ack(a.refId) { server.acked(a, pending: pending, from: self) }
        default:
            var ack: Ack?
            switch server.handle(m, payload: inb.payload, from: self) {
            case .deferred: return
            case .handled(let a): ack = a
            case .notMine: ack = nil
            }
            if policy.ack {
                let a = ack ?? Ack(refId: m.id, ok: false, error: "unsupported")
                if policy.dedupe { dedupe.recordAck(m.id, a) }
                send(a)
            }
        }
    }

    // MARK: - Liveness (§5.1)

    private func tick() {
        let now = Date()
        switch phase {
        case .awaitingCommit, .awaitingHello, .held:
            if now.timeIntervalSince(started) > 10 { close("handshake timeout") }
        case .pairing:
            if now.timeIntervalSince(pairingStarted) > 120 { fail("pairing_timeout", reason: "pairing timed out"); return }
            fallthrough
        case .paired:
            if now.timeIntervalSince(lastRx) > 30 { close("no data from the phone for 30s"); return }
            if now.timeIntervalSince(lastTx) > 10 { sendPing() }
        case .closed:
            break
        }
    }
}
