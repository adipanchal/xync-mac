import Foundation

public let protocolVersion = 1

public func newId() -> String { UUID().uuidString.lowercased() }

/// A UUID exactly as §1 writes it (lowercase, hyphenated, 36 chars). Check ids from the phone this way
/// before they name anything on disk (§6.5 `fileId`).
public func isProtocolId(_ s: String) -> Bool {
    let u = Array(s.utf8)
    guard u.count == 36 else { return false }
    for (i, c) in u.enumerated() {
        if i == 8 || i == 13 || i == 18 || i == 23 {
            if c != UInt8(ascii: "-") { return false }
        } else if !((c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9")) || (c >= UInt8(ascii: "a") && c <= UInt8(ascii: "f"))) {
            return false
        }
    }
    return true
}
public func nowMs() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

/// Every protocol message: a Codable struct with a static wire `type` (PROTOCOL.md §1.1).
public protocol XyncMessage: Codable, Sendable {
    static var type: String { get }
    var id: String { get }
    var ts: Int64 { get }
}

/// Messages followed by `payloadSize` raw bytes.
public protocol HasPayload { var payloadSize: Int { get } }
extension FileChunk: HasPayload {}
extension MirrorFrame: HasPayload {}
extension MediaThumbs: HasPayload {}
extension ClipboardImage: HasPayload {}
extension Wallpaper: HasPayload {}
extension WallpaperMac: HasPayload {}
extension PlayerState: HasPayload {}

public struct ProtocolError: Error, CustomStringConvertible {
    public let description: String
    public init(_ d: String) { description = d }
}

/// JSON encoding rules (PROTOCOL.md §1): optionals omitted, unknown fields/types ignored.
public enum Wire {
    private struct TypeKey: CodingKey {
        var stringValue: String
        init(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
        static let type = TypeKey(stringValue: "type")
    }

    /// Adds "type" next to the message's own fields (same keyed container).
    private struct Envelope: Encodable {
        let message: any XyncMessage
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: TypeKey.self)
            try c.encode(Swift.type(of: message).type, forKey: .type)
            try message.encode(to: encoder)
        }
    }

    private struct Decoded: Decodable {
        let type: String
        let message: (any XyncMessage)?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: TypeKey.self)
            type = try c.decode(String.self, forKey: .type)
            message = try Wire.registry[type].map { try $0.init(from: decoder) }
        }
    }

    static let registry: [String: any XyncMessage.Type] =
        Dictionary(uniqueKeysWithValues: allMessageTypes.map { ($0.type, $0) })

    public static var knownTypes: Set<String> { Set(registry.keys) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }()

    public static func encode(_ m: any XyncMessage) throws -> Data { try encoder.encode(Envelope(message: m)) }

    /// `message` is nil for an unknown type (receivers ignore those).
    public static func decode(_ data: Data) throws -> (type: String, message: (any XyncMessage)?) {
        let d = try JSONDecoder().decode(Decoded.self, from: data)
        return (d.type, d.message)
    }

    public static func payloadSize(ofJSON data: Data) -> Int {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 0 }
        return (o["payloadSize"] as? NSNumber)?.intValue ?? 0
    }
}

/// Per-type delivery rules (PROTOCOL.md §5.2/§5.3, schema.json ack/queue/ttlMs/dedupe).
public struct Policy: Equatable {
    public let ack: Bool, queue: Bool, ttlMs: Int64?, dedupe: Bool

    public static func of(_ type: String) -> Policy {
        switch type {
        case "call.action", "call.dial": return Policy(ack: true, queue: true, ttlMs: 10_000, dedupe: true)
        case "sms.send": return Policy(ack: true, queue: true, ttlMs: 600_000, dedupe: true)
        case "sms.read", "calls.read": return Policy(ack: true, queue: true, ttlMs: 86_400_000, dedupe: true)
        case "notif.reply", "notif.dismiss", "dnd.set",
             "file.offer", "file.accept", "file.reject", "file.done", "file.cancel":
            return Policy(ack: true, queue: true, ttlMs: 120_000, dedupe: true)
        case "file.chunk": return Policy(ack: true, queue: false, ttlMs: nil, dedupe: false)
        case "mirror.start": return Policy(ack: true, queue: false, ttlMs: 60_000, dedupe: true)
        case "player.control", "phone.ring": return Policy(ack: true, queue: false, ttlMs: 10_000, dedupe: true)
        case "mirror.frame", "input.tap", "input.swipe", "input.key", "input.touch", "input.text", "input.edit", "ping", "pong":
            return Policy(ack: false, queue: false, ttlMs: nil, dedupe: false)
        default: return Policy(ack: false, queue: false, ttlMs: nil, dedupe: true)
        }
    }
}
