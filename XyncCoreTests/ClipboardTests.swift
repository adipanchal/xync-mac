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

    func testClipboardBothWaysEchoConcealedAndCatchUp() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let pb = FakePasteboard()
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults))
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

        // catch-up: Mac copies while the phone is away; the phone gets it on reconnect
        p1.terminate(); p1.waitUntilExit()
        waitUntil(5, "disconnected") { state.phones.first?.connected == false }
        pb.userCopies("copied while away")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        (p1, in1) = try phone()
        defer { if p1.isRunning { p1.terminate() } }
        waitUntil(8, "catch-up delivered") { phoneReceived("copied while away") }

        // history: newest first, no secrets, copying again moves to the top, clearable
        XCTAssertEqual(state.clipboardHistory.map(\.text), ["copied while away", "from mac", "from phone"])
        XCTAssertEqual(state.clipboardHistory.map(\.fromPhone), [nil, nil, "Fake Phone"])
        pb.userCopies("from mac")
        waitUntil(5, "moved to top") { state.clipboardHistory.map(\.text) == ["from mac", "copied while away", "from phone"] }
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
