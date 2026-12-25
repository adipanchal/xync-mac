@testable import XyncCore
import AppKit
import XCTest

/// Real XyncServer + FilesFeature + PhotosFeature ⇄ Python reference phone serving a folder as its photo library (§6.12).
final class PhotosInteropTests: XCTestCase {
    func testThumbnailBatchRejectsOverflowAndUnrequestedIds() {
        let payload = Data([0, 1, 2]).dropFirst()
        let first = MediaThumb(mediaId: "a", length: 1)
        var reply = MediaThumbs(refId: newId(), size: "grid", thumbs: [first, MediaThumb(mediaId: "b", length: 1)], payloadSize: 2)
        func split() -> [String: Data]? { PhotosFeature.splitThumbs(reply, payload, requested: ["a", "b"]) }
        XCTAssertEqual(split(), ["a": Data([1]), "b": Data([2])])
        reply.thumbs[1].length = Int.max
        XCTAssertNil(split())
        reply.thumbs[1] = MediaThumb(mediaId: "other", length: 1)
        XCTAssertNil(split())
        reply.thumbs[1] = first
        XCTAssertNil(split())
    }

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

    func testLibraryThumbsAndPull() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default

        // the phone's library: 3 camera photos (one too big for a "thumbnail"), 1 screenshot, 1 video
        let media = tmp.appendingPathComponent("media")
        try fm.createDirectory(at: media.appendingPathComponent("Screenshots"), withIntermediateDirectories: true)
        let now = Date()
        func put(_ rel: String, _ data: Data, ageMin: Double) throws {
            let u = media.appendingPathComponent(rel)
            try data.write(to: u)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-ageMin * 60)], ofItemAtPath: u.path)
        }
        let small = Data((0..<5000).map { UInt8($0 % 251) })
        let big = Data((0..<400_000).map { _ in UInt8.random(in: 0...255) })
        try put("a.jpg", small, ageMin: 30)
        try put("b.jpg", Data("bbb".utf8), ageMin: 20)
        try put("big.jpg", big, ageMin: 10)
        try put("Screenshots/shot.png", Data("png".utf8), ageMin: 5)
        try put("clip.mp4", Data("mp4".utf8), ageMin: 1)

        let files = FilesFeature(directory: tmp.appendingPathComponent("mac-downloads"))
        let photos = PhotosFeature(files: files)
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        let desktop = tmp.appendingPathComponent("desktop.png")
        let wallpaper = WallpaperFeature(macImage: { desktop })
        server.register(files); server.register(photos); server.register(wallpaper)
        var paper: PhoneWallpaper?
        wallpaper.onWallpaper = { w in DispatchQueue.main.async { paper = w } }
        let paperJpeg = Data((0..<3000).map { UInt8($0 % 239) })
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        try paperJpeg.write(to: tmp.appendingPathComponent("wallpaper.jpg"))
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 900, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: desktop)
        var state = XyncState()
        server.onState = { state = $0 }
        var lib = PhotosLibrary()
        var thumbs: [String: Data] = [:]
        var missing: [String] = []
        photos.onLibrary = { l in DispatchQueue.main.async { lib = l } }
        photos.onThumbs = { t, _ in DispatchQueue.main.async { thumbs.merge(t) { $1 } } }
        photos.onMissing = { m in DispatchQueue.main.async { missing += m } }
        server.start()
        defer { server.stop() }
        waitUntil(5, "listening") { state.listening }
        server.startPairingMode()

        let p = Process(), o = Pipe(), i = Pipe()
        p.executableURL = python
        p.currentDirectoryURL = ProtocolTests.root
        p.arguments = ["tools/fakepeer.py", "--as", "phone", "--auto-confirm", "--no-beacon", "--no-bonjour",
                       "--connect", "127.0.0.1:\(state.port!)", "--state", tmp.appendingPathComponent("state").path,
                       "--files-dir", tmp.appendingPathComponent("phone-files").path, "--media-dir", media.path,
                       "--wallpaper", tmp.appendingPathComponent("wallpaper.jpg").path]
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

        // §6.13: the Mac asks for the wallpaper when the session starts
        waitUntil(5, "wallpaper") { paper != nil }
        XCTAssertEqual(paper?.jpeg, paperJpeg)
        XCTAssertEqual(paper?.screenWidth, 1080)
        XCTAssertEqual(paper?.screenHeight, 2340)
        XCTAssertNil(paper?.error)
        // a new wallpaper on the phone: the Mac asks again
        let newJpeg = Data((0..<2000).map { UInt8($0 % 233) })
        try newJpeg.write(to: tmp.appendingPathComponent("wallpaper.jpg"))
        i.fileHandleForWriting.write(Data("send wallpaper.changed\n".utf8))
        waitUntil(5, "new wallpaper") { paper?.jpeg == newJpeg }
        // and sends this Mac's desktop picture, scaled down
        waitUntil(5, "wallpaper.mac") { self.outLock.withLock { self.output.contains("<- wallpaper.mac") } }
        let line = outLock.withLock { output.split(separator: "\n").first { $0.contains("<- wallpaper.mac") } }.map(String.init) ?? ""
        XCTAssertTrue(line.contains("\"width\": 800") && line.contains("\"height\": 450"), line)
        XCTAssertNil(WallpaperFeature.picture(tmp.appendingPathComponent("wallpaper.jpg")), "not a picture")

        // the page opens: newest first, albums largest first
        photos.setActive(true)
        waitUntil(5, "items") { lib.loaded && !lib.loading && !lib.albums.isEmpty }
        XCTAssertEqual(lib.items.map(\.name), ["clip.mp4", "shot.png", "big.jpg", "b.jpg", "a.jpg"])
        XCTAssertEqual(lib.total, 5)
        XCTAssertEqual(lib.items.first?.video, true)
        XCTAssertEqual(lib.albums.map(\.name), ["Camera", "Screenshots"])
        XCTAssertEqual(lib.albums.map(\.count), [4, 1])

        // filters
        let shots = try XCTUnwrap(lib.albums.first { $0.name == "Screenshots" })
        photos.show(PhotosFilter(albumId: shots.albumId))
        waitUntil(5, "album") { lib.filter.albumId == shots.albumId && lib.loaded && !lib.loading }
        XCTAssertEqual(lib.items.map(\.name), ["shot.png"])
        photos.show(PhotosFilter(kind: "video"))
        waitUntil(5, "videos") { lib.filter.kind == "video" && lib.loaded && !lib.loading }
        XCTAssertEqual(lib.items.map(\.name), ["clip.mp4"])
        photos.show(PhotosFilter())
        waitUntil(5, "all") { lib.filter == PhotosFilter() && lib.loaded && !lib.loading && lib.items.count == 5 }

        // thumbnails: payload split by length; the big one has no picture
        let byName = Dictionary(uniqueKeysWithValues: lib.items.map { ($0.name, $0.mediaId) })
        photos.requestThumbs([byName["a.jpg"]!, byName["b.jpg"]!, byName["big.jpg"]!])
        waitUntil(5, "thumbs") { thumbs.count == 2 && missing.count == 1 }
        XCTAssertEqual(thumbs[byName["a.jpg"]!], small)
        XCTAssertEqual(thumbs[byName["b.jpg"]!], Data("bbb".utf8))
        XCTAssertEqual(missing, [byName["big.jpg"]!])

        // pull originals into a folder; a clash gets a free name
        let dest = tmp.appendingPathComponent("Desktop")
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: dest.appendingPathComponent("b.jpg"))
        var result: Result<[URL], Error>?
        photos.pull([byName["big.jpg"]!, byName["b.jpg"]!, "nope"], into: dest) { result = $0 }
        waitUntil(15, "pull") { result != nil }
        let saved = try XCTUnwrap(try? result?.get())
        XCTAssertEqual(Set(saved.map(\.lastPathComponent)), ["big.jpg", "b (1).jpg"])
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("big.jpg")), big)
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("b (1).jpg")), "bbb")
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("b.jpg")), "old")
        XCTAssertFalse(fm.fileExists(atPath: tmp.appendingPathComponent("mac-downloads/big.jpg").path), "pulled files skip Downloads/Xync")

        var none: Result<[URL], Error>?
        photos.pull(["nope"], into: dest) { none = $0 }
        waitUntil(5, "pull nothing") { none != nil }
        if case .success = none! { XCTFail("unknown ids should fail") }

        // Deleted IDs in an earlier batch must not hide the last selected original.
        var many: Result<[URL], Error>?
        let ids = (0..<500).map { "gone-\($0)" } + [try XCTUnwrap(byName["a.jpg"])]
        photos.pull(ids, into: dest) { many = $0 }
        waitUntil(10, "second batch") { many != nil }
        XCTAssertEqual(try many?.get().map(\.lastPathComponent), ["a.jpg"])

        // the phone says the library changed: the open page reloads
        try put("new.jpg", Data("n".utf8), ageMin: 0)
        i.fileHandleForWriting.write(Data("send media.changed\n".utf8))
        waitUntil(5, "reloaded") { lib.items.first?.name == "new.jpg" }
        XCTAssertEqual(lib.total, 6)
    }
}
