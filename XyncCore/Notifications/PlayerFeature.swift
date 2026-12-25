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
        let delta = playing ? date.timeIntervalSince(since) * 1000 * speed : 0
        let end = max(0, durationMs ?? Int64.max)
        let p = Double(positionMs) + delta
        guard p > 0 else { return 0 }
        return p >= Double(end) ? end : Int64(p)
    }

    public func position(atFraction fraction: Double) -> Int64 {
        guard let durationMs, durationMs > 0, fraction > 0 else { return 0 }
        if fraction >= 1 { return durationMs }
        return Int64(fraction * Double(durationMs))
    }
}

/// Receives `player.state` and sends `player.control`. Kept out of XyncState: it carries a picture.
public final class PlayerFeature: XyncFeature {
    private weak var server: XyncServer?
    private var art: [String: (key: String, jpeg: Data)] = [:] // deviceId -> last artwork (server queue)
    /// What the phone last said (server queue); the UI may show a guess on top until the next message.
    private var confirmed: [String: NowPlaying] = [:]
    private var shown: NowPlaying?
    /// The media volume of phones that play nothing: what they last said, and what's shown for the selected one.
    private var idleVolumes: [String: Int] = [:]
    private var idleVolume: Int?
    private var volumeTimer: DispatchWorkItem?

    /// Called on the server queue; nil = nothing playing.
    public var onChange: ((NowPlaying?) -> Void)?
    /// Called on the server queue: the phone's volume (0–100), playing or not; nil = it can't be changed.
    public var onVolume: ((Int?) -> Void)?

    public init() {}

    // The phone sends no update while playback is steady. Keep each live session current.
    public var handlesAllPhones: Bool { true }

    public func selectionChanged() {
        volumeTimer?.cancel()
        volumeTimer = nil
        pendingVolume = nil
        showConfirmed()
    }

    /// What the selected phone last said, without any guess.
    private func showConfirmed() {
        let d = server?.selectedDeviceId
        idleVolume = d.flatMap { idleVolumes[$0] }
        set(d.flatMap { confirmed[$0] })
    }

    public func disconnected(_ deviceId: String) {
        art[deviceId] = nil
        confirmed[deviceId] = nil
        idleVolumes[deviceId] = nil
        if server?.selectedDeviceId == deviceId { selectionChanged() }
    }

    public func forgot(_ deviceId: String) { disconnected(deviceId) }

    public func attach(to server: XyncServer) { self.server = server }

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        guard let m = message as? PlayerState else { return .notMine }
        guard m.active else {
            confirmed[deviceId] = nil
            idleVolumes[deviceId] = m.volume.map { min(100, max(0, $0)) }
            if server?.selectedDeviceId == deviceId { showConfirmed() }
            return .handled(nil)
        }
        idleVolumes[deviceId] = nil
        if let key = m.artKey, !payload.isEmpty, payload.count <= 150 * 1024 { art[deviceId] = (key, payload) }
        let jpeg = m.artKey.flatMap { key in art[deviceId].flatMap { $0.key == key ? $0.jpeg : nil } }
        let now = NowPlaying(deviceId: deviceId, app: m.app, appName: m.appName, title: m.title, artist: m.artist, album: m.album,
                             playing: m.playing ?? false, positionMs: m.positionMs ?? 0, durationMs: m.durationMs, speed: m.speed ?? 1,
                             actions: Set(m.actions ?? []), volume: m.volume.map { min(100, max(0, $0)) },
                             artKey: m.artKey, artwork: jpeg, since: Date())
        let old = confirmed.updateValue(now, forKey: deviceId)
        guard server?.selectedDeviceId == deviceId else { return .handled(nil) }
        idleVolume = nil
        if old?.title != now.title || old?.playing != now.playing || old?.app != now.app {
            Log.write("now playing: \(now.playing ? "▶" : "⏸") \(now.appName ?? now.app ?? "?")")
        }
        set(now)
        return .handled(nil)
    }

    private func set(_ p: NowPlaying?) {
        shown = p
        onChange?(p)
        onVolume?(p == nil ? idleVolume : p?.volume)
    }

    // MARK: UI (any thread)

    public func play() { control("play") { $0.playing = true; $0.since = Date() } }
    public func pause() { control("pause") { $0.positionMs = $0.position(); $0.playing = false; $0.since = Date() } }
    public func togglePlay() {
        server?.forSelection { [self] in
            guard var p = shown else { return }
            p.positionMs = p.position()
            p.playing.toggle()
            p.since = Date()
            set(p)
            send(PlayerControl(action: p.playing ? "play" : "pause"), to: p.deviceId)
        }
    }
    public func next() { control("next") { _ in } }
    public func previous() { control("previous") { _ in } }
    public func seek(toMs ms: Int64) { control("seek", positionMs: ms) { $0.positionMs = ms; $0.since = Date() } }

    /// Sends at most one volume change per 150 ms while a slider moves; the last value always goes out.
    public func setVolume(_ v: Int) {
        let v = min(100, max(0, v))
        server?.forSelection { [self] in
            guard let d = server?.selectedDeviceId, shown != nil || idleVolume != nil else { return }
            if shown == nil { idleVolume = v }
            var p = shown
            p?.volume = v
            set(p)
            guard volumeTimer == nil else { pendingVolume = v; return }
            send(PlayerControl(action: "volume", volume: v), to: d)
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                volumeTimer = nil
                if let v = pendingVolume, let d = server?.selectedDeviceId { pendingVolume = nil; send(PlayerControl(action: "volume", volume: v), to: d) }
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
            set(p)
            send(PlayerControl(action: action, positionMs: positionMs), to: p.deviceId)
        }
    }

    private func send(_ m: PlayerControl, to deviceId: String) {
        server?.sendAction(m, to: deviceId)
    }

    public func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        guard !ok, let m = message as? PlayerControl, server?.selectedDeviceId == deviceId else { return }
        Log.write("player \(m.action) refused: \(error ?? "?")")
        showConfirmed() // take back the guess
    }
}
