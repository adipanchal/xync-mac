import Foundation

/// Find my phone (PROTOCOL.md §6.15): sends `phone.ring`; the phone rings for 30 s.
public final class FindPhoneFeature: XyncFeature {
    private weak var server: XyncServer?
    private var stopTimer: DispatchWorkItem?
    /// Called on the server queue: true while the phone should be ringing.
    public var onChange: ((Bool) -> Void)?
    /// Called on the server queue when the phone couldn't ring (offline, error).
    public var onFailed: ((String) -> Void)?
    private var ringing = false { didSet { if ringing != oldValue { onChange?(ringing) } } }

    /// How long the phone rings by itself (§6.15).
    static let ringSeconds = 30.0

    public init() {}

    public func selectionChanged() {
        stopTimer?.cancel()
        ringing = false
    }

    public func attach(to server: XyncServer) { self.server = server }

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult { .notMine }

    /// Starts ringing the connected phone, or stops it when it's ringing.
    public func toggle() {
        server?.forSelection { [self] in
            guard let server, let phone = server.selectedConnected else { onFailed?("not_connected"); return }
            let on = !ringing
            if on { ringing = true; scheduleStop() } else { stopTimer?.cancel(); ringing = false }
            Log.write("find phone: \(on ? "ring" : "stop")")
            server.sendAction(PhoneRing(on: on), to: phone)
        }
    }

    private func scheduleStop() {
        stopTimer?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.ringing = false }
        stopTimer = w
        server?.queue.asyncAfter(deadline: .now() + Self.ringSeconds, execute: w)
    }

    public func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        guard let m = message as? PhoneRing, m.on, !ok else { return }
        stopTimer?.cancel()
        ringing = false
        onFailed?(error ?? "failed")
    }
}
