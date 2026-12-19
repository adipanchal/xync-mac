import Foundation

/// A feature module (Clipboard, Notifications, Files, …) plugged into the server.
/// All calls happen on the server's queue.
public protocol XyncFeature: AnyObject {
    var handlesAllPhones: Bool { get }
    func selectionChanged()
    func forgot(_ deviceId: String)
    func disconnected(_ deviceId: String)

    func attach(to server: XyncServer)
    /// Handle a phone message. `.notMine` lets other features try; `.handled(ack)` replies to actions.
    func handle(_ message: any XyncMessage, payload: Data, from deviceId: String) -> FeatureResult
    /// Add this feature's state to the Mac's `sync.snapshot`.
    func contribute(to snapshot: inout SyncSnapshot)
    /// A phone's `sync.snapshot` arrived (start of every paired session).
    func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String)
    /// An action this Mac sent finished: acked (`ok`), or failed (`error`: ack error, "expired", "disconnected").
    func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String)
}

public enum FeatureResult {
    case notMine
    /// Handled; the Ack answers an action (nil = plain message / unsupported action).
    case handled(Ack?)
    /// The feature sends the ack itself later (e.g. after hashing a file, PROTOCOL.md §5.2).
    case deferred
}

public extension XyncFeature {
    var handlesAllPhones: Bool { false }
    func selectionChanged() {}
    func forgot(_ deviceId: String) {}
    func disconnected(_ deviceId: String) {}

    func contribute(to snapshot: inout SyncSnapshot) {}
    func peerSnapshot(_ snapshot: SyncSnapshot, from deviceId: String) {}
    func actionCompleted(_ message: any XyncMessage, ok: Bool, error: String?, deviceId: String) {}
}
