import CryptoKit
import Foundation
import Security

/// Long-term identity (PROTOCOL.md §4.1) in the login Keychain: deviceId + X25519 private key.
public final class IdentityStore {
    public let deviceId: String
    public let privateKey: Curve25519.KeyAgreement.PrivateKey
    /// Set when the Keychain could not be read (e.g. access denied): identity is temporary.
    public private(set) var keychainError: String?

    public var publicKeyBase64: String { privateKey.publicKey.rawRepresentation.base64EncodedString() }

    /// "Aditya's MacBook Pro" (System Settings → General → Sharing → name), 1–64 chars.
    public var name: String {
        let n = Host.current().localizedName ?? "Mac"
        return String((n.isEmpty ? "Mac" : n).prefix(64))
    }

    private struct Stored: Codable { let deviceId: String; let identityPriv: String }
    private static let service = "com.theadidev.xync.mac.identity"
    private static let account = "identity"

    /// In-memory identity for tests (never touches the Keychain).
    public init(ephemeral: Void) {
        deviceId = newId()
        privateKey = Curve25519.KeyAgreement.PrivateKey()
    }

    public init() {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecSuccess, let data = out as? Data,
           let s = try? JSONDecoder().decode(Stored.self, from: data),
           let raw = Data(base64Encoded: s.identityPriv),
           let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            deviceId = s.deviceId
            privateKey = key
            return
        }
        deviceId = newId()
        privateKey = Curve25519.KeyAgreement.PrivateKey()
        guard status == errSecItemNotFound else {
            keychainError = "Keychain read failed (\(status)); using a temporary identity"
            return
        }
        let stored = Stored(deviceId: deviceId, identityPriv: privateKey.rawRepresentation.base64EncodedString())
        query.removeValue(forKey: kSecReturnData as String)
        query.removeValue(forKey: kSecMatchLimit as String)
        query[kSecValueData as String] = try! JSONEncoder().encode(stored)
        query[kSecAttrLabel as String] = "Xync device identity"
        let add = SecItemAdd(query as CFDictionary, nil)
        if add != errSecSuccess { keychainError = "Keychain write failed (\(add))" }
    }
}
