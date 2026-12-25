@testable import XyncCore
import XCTest

final class PhoneBookStateTests: XCTestCase {
    /// Before Contacts access is allowed the phone answers an empty list: ask again later.
    func testEmptyContactsAreAskedForAgain() {
        var s = PhoneBookState()
        XCTAssertTrue(s.contactsNeeded)
        s.contactsLoaded = true
        XCTAssertTrue(s.contactsNeeded)
        s.contacts = [Contact(contactId: "1", name: "Sam Lee", numbers: [ContactNumber(number: "+15550100")], starred: false)]
        XCTAssertFalse(s.contactsNeeded)
        s.contactsError = "The phone didn't answer"
        XCTAssertTrue(s.contactsNeeded)
    }
}

final class SmsRoutingTests: XCTestCase {
    func testRecipientIncludesCountryCodeAndExcludesGroups() {
        var thread = SmsThread(threadId: "42", addresses: ["+1 (415) 555-0123"], snippet: "", date: 0, unreadCount: 0)
        XCTAssertTrue(thread.matchesRecipient("+14155550123"))
        XCTAssertFalse(thread.matchesRecipient("+444155550123"))
        thread.addresses.append("+14155550124")
        XCTAssertFalse(thread.matchesRecipient("+14155550123"))
        XCTAssertNil(thread.directAddress)
    }

    func testRefreshDoesNotLoseRepeatedSendsOrUnconfirmedLocalResults() {
        let stored = SmsFeature.bubble(SmsMessage(msgId: "stored", threadId: "42", address: "+1",
            body: "OK", date: 1000, box: "sent", read: true))
        let local = [ChatMessage.Status.sent, .sent, .sending, .failed("failed")].enumerated().map { i, status in
            ChatMessage(id: "\(i)", body: "OK", date: stored.date, outgoing: true, status: status)
        }
        XCTAssertEqual(SmsFeature.mergePage([], into: local), local)
        XCTAssertEqual(SmsFeature.mergePage([stored], into: local).map(\.id), ["stored", "1", "2", "3"])
    }
}

/// Real XyncServer + SmsFeature + CallsFeature ⇄ Python reference phone (fixtures as data).
final class SmsCallsInteropTests: XCTestCase {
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

    func testThreadsMessagesSendIncomingAndCalls() throws {
        let python = ProtocolTests.root.appendingPathComponent("tools/.venv/bin/python")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "needs tools/.venv")
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: tmp) }

        let sms = SmsFeature(), calls = CallsFeature(), phoneBook = PhoneBookFeature()
        let server = XyncServer(identity: IdentityStore(ephemeral: ()), pairing: PairingStore(defaults: defaults), advertises: false)
        server.register(sms); server.register(phoneBook); server.register(calls)
        var state = XyncState()
        server.onState = { state = $0 }
        server.start()
        defer { server.stop() }
        waitUntil(5, "listening") { state.listening }
        server.startPairingMode()

        let p = Process(), o = Pipe(), i = Pipe()
        p.executableURL = python
        p.currentDirectoryURL = ProtocolTests.root
        p.arguments = ["tools/fakepeer.py", "--as", "phone", "--auto-confirm", "--no-beacon", "--no-bonjour", "--full",
                       "--connect", "127.0.0.1:\(state.port!)", "--state", tmp.path]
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

        // the snapshot fixture has a ringing call
        waitUntil(5, "call from snapshot") { state.call?.state == .ringing }
        XCTAssertEqual(state.call?.title, "Alex Doe")
        calls.answer()
        waitUntil(5, "phone got answer") { out.contains(#"<- call.action {"action": "answer"}"#) }
        say("send call.state state=active")
        waitUntil(5, "active") { state.call?.state == .active }
        XCTAssertEqual(state.call?.muted, false)
        calls.setMuted(true)
        waitUntil(5, "phone got mute") { out.contains(#"<- call.action {"action": "mute"}"#) }
        say("send call.state.muted")
        waitUntil(5, "muted") { state.call?.muted == true }
        say("send call.state.ended")
        waitUntil(5, "ended") { state.call == nil }
        calls.dial("+14155550123")
        waitUntil(5, "phone got dial") { out.contains(#"<- call.dial {"number": "+14155550123"}"#) }

        // recent calls + contacts (fixtures); a phone-book feature in front must not swallow call.state
        phoneBook.refreshRecents()
        waitUntil(5, "recents") { state.phoneBook.recents.count == 3 }
        XCTAssertEqual(state.phoneBook.recents[0].contactName, "Alex Doe")
        XCTAssertEqual(state.phoneBook.recents[1].kind, "missed")
        XCTAssertNil(state.phoneBook.recents[2].number)
        phoneBook.markCallsSeen()
        phoneBook.markCallsSeen() // same missed call: told once
        let missedDate = state.phoneBook.recents[1].date
        waitUntil(5, "phone got calls.read") { out.contains(#"<- calls.read {"upTo": \#(missedDate)}"#) }
        phoneBook.refreshContacts()
        waitUntil(5, "contacts") { state.phoneBook.contactsLoaded }
        XCTAssertEqual(state.phoneBook.contacts.map(\.name), ["Alex Doe", "Sam Lee"])
        XCTAssertEqual(state.phoneBook.contacts[0].numbers.map(\.label), ["Mobile", "Work"])
        XCTAssertEqual(state.phoneBook.contacts.map(\.hasPhoto), [true, nil])
        // photos: batched, only once per contact, JPEG bytes out
        let photoLock = NSLock()
        var photos: [String: Data] = [:]
        phoneBook.onPhotos = { p, large in photoLock.withLock { if !large { photos.merge(p) { $1 } } } }
        phoneBook.requestPhotos(["12"], large: false)
        phoneBook.requestPhotos(["40", "12"], large: false) // same batch window; 12 not asked twice
        waitUntil(5, "photo") { photoLock.withLock { photos["12"] != nil } }
        XCTAssertEqual(photoLock.withLock { photos["12"]?.prefix(2) }, Data([0xFF, 0xD8])) // a JPEG
        XCTAssertNil(photoLock.withLock { photos["40"] })
        XCTAssertEqual(out.components(separatedBy: "<- contacts.photos.get").count, 2) // one request
        phoneBook.requestPhotos(["12"], large: false)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(out.components(separatedBy: "<- contacts.photos.get").count, 2) // cached: not asked again
        say("send call.state state=active")
        waitUntil(5, "active again") { state.call?.state == .active }
        say("send call.state.ended")
        waitUntil(5, "ended again") { state.call == nil }
        waitUntil(5, "recents refreshed after the call") { out.components(separatedBy: "<- calls.log.get").count == 3 }

        // threads + messages (fakepeer answers with the fixtures)
        sms.refreshThreads()
        waitUntil(5, "threads") { state.sms.threads.count == 2 }
        XCTAssertEqual(state.sms.threads[0].contactName, "Alex Doe")
        sms.loadMessages("42")
        waitUntil(5, "messages") { state.sms.messages["42"]?.count == 2 }
        XCTAssertEqual(state.sms.messages["42"]?.first?.body, "Dinner tonight?") // oldest first
        XCTAssertEqual(state.sms.hasMore["42"], true)

        // send: optimistic bubble, then "sent" after the phone's ack
        sms.send(to: "+14155550123", body: "On my way", threadId: "42")
        waitUntil(5, "bubble") { state.sms.messages["42"]?.last?.body == "On my way" }
        waitUntil(5, "sent") { state.sms.messages["42"]?.last?.status == .sent }
        XCTAssertTrue(out.contains(#""body": "On my way""#))

        // incoming SMS updates the open conversation and the thread list
        say(#"raw {"type":"sms.received","message":{"msgId":"2001","threadId":"42","address":"+14155550123","contactName":"Alex Doe","body":"Great, see you","date":1764432999000,"box":"inbox","read":false}}"#)
        waitUntil(5, "incoming") { state.sms.messages["42"]?.contains { $0.body == "Great, see you" } == true }
        XCTAssertEqual(state.sms.threads.first?.snippet, "Great, see you")
        XCTAssertEqual(state.sms.threads.first?.unreadCount, 2)

        // reading it here: cleared at once, the phone is told up to the newest message, and it stays read after a
        // refresh even though the phone's (older) list still says unread
        sms.markRead("42")
        waitUntil(5, "read") { state.sms.threads.first { $0.threadId == "42" }?.unreadCount == 0 }
        waitUntil(5, "phone got sms.read") { // (JSON key order varies)
            out.split(separator: "\n").contains { $0.contains("<- sms.read") && $0.contains(#""threadId": "42""#) && $0.contains(#""upTo": 1764432999000"#) }
        }
        sms.refreshThreads()
        waitUntil(5, "refreshed") { !state.sms.loadingThreads && state.sms.threads.first?.snippet != "Great, see you" }
        XCTAssertEqual(state.sms.threads.first { $0.threadId == "42" }?.unreadCount, 0)
        XCTAssertEqual(out.components(separatedBy: "<- calls.read").count, 2)

        // the user switches features off in the phone app: what they shared goes away here, without a click (§5.4)
        say("off messages")
        waitUntil(5, "texts gone") { state.sms.threads.isEmpty && state.sms.messages.isEmpty }
        XCTAssertEqual(state.phoneBook.recents.count, 3)
        say("off calls") // contacts belong to both
        waitUntil(5, "calls and contacts gone") { state.phoneBook.recents.isEmpty && state.phoneBook.contacts.isEmpty }
        XCTAssertNil(state.sms.error ?? state.phoneBook.recentsError ?? state.phoneBook.contactsError)
        // and on again: it's all back by itself
        say("on messages")
        waitUntil(5, "texts and contacts back") { state.sms.threads.count == 2 && state.phoneBook.contacts.count == 2 }
        XCTAssertTrue(state.phoneBook.recents.isEmpty)
        say("on calls")
        waitUntil(5, "calls back") { state.phoneBook.recents.count == 3 }
    }
}
