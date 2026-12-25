@testable import XyncCore
import XCTest

final class FakePasteboard: PasteboardIO {
    private let lock = NSLock()
    private var _changeCount = 0
    private var text: String?
    private var concealed = false
    private(set) var written: [String] = []

    var changeCount: Int { lock.withLock { _changeCount } }
    func read() -> (text: String?, concealed: Bool) { lock.withLock { (concealed ? nil : text, concealed) } }
    private var image: ClipImage?
    private(set) var pictures: [ClipImage] = []
    func readImage() -> ClipImage? { lock.withLock { concealed ? nil : image } }
    func write(_ i: ClipImage) { lock.withLock { text = nil; image = i; concealed = false; _changeCount += 1; pictures.append(i) } }
    func userCopies(picture: Data, concealed c: Bool = false) { lock.withLock { text = nil; image = ClipImage(picture: picture); concealed = c; _changeCount += 1 } }
    var receivedPictures: [ClipImage] { lock.withLock { pictures } }
    func write(_ t: String) { lock.withLock { text = t; concealed = false; _changeCount += 1; written.append(t) } }
    /// Simulates the user copying something on the Mac.
    func userCopies(_ t: String, concealed c: Bool = false) { lock.withLock { text = t; concealed = c; _changeCount += 1 } }
    var writes: [String] { lock.withLock { written } }
}

/// Real XyncServer + ClipboardSync (fake pasteboard) ⇄ Python reference phone (fakepeer).
final class ClipboardInteropTests: XCTestCase {
    private var output = ""
    private let outLock = NSLock()
    private var out: String { outLock.withLock { output } }

    /// A line where the phone logged receiving a clipboard with exactly this text (key order varies).
    private func phoneReceived(_ text: String) -> Bool {
        out.split(separator: "\n").contains { $0.contains("<- clipboard") && $0.contains("\"text\": \"\(text)\"") }
    }

    private func waitUntil(_ timeout: TimeInterval, _ what: String, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > end { XCTFail("timed out: \(what)\n--- fakepeer ---\n\(out)"); return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    /// A photo goes on the pasteboard as it came, and as a PNG for apps that want one.
    func testPhotoOnThePasteboard() throws {
        let board = NSPasteboard(name: .init("xync-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let jpeg = NSBitmapImageRep(data: Self.picture(300, 200))!.representation(using: .jpeg, properties: [:])!
        let pasteboard = SystemPasteboard(board)
        pasteboard.write(try XCTUnwrap(ClipImage(picture: jpeg)))
        XCTAssertNil(pasteboard.read().text)
        XCTAssertEqual(pasteboard.readImage()?.data, jpeg)
        let png = try XCTUnwrap(board.data(forType: .png))
        XCTAssertEqual(ClipImage(picture: png)?.mime, "image/png")
        XCTAssertEqual(NSBitmapImageRep(data: png)?.pixelsWide, 300)
    }

    /// Noise, so the PNG doesn't shrink.
    private static func picture(_ w: Int, _ h: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 3, bitsPerPixel: 24)!
        for i in 0..<w * h * 3 { rep.bitmapData![i] = UInt8.random(in: 0...255) }
        return rep.representation(using: .png, properties: [:])!
    }

    func testClipboardBothWaysEchoConcealedAndCatchUp() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let pb = FakePasteboard()
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        let clipboard = ClipboardSync(pasteboard: pb, defaults: defaults)
        server.register(clipboard)
        var state = XyncState()
        server.onState = { state = $0 }
        server.start()
        defer { server.stop() }
        waitUntil(5, "listening") { state.listening }
        server.startPairingMode()

        let stateDir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: stateDir) }
        func phone() throws -> (Process, FileHandle) {
            let p = Process(), outPipe = Pipe(), inPipe = Pipe()
            p.executableURL = python
            p.currentDirectoryURL = ProtocolTests.root
            p.arguments = ["tools/fakepeer.py", "--as", "phone", "--auto-confirm", "--no-beacon", "--no-bonjour", "--full",
                           "--connect", "127.0.0.1:\(state.port!)", "--state", stateDir.path, "--name", "Fake Phone"]
            p.standardOutput = outPipe; p.standardError = outPipe; p.standardInput = inPipe
            outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let s = String(decoding: h.availableData, as: UTF8.self)
                self?.outLock.withLock { self?.output += s }
            }
            try p.run()
            return (p, inPipe.fileHandleForWriting)
        }
        func say(_ h: FileHandle, _ cmd: String) { h.write(Data((cmd + "\n").utf8)) }

        // pair
        var (p1, in1) = try phone()
        waitUntil(8, "pairing prompt") { state.pairing != nil }
        server.confirmPairing(connectionId: state.pairing!.connectionId)
        waitUntil(8, "connected") { state.phones.first?.connected == true }

        // phone -> Mac
        say(in1, #"send clipboard text="from phone""#)
        waitUntil(5, "Mac pasteboard written") { pb.writes == ["from phone"] }
        XCTAssertEqual(state.clipboard?.fromPhone, "Fake Phone")

        // Mac -> phone (and the Mac's own write above was not echoed back)
        pb.userCopies("from mac")
        waitUntil(5, "phone got Mac clipboard") { phoneReceived("from mac") }
        XCTAssertFalse(phoneReceived("from phone"), "echo sent back to phone")

        // concealed (password manager) content is never sent
        pb.userCopies("hunter2", concealed: true)
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        XCTAssertFalse(out.contains("hunter2"))

        XCTAssertEqual(state.clipboardHistory.map(\.text), ["from mac", "from phone"])
        XCTAssertEqual(state.clipboardHistory.map(\.fromPhone), [nil, "Fake Phone"])

        // a screenshot bigger than one message, both ways, never when it's secret
        let shot = Self.picture(700, 500), tiff = NSBitmapImageRep(data: shot)!.tiffRepresentation!
        XCTAssertGreaterThan(shot.count, 512 * 1024)
        pb.userCopies(picture: shot, concealed: true)
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        XCTAssertFalse(out.contains("picture on the clipboard"))
        pb.userCopies(picture: shot)
        waitUntil(8, "phone got the screenshot") { out.contains("picture on the clipboard: \(shot.count) bytes, image/png, hash ok") }
        XCTAssertEqual(state.clipboard?.preview, "Picture, 700 × 500")
        XCTAssertEqual(ClipImage(picture: tiff)?.mime, "image/png")
        XCTAssertNil(ClipImage(picture: Data("no picture".utf8)))

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).png"), other = Self.picture(640, 480)
        try other.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        say(in1, "clipimage \(file.path)")
        waitUntil(8, "Mac got the phone's picture") { pb.receivedPictures.map(\.data) == [other] }
        XCTAssertEqual(state.clipboard?.fromPhone, "Fake Phone")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(out.contains("picture on the clipboard: \(other.count) bytes"), "echo sent back to phone")
        clipboard.clearHistory()

        // catch-up: Mac copies while the phone is away; the phone gets it on reconnect
        p1.terminate(); p1.waitUntilExit()
        waitUntil(5, "disconnected") { state.phones.first?.connected == false }
        pb.userCopies("copied while away")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        (p1, in1) = try phone()
        defer { if p1.isRunning { p1.terminate() } }
        waitUntil(8, "catch-up delivered") { phoneReceived("copied while away") }

        // history: newest first, no secrets, copying again moves to the top, clearable
        XCTAssertEqual(state.clipboardHistory.map(\.text), ["copied while away"])
        XCTAssertEqual(state.clipboardHistory.map(\.fromPhone), [nil])
        pb.userCopies("from mac")
        waitUntil(5, "moved to top") { state.clipboardHistory.map(\.text) == ["from mac", "copied while away"] }
        for i in 0..<ClipboardSync.historyLimit + 1 {
            pb.userCopies("item \(i)")
            waitUntil(5, "item \(i)") { state.clipboard?.text == "item \(i)" }
        }
        XCTAssertEqual(state.clipboardHistory.count, ClipboardSync.historyLimit)
        clipboard.clearHistory()
        waitUntil(5, "cleared") { state.clipboardHistory.isEmpty }
        server.queue.sync {
            var snap = SyncSnapshot(notifications: [], dnd: DndView(on: false))
            clipboard.contribute(to: &snap)
            XCTAssertNil(snap.clipboard)
        }
    }
}
