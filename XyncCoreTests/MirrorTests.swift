@testable import XyncCore
import XCTest

final class H264DecoderTests: XCTestCase {
    static let video = ProtocolTests.root.appendingPathComponent("tools/testdata/mirror-320x640.h264")

    /// Access units split at AUD NALs (like the phone sends them).
    static func accessUnits() throws -> [Data] {
        let data = try Data(contentsOf: video)
        var units: [Data] = [], cur = Data()
        for nal in H264Decoder.nalUnits(data) where !nal.isEmpty {
            if nal[nal.startIndex] & 0x1F == 9, !cur.isEmpty { units.append(cur); cur = Data() }
            cur.append(contentsOf: [0, 0, 0, 1]); cur.append(nal)
        }
        if !cur.isEmpty { units.append(cur) }
        return units
    }

    func testDecodesEveryFrameOfARealStream() throws {
        let units = try Self.accessUnits()
        XCTAssertEqual(units.count, 60)
        let d = H264Decoder()
        var errors = 0, width = 0
        d.onError = { errors += 1 }
        d.onFrame = { width = CVPixelBufferGetWidth($0) }
        for (i, u) in units.enumerated() { XCTAssertTrue(d.decode(annexB: u, ptsUs: Int64(i) * 33_333)) }
        let end = Date().addingTimeInterval(5)
        while d.decodedFrames < 60, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(d.decodedFrames, 60)
        XCTAssertEqual(errors, 0)
        XCTAssertEqual(d.dimensions?.width, 320); XCTAssertEqual(d.dimensions?.height, 640)
        XCTAssertEqual(width, 320)
    }

    func testFramesBeforeAKeyframeAskForOne() throws {
        let units = try Self.accessUnits()
        let d = H264Decoder()
        var errors = 0
        d.onError = { errors += 1 }
        XCTAssertFalse(d.decode(annexB: units[5], ptsUs: 0)) // P-frame without SPS/PPS
        XCTAssertGreaterThan(errors, 0)
        XCTAssertTrue(d.decode(annexB: units[0], ptsUs: 0))  // keyframe carries SPS/PPS: recovers
    }

    func testDecodesAgainAfterInvalidate() throws {
        let units = try Self.accessUnits()
        let d = H264Decoder()
        for (i, u) in units.prefix(10).enumerated() { d.decode(annexB: u, ptsUs: Int64(i)) }
        d.invalidate() // a new mirroring session with the same SPS/PPS
        XCTAssertNil(d.dimensions)
        for (i, u) in units.prefix(10).enumerated() { XCTAssertTrue(d.decode(annexB: u, ptsUs: Int64(i))) }
        let end = Date().addingTimeInterval(3)
        while d.decodedFrames < 20, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(d.decodedFrames, 20)
    }

    func testNalSplitting() {
        let nals = H264Decoder.nalUnits(Data([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 4, 5]))
        XCTAssertEqual(nals, [Data([0x67, 1, 2]), Data([0x68, 3]), Data([0x65, 4, 5])])
    }

    func testMirrorSizesAreBoundedInEitherOrientation() {
        XCTAssertTrue(MirrorInfo.validSize(width: 880, height: 1920))
        XCTAssertTrue(MirrorInfo.validSize(width: 1920, height: 880))
        XCTAssertFalse(MirrorInfo.validSize(width: 320, height: 0))
        XCTAssertFalse(MirrorInfo.validSize(width: Int.max, height: 640))
        XCTAssertFalse(MirrorInfo.validSize(width: 1920, height: 1920))
    }
}

/// Real XyncServer + MirrorFeature ⇄ Python phone streaming a real H.264 file.
final class MirrorInteropTests: XCTestCase {
    private var output = ""
    private let outLock = NSLock()
    private var out: String { outLock.withLock { output } }

    private func waitUntil(_ timeout: TimeInterval, _ what: String, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > end { XCTFail("timed out: \(what)\n--- fakepeer ---\n\(out.suffix(3000))"); return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    /// The phone logged receiving `type` with all `parts` (Swift's JSON key order varies per run).
    private func received(_ type: String, _ parts: String...) -> Bool {
        out.split(separator: "\n").contains { l in l.contains("<- \(type) ") && parts.allSatisfy { l.contains($0) } }
    }

    func testStreamDecodeInputAndStop() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: tmp) }

        // two dragged files with the same name
        let photos = try (0..<2).map { i in
            let dir = tmp.appendingPathComponent("photos\(i)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = dir.appendingPathComponent("beach.jpg")
            try Data(repeating: UInt8(i + 1), count: 300_000 + i).write(to: f)
            return f
        }
        let files = FilesFeature(directory: tmp.appendingPathComponent("downloads"))
        let mirror = MirrorFeature(files: files, dragFolder: tmp.appendingPathComponent("dragged"))
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        server.register(files)
        server.register(mirror)
        var state = XyncState()
        server.onState = { state = $0 }
        server.start()
        defer { server.stop() }
        waitUntil(5, "listening") { state.listening }
        server.startPairingMode()

        let p = Process(), o = Pipe(), i = Pipe()
        p.executableURL = python
        p.currentDirectoryURL = ProtocolTests.root
        p.arguments = ["tools/fakepeer.py", "--as", "phone", "--auto-confirm", "--no-beacon", "--no-bonjour",
                       "--connect", "127.0.0.1:\(state.port!)", "--state", tmp.path,
                       "--mirror-file", H264DecoderTests.video.path, "--mirror-size", "320x640", "--mirror-busy-once",
                       "--drag-file", photos[0].path, "--drag-file", photos[1].path]
        p.standardOutput = o; p.standardError = o; p.standardInput = i
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            self?.outLock.withLock { self?.output += s }
        }
        try p.run()
        defer { p.terminate() }
        func say(_ cmd: String) { i.fileHandleForWriting.write(Data((cmd + "\n").utf8)) }
        waitUntil(8, "pairing") { state.pairing != nil }
        server.confirmPairing(connectionId: state.pairing!.connectionId)
        waitUntil(8, "connected") { state.phones.first?.connected == true }

        // the phone first says it's busy (a session from before a reconnect): the Mac ends that one and retries
        mirror.start()
        waitUntil(5, "streaming") { state.mirror.status == .streaming }
        XCTAssertTrue(received("mirror.stop", #""reason": "restart""#))
        mirror.start() // already on: nothing happens
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(state.mirror.status, .streaming)
        XCTAssertEqual(out.split(separator: "\n").filter { $0.contains("<- mirror.start ") }.count, 2)
        XCTAssertEqual(state.mirror.width, 320); XCTAssertEqual(state.mirror.height, 640)
        XCTAssertTrue(state.mirror.canControl)
        waitUntil(8, "frames decoded") { mirror.decoder.decodedFrames >= 45 }
        waitUntil(3, "fps measured") { state.mirror.fps >= 15 }

        mirror.tap(x: 0.25, y: 0.75)
        mirror.swipe(x1: 0.5, y1: 0.8, x2: 0.5, y2: 0.2, durationMs: 300)
        mirror.key("home")
        waitUntil(5, "input reached the phone") {
            received("input.tap", #""x": 0.25"#, #""y": 0.75"#) && received("input.swipe", #""durationMs": 300"#)
                && received("input.key", #""key": "home""#)
        }

        // live touch: down, moves, up arrive in order
        mirror.touch("down", x: 0.5, y: 0.8)
        mirror.touch("move", x: 0.5, y: 0.5)
        mirror.touch("up", x: 0.5, y: 0.2)
        waitUntil(5, "live touch reached the phone") {
            received("input.touch", #""action": "down""#, #""y": 0.8"#) && received("input.touch", #""action": "move""#)
                && received("input.touch", #""action": "up""#, #""y": 0.2"#)
        }

        // typing: in order, long text in pieces that never split a character
        mirror.type("Kem cho?")
        mirror.edit("backspace", by: "word")
        mirror.edit("left", shift: true)
        waitUntil(5, "typing reached the phone") {
            received("input.text", #""text": "Kem cho?""#) && received("input.edit", #""action": "backspace""#, #""by": "word""#)
                && received("input.edit", #""action": "left""#, #""shift": true"#)
        }
        let texts = { self.out.split(separator: "\n").filter { $0.contains("<- input.text ") }.count }
        let typed = texts()
        mirror.type(String(repeating: "👨‍👩‍👧", count: 2_000)) // 8 UTF-16 units each
        waitUntil(5, "long text in two pieces") { texts() == typed + 2 }

        // an item dragged off the phone's screen
        var dragging = false
        mirror.onPhoneDrag = { dragging = $0 }
        say("send mirror.drag active=true")
        waitUntil(5, "told about the drag") { dragging }
        var taken: PhoneDrag?
        mirror.takeDrag { r in DispatchQueue.main.async { taken = try? r.get() } }
        waitUntil(5, "items announced") { taken != nil }
        XCTAssertEqual(taken?.items.map(\.name), ["beach.jpg", "beach.jpg"])
        var saved: [Int: URL] = [:]
        for i in 0..<2 { taken?.whenReady(i) { r in DispatchQueue.main.async { saved[i] = try? r.get() } } }
        waitUntil(10, "both files here") { saved.count == 2 }
        for i in 0..<2 {
            XCTAssertEqual(saved[i]?.lastPathComponent, "beach.jpg")
            XCTAssertEqual(try saved[i].map { try Data(contentsOf: $0) }, try Data(contentsOf: photos[i]))
            XCTAssertEqual(taken?.wait(i, timeout: 0.1), saved[i])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory.appendingPathComponent("beach.jpg").path))

        // the phone user stops sharing
        say("send mirror.stop reason=user_stopped")
        waitUntil(5, "stopped on phone") { state.mirror.status == .ended("Stopped on the phone") }
        XCTAssertFalse(state.mirror.canControl)
        XCTAssertEqual(state.mirror.width, 0)

        // start again, then the Mac closes the window
        let before = mirror.decoder.decodedFrames
        mirror.start()
        waitUntil(5, "streaming again") { state.mirror.status == .streaming }
        waitUntil(5, "decoding again after a restart") { mirror.decoder.decodedFrames >= before + 20 }
        mirror.stop()
        waitUntil(5, "phone told to stop") { out.contains("mirroring stopped by the Mac") }
        XCTAssertEqual(state.mirror.status, .idle)

        // the phone disappears while mirroring
        mirror.start()
        waitUntil(5, "streaming a third time") { state.mirror.status == .streaming }
        p.terminate()
        waitUntil(8, "noticed the phone is gone") { state.mirror.status == .ended("Connection lost") }
        XCTAssertFalse(state.mirror.canControl)
    }
}
