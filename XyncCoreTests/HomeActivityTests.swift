import XCTest
@testable import XyncCore

final class HomeActivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ s: Double) -> Date { now.addingTimeInterval(-s) }
    private func ms(_ s: Double) -> Int64 { Int64(ago(s).timeIntervalSince1970 * 1000) }

    private func item(_ package: String, _ s: Double) -> NotificationsInfo.Item {
        .init(id: "p|\(package)", packageName: package, appName: package, title: "", text: "", canReply: false, postedAt: ago(s), iconPng: nil)
    }
    private func transfer(_ id: String, _ state: TransferInfo.State, _ sent: Int64 = 0) -> TransferInfo {
        TransferInfo(fileId: id, name: id, size: 100, outgoing: true, transferred: sent, state: state, error: nil, url: nil, phoneName: "phone")
    }
    private func player(_ playing: Bool, _ title: String = "a") -> NowPlaying {
        NowPlaying(deviceId: "p", app: nil, appName: nil, title: title, artist: nil, album: nil, playing: playing, positionMs: 0,
                   durationMs: nil, speed: 1, actions: [], volume: nil, artKey: nil, artwork: nil, since: now)
    }

    func testNewestFirstAndTheRestKeepTheirOrder() {
        let order: [HomeActivity] = [.files, .nowPlaying, .messages, .calls, .notifications, .clipboard]
        XCTAssertEqual(HomeActivityLog.sorted(order, by: [:]), order)
        XCTAssertEqual(HomeActivityLog.sorted(order, by: [.calls: ago(5), .clipboard: ago(1), .messages: ago(5)]),
                       [.clipboard, .messages, .calls, .files, .nowPlaying, .notifications])
    }

    func testTimesComeFromTheState() {
        var s = XyncState()
        XCTAssertTrue(HomeActivityLog().latest(s, nowPlaying: nil, now: now).isEmpty)
        s.sms.threads = [SmsThread(threadId: "1", addresses: ["1"], snippet: "", date: ms(300), unreadCount: 0)]
        s.phoneBook.recents = [CallLogEntry(callId: "1", date: ms(600), durationSec: 540, kind: "incoming")]
        // the text's and the missed call's own notifications don't count, WhatsApp's does
        s.notifications.items = [item("com.samsung.android.messaging", 1), item("com.samsung.android.dialer", 2), item("com.whatsapp", 900)]
        let at = HomeActivityLog().latest(s, nowPlaying: nil, now: now)
        XCTAssertEqual(at, [.messages: ago(300), .calls: ago(60), .notifications: ago(900)])
        s.sms.threads[0].date = ms(-500) // the phone's clock is ahead
        XCTAssertEqual(HomeActivityLog().latest(s, nowPlaying: nil, now: now)[.messages], now)
    }

    func testTransfersCountWhenTheyChangeState() {
        var log = HomeActivityLog(), s = XyncState()
        func at() -> Date? { log.latest(s, nowPlaying: nil, now: now)[.files] }
        s.transfers = [transfer("a", .active)]
        log.transfers([], s.transfers, now: ago(100))
        XCTAssertEqual(at(), ago(100))
        log.transfers(s.transfers, [transfer("a", .active, 50)], now: ago(90)) // progress
        XCTAssertEqual(at(), ago(100))
        log.transfers(s.transfers, [transfer("a", .done, 100)], now: ago(80))
        XCTAssertEqual(at(), ago(80))
        log.transfers([transfer("a", .done), transfer("b", .done)], [transfer("a", .done)], now: ago(70)) // an old one dropped off
        XCTAssertEqual(at(), ago(80))
        s.transfers = []
        XCTAssertNil(at())
    }

    func testPlaybackCountsWhenItStarts() {
        var log = HomeActivityLog()
        func at(_ p: NowPlaying?) -> Date? { log.latest(XyncState(), nowPlaying: p, now: now)[.nowPlaying] }
        log.player(player(false), now: ago(200))
        XCTAssertNil(at(player(false)))
        log.player(player(true), now: ago(100))
        log.player(player(true, "b"), now: ago(90))  // the next track
        log.player(player(false, "b"), now: ago(80)) // a short silence between tracks
        log.player(player(true, "c"), now: ago(78))
        log.player(player(false, "c"), now: ago(60)) // paused
        XCTAssertEqual(at(player(false, "c")), ago(100))
        XCTAssertNil(at(nil))
        log.player(player(true, "c"), now: ago(5)) // started again later
        XCTAssertEqual(at(player(true, "c")), ago(5))
    }
}
