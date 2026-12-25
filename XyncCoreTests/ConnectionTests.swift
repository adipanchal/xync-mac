@testable import XyncCore
import Network
import XCTest

/// Real XyncServer ⇄ Python reference phone (fakepeer): removing, pairing again, and disconnecting without unpairing (§4.11).
final class ConnectionInteropTests: XCTestCase {
    private var output = ""
    private let outLock = NSLock()
    private var out: String { outLock.withLock { output } }

    private func waitUntil(_ timeout: TimeInterval, _ what: String, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > end { XCTFail("timed out: \(what)\n--- fakepeer ---\n\(out)"); return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    func testStopClearsPairingAndRestartsListener() {
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        defer { server.stop() }
        var state = XyncState()
        server.onState = { state = $0 }
        server.start()
        server.startPairingMode()
        waitUntil(5, "pairing available") { state.listening && state.pairingQR != nil }
        server.stop()
        waitUntil(3, "stopped") { !state.listening }
        XCTAssertNil(state.port)
        XCTAssertNil(state.pairingQR)
        XCTAssertNil(state.pairingModeUntil)
        server.start()
        waitUntil(5, "listening again") { state.listening && state.port != nil }
        XCTAssertNil(state.pairingQR)
    }

    /// QR pairing (§4.12): pairs with no code on either side; the same QR afterwards is refused, and so is a wrong secret.
    func testQRPairing() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        var state = XyncState()
        var sawCode = false
        server.onState = { state = $0; if $0.pairing != nil { sawCode = true } }
        server.start()
        defer { server.stop() }
        waitUntil(5, "listening") { state.listening }
        server.startPairingMode()
        waitUntil(5, "QR") { state.pairingQR != nil }
        // loopback instead of the LAN addresses (firewalls on dev Macs)
        let uri = state.pairingQR!.replacingOccurrences(of: #"&a=[^&]*$"#, with: "&a=127.0.0.1:\(state.port!)", options: .regularExpression)

        func phone(_ uri: String) throws -> Process {
            let p = Process(), o = Pipe()
            p.executableURL = python
            p.currentDirectoryURL = ProtocolTests.root
            p.arguments = ["tools/fakepeer.py", "--as", "phone", "--ephemeral", "--no-beacon", "--no-bonjour", "--no-prompt",
                           "--qr", uri, "--name", "QR Phone"]
            p.standardOutput = o; p.standardError = o
            o.fileHandleForReading.readabilityHandler = { [weak self] h in
                let s = String(decoding: h.availableData, as: UTF8.self)
                self?.outLock.withLock { self?.output += s }
            }
            try p.run()
            return p
        }

        let good = try phone(uri)
        defer { good.terminate() }
        waitUntil(10, "paired by QR") { state.phones.first?.connected == true }
        XCTAssertFalse(sawCode, "a QR pairing never shows the code")
        XCTAssertNil(state.pairingQR, "the QR is used once")
        XCTAssertNil(state.pairingModeUntil)

        let again = try phone(uri)
        defer { again.terminate() }
        waitUntil(10, "old QR refused") { out.contains("This QR code has expired") }
        XCTAssertEqual(state.phones.count, 1)

        server.startPairingMode()
        waitUntil(5, "new QR") { state.pairingQR != nil }
        let wrong = uri.replacingOccurrences(of: #"&s=[^&]*"#, with: "&s=AAAAAAAAAAAAAAAAAAAAAA", options: .regularExpression)
            .replacingOccurrences(of: #"&a=[^&]*$"#, with: "&a=127.0.0.1:\(state.port!)", options: .regularExpression)
        let bad = try phone(wrong)
        defer { bad.terminate() }
        waitUntil(10, "wrong secret refused") { out.contains("qr_invalid") }
        XCTAssertEqual(state.phones.count, 1)
    }

    /// §4.8 one code at a time: a second phone asking to pair while a code is on screen is refused with
    /// `busy` and never replaces that code; Confirm acts only on the connection whose code was shown.
    func testSecondPhoneCannotReplaceTheCodeOnScreen() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        var state = XyncState()
        server.onState = { state = $0 }
        server.start()
        defer { server.stop() }
        waitUntil(5, "listening") { state.listening }

        func phone(_ name: String) throws -> Process {
            let p = Process(), o = Pipe()
            p.executableURL = python
            p.currentDirectoryURL = ProtocolTests.root
            p.arguments = ["tools/fakepeer.py", "--as", "phone", "--ephemeral", "--auto-confirm", "--no-beacon", "--no-bonjour",
                           "--no-prompt", "--connect", "127.0.0.1:\(state.port!)", "--name", name]
            p.standardOutput = o; p.standardError = o
            o.fileHandleForReading.readabilityHandler = { [weak self] h in
                let s = String(decoding: h.availableData, as: UTF8.self)
                self?.outLock.withLock { self?.output += s }
            }
            try p.run()
            return p
        }

        server.startPairingMode()
        let real = try phone("Real Phone")
        defer { real.terminate() }
        waitUntil(8, "code on screen") { state.pairing != nil }
        let shown = state.pairing!
        XCTAssertEqual(shown.phoneName, "Real Phone")

        let intruder = try phone("Intruder")
        defer { intruder.terminate() }
        waitUntil(8, "intruder refused") { (state.pairing?.othersTried ?? 0) >= 1 && out.contains("busy") }
        XCTAssertEqual(state.pairing?.connectionId, shown.connectionId, "the code on screen stays the real phone's")
        XCTAssertEqual(state.pairing?.phoneName, "Real Phone")
        XCTAssertEqual(state.pairing?.code, shown.code)

        // a click meant for some other prompt does nothing
        server.confirmPairing(connectionId: UUID())
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(state.phones.count, 0)

        server.confirmPairing(connectionId: shown.connectionId)
        waitUntil(8, "real phone paired") { state.phones.first?.connected == true }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5)) // the intruder keeps retrying
        XCTAssertEqual(state.phones.map(\.name), ["Real Phone"])
    }

    func testDisconnectReconnectAndRemove() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let stateDir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: stateDir) }

        let store = PairingStore(defaults: defaults)
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: store, advertises: false)
        var state = XyncState()
        server.onState = { state = $0 }
        server.start()
        defer { server.stop() }
        waitUntil(5, "listening") { state.listening }

        let p = Process(), o = Pipe(), i = Pipe()
        p.executableURL = python
        p.currentDirectoryURL = ProtocolTests.root
        p.arguments = ["tools/fakepeer.py", "--as", "phone", "--auto-confirm", "--no-beacon", "--no-bonjour",
                       "--connect", "127.0.0.1:\(state.port!)", "--state", stateDir.path, "--name", "Fake Phone"]
        p.standardOutput = o; p.standardError = o; p.standardInput = i
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            self?.outLock.withLock { self?.output += s }
        }
        func say(_ cmd: String) { i.fileHandleForWriting.write(Data((cmd + "\n").utf8)) }
        server.startPairingMode()
        try p.run()
        defer { p.terminate() }
        waitUntil(8, "pairing prompt") { state.pairing != nil }
        server.confirmPairing(connectionId: state.pairing!.connectionId)
        waitUntil(8, "connected") { state.phones.first?.connected == true }
        let id = state.phones[0].deviceId

        // Disconnect: the phone stays paired, and its automatic retries don't get in
        server.disconnect(deviceId: id)
        waitUntil(5, "disconnected") { state.phones.first?.connected == false && state.phones.first?.paused == true }
        waitUntil(8, "a retry was refused") { out.components(separatedBy: "peer error: paused").count >= 3 }
        XCTAssertEqual(state.phones.first?.connected, false)
        XCTAssertTrue(PairingStore(defaults: defaults).isPaused(id), "remembered after a restart")

        // Connect on the Mac: the next retry succeeds
        server.connect(deviceId: id)
        waitUntil(35, "connected again") { state.phones.first?.connected == true }
        XCTAssertEqual(state.phones.first?.paused, false)

        // Disconnect on the Mac, then Reconnect on the phone
        server.disconnect(deviceId: id)
        waitUntil(5, "disconnected again") { state.phones.first?.connected == false }
        say("resume")
        waitUntil(10, "reconnected from the phone") { state.phones.first?.connected == true }
        XCTAssertEqual(state.phones.first?.paused, false)

        // Disconnected here and removed on the phone: pairing again from the phone works without "Connect"
        server.disconnect(deviceId: id)
        waitUntil(5, "disconnected before re-pairing") { state.phones.first?.connected == false }
        say("forget")
        say("pair")
        waitUntil(35, "pairing prompt again") { state.pairing != nil }
        server.confirmPairing(connectionId: state.pairing!.connectionId)
        waitUntil(8, "paired again") { state.phones.first?.connected == true }
        XCTAssertEqual(state.phones.first?.paused, false)

        // Remove on the Mac: the phone forgets it too (§4.14), and pairing again starts afresh
        func told() -> Int { out.components(separatedBy: "removed this device: forgotten here too").count - 1 }
        func pairAgain(_ what: String) {
            say("pair")
            server.startPairingMode()
            waitUntil(35, "pairing prompt \(what)") { state.pairing != nil }
            server.confirmPairing(connectionId: state.pairing!.connectionId)
            waitUntil(8, "connected \(what)") { state.phones.first?.connected == true }
        }
        server.forget(deviceId: id)
        waitUntil(5, "removed") { state.phones.isEmpty }
        waitUntil(5, "the phone forgot the Mac") { told() == 1 }
        pairAgain("after removal")

        // Remove on the Mac while the phone is away: it's told when it comes back
        server.disconnect(deviceId: id)
        waitUntil(5, "phone away") { state.phones.first?.connected == false }
        server.forget(deviceId: id)
        waitUntil(5, "removed while away") { state.phones.isEmpty }
        XCTAssertEqual(told(), 1)
        waitUntil(35, "the phone forgot the Mac once back") { told() == 2 }
        pairAgain("after removal while away")

        // Remove on the phone: gone here too
        say("remove")
        waitUntil(8, "removed by the phone") { state.phones.isEmpty }
        XCTAssertTrue(PairingStore(defaults: defaults).phones.isEmpty, "also after a restart")
        pairAgain("after removal on the phone")

        // ...also while it's disconnected here (held, §4.11)
        server.disconnect(deviceId: id)
        waitUntil(5, "held") { state.phones.first?.connected == false }
        say("remove")
        waitUntil(35, "removed by a held phone") { state.phones.isEmpty }
    }

    /// No trial and no license (§4.13): the open session ends with `unlicensed`, retries are turned away,
    /// pairing mode doesn't start, and once unlocked the phone comes back by itself.
    func testLockedWithoutLicense() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let stateDir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: stateDir) }

        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        var state = XyncState()
        server.onState = { state = $0 }
        server.start()
        defer { server.stop() }
        waitUntil(5, "listening") { state.listening }

        let p = Process(), o = Pipe()
        p.executableURL = python
        p.currentDirectoryURL = ProtocolTests.root
        p.arguments = ["tools/fakepeer.py", "--as", "phone", "--auto-confirm", "--no-beacon", "--no-bonjour",
                       "--connect", "127.0.0.1:\(state.port!)", "--state", stateDir.path, "--name", "Fake Phone"]
        p.standardOutput = o; p.standardError = o
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            self?.outLock.withLock { self?.output += s }
        }
        server.startPairingMode()
        try p.run()
        defer { p.terminate() }
        waitUntil(8, "pairing prompt") { state.pairing != nil }
        server.confirmPairing(connectionId: state.pairing!.connectionId)
        waitUntil(8, "connected") { state.phones.first?.connected == true }

        server.setLocked(true)
        waitUntil(5, "closed") { state.phones.first?.connected == false }
        waitUntil(10, "retries turned away") { out.components(separatedBy: "peer error: unlicensed").count >= 3 }
        XCTAssertEqual(state.phones.count, 1, "stays paired")
        XCTAssertEqual(state.phones.first?.connected, false)
        server.startPairingMode()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertNil(state.pairingModeUntil, "no pairing while locked")

        server.setLocked(false)
        waitUntil(35, "back by itself") { state.phones.first?.connected == true }
    }
}

final class SecurityBoundaryTests: XCTestCase {
    private let suite = "xync-tests-" + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private lazy var pairing = PairingStore(defaults: defaults)
    private lazy var server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: pairing, advertises: false)

    override func tearDown() {
        server.stop()
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func phone(_ id: String) -> Hello {
        Hello(deviceId: id, name: id, platform: "android", protocolVersion: protocolVersion, identityPub: "key-" + id, ephemeralPub: "")
    }

    func testUnauthenticatedNameAndForgottenRetry() {
        pairing.save(phone("a"))
        server.queue.sync {
            var hello = phone("a")
            hello.name = "other"
            _ = server.classify(hello)
            XCTAssertEqual(pairing.phones.first?.name, "a")
            server.sendAction(SmsSend(address: "100", body: "old"), to: "a")
            XCTAssertEqual(server.queue(for: "a").forResend().count, 1)
        }
        server.forget(deviceId: "a")
        server.queue.sync {
            server.sendAction(SmsSend(address: "100", body: "late"), to: "a")
            pairing.save(phone("a"))
            XCTAssertTrue(server.queue(for: "a").forResend().isEmpty)
        }
    }

    func testRemovedPhoneIsToldUntilPairedAgain() {
        pairing.save(phone("a"))
        XCTAssertEqual(server.queue.sync { server.classify(phone("a")) }, .known)
        server.forget(deviceId: "a")
        server.queue.sync {
            XCTAssertEqual(server.classify(phone("a")), .removed)
            var other = phone("a")
            other.identityPub = "another key"
            XCTAssertEqual(server.classify(other), .reject, "only the phone itself")
            XCTAssertEqual(server.classify(phone("b")), .reject)
            server.removedByPhone(other)
            pairing.save(phone("a"))
            server.removedByPhone(other)
            XCTAssertEqual(server.classify(phone("a")), .known, "another key can't remove it")
            server.removedByPhone(phone("a"))
            XCTAssertEqual(server.classify(phone("a")), .reject, "it already knows")
        }
    }

    func testSameThreadOnTwoPhonesAndStaleSelection() {
        pairing.save(phone("a"))
        pairing.save(phone("b"))
        let sms = SmsFeature()
        let before = server.displayedSelection
        server.register(sms)
        let updated = expectation(description: "isolated thread")
        server.onState = { state in
            guard let thread = state.sms.threads.first else { return }
            XCTAssertEqual(thread.addresses, ["b"])
            XCTAssertEqual(thread.snippet, "from b")
            updated.fulfill()
        }
        server.queue.sync {
            for id in ["b", "a"] {
                let msg = SmsMessage(msgId: id, threadId: "7", address: id, body: "from " + id, date: 1, box: "inbox", read: false)
                _ = sms.handle(SmsReceived(message: msg), payload: Data(), from: id)
            }
        }
        wait(for: [updated], timeout: 2)
        server.selectPhone("a")
        server.forSelection(before) { XCTFail("old UI selection reached another phone") }
        sms.send(to: "b", body: "stale reply", threadId: "7", selection: before)
        server.queue.sync {
            XCTAssertEqual(server.selectedDeviceId, "a")
            XCTAssertTrue(server.queue(for: "a").forResend().isEmpty)
            XCTAssertTrue(server.queue(for: "b").forResend().isEmpty)
        }
    }

    func testDisabledClipboardAndNewPhoneHaveNoPreviousMetadata() {
        pairing.save(phone("a"))
        pairing.save(phone("b"))
        let pb = FakePasteboard()
        let clipboard = ClipboardSync(pasteboard: pb, defaults: defaults)
        server.register(clipboard)
        server.queue.sync {
            pb.userCopies("private")
            clipboard.poll()
            XCTAssertNotNil(server.snapshot(for: "b").clipboard)
            XCTAssertNil(server.snapshot(for: "a").clipboard)
        }
        clipboard.setEnabled(false)
        server.queue.sync { XCTAssertNil(server.snapshot(for: "b").clipboard) }
        clipboard.setEnabled(true)
        server.queue.sync {
            XCTAssertNil(server.snapshot(for: "b").clipboard)
            pb.userCopies("second")
            clipboard.poll()
        }
        server.selectPhone("a")
        server.queue.sync { XCTAssertNil(server.snapshot(for: "a").clipboard) }
    }

    func testQRReservedBeforePairConfirmation() throws {
        let shown = expectation(description: "QR displayed")
        let renewed = expectation(description: "QR renewed after an interrupted scan")
        var qr: String?
        server.onState = { s in
            if let qr, let next = s.pairingQR, next != qr { renewed.fulfill() }
            if qr == nil, let uri = s.pairingQR { qr = uri; shown.fulfill() }
        }
        server.startPairingMode()
        wait(for: [shown], timeout: 2)
        let encoded = try XCTUnwrap(URLComponents(string: try XCTUnwrap(qr))?.queryItems?.first { $0.name == "s" }?.value)
        let secret = try XCTUnwrap(Data(base64Encoded: encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "=="))
        let transcript = Data("synthetic".utf8)
        let proof = QRPairing.proof(secret: secret, transcript: transcript)
        server.queue.sync {
            let peer = PeerConnection(connection: NWConnection(host: "127.0.0.1", port: 1, using: .tcp),
                                      queue: server.queue, server: server, identity: server.identity)
            XCTAssertTrue(server.checkQRProof(proof, transcript: transcript, connectionId: peer.id))
            XCTAssertFalse(server.checkQRProof(proof, transcript: transcript, connectionId: UUID()))
            server.connectionClosed(peer, reason: "interrupted scan")
            XCTAssertFalse(server.checkQRProof(proof, transcript: transcript, connectionId: UUID()))
        }
        wait(for: [renewed], timeout: 2)
        server.cancelPairingMode()
    }

    func testOfflineDeferredAckAvailableOnRetry() {
        pairing.save(phone("a"))
        let done = FileDone(fileId: newId(), sha256: "hash")
        server.queue.sync {
            let dedupe = server.dedupe(for: "a")
            guard case .new = dedupe.check(done.id) else { return XCTFail("new action marked duplicate") }
            server.sendDeferredAck(Ack(refId: done.id, ok: true), to: "a")
            guard case .duplicate(let result) = dedupe.check(done.id) else { return XCTFail("lost action") }
            XCTAssertEqual(result?.refId, done.id)
            XCTAssertEqual(result?.ok, true)
        }
    }

    func testCallsAndPlaybackFollowLivePhoneAndClearAfterDisconnect() {
        pairing.save(phone("a"))
        pairing.save(phone("b"))
        let calls = CallsFeature(), player = PlayerFeature()
        var latest: NowPlaying?
        player.onChange = { latest = $0 }
        let switched = expectation(description: "fresh call on a")
        let removed = expectation(description: "disconnected call gone")
        var displayedCall = false
        server.onState = { s in
            guard s.selectedDeviceId == "a" else { return }
            if !displayedCall {
                XCTAssertEqual(s.call?.number, "123")
                XCTAssertEqual(s.call?.state, .active)
                displayedCall = true
                switched.fulfill()
            } else if s.call == nil { removed.fulfill() }
        }
        server.register(calls)
        server.register(player)
        server.queue.sync {
            XCTAssertTrue(calls.handlesAllPhones)
            XCTAssertTrue(player.handlesAllPhones)
            calls.peerSnapshot(SyncSnapshot(notifications: [], dnd: DndView(on: false),
                                            call: CallView(state: "ringing", number: "123")), from: "a")
            _ = calls.handle(CallState(state: "active", number: "123"), payload: Data(), from: "a")
            for id in ["b", "a"] {
                let song = PlayerState(active: true, title: id, artKey: "same", payloadSize: 1)
                _ = player.handle(song, payload: Data(id.utf8), from: id)
            }
            XCTAssertEqual(latest?.deviceId, "b")
        }
        server.selectPhone("a")
        wait(for: [switched], timeout: 2)
        server.queue.sync {
            XCTAssertEqual(latest?.deviceId, "a")
            XCTAssertEqual(latest?.artwork, Data("a".utf8))
            calls.disconnected("a")
            player.disconnected("a")
            XCTAssertNil(latest)
        }
        wait(for: [removed], timeout: 2)
        server.onState = nil
        server.forget(deviceId: "a")
        server.queue.sync { XCTAssertEqual(latest?.deviceId, "b") }
    }

    func testWrongOwnerAndSizeCannotGrowPartial() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let files = FilesFeature(directory: tmp)
        let id = newId()
        let offer = FileOffer(fileId: id, name: "one", size: 1, mime: "text/plain")
        func ack(_ m: any XyncMessage, _ from: String, _ data: Data = Data()) -> Bool {
            guard case .handled(let a?) = files.handle(m, payload: data, from: from) else { return false }
            return a.ok
        }
        server.queue.sync {
            files.attach(to: server)
            XCTAssertTrue(ack(offer, "a"))
            XCTAssertFalse(ack(offer, "b"))
            let chunk = FileChunk(fileId: id, offset: 0, payloadSize: 1)
            XCTAssertFalse(ack(chunk, "b", Data([1])))
            XCTAssertFalse(ack(FileChunk(fileId: id, offset: 0, payloadSize: 2), "a", Data([1, 2])))
            XCTAssertTrue(ack(chunk, "a", Data([42])))
            XCTAssertFalse(ack(FileChunk(fileId: id, offset: 1, payloadSize: 1), "a", Data([2])))
            files.forgot("a")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tmp.appendingPathComponent(".incoming").path), [])
    }
}
