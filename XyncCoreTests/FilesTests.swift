@testable import XyncCore
import XCTest

/// Real XyncServer + FilesFeature ⇄ Python reference phone, with a dropped connection mid-transfer.
final class FilesInteropTests: XCTestCase {
    private var output = ""
    private let outLock = NSLock()
    private var out: String { outLock.withLock { output } }

    private func waitUntil(_ timeout: TimeInterval, _ what: String, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > end { XCTFail("timed out: \(what)\n--- fakepeer ---\n\(out.suffix(4000))"); return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    func testSanitize() {
        XCTAssertEqual(FilesFeature.sanitize("../../etc/passwd"), "etcpasswd")
        XCTAssertEqual(FilesFeature.sanitize("..."), "file")
        XCTAssertEqual(FilesFeature.sanitize("a\nb:c/d.txt"), "abcd.txt")
    }

    func testProtocolId() {
        XCTAssertTrue(isProtocolId(newId()))
        XCTAssertTrue(isProtocolId("c0ffee00-1234-4abc-8def-001122334455"))
        XCTAssertFalse(isProtocolId("C0FFEE00-1234-4ABC-8DEF-001122334455"), "§1: lowercase")
        XCTAssertFalse(isProtocolId("c0ffee00123414abc18def1001122334455"))
        XCTAssertFalse(isProtocolId("../../../Library/LaunchAgents/evil0"))
        XCTAssertFalse(isProtocolId("c0ffee00-1234-4abc-8def-00112233445/"))
        XCTAssertFalse(isProtocolId(""))
    }

    /// §6.5: a fileId that isn't a UUID is refused before anything touches the disk (it names the partial file).
    func testOfferWithPathInFileIdIsRefused() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xync-tests-\(UUID().uuidString)")
        let downloads = tmp.appendingPathComponent("a/b/downloads")
        try FileManager.default.createDirectory(at: downloads.appendingPathComponent(".incoming"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let files = FilesFeature(directory: downloads)
        for bad in ["../../../escaped", "/tmp/escaped", "f1"] {
            let r = files.handle(FileOffer(fileId: bad, name: "x.txt", size: 3, mime: "text/plain"), payload: Data(), from: "phone")
            guard case .handled(let ack?) = r else { return XCTFail("no ack for \(bad)") }
            XCTAssertFalse(ack.ok, bad)
            XCTAssertEqual(ack.error, "rejected", bad)
        }
        let leftovers = FileManager.default.enumerator(atPath: tmp.path)?.compactMap { $0 as? String }
            .filter { $0.hasSuffix(".xyncpart") || $0.hasSuffix(".json") } ?? []
        XCTAssertEqual(leftovers, [], "nothing written anywhere")
    }

    func testBothDirectionsWithResume() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: tmp) }

        let files = FilesFeature(directory: tmp.appendingPathComponent("mac-downloads"))
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults))
        server.register(files)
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
                       "--connect", "127.0.0.1:\(state.port!)", "--state", tmp.appendingPathComponent("phone").path,
                       "--files-dir", tmp.appendingPathComponent("phone-files").path, "--drop-after-chunks", "3"]
        p.standardOutput = o; p.standardError = o; p.standardInput = i
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            self?.outLock.withLock { self?.output += s }
        }
        try p.run()
        defer { p.terminate() }
        waitUntil(8, "pairing") { state.pairing != nil }
        server.confirmPairing(connectionId: state.pairing!.connectionId)
        waitUntil(8, "connected") { state.phones.first?.connected == true }

        // phone -> Mac (the phone drops after 3 chunks, reconnects, the Mac tells it where to resume)
        var bytes = [UInt8](repeating: 0, count: 10 * FilesFeature.chunk + 4321)
        for k in bytes.indices { bytes[k] = UInt8(truncatingIfNeeded: k &* 2654435761 >> 7) }
        let src = tmp.appendingPathComponent("from phone.bin")
        try Data(bytes).write(to: src)
        i.fileHandleForWriting.write(Data("sendfile \(src.path)\n".utf8))
        waitUntil(25, "Mac received") { state.transfers.contains { !$0.outgoing && $0.state == .done } }
        let got = try XCTUnwrap(state.transfers.first { !$0.outgoing }?.url)
        XCTAssertEqual(got.lastPathComponent, "from phone.bin")
        XCTAssertEqual(try Data(contentsOf: got), Data(bytes))
        XCTAssertTrue(out.contains("dropping the connection after 3 chunks"))
        waitUntil(5, "phone saw OK") { out.contains("sent from phone.bin OK") }

        // Mac -> phone
        let macFile = tmp.appendingPathComponent("from mac.txt")
        try Data((0..<(3 * FilesFeature.chunk + 99)).map { UInt8($0 % 251) }).write(to: macFile)
        files.send([macFile])
        waitUntil(15, "phone received") { out.contains("received from mac.txt ->") }
        waitUntil(5, "Mac marked sent") { state.transfers.contains { $0.outgoing && $0.state == .done } }
        let phoneCopy = tmp.appendingPathComponent("phone-files/from mac.txt")
        XCTAssertEqual(try Data(contentsOf: phoneCopy), try Data(contentsOf: macFile))
    }
}
