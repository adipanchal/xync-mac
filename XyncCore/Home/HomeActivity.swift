import Foundation

/// The Home sections that can move with "Automatic Order".
public enum HomeActivity: String, CaseIterable, Sendable { case nowPlaying, messages, calls, notifications, clipboard, files }

/// When each part of Home last had something new. Most of it is read from the state when asked; transfers and
/// playback carry no time of their own, so theirs is noted as they change. Kept in memory only.
public struct HomeActivityLog {
    private var filesAt: Date?
    private var playingSince: Date?
    private var playing = false
    private var stoppedAt: Date?
    /// A shorter silence is a track change or a dropped connection, not a new start.
    static let gap = 10.0

    public init() {}

    /// A new transfer, or one that started, finished or failed. Progress and tidying the list don't count.
    public mutating func transfers(_ old: [TransferInfo], _ new: [TransferInfo], now: Date = Date()) {
        let before = Dictionary(old.map { ($0.fileId, $0.state) }, uniquingKeysWith: { a, _ in a })
        if new.contains(where: { before[$0.fileId] != $0.state }) { filesAt = now }
    }

    public mutating func player(_ p: NowPlaying?, now: Date = Date()) {
        let on = p?.playing == true
        if on, !playing, stoppedAt.map({ now.timeIntervalSince($0) > Self.gap }) ?? true { playingSince = now }
        if !on, playing { stoppedAt = now }
        playing = on
    }

    /// Sections with nothing to show are left out.
    public func latest(_ s: XyncState, nowPlaying: NowPlaying?, now: Date = Date()) -> [HomeActivity: Date] {
        func ms(_ t: Int64) -> Date { Date(timeIntervalSince1970: Double(t) / 1000) }
        var at: [HomeActivity: Date] = [:]
        at[.messages] = s.sms.threads.map(\.date).max().map(ms)
        // a call counts from when it ended
        at[.calls] = s.phoneBook.recents.map { $0.date + Int64($0.durationSec) * 1000 }.max().map(ms)
        // texts and missed calls also notify: they count under Messages and Calls
        at[.notifications] = s.notifications.items.filter { !NotificationsFeature.isTextOrCall($0.packageName) }.map(\.postedAt).max()
        at[.clipboard] = s.clipboardEnabled ? s.clipboardHistory.map(\.at).max() : nil
        at[.files] = s.transfers.isEmpty ? nil : filesAt
        at[.nowPlaying] = nowPlaying == nil ? nil : playingSince
        return at.mapValues { min($0, now) } // the phone's clock may be ahead
    }

    /// Newest first; those without activity keep their order, after the others.
    public static func sorted(_ order: [HomeActivity], by at: [HomeActivity: Date]) -> [HomeActivity] {
        order.enumerated().sorted { a, b in
            let x = at[a.element] ?? .distantPast, y = at[b.element] ?? .distantPast
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }
}
