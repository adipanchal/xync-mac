@testable import XyncCore
import XCTest

final class FakePresenter: NotificationPresenter {
    struct Shown { let id: String; let title: String; let body: String; let canReply: Bool; let hasIcon: Bool; let quiet: Bool }
    private let lock = NSLock()
    private var _shown: [Shown] = []
    private var _removed: [String] = []
    var onReply: ((String, String) -> Void)?
    var onDismiss: ((String) -> Void)?
    var shown: [Shown] { lock.withLock { _shown } }
    var removed: [String] { lock.withLock { _removed } }
    func present(id: String, title: String, subtitle: String, body: String, canReply: Bool, iconPng: Data?, quiet: Bool, isMessage: Bool, thread: String) {
        lock.withLock { _shown.append(Shown(id: id, title: title, body: body, canReply: canReply, hasIcon: iconPng != nil, quiet: quiet)) }
    }
    func remove(ids: [String]) { lock.withLock { _removed += ids } }
    func authorize(_ done: @escaping (Bool) -> Void) { done(true) }
}

final class MessageToneTests: XCTestCase {
    func testOnlyTextsAndChatsUseTheMessageTone() {
        func n(_ pkg: String, canReply: Bool) -> NotificationData {
            NotificationData(key: "k", packageName: pkg, appName: "App", title: "t", text: "x", canReply: canReply, postedAt: 0, iconPng: nil)
        }
        XCTAssertTrue(NotificationsFeature.isMessage(n("com.whatsapp", canReply: true)))
        XCTAssertTrue(NotificationsFeature.isMessage(n("com.samsung.android.messaging", canReply: false)))
        XCTAssertFalse(NotificationsFeature.isMessage(n("com.android.vending", canReply: false)))
    }
}

/// Real XyncServer + NotificationsFeature (fake presenter) ⇄ Python reference phone (fakepeer).
final class NotificationsInteropTests: XCTestCase {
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

    func testNotificationsBannersQuietUpdatesMuteReplyDismiss() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let ui = FakePresenter()
        let feature = NotificationsFeature(presenter: ui, defaults: defaults)
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        server.register(feature)
        var state = XyncState()
        server.onState = { state = $0 }
        server.start()
        defer { server.stop() }
        waitUntil(5, "listening") { state.listening }
        server.startPairingMode()

        let stateDir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: stateDir) }
        func phone(_ extra: [String] = []) throws -> (Process, FileHandle) {
            let p = Process(), o = Pipe(), i = Pipe()
            p.executableURL = python
            p.currentDirectoryURL = ProtocolTests.root
            p.arguments = ["tools/fakepeer.py", "--as", "phone", "--auto-confirm", "--no-beacon", "--no-bonjour", "--full",
                           "--connect", "127.0.0.1:\(state.port!)", "--state", stateDir.path, "--name", "Fake Phone"] + extra
            p.standardOutput = o; p.standardError = o; p.standardInput = i
            o.fileHandleForReading.readabilityHandler = { [weak self] h in
                let s = String(decoding: h.availableData, as: UTF8.self)
                self?.outLock.withLock { self?.output += s }
            }
            try p.run()
            return (p, i.fileHandleForWriting)
        }
        func say(_ h: FileHandle, _ cmd: String) { h.write(Data((cmd + "\n").utf8)) }

        var (p1, in1) = try phone()
        waitUntil(8, "pairing prompt") { state.pairing != nil }
        server.confirmPairing(connectionId: state.pairing!.connectionId)
        waitUntil(8, "connected") { state.phones.first?.connected == true }

        // snapshot (fixture: WhatsApp "Mom" + Gmail) -> added quietly, no banners
        waitUntil(5, "snapshot shown") { ui.shown.count == 2 }
        XCTAssertTrue(ui.shown.allSatisfy(\.quiet))
        let phoneId = state.phones[0].deviceId
        let waKey = "0|com.whatsapp|1|whatsapp_msg|10123"
        XCTAssertEqual(state.notifications.showing, 2)
        XCTAssertEqual(state.notifications.items.count, 2)

        // same notification again with an icon -> quiet update with icon (no banner)
        say(in1, "send notif.posted")
        waitUntil(5, "icon update") { ui.shown.count == 3 }
        XCTAssertTrue(ui.shown[2].quiet && ui.shown[2].hasIcon && ui.shown[2].canReply)
        XCTAssertEqual(state.notifications.apps.first { $0.name == "WhatsApp" }?.recent, false, "an icon alone isn't a new notification")
        // new message on the same conversation -> banner
        say(in1, #"send notif.posted text="Are you coming?""#)
        waitUntil(5, "banner") { ui.shown.count == 4 }
        XCTAssertFalse(ui.shown[3].quiet)
        XCTAssertEqual(ui.shown[3].body, "Are you coming?")

        // mute Gmail: its notification is removed and new ones don't show
        feature.setMuted("com.google.android.gm", true)
        waitUntil(3, "muted removal") { ui.removed.contains { $0.contains("com.google.android.gm") } }
        say(in1, #"send notif.posted.noicon text="Another newsletter""#)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertEqual(ui.shown.count, 4)
        XCTAssertEqual(state.notifications.apps.first { $0.packageName == "com.google.android.gm" }?.muted, true)
        XCTAssertFalse(state.notifications.items.contains { $0.packageName == "com.google.android.gm" }) // muted apps are hidden from the page

        // All Apps has every app on the phone (Calculator never notified) and every app that has notified; only
        // apps of the last 24 hours count as recent
        func app(_ name: String) -> NotificationsInfo.App? { state.notifications.apps.first { $0.name == name } }
        XCTAssertNil(app("Calculator"))
        defaults.set(["old.app": "Old App"].merging(defaults.dictionary(forKey: "seenApps") as! [String: String]) { a, _ in a }, forKey: "seenApps")
        defaults.set(["old.app": Date().addingTimeInterval(-25 * 3600)].merging(defaults.dictionary(forKey: "appsNotifiedAt") as! [String: Date]) { a, _ in a },
                     forKey: "appsNotifiedAt")
        feature.refreshApps()
        waitUntil(5, "app list") { app("Calculator") != nil }
        waitUntil(3, "loading done") { !state.notifications.loadingApps }
        XCTAssertEqual(app("Calculator")?.recent, false)
        XCTAssertEqual(app("Old App")?.recent, false)
        XCTAssertEqual(app("WhatsApp")?.recent, true)
        XCTAssertEqual(app("WhatsApp")!.lastNotified!.timeIntervalSinceNow, 0, accuracy: 30)
        XCTAssertNotNil(app("WhatsApp")?.iconPng)
        XCTAssertEqual(state.notifications.apps.first { $0.packageName == "com.google.android.gm" }?.muted, true) // not in the phone's list: kept

        // switched off in the phone app: everything goes away here and the page can say why; on again, it's all back (§5.4)
        XCTAssertFalse(state.notifications.offOnPhone)
        say(in1, "off notifications")
        waitUntil(5, "off on the phone") { state.notifications.offOnPhone && state.notifications.items.isEmpty }
        say(in1, "on notifications")
        waitUntil(5, "on again") { !state.notifications.offOnPhone && state.notifications.items.contains { $0.id == "\(phoneId)|\(waKey)" } }

        // reply and clear from the Notifications page reach the phone as actions (fakepeer acks ok)
        feature.reply(id: "\(phoneId)|\(waKey)", text: "On my way!")
        waitUntil(5, "phone got reply") { out.contains(#"<- notif.reply"#) && out.contains("On my way!") }
        feature.dismiss(ids: ["\(phoneId)|\(waKey)"])
        waitUntil(5, "phone got dismiss") { out.contains("<- notif.dismiss") }
        waitUntil(3, "gone from the page") { !state.notifications.items.contains { $0.id == "\(phoneId)|\(waKey)" } }
        XCTAssertTrue(ui.removed.contains("\(phoneId)|\(waKey)"))
        XCTAssertNil(state.notifications.lastFailure)

        // phone removes a notification -> Mac removes it
        say(in1, "send notif.removed")
        waitUntil(3, "removed on Mac") { ui.removed.contains("\(phoneId)|\(waKey)") }

        // a phone that refuses the reply -> "Reply not sent" notification on the Mac
        p1.terminate(); p1.waitUntilExit()
        waitUntil(5, "disconnected") { state.phones.first?.connected == false }
        (p1, in1) = try phone(["--ack", "fail"])
        defer { if p1.isRunning { p1.terminate() } }
        waitUntil(8, "reconnected") { state.phones.first?.connected == true }
        ui.onReply?("\(phoneId)|\(waKey)", "second try")
        waitUntil(5, "failure shown") { ui.shown.contains { $0.title == "Reply not sent" } }
        XCTAssertNotNil(state.notifications.lastFailure)
        feature.clearFailure()
        waitUntil(3, "failure dismissed") { state.notifications.lastFailure == nil }
    }
}
