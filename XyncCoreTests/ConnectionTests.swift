@testable import XyncCore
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

    /// QR pairing (§4.12): pairs with no code on either side; the same QR afterwards is refused, and so is a wrong secret.
    func testQRPairing() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults))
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

        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults))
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
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: store)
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

        // Remove on the Mac, then pair again while the phone still remembers it
        server.forget(deviceId: id)
        waitUntil(5, "removed") { state.phones.isEmpty }
        server.startPairingMode()
        waitUntil(35, "pairing prompt after removal") { state.pairing != nil }
        server.confirmPairing(connectionId: state.pairing!.connectionId)
        waitUntil(8, "connected after removal") { state.phones.first?.connected == true }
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

        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults))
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
