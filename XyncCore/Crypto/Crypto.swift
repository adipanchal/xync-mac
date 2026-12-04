import CryptoKit
import Foundation

/// PROTOCOL.md §4: canonical hello, X25519, HKDF-SHA256, ChaCha20-Poly1305 (CryptoKit).
public enum Canon {
    public static func string(_ s: String) -> String {
        var o = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\u{08}": o += "\\b"
            case "\t": o += "\\t"
            case "\n": o += "\\n"
            case "\u{0C}": o += "\\f"
            case "\r": o += "\\r"
            default:
                if u.value < 0x20 { o += String(format: "\\u%04x", u.value) } else { o.unicodeScalars.append(u) }
            }
        }
        return o + "\""
    }

    /// Exactly six fields, alphabetical, no whitespace (§4.4).
    public static func hello(_ h: Hello) -> Data {
        let s = "{\"deviceId\":\(string(h.deviceId)),\"ephemeralPub\":\(string(h.ephemeralPub)),"
            + "\"identityPub\":\(string(h.identityPub)),\"name\":\(string(h.name)),"
            + "\"platform\":\(string(h.platform)),\"protocolVersion\":\(h.protocolVersion)}"
        return Data(s.utf8)
    }

    public static func transcriptInput(_ a: Hello, _ b: Hello) -> Data {
        let aFirst = Array(a.deviceId.utf8).lexicographicallyPrecedes(Array(b.deviceId.utf8)) || a.deviceId == b.deviceId
        let (low, high) = aFirst ? (a, b) : (b, a)
        return Data("[".utf8) + hello(low) + Data(",".utf8) + hello(high) + Data("]".utf8)
    }
}

public func sha256(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }

/// QR pairing (§4.12).
public enum QRPairing {
    /// base64(HMAC-SHA256(key = secret, data = "xync v2 qr-pair" || transcript))
    public static func proof(secret: Data, transcript: Data) -> String {
        var data = Data("xync v2 qr-pair".utf8)
        data.append(transcript)
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: secret))).base64EncodedString()
    }

    /// Constant-time check of a proof the phone sent.
    public static func verify(_ proof: String, secret: Data, transcript: Data) -> Bool {
        guard let got = Data(base64Encoded: proof), got.count == 32 else { return false }
        var data = Data("xync v2 qr-pair".utf8)
        data.append(transcript)
        return HMAC<SHA256>.isValidAuthenticationCode(got, authenticating: data, using: SymmetricKey(data: secret))
    }

    public static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// xync://pair?v=1&id=…&n=…&k=…&s=…&a=host:port,…
    public static func uri(deviceId: String, name: String, identityPub: Data, secret: Data, addresses: [String]) -> String {
        func pct(_ s: String) -> String {
            // ASCII unreserved only, as Python's quote(safe='') does
            s.utf8.map { b -> String in
                let c = Character(Unicode.Scalar(b))
                return b < 0x80 && (c.isLetter || c.isNumber || "-._~".contains(c)) ? String(c) : String(format: "%%%02X", b)
            }.joined()
        }
        return "xync://pair?v=1&id=\(pct(deviceId))&n=\(pct(name))&k=\(base64url(identityPub))&s=\(base64url(secret))&a=\(addresses.joined(separator: ","))"
    }
}

public extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var d = Data(capacity: hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            d.append(b); i = j
        }
        self = d
    }
}

public struct SessionKeys {
    public let transcript: Data
    public let ikm: Data
    public let macToPhone: SymmetricKey
    public let phoneToMac: SymmetricKey

    /// 6-digit pairing code (§4.8).
    public var code: String {
        let v = transcript.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        return String(format: "%06u", v)
    }

    public static func commit(_ h: Hello) -> Data { sha256(Canon.hello(h)) }

    public static func derive(mine: Hello, peer: Hello,
                              identity: Curve25519.KeyAgreement.PrivateKey,
                              ephemeral: Curve25519.KeyAgreement.PrivateKey) throws -> SessionKeys {
        guard let pe = Data(base64Encoded: peer.ephemeralPub), let pi = Data(base64Encoded: peer.identityPub),
              pe.count == 32, pi.count == 32 else { throw ProtocolError("bad public key") }
        let dhEph = try ephemeral.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: pe)).withUnsafeBytes { Data($0) }
        let dhId = try identity.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: pi)).withUnsafeBytes { Data($0) }
        guard dhEph.contains(where: { $0 != 0 }), dhId.contains(where: { $0 != 0 }) else { throw ProtocolError("all-zero shared secret") }
        let ikm = dhEph + dhId
        let t = sha256(Canon.transcriptInput(mine, peer))
        func k(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: t, info: Data(info.utf8), outputByteCount: 32)
        }
        return SessionKeys(transcript: t, ikm: ikm, macToPhone: k("xync v2 mac->phone"), phoneToMac: k("xync v2 phone->mac"))
    }
}

/// One direction of the AEAD channel: nonce = 00000000 || counter (u64 BE), starting at 0.
public final class DirectionalCipher {
    private let key: SymmetricKey
    public var counter: UInt64 = 0

    public init(key: SymmetricKey) { self.key = key }

    private func nonce() throws -> ChaChaPoly.Nonce {
        var d = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { d.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: d)
    }

    /// ciphertext || 16-byte tag (never CryptoKit's `combined`, which prepends the nonce).
    public func seal(_ plaintext: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: nonce())
        counter += 1
        return box.ciphertext + box.tag
    }

    public func open(_ body: Data) throws -> Data {
        guard body.count >= 16 else { throw ProtocolError("frame shorter than tag") }
        let box = try ChaChaPoly.SealedBox(nonce: nonce(), ciphertext: body.dropLast(16), tag: body.suffix(16))
        let pt = try ChaChaPoly.open(box, using: key)
        counter += 1
        return pt
    }
}
