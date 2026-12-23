import Foundation

public struct CallInfo: Equatable {
    public enum State: String { case ringing, active }
    public let state: State
    public let number: String?
    public let contactName: String?
    public let phoneName: String
    public let since: Date
    /// The phone's microphone is muted (§6.7 Mute; only while active).
    public var muted: Bool
    public var title: String { contactName ?? number ?? "Unknown caller" }

    public init(state: State, number: String?, contactName: String?, phoneName: String, since: Date, muted: Bool = false) {
        self.state = state; self.number = number; self.contactName = contactName; self.phoneName = phoneName; self.since = since
        self.muted = muted
    }
}

/// Calls on the Mac (PROTOCOL.md §6.7): incoming-call popup state, answer/decline/end, dial.
/// Call audio stays on the phone.
public final class CallsFeature: XyncFeature {
    private weak var server: XyncServer?
    private var calls: [String: CallInfo] = [:]
    private var pendingCalls: [String: Date] = [:]

    public init() {}

    // call.state often changes after sync.snapshot while a different phone is selected.
    public var handlesAllPhones: Bool { true }

    public func selectionChanged() {
        pendingCalls.removeAll()
        let current = server?.selectedDeviceId.flatMap { calls[$0] }
        server?.mutateState { $0.call = current; $0.callError = nil }
    }

    public func disconnected(_ deviceId: String) {
        calls[deviceId] = nil
        if deviceId == server?.selectedDeviceId { selectionChanged() }
    }

    public func forgot(_ deviceId: String) { disconnected(deviceId) }

    public func attach(to server: XyncServer) { self.server = server }

    public func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult {
        guard let c = message as? CallState else { return .notMine }
        apply(state: c.state, number: c.number, name: c.contactName, muted: c.muted == true, from: deviceId)
        return .handled(nil)
    }

    public func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {
        apply(state: snapshot.call?.state ?? "ended", number: snapshot.call?.number, name: snapshot.call?.contactName,
              muted: snapshot.call?.muted == true, from: deviceId)
    }

    private func apply(state: String, number: String?, name: String?, muted: Bool, from deviceId: String) {
        let phone = server?.phoneName(deviceId) ?? "phone"
        let previous = calls[deviceId]
        calls[deviceId] = CallInfo.State(rawValue: state).map { st in
            let same = previous?.state == st && previous?.number == number
            return CallInfo(state: st, number: number, contactName: name, phoneName: phone,
                            since: same ? previous?.since ?? Date() : Date(), muted: st == .active && muted)
        }
        guard deviceId == server?.selectedDeviceId else { return }
        let current = calls[deviceId]
        server?.mutateState { $0.call = current; $0.callError = nil }
        Log.write("call \(state)")
    }

    // MARK: UI (any thread)

    public func answer(since: Date? = nil) { act(CallAction(action: "answer"), since: since) }
    public func decline(since: Date? = nil) { act(CallAction(action: "decline"), since: since) }
    public func end(since: Date? = nil) { act(CallAction(action: "end"), since: since) }

    /// Mute / unmute the phone's microphone. The button flips at once; the phone's call.state confirms it
    /// (and a refusal flips it back, see actionCompleted).
    public func setMuted(_ on: Bool, since: Date? = nil) {
        act(CallAction(action: on ? "mute" : "unmute"), since: since)
    }

    public func dial(_ number: String) {
        let n = number.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        act(CallDial(number: n))
    }

    private func act(_ m: any XyncMessage, since: Date? = nil) {
        server?.forSelection { [self] in
            guard let server, let phone = server.selectedDeviceId else { return }
            if let command = m as? CallAction {
                let expected: CallInfo.State = ["answer", "decline"].contains(command.action) ? .ringing : .active
                guard let current = calls[phone], current.state == expected, phone == server.selectedConnected,
                      since == nil || since == current.since else { return }
                pendingCalls[m.id] = current.since
                if ["mute", "unmute"].contains(command.action) {
                    server.mutateState { s in if s.call?.state == .active { s.call?.muted = command.action == "mute" } }
                }
            }
            server.sendAction(m, to: phone)
        }
    }

    public func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {
        guard deviceId == server?.selectedDeviceId else { return }
        if message is CallAction {
            guard let since = pendingCalls.removeValue(forKey: message.id), calls[deviceId]?.since == since else { return }
        }
        guard !ok, message is CallAction || message is CallDial else { return }
        let what = (message as? CallAction)?.action ?? "dial"
        if what == "mute" || what == "unmute" { server?.mutateState { s in if s.call?.state == .active { s.call?.muted = what == "unmute" } } }
        let why = error == "permission_denied" ? "phone permission is off in Xync on the phone"
            : error == "not_found" ? "the call already ended" : error == "expired" ? "phone not reachable" : "the phone refused"
        server?.mutateState { $0.callError = "Couldn't \(what): \(why)" }
    }
}
