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

    func testCancellationBeforeOfferCountsOnlyOnTheSelectedPhone() {
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: tmp) }
        let pairing = PairingStore(defaults: defaults)
        pairing.save(Hello(deviceId: "phone", name: "phone", platform: "android",
                           protocolVersion: protocolVersion, identityPub: "key", ephemeralPub: ""))
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: pairing, advertises: false)
        let files = FilesFeature(directory: tmp)
        server.register(files)
        server.queue.sync {
            var cancelled: [String] = []
            files.addPullHandler(.init(destination: { _, _ in nil }, finished: { id, saved in
                XCTAssertNil(saved)
                cancelled.append(id)
            }))
            let batch = newId()
            let cancel = FileCancel(fileId: newId(), reason: "user_cancelled", pullId: batch)
            _ = files.handle(cancel, payload: Data(), from: "other")
            XCTAssertTrue(cancelled.isEmpty)
            _ = files.handle(cancel, payload: Data(), from: "phone")
            XCTAssertEqual(cancelled, [batch])
        }
    }

    /// Hashing a large file must not hold all of it in memory.
    func testHashingALargeFileStaysSmall() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xync-tests-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 200 << 20)
        try h.close()
        func footprint() -> Int {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return Int(info.phys_footprint)
        }
        let before = footprint()
        XCTAssertEqual(FilesFeature.sha256(of: url)?.count, 64)
        XCTAssertLessThan(footprint() - before, 50 << 20)
    }

    func testBoundedOffersAndRejectedTransfers() throws {
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let pairing = PairingStore(defaults: defaults)
        pairing.save(Hello(deviceId: "phone", name: "phone", platform: "android",
                           protocolVersion: protocolVersion, identityPub: "key", ephemeralPub: ""))
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: pairing, advertises: false)
        let files = FilesFeature(directory: tmp)
        server.register(files)
        let urls = (0..<5).map { tmp.appendingPathComponent("\($0).txt") }
        for url in urls { try Data("hi".utf8).write(to: url) }
        files.send(urls)
        try server.queue.sync {
            let queue = server.queue(for: "phone")
            func offers() -> [FileOffer] { queue.forResend().compactMap { $0.message as? FileOffer } }
            XCTAssertEqual(offers().map(\.name), ["0.txt", "1.txt"])
            let first = try XCTUnwrap(offers().first)
            _ = queue.ack(first.id)
            files.actionCompleted(first, ok: false, error: "permission_denied", deviceId: "phone")
            XCTAssertEqual(offers().map(\.name), ["1.txt", "2.txt"])
            let second = try XCTUnwrap(offers().first)
            _ = files.handle(FileAccept(fileId: second.fileId, offset: 0), payload: Data(), from: "phone")
            files.peerSnapshot(server.snapshot(for: "phone"), from: "phone")
            XCTAssertEqual(offers().count, 2, "an updated snapshot isn't a reconnect")
            files.disconnected("phone")
            files.peerSnapshot(server.snapshot(for: "phone"), from: "phone")
            XCTAssertEqual(offers().last?.fileId, second.fileId)
            XCTAssertEqual(offers().count, 3)
        }
    }

    func testReconnectRetriesAcknowledgedOfferWhenAcceptanceWasLost() throws {
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let pairing = PairingStore(defaults: defaults)
        pairing.save(Hello(deviceId: "phone", name: "phone", platform: "android",
                           protocolVersion: protocolVersion, identityPub: "key", ephemeralPub: ""))
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: pairing, advertises: false)
        let files = FilesFeature(directory: tmp)
        server.register(files)
        let urls = (0..<3).map { tmp.appendingPathComponent("\($0).txt") }
        for url in urls { try Data("hi".utf8).write(to: url) }
        files.send(urls)
        try server.queue.sync {
            let queue = server.queue(for: "phone")
            func offers() -> [FileOffer] { queue.forResend().compactMap { $0.message as? FileOffer } }
            let first = try XCTUnwrap(offers().first)
            _ = queue.ack(first.id)
            files.actionCompleted(first, ok: true, error: nil, deviceId: "phone")
            let snapshot = server.snapshot(for: "phone")
            files.peerSnapshot(snapshot, from: "phone")
            XCTAssertEqual(offers().map(\.name), ["1.txt"])
            files.disconnected("phone")
            files.peerSnapshot(snapshot, from: "phone")
            let retry = try XCTUnwrap(offers().last)
            XCTAssertEqual(retry.fileId, first.fileId)
            XCTAssertNotEqual(retry.id, first.id)
            files.disconnected("phone")
            files.peerSnapshot(snapshot, from: "phone")
            XCTAssertEqual(offers().map(\.name), ["1.txt", "0.txt"], "unacked retries stay in the action queue")
            _ = queue.ack(retry.id)
            files.actionCompleted(retry, ok: false, error: "rejected", deviceId: "phone")
            XCTAssertEqual(offers().map(\.name), ["1.txt", "2.txt"])
        }
    }

    func testCleanupPreservesUnrelatedFilesAndRefusesLinkedStagingFolder() throws {
        let fm = FileManager.default
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = fm.temporaryDirectory.appendingPathComponent(suite)
        let downloads = tmp.appendingPathComponent("downloads")
        let incoming = downloads.appendingPathComponent(".incoming")
        defer { defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: incoming, withIntermediateDirectories: true)
        let unrelated = incoming.appendingPathComponent("other.json")
        let partial = incoming.appendingPathComponent("\(newId()).xyncpart")
        for url in [unrelated, partial] {
            try Data("hello".utf8).write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        }
        let files = FilesFeature(directory: downloads)
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        server.register(files)
        server.queue.sync {}
        XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
        XCTAssertFalse(fm.fileExists(atPath: partial.path))
        let other = tmp.appendingPathComponent("other")
        try fm.moveItem(at: incoming, to: other)
        try fm.createSymbolicLink(at: incoming, withDestinationURL: other)
        server.queue.sync {
            let offer = FileOffer(fileId: newId(), name: "received", size: 0, mime: "text/plain")
            guard case .handled(let ack?) = files.handle(offer, payload: Data(), from: "phone") else {
                return XCTFail("no ack")
            }
            XCTAssertFalse(ack.ok)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: other.path), ["other.json"])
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
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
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
