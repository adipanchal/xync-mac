@testable import XyncCore
import XCTest

/// Real XyncServer + PlayerFeature ⇄ Python reference phone playing the player.state fixture (§6.14).
final class PlayerInteropTests: XCTestCase {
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

    func testStateArtworkAndControls() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: tmp) }
        let art = Data((0..<4000).map { UInt8($0 % 241) })
        try art.write(to: tmp.appendingPathComponent("art.jpg"))

        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        let player = PlayerFeature()
        server.register(player)
        var now: NowPlaying?
        var updates = 0
        var volume: Int?
        player.onVolume = { v in DispatchQueue.main.async { volume = v } }
        player.onChange = { p in DispatchQueue.main.async { now = p; updates += 1 } }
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
                       "--connect", "127.0.0.1:\(state.port!)", "--state", tmp.appendingPathComponent("state").path,
                       "--player", tmp.appendingPathComponent("art.jpg").path]
        p.standardOutput = o; p.standardError = o; p.standardInput = i
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            self?.outLock.withLock { self?.output += s }
        }
        try p.run()
        defer { p.terminate() }
        waitUntil(8, "pairing") { state.pairing != nil }
        server.confirmPairing(connectionId: state.pairing!.connectionId)

        // the phone sends what it plays when the session starts, with the artwork
        waitUntil(8, "player.state") { now != nil }
        XCTAssertEqual(now?.title, "Weightless")
        XCTAssertEqual(now?.appName, "Spotify")
        XCTAssertEqual(now?.playing, true)
        XCTAssertEqual(now?.durationMs, 485_000)
        XCTAssertEqual(now?.volume, 40)
        XCTAssertEqual(now?.artwork, art)
        XCTAssertTrue(now?.can("next") == true && now?.can("play") == false)
        let pos = now!.position(at: now!.since.addingTimeInterval(2))
        XCTAssertEqual(pos, 61_250 + 2000)

        // pause: shown at once, confirmed by the phone; the artwork is kept although not sent again
        player.pause()
        waitUntil(5, "paused") { now?.playing == false && now?.can("play") == true }
        XCTAssertEqual(now?.artwork, art)
        let frozen = now!.positionMs
        XCTAssertEqual(now!.position(at: Date().addingTimeInterval(10)), frozen)

        // seek and volume
        player.seek(toMs: 200_000)
        waitUntil(5, "seek") { now?.positionMs == 200_000 }
        player.setVolume(70)
        player.setVolume(71)
        player.setVolume(72)
        waitUntil(5, "volume") { out.contains("\"volume\": 72") && now?.volume == 72 && volume == 72 }

        // next track: a new artKey, but the fakepeer sends the same file as its art
        player.next()
        waitUntil(5, "next") { now?.title == "Track 2" }
        XCTAssertEqual(now?.positionMs, 0)
        XCTAssertNotNil(now?.artwork)

        // nothing playing any more
        i.fileHandleForWriting.write(Data("send player.state.inactive\n".utf8))
        waitUntil(5, "inactive") { now == nil && volume == nil }
        player.setVolume(10) // an older phone app: no volume without a player

        // nothing playing, but the phone's volume can be changed
        i.fileHandleForWriting.write(Data("send player.state.inactive.volume\n".utf8))
        waitUntil(5, "idle volume") { now == nil && volume == 35 }
        player.setVolume(51)
        waitUntil(5, "idle volume sent") { out.contains("\"volume\": 51") && volume == 51 }
        XCTAssertFalse(out.contains("\"volume\": 10,") || out.contains("\"volume\": 10}"), out)
        XCTAssertFalse(out.contains("FAILED"), out)
    }

    func testClock() {
        XCTAssertEqual(NowPlaying(deviceId: "d", playing: true, positionMs: 1000, durationMs: 3000, speed: 2, actions: [], since: Date(timeIntervalSince1970: 0))
            .position(at: Date(timeIntervalSince1970: 5)), 3000, "stops at the end")
    }

    func testExtremeMediaTimesAreClamped() {
        let start = Date()
        let track = NowPlaying(deviceId: "d", playing: true, positionMs: Int64.max, durationMs: Int64.max,
                               speed: .greatestFiniteMagnitude, actions: [], since: start)
        XCTAssertEqual(track.position(at: start.addingTimeInterval(1)), Int64.max)
        XCTAssertEqual(track.position(at: start.addingTimeInterval(-1)), 0)
        XCTAssertEqual(track.position(atFraction: 1), Int64.max)
        XCTAssertEqual(track.position(atFraction: -.infinity), 0)
    }
}
