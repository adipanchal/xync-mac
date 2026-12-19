import Foundation

public struct PairedPhone: Codable, Equatable, Identifiable, Sendable {
    public let deviceId: String
    public let identityPub: String
    public var name: String
    public let platform: String
    var epoch: UUID?
    public var id: String { deviceId }
}

/// Paired phones (PROTOCOL.md §4.8). Public keys are not secret, so UserDefaults is fine;
/// the Mac's own private key lives in the Keychain.
public final class PairingStore {
    private let defaults: UserDefaults
    private let key = "pairedPhones"
    private let pausedKey = "pausedPhones"
    public private(set) var phones: [PairedPhone]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        phones = (defaults.data(forKey: key)).flatMap { try? JSONDecoder().decode([PairedPhone].self, from: $0) } ?? []
    }

    public func find(deviceId: String, identityPub: String) -> PairedPhone? {
        phones.first { $0.deviceId == deviceId && $0.identityPub == identityPub }
    }

    var selectedId: String? {
        get {
            let stored = defaults.string(forKey: "selectedPhone")
            return phones.first { $0.deviceId == stored }?.deviceId ?? phones.last?.deviceId
        }
        set { defaults.set(newValue, forKey: "selectedPhone") }
    }

    func updateName(_ hello: Hello) {
        guard let index = phones.firstIndex(where: { $0.deviceId == hello.deviceId && $0.identityPub == hello.identityPub }),
              phones[index].name != hello.name else { return }
        phones[index].name = hello.name
        persist()
    }

    public func save(_ hello: Hello) {
        phones.removeAll { $0.deviceId == hello.deviceId }
        phones.append(PairedPhone(deviceId: hello.deviceId, identityPub: hello.identityPub, name: hello.name, platform: hello.platform, epoch: UUID()))
        persist()
    }

    public func forget(_ deviceId: String) {
        phones.removeAll { $0.deviceId == deviceId }
        setPaused(deviceId, false)
        persist()
    }

    /// Phones the user disconnected without removing them (§4.11).
    public func isPaused(_ deviceId: String) -> Bool { defaults.stringArray(forKey: pausedKey)?.contains(deviceId) ?? false }

    public func setPaused(_ deviceId: String, _ on: Bool) {
        let others = (defaults.stringArray(forKey: pausedKey) ?? []).filter { $0 != deviceId }
        defaults.set(on ? others + [deviceId] : others, forKey: pausedKey)
    }

    private func persist() { defaults.set(try? JSONEncoder().encode(phones), forKey: key) }
}
