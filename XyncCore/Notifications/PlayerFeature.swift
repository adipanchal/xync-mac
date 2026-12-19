import Foundation

/// What the phone is playing (PROTOCOL.md §6.14), for the player on Home and in the menu bar.
public struct NowPlaying: Equatable, Sendable {
    public var deviceId: String
    public var app: String?
    public var appName: String?
    public var title: String?
    public var artist: String?
    public var album: String?
    public var playing: Bool
    /// Position at `since`; see `position(at:)`.
    public var positionMs: Int64
    public var durationMs: Int64?
    public var speed: Double
    public var actions: Set<String>
    /// 0–100, nil when the phone can't change it.
    public var volume: Int?
    public var artKey: String?
    /// JPEG, nil when the app shows none.
    public var artwork: Data?
    public var since: Date

    public func can(_ action: String) -> Bool { actions.contains(action) }

    /// The position now, counted forward from the last message while playing.
    public func position(at date: Date = Date()) -> Int64 {
        guard playing else { return positionMs }
        let p = positionMs + Int64(date.timeIntervalSince(since) * 1000 * speed)
        return max(0, durationMs.map { min(p, $0) } ?? p)
    }
}

/// Receives `player.state` and sends `player.control`. Kept out of XyncState: it carries a picture.
public final class PlayerFeature: XyncFeature {
    private weak var server: XyncServer?
    private var art: [String: (key: String, jpeg: Data)] = [:] // deviceId -> last artwork (server queue)
    /// What the phone last said (server queue); the UI may show a guess on top until the next message.
    private var confirmed: NowPlaying?
    private var shown: NowPlaying?
    private var volumeTimer: DispatchWorkItem?

    /// Called on the server queue; nil = nothing playing.
    public var onChange: ((NowPlaying?) -> Void)?

    public init() {}

    public func selectionChanged() {
        volumeTimer?.cancel()
        pendingVolume = nil
        art = [:]
        set(nil, confirmed: true)
    }

    public func attach(to server: XyncServer) { self.server = server }

    /// A new session: the phone sends its state and artwork again.
    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        art[deviceId] = nil
    }

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        guard let m = message as? PlayerState else { return .notMine }
        guard m.active else {
            if confirmed?.deviceId == deviceId || confirmed == nil { set(nil, confirmed: true) }
            return .handled(nil)
        }
        if let key = m.artKey, !payload.isEmpty { art[deviceId] = (key, payload) }
        let jpeg = m.artKey.flatMap { key in art[deviceId].flatMap { $0.key == key ? $0.jpeg : nil } }
        let now = NowPlaying(deviceId: deviceId, app: m.app, appName: m.appName, title: m.title, artist: m.artist, album: m.album,
                             playing: m.playing ?? false, positionMs: m.positionMs ?? 0, durationMs: m.durationMs, speed: m.speed ?? 1,
                             actions: Set(m.actions ?? []), volume: m.volume, artKey: m.artKey, artwork: jpeg, since: Date())
        if confirmed?.title != now.title || confirmed?.playing != now.playing || confirmed?.app != now.app {
            Log.write("now playing: \(now.playing ? "▶" : "⏸") \(now.appName ?? now.app ?? "?")")
        }
        set(now, confirmed: true)
        return .handled(nil)
    }

    private func set(_ p: NowPlaying?, confirmed isConfirmed: Bool) {
        if isConfirmed { confirmed = p }
        shown = p
        onChange?(p)
    }

    // MARK: UI (any thread)

    public func play() { control("play") { $0.playing = true; $0.since = Date() } }
    public func pause() { control("pause") { $0.positionMs = $0.position(); $0.playing = false; $0.since = Date() } }
    public func togglePlay() {
        server?.forSelection { [self] in if shown?.playing == true { pause() } else { play() } }
    }
    public func next() { control("next") { _ in } }
    public func previous() { control("previous") { _ in } }
    public func seek(toMs ms: Int64) { control("seek", positionMs: ms) { $0.positionMs = ms; $0.since = Date() } }

    /// Sends at most one volume change per 150 ms while a slider moves; the last value always goes out.
    public func setVolume(_ v: Int) {
        let v = min(100, max(0, v))
        server?.forSelection { [self] in
            guard var p = shown else { return }
            p.volume = v
            set(p, confirmed: false)
            guard volumeTimer == nil else { pendingVolume = v; return }
            send(PlayerControl(action: "volume", volume: v), to: p.deviceId)
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                volumeTimer = nil
                if let v = pendingVolume, let d = shown?.deviceId { pendingVolume = nil; send(PlayerControl(action: "volume", volume: v), to: d) }
            }
            volumeTimer = w
            server?.queue.asyncAfter(deadline: .now() + 0.15, execute: w)
        }
    }
    private var pendingVolume: Int?

    private func control(_ action: String, positionMs: Int64? = nil, guess: @escaping (inout NowPlaying) -> Void) {
        server?.forSelection { [self] in
            guard var p = shown else { return }
            guess(&p)
            set(p, confirmed: false)
            send(PlayerControl(action: action, positionMs: positionMs), to: p.deviceId)
        }
    }

    private func send(_ m: PlayerControl, to deviceId: String) {
        server?.sendAction(m, to: deviceId)
    }

    public func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        guard !ok, let m = message as? PlayerControl else { return }
        Log.write("player \(m.action) refused: \(error ?? "?")")
        server?.forSelection { [self] in set(confirmed, confirmed: true) } // take back the guess
    }
}
