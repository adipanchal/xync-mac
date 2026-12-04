import Foundation

/// Wire framing (PROTOCOL.md §3).
public enum Framing {
    public static let maxFrame = 1_048_576
    public static let maxHandshakeFrame = 16_384

    public static func frame(_ body: Data) -> Data {
        var len = UInt32(body.count).bigEndian
        return Data(bytes: &len, count: 4) + body
    }

    public static func encodeInner(_ m: any XyncMessage, payload: Data = Data()) throws -> Data {
        let j = try Wire.encode(m)
        var len = UInt32(j.count).bigEndian
        return Data(bytes: &len, count: 4) + j + payload
    }

    public struct Inbound {
        public let type: String
        public let message: (any XyncMessage)?
        public let payload: Data
    }

    public static func decodeInner(_ body: Data) throws -> Inbound {
        let b = Data(body) // reset indices
        guard b.count >= 4 else { throw ProtocolError("inner frame too short") }
        let jlen = Int(b.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard 4 + jlen <= b.count else { throw ProtocolError("json length exceeds frame") }
        let json = b.subdata(in: 4..<(4 + jlen))
        let payload = b.subdata(in: (4 + jlen)..<b.count)
        let decoded: (type: String, message: (any XyncMessage)?)
        do { decoded = try Wire.decode(json) } catch { throw ProtocolError("bad json: \(error)") }
        guard payload.count == Wire.payloadSize(ofJSON: json) else { throw ProtocolError("payload length mismatch") }
        return Inbound(type: decoded.type, message: decoded.message, payload: payload)
    }
}

/// Accumulates TCP bytes and yields complete frame bodies.
struct FrameBuffer {
    private var buf = Data()

    mutating func append(_ d: Data) { buf.append(d) }

    /// Next complete body, nil if more bytes are needed. Throws if the length exceeds `limit`.
    mutating func next(limit: Int) throws -> Data? {
        guard buf.count >= 4 else { return nil }
        let n = Int(buf.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard n <= limit else { throw ProtocolError("frame length \(n) exceeds \(limit)") }
        guard buf.count >= 4 + n else { return nil }
        let body = buf.subdata(in: (buf.startIndex + 4)..<(buf.startIndex + 4 + n))
        buf = Data(buf.dropFirst(4 + n))
        return body
    }
}
