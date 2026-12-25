@testable import XyncCore
import CryptoKit
import XCTest

/// Runs every fixture and vector from protocol/ (PROTOCOL.md §7).
final class ProtocolTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    static let protocolDir = root.appendingPathComponent("protocol")

    func vector(_ name: String) throws -> [String: Any] {
        let d = try Data(contentsOf: Self.protocolDir.appendingPathComponent("vectors/\(name)"))
        return try JSONSerialization.jsonObject(with: d) as! [String: Any]
    }

    func hello(_ o: Any?) throws -> Hello {
        let d = try JSONSerialization.data(withJSONObject: o!)
        return try XCTUnwrap(Wire.decode(d).message as? Hello)
    }

    func testEveryFixtureDecodesAndReencodesIdentically() throws {
        let dir = Self.protocolDir.appendingPathComponent("fixtures")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertGreaterThanOrEqual(files.count, 42)
        var covered = Set<String>()
        for f in files {
            let data = try Data(contentsOf: f)
            let decoded = try Wire.decode(data)
            let m = try XCTUnwrap(decoded.message, "\(f.lastPathComponent): no model for \(decoded.type)")
            let original = try JSONSerialization.jsonObject(with: data) as! NSDictionary
            let reencoded = try JSONSerialization.jsonObject(with: Wire.encode(m)) as! NSDictionary
            XCTAssertEqual(original, reencoded, f.lastPathComponent)
            covered.insert(decoded.type)
        }
        XCTAssertEqual(covered, Wire.knownTypes)
        XCTAssertEqual(Wire.knownTypes.count, 83)
    }

    func testUnknownTypeIgnoredAndOptionalsOmitted() throws {
        XCTAssertNil(try Wire.decode(Data(#"{"type":"future.thing","id":"x","ts":1}"#.utf8)).message)
        let json = String(decoding: try Wire.encode(PairReject()), as: UTF8.self)
        XCTAssertFalse(json.contains("null") || json.contains("reason"), json)
        XCTAssertTrue(json.contains(#""type":"pair.reject""#), json)
    }

    func testCanonicalVectors() throws {
        let v = try vector("canonical.json")
        for c in v["strings"] as! [[String: Any]] {
            let input = String(decoding: Data(hex: c["inputUtf8Hex"] as! String)!, as: UTF8.self)
            XCTAssertEqual(Data(Canon.string(input).utf8).hex, c["canonUtf8Hex"] as? String, c["name"] as? String ?? "")
        }
        for c in v["hellos"] as! [[String: Any]] {
            XCTAssertEqual(Canon.hello(try hello(c["input"])).hex, c["canonUtf8Hex"] as? String)
        }
    }

    func testHandshakeVectors() throws {
        for c in try vector("handshake.json")["cases"] as! [[String: Any]] {
            let mac = c["mac"] as! [String: Any], phone = c["phone"] as! [String: Any], e = c["expected"] as! [String: Any]
            let mh = try hello(mac["hello"]), ph = try hello(phone["hello"])
            XCTAssertEqual(Canon.hello(mh).hex, e["canonMacHex"] as? String)
            XCTAssertEqual(Canon.hello(ph).hex, e["canonPhoneHex"] as? String)
            XCTAssertEqual(SessionKeys.commit(ph).hex, e["commitHex"] as? String)
            XCTAssertEqual(Canon.transcriptInput(mh, ph).hex, e["transcriptInputHex"] as? String)
            for (me, peer, k) in [(mh, ph, mac), (ph, mh, phone)] {
                let idk = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(hex: k["identityPriv"] as! String)!)
                let ephk = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(hex: k["ephemeralPriv"] as! String)!)
                XCTAssertEqual(idk.publicKey.rawRepresentation.hex, k["identityPub"] as? String)
                let keys = try SessionKeys.derive(mine: me, peer: peer, identity: idk, ephemeral: ephk)
                XCTAssertEqual(keys.transcript.hex, e["transcriptHex"] as? String)
                XCTAssertEqual(keys.ikm.hex, e["ikmHex"] as? String)
                XCTAssertEqual(keys.macToPhone.withUnsafeBytes { Data($0) }.hex, e["keyMacToPhoneHex"] as? String)
                XCTAssertEqual(keys.phoneToMac.withUnsafeBytes { Data($0) }.hex, e["keyPhoneToMacHex"] as? String)
                XCTAssertEqual(keys.code, e["pairingCode"] as? String)
            }
            // QR pairing (§4.12)
            let qr = e["qr"] as! [String: Any]
            let secret = Data(hex: qr["secretHex"] as! String)!, transcript = Data(hex: e["transcriptHex"] as! String)!
            XCTAssertEqual(QRPairing.proof(secret: secret, transcript: transcript), qr["proof"] as? String)
            XCTAssertTrue(QRPairing.verify(qr["proof"] as! String, secret: secret, transcript: transcript))
            XCTAssertFalse(QRPairing.verify(qr["proof"] as! String, secret: Data(count: 16), transcript: transcript))
            XCTAssertEqual(QRPairing.uri(deviceId: mh.deviceId, name: mh.name, identityPub: Data(base64Encoded: mh.identityPub)!,
                                         secret: secret, addresses: ["192.168.1.20:52100", "10.0.0.5:52100"]), qr["uri"] as? String)
        }
    }

    /// Frames come out whole and in order however the network cuts them up.
    func testFramesFromAnyPieces() throws {
        let bodies = [Data([1]), Data(), Data(repeating: 7, count: 70_000), Data((0..<255).map { UInt8($0) })]
        let stream = bodies.reduce(Data()) { $0 + Framing.frame($1) }
        for piece in [1, 3, 5, 4096, 70_004, stream.count] {
            var buffer = FrameBuffer(), out: [Data] = []
            var at = 0
            while at < stream.count {
                let end = min(at + piece, stream.count)
                buffer.append(stream[at..<end]); at = end
                while let body = try buffer.next(limit: Framing.maxFrame) { out.append(body) }
            }
            XCTAssertEqual(out, bodies, "pieces of \(piece)")
        }
    }

    func testFrameVectors() throws {
        let v = try vector("frames.json")
        let keys = ["mac->phone": SymmetricKey(data: Data(hex: v["keyMacToPhoneHex"] as! String)!),
                    "phone->mac": SymmetricKey(data: Data(hex: v["keyPhoneToMacHex"] as! String)!)]
        for f in v["frames"] as! [[String: Any]] {
            let key = keys[f["direction"] as! String]!
            let ctr = UInt64((f["counter"] as! NSNumber).int64Value)
            let c = DirectionalCipher(key: key); c.counter = ctr
            XCTAssertEqual(Framing.frame(try c.seal(Data(hex: f["innerHex"] as! String)!)).hex, f["wireHex"] as? String)
            let d = DirectionalCipher(key: key); d.counter = ctr
            let wire = Data(hex: f["wireHex"] as! String)!
            let inb = try Framing.decodeInner(try d.open(wire.dropFirst(4)))
            XCTAssertEqual(inb.payload.hex, f["payloadHex"] as? String)
            let expected = f["message"] as! NSDictionary
            XCTAssertEqual(try JSONSerialization.jsonObject(with: Wire.encode(inb.message!)) as! NSDictionary, expected)
        }
        for b in v["mustFail"] as! [[String: Any]] {
            let d = DirectionalCipher(key: keys[b["direction"] as! String]!)
            d.counter = UInt64((b["counter"] as! NSNumber).int64Value)
            XCTAssertThrowsError(try d.open(Data(hex: b["wireHex"] as! String)!.dropFirst(4)), b["name"] as! String)
        }
    }

    func testQueueAndDedupe() {
        var now: Int64 = 1_000_000
        let q = ActionQueue { now }
        let a = q.add(NotifReply(key: "k", text: "hi", ts: now))
        let b = q.add(CallAction(action: "answer", ts: now))
        XCTAssertEqual(q.forResend().map(\.message.id), [a.message.id, b.message.id])
        now += 11_000
        XCTAssertEqual(q.forResend().map(\.message.id), [a.message.id], "do not dial an expired call before the timer fires")
        XCTAssertEqual(q.expired().map(\.message.id), [b.message.id])
        XCTAssertNotNil(q.ack(a.message.id))
        XCTAssertEqual(q.count, 0)

        let d = Dedupe(capacity: 2)
        guard case .new = d.check("1") else { return XCTFail() }
        d.recordAck("1", Ack(refId: "1", ok: true))
        guard case .duplicate(let ack) = d.check("1"), ack?.ok == true else { return XCTFail("ack not replayed") }
        _ = d.check("2"); _ = d.check("3")
        guard case .new = d.check("1") else { return XCTFail("oldest not evicted") }
    }
}

/// Real XyncServer ⇄ Python reference phone (tools/fakepeer.py) over loopback.
final class InteropTests: XCTestCase {
    func testPairAndReconnectWithFakePhone() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")

        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        var latest = XyncState()
        let gotPort = expectation(description: "listening")
        let gotPrompt = expectation(description: "pairing prompt")
        let gotBattery = expectation(description: "phone battery")
        var fulfilledPort = false, fulfilledPrompt = false, fulfilledBattery = false
        server.onState = { s in
            latest = s
            if s.listening, !fulfilledPort { fulfilledPort = true; gotPort.fulfill() }
            if s.pairing != nil, !fulfilledPrompt { fulfilledPrompt = true; gotPrompt.fulfill() }
            if s.phones.first?.battery?.level == 81, !fulfilledBattery { fulfilledBattery = true; gotBattery.fulfill() }
        }
        server.start()
        defer { server.stop() }
        wait(for: [gotPort], timeout: 5)
        let port = try XCTUnwrap(latest.port)
        server.startPairingMode()

        let state = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        func phone() throws -> (Process, Pipe) {
            let p = Process(), out = Pipe()
            p.executableURL = python
            p.currentDirectoryURL = ProtocolTests.root
            p.arguments = ["tools/fakepeer.py", "--as", "phone", "--auto-confirm", "--no-beacon", "--no-bonjour", "--no-prompt",
                           "--connect", "127.0.0.1:\(port)", "--state", state.path, "--name", "Fake Phone"]
            p.standardOutput = out; p.standardError = out
            try p.run()
            return (p, out)
        }
        let (p1, _) = try phone()
        defer { if p1.isRunning { p1.terminate() } }
        wait(for: [gotPrompt], timeout: 8)
        XCTAssertEqual(latest.pairing?.code.count, 6)
        server.confirmPairing(connectionId: latest.pairing!.connectionId)
        wait(for: [gotBattery], timeout: 8) // fixture snapshot: battery 81 %
        XCTAssertEqual(latest.phones.count, 1)
        XCTAssertTrue(latest.phones[0].connected)
        XCTAssertNil(latest.pairingModeUntil)

        // restart the phone: it must reconnect as a known device, no pairing prompt
        let disconnected = expectation(description: "disconnected")
        let reconnected = expectation(description: "reconnected")
        var sawDisconnect = false, sawReconnect = false
        server.onState = { s in
            latest = s
            if !sawDisconnect, s.phones.first?.connected == false { sawDisconnect = true; disconnected.fulfill() }
            if sawDisconnect, !sawReconnect, s.phones.first?.connected == true { sawReconnect = true; reconnected.fulfill() }
            XCTAssertNil(s.pairing, "known phone must not trigger pairing")
        }
        p1.terminate(); p1.waitUntilExit()
        wait(for: [disconnected], timeout: 5)
        let (p2, _) = try phone()
        defer { if p2.isRunning { p2.terminate() } }
        wait(for: [reconnected], timeout: 8)
        try? FileManager.default.removeItem(at: state)
    }
}
