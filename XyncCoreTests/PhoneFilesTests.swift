@testable import XyncCore
import XCTest

/// Real XyncServer + FilesFeature + PhoneFilesFeature ⇄ Python reference phone serving a real folder (§6.11).
final class PhoneFilesInteropTests: XCTestCase {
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

    func testExpandFoldersForAPhoneFolder() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xync-expand-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default
        try fm.createDirectory(at: tmp.appendingPathComponent("Trip/day1"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: tmp.appendingPathComponent("Trip/a.txt"))
        try Data("b".utf8).write(to: tmp.appendingPathComponent("Trip/day1/b.txt"))
        try Data("h".utf8).write(to: tmp.appendingPathComponent("Trip/.hidden"))
        try Data("c".utf8).write(to: tmp.appendingPathComponent("c.txt"))
        let got = FilesFeature.expand([tmp.appendingPathComponent("Trip"), tmp.appendingPathComponent("c.txt")], destDir: "Documents")
        let byName = Dictionary(uniqueKeysWithValues: got.map { ($0.0.lastPathComponent, $0.1) })
        XCTAssertEqual(byName, ["a.txt": "Documents/Trip", "b.txt": "Documents/Trip/day1", "c.txt": "Documents"])
        XCTAssertEqual(FilesFeature.expand([tmp.appendingPathComponent("Trip")], destDir: "").first.map { $0.1 } ?? nil, "Trip")
        XCTAssertEqual(FilesFeature.joinPath(["", "DCIM", "a/b"]), "DCIM/a/b")
    }

    func testBrowsePullAndPush() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default

        // the phone's storage
        let storage = tmp.appendingPathComponent("storage")
        try fm.createDirectory(at: storage.appendingPathComponent("DCIM/Camera/2024"), withIntermediateDirectories: true)
        let big = Data((0..<700_000).map { _ in UInt8.random(in: 0...255) }) // 3 chunks
        try big.write(to: storage.appendingPathComponent("DCIM/Camera/a.jpg"))
        try Data("hello".utf8).write(to: storage.appendingPathComponent("DCIM/Camera/2024/b.txt"))
        try Data("x".utf8).write(to: storage.appendingPathComponent("DCIM/notes.txt"))
        let sd = tmp.appendingPathComponent("sdcard")
        try fm.createDirectory(at: sd.appendingPathComponent("Music"), withIntermediateDirectories: true)
        try Data("la la".utf8).write(to: sd.appendingPathComponent("Music/song.mp3"))

        let files = FilesFeature(directory: tmp.appendingPathComponent("mac-downloads"))
        let phoneFiles = PhoneFilesFeature(files: files)
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        server.register(files); server.register(phoneFiles)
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
                       "--files-dir", tmp.appendingPathComponent("phone-files").path, "--fs-root", storage.path, "--fs-volume", "1A2B-3C4D=\(sd.path)"]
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

        // storages: internal + the SD card
        phoneFiles.list("")
        waitUntil(5, "volumes") { state.phoneFiles.listedPath == "" && !state.phoneFiles.loading }
        XCTAssertEqual(state.phoneFiles.volumes.map(\.name), ["primary", "1A2B-3C4D"])
        XCTAssertEqual(state.phoneFiles.volumes[1].volume?.kind, "sdcard")
        XCTAssertEqual(state.phoneFiles.volume(of: "1A2B-3C4D/Music")?.volume?.label, "SD card 1A2B-3C4D")

        // browse
        phoneFiles.list("primary/DCIM")
        waitUntil(5, "listing") { state.phoneFiles.listedPath == "primary/DCIM" && !state.phoneFiles.loading }
        XCTAssertEqual(state.phoneFiles.entries.map(\.name).sorted(), ["Camera", "notes.txt"])
        XCTAssertEqual(state.phoneFiles.entries.first { $0.name == "Camera" }?.dir, true)
        phoneFiles.list("1A2B-3C4D/Music")
        waitUntil(5, "sd listing") { state.phoneFiles.listedPath == "1A2B-3C4D/Music" && !state.phoneFiles.loading }
        XCTAssertEqual(state.phoneFiles.entries.map(\.name), ["song.mp3"])
        phoneFiles.list("primary/DCIM/../..")
        waitUntil(5, "bad path") { state.phoneFiles.error == "not_found" }

        // pull a folder to an exact destination (what a Finder drop asks for), keeping its structure
        let dest = tmp.appendingPathComponent("Desktop/Camera")
        var folderDone: Error?? = .none
        phoneFiles.pull("primary/DCIM/Camera", isDir: true, to: dest) { folderDone = .some($0) }
        waitUntil(15, "folder pull") { folderDone != nil }
        XCTAssertNil(folderDone!)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("a.jpg")), big)
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("2024/b.txt")), "hello")
        XCTAssertFalse(fm.fileExists(atPath: tmp.appendingPathComponent("mac-downloads/a.jpg").path), "pulled files skip Downloads/Xync")

        // pull one file; a missing one fails
        var fileDone: Error?? = .none, missing: Error?? = .none
        var sdDone: Error?? = .none
        phoneFiles.pull("primary/DCIM/notes.txt", isDir: false, to: tmp.appendingPathComponent("Desktop/n.txt")) { fileDone = .some($0) }
        phoneFiles.pull("primary/DCIM/nope", isDir: false, to: tmp.appendingPathComponent("Desktop/nope")) { missing = .some($0) }
        phoneFiles.pull("1A2B-3C4D/Music/song.mp3", isDir: false, to: tmp.appendingPathComponent("Desktop/song.mp3")) { sdDone = .some($0) }
        waitUntil(10, "file pull") { fileDone != nil && missing != nil && sdDone != nil }
        XCTAssertNil(fileDone!)
        XCTAssertNotNil(missing!)
        XCTAssertNil(sdDone!)
        XCTAssertEqual(try String(contentsOf: tmp.appendingPathComponent("Desktop/n.txt")), "x")
        XCTAssertEqual(try String(contentsOf: tmp.appendingPathComponent("Desktop/song.mp3")), "la la")

        // push a Mac folder into a phone folder: one offer per file with destDir
        let trip = tmp.appendingPathComponent("Trip")
        try fm.createDirectory(at: trip.appendingPathComponent("day1"), withIntermediateDirectories: true)
        try Data("1".utf8).write(to: trip.appendingPathComponent("day1/one.txt"))
        files.send([trip], destDir: "1A2B-3C4D/Documents")
        waitUntil(10, "pushed") { out.contains("for folder '1A2B-3C4D/Documents/Trip/day1'") && state.transfers.contains { $0.name == "one.txt" && $0.state == .done } }

        // change files on the phone: new folder, copy, move to the SD card, delete
        func change(_ what: String, _ run: (@escaping (String?) -> Void) -> Void) -> String? {
            var got: String?? = .none
            run { got = .some($0) }
            waitUntil(5, what) { got != nil }
            return got ?? nil
        }
        phoneFiles.list("primary/DCIM")
        XCTAssertNil(change("mkdir") { phoneFiles.makeFolder("primary/DCIM/New", completion: $0) })
        waitUntil(5, "new folder listed") { state.phoneFiles.entries.contains { $0.name == "New" && $0.dir } }
        XCTAssertEqual(change("mkdir again") { phoneFiles.makeFolder("primary/DCIM/New", completion: $0) }, "exists")
        XCTAssertNil(change("copy") { phoneFiles.copy(["primary/DCIM/notes.txt", "primary/DCIM/Camera"], to: "primary/DCIM/New", move: false, completion: $0) })
        XCTAssertEqual(try String(contentsOf: storage.appendingPathComponent("DCIM/New/Camera/2024/b.txt")), "hello")
        XCTAssertNil(change("move") { phoneFiles.copy(["primary/DCIM/New/notes.txt"], to: "1A2B-3C4D/Music", move: true, completion: $0) })
        XCTAssertTrue(fm.fileExists(atPath: sd.appendingPathComponent("Music/notes.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: storage.appendingPathComponent("DCIM/New/notes.txt").path))
        XCTAssertNil(change("delete") { phoneFiles.delete(["primary/DCIM/New"], completion: $0) })
        waitUntil(5, "folder gone") { !state.phoneFiles.entries.contains { $0.name == "New" } }
        XCTAssertTrue(fm.fileExists(atPath: storage.appendingPathComponent("DCIM/Camera/a.jpg").path))
        XCTAssertEqual(change("delete a volume") { phoneFiles.delete(["primary"], completion: $0) }, "not_found")
        XCTAssertTrue(state.phoneFiles.edits.isEmpty)

        // the user stops sharing files in the phone app, then shares them again: the shown folder follows (§5.4)
        waitUntil(5, "settled") { !state.phoneFiles.loading && !state.phoneFiles.entries.isEmpty }
        i.fileHandleForWriting.write(Data("off files\n".utf8))
        waitUntil(5, "folder gone") { state.phoneFiles.error == "permission_denied" && state.phoneFiles.entries.isEmpty }
        i.fileHandleForWriting.write(Data("on files\n".utf8))
        waitUntil(5, "folder back") { state.phoneFiles.listedPath == "primary/DCIM" && !state.phoneFiles.entries.isEmpty }
    }
}
