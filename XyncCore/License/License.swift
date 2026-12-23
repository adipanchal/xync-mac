import Foundation
import IOKit

/// Xync for Mac is paid: a 14-day trial from the first launch, then a Dodo Payments license key
/// (PROTOCOL.md §4.13 for what the phone sees). Everything here runs on the Mac; the phone app is free.
/// Only official builds (scripts/release.sh compiles with `XYNC_OFFICIAL`) have a
/// trial: Xync is open source, and a copy someone builds from source is free, with no trial and no key.
public enum LicenseConfig {
    public static let trialDays = 14
    /// How long a license keeps working without reaching Dodo to re-check it (a refund, a cancelled
    /// key disabled in Dodo or a deactivation shows up at the next check).
    public static let offlineGraceDays = 30
    /// How often a licensed Mac re-checks its key while it can reach the internet.
    public static let checkEvery: TimeInterval = 24 * 3600

    /// Keep the checkout and the product accepted by the licensing client in sync.
    public static let liveProductId = "pdt_0NuPowHS7Nf2aluqVfgMi"
    public static let liveCheckout = URL(string: "https://checkout.dodopayments.com/buy/\(liveProductId)?quantity=1")!

    #if DEBUG
    public static let productIds: Set<String> = []
    public static let testProductIds: Set<String> = ["pdt_0NuPkXatQHJLOaMcpK938"]
    /// The development site adds the return URL for the test checkout.
    public static let buyURL = URL(string: "http://localhost:5173/#pricing")!
    #else
    public static let productIds: Set<String> = [liveProductId]
    public static let testProductIds: Set<String> = []
    public static let buyURL = liveCheckout
    #endif
}

/// A key activated on this Mac.
public struct LicenseInfo: Codable, Equatable, Sendable {
    public var key: String
    /// Dodo's activation instance (lki_…), needed to deactivate.
    public var instanceId: String
    /// The Mac it was activated on (IOPlatformUUID). A copied record on another Mac doesn't count.
    public var macId: String
    public var productId: String?
    public var productName: String?
    public var customerName: String?
    public var customerEmail: String?
    public var activatedAt: Date
    public var lastValidated: Date
    /// Dodo said the key is no longer valid (refund, key disabled, instance removed).
    public var revoked = false
    /// Activated against Dodo's test mode (debug builds only).
    public var testMode = false
}

/// What's stored (Keychain, see `KeychainLicenseStorage`).
public struct LicenseRecord: Codable, Equatable, Sendable {
    public var trialStart: Date
    /// The latest time Xync has seen, so turning the clock back doesn't stretch the trial.
    public var lastSeen: Date
    public var license: LicenseInfo?

    public init(trialStart: Date, lastSeen: Date? = nil, license: LicenseInfo? = nil) {
        self.trialStart = trialStart
        self.lastSeen = lastSeen ?? trialStart
        self.license = license
    }
}

public enum LicenseStatus: Equatable, Sendable {
    /// In the trial: every feature works.
    case trial(endsAt: Date, daysLeft: Int)
    case licensed(LicenseInfo)
    /// Licensed, but not checked for longer than the offline grace: locked until a check succeeds.
    case checkNeeded(LicenseInfo)
    /// Trial over, no working license. `revoked` holds a key Dodo turned down.
    case expired(revoked: LicenseInfo?)
    /// Cannot read the saved record or persist a new trial. Never report this as expiry.
    case storageUnavailable
    /// Built from source, not an official release: free, nothing to check.
    case sourceBuild

    /// Xync stops syncing with the phone.
    public var locked: Bool {
        switch self {
        case .trial, .licensed, .sourceBuild: return false
        case .checkNeeded, .expired, .storageUnavailable: return true
        }
    }

    public var license: LicenseInfo? {
        switch self {
        case .licensed(let l), .checkNeeded(let l): return l
        case .expired(let l): return l
        case .trial, .sourceBuild, .storageUnavailable: return nil
        }
    }

    /// From the stored record. `now` is clamped to `lastSeen` (clock turned back).
    public static func of(_ r: LicenseRecord, now: Date, macId: String) -> LicenseStatus {
        let now = max(now, r.lastSeen)
        let mine = r.license.flatMap { $0.macId == macId ? $0 : nil }
        if let l = mine, !l.revoked {
            if now.timeIntervalSince(l.lastValidated) <= Double(LicenseConfig.offlineGraceDays) * 86400 { return .licensed(l) }
        }
        let end = r.trialStart.addingTimeInterval(Double(LicenseConfig.trialDays) * 86400)
        if now < end {
            return .trial(endsAt: end, daysLeft: max(1, Int((end.timeIntervalSince(now) / 86400).rounded(.up))))
        }
        if let l = mine, !l.revoked { return .checkNeeded(l) }
        return .expired(revoked: mine?.revoked == true ? mine : nil)
    }
}

// MARK: - Storage

public protocol LicenseStorage: AnyObject {
    func load() -> LicenseRecord?
    @discardableResult func save(_ record: LicenseRecord) -> Bool
}

public final class MemoryLicenseStorage: LicenseStorage {
    public var record: LicenseRecord?
    public init(_ record: LicenseRecord? = nil) { self.record = record }
    public func load() -> LicenseRecord? { record }
    @discardableResult public func save(_ record: LicenseRecord) -> Bool { self.record = record; return true }
}

/// Store the record in the protected password field. Read old metadata only for migration.
public final class KeychainLicenseStorage: LicenseStorage {
    // Debug trials and activations must never replace a customer's saved license.
    #if DEBUG
    private static let service = "com.theadidev.xync.mac.license.test"
    private static let legacyKey = "licenseRecord.test"
    #else
    private static let service = "com.theadidev.xync.mac.license"
    private static let legacyKey = "licenseRecord"
    #endif
    private let defaultsKey: String
    private let defaults: UserDefaults
    private let readItem: () -> (OSStatus, [String: Any])
    private let writeItem: ([String: Any]) -> OSStatus
    private var writable = false

    public convenience init(defaults: UserDefaults = .standard) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service, kSecAttrAccount as String: "license"]
        self.init(defaults: defaults, defaultsKey: Self.legacyKey, read: {
            var q = base
            q[kSecReturnData as String] = true
            q[kSecReturnAttributes as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            return (status, out as? [String: Any] ?? [:])
        }, write: { fields in
            let status = SecItemUpdate(base as CFDictionary, fields as CFDictionary)
            if status != errSecItemNotFound { return status }
            var item = base.merging(fields) { _, value in value }
            item[kSecAttrLabel as String] = "Xync license"
            return SecItemAdd(item as CFDictionary, nil)
        })
    }

    init(defaults: UserDefaults, defaultsKey: String = "licenseRecord", read: @escaping () -> (OSStatus, [String: Any]),
         write: @escaping ([String: Any]) -> OSStatus) {
        self.defaults = defaults
        self.defaultsKey = defaultsKey
        readItem = read
        writeItem = write
    }

    public func load() -> LicenseRecord? {
        let (status, fields) = readItem()
        writable = false
        // On a read failure writable stays false, so starting a trial cannot overwrite the item.
        guard status == errSecSuccess || status == errSecItemNotFound else { return nil }
        func decode(_ bytes: Data?) -> LicenseRecord? {
            bytes.flatMap { try? Self.decoder.decode(LicenseRecord.self, from: $0) }
        }
        let data = fields[kSecValueData as String] as? Data ?? Data()
        let legacy = fields[kSecAttrGeneric as String] as? Data ?? Data()
        let backup = decode(defaults.data(forKey: defaultsKey))
        var record = decode(data)
        guard data.isEmpty || record != nil else { return nil }
        if record == nil {
            record = decode(legacy)
            guard legacy.isEmpty || record != nil else { return nil }
            if record == nil, let created = fields[kSecAttrCreationDate as String] as? Date {
                record = LicenseRecord(trialStart: created)
            }
        }
        writable = true
        if let backup {
            // A legacy preference alone must never grant a paid entitlement.
            if record == nil { record = LicenseRecord(trialStart: backup.trialStart) }
            if var merged = record {
                merged.trialStart = min(merged.trialStart, backup.trialStart)
                merged.lastSeen = max(merged.lastSeen, backup.lastSeen)
                if data.isEmpty, merged.license == nil {
                    merged.license = backup.license
                    merged.license?.lastValidated = .distantPast
                }
                record = merged
            }
        }
        if let record, data.isEmpty || !legacy.isEmpty || backup != nil { save(record) }
        return record
    }

    @discardableResult
    public func save(_ record: LicenseRecord) -> Bool {
        guard writable else { return false }
        var stored = record
        stored.license?.customerName = nil
        guard let data = try? Self.encoder.encode(stored),
              writeItem([kSecValueData as String: data]) == errSecSuccess else { return false }
        let (status, fields) = readItem()
        guard status == errSecSuccess, fields[kSecValueData as String] as? Data == data else { return false }
        if let legacy = fields[kSecAttrGeneric as String] as? Data, !legacy.isEmpty {
            // The protected record is already committed. Retry cleanup on the next load.
            // Reporting a failed activation here would revoke the key we just saved.
            if writeItem([kSecAttrGeneric as String: Data()]) != errSecSuccess { return true }
        }
        defaults.removeObject(forKey: defaultsKey)
        return true
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()
}

/// This Mac's hardware UUID (IOPlatformUUID), the same one System Information shows.
public func macHardwareId() -> String {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    defer { IOObjectRelease(service) }
    let uuid = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
    return uuid ?? "unknown"
}

// MARK: - Dodo Payments

public enum LicenseError: LocalizedError, Equatable {
    case busy
    case empty
    case notFound
    case inactive
    case limitReached
    case wrongProduct
    case storageUnavailable
    case notConfigured
    case offline(String)
    case server(Int)

    public var errorDescription: String? {
        switch self {
        case .busy: return "Another license request is in progress. Try again in a moment."
        case .empty: return "Enter your license key."
        case .notFound: return "That license key doesn't exist. Check it against the email from your purchase."
        case .inactive: return "That license key isn't active. It may have been refunded or disabled."
        case .limitReached: return "That license key is already in use on as many Macs as it allows. Deactivate it on another Mac first."
        case .wrongProduct: return "That license key isn't for Xync."
        case .storageUnavailable: return "Xync could not save the license. Check Keychain access and reopen Xync."
        case .notConfigured: return "This build of Xync can't activate licenses yet."
        case .offline(let why): return "Couldn't reach the license server. Check your internet connection and try again. (\(why))"
        case .server(let code): return "The license server had a problem (\(code)). Try again in a moment."
        }
    }
}

/// Dodo's public license endpoints (no API key): POST /licenses/activate, /validate, /deactivate.
public struct DodoLicenseClient: Sendable {
    public struct Activation: Equatable, Sendable {
        public var instanceId: String
        public var productId: String?
        public var productName: String?
        public var customerName: String?
        public var customerEmail: String?
    }

    public var session: URLSession = .shared

    public init(session: URLSession = .shared) { self.session = session }

    static func host(test: Bool) -> URL { URL(string: test ? "https://test.dodopayments.com" : "https://live.dodopayments.com")! }

    public func activate(key: String, name: String, test: Bool) async throws -> Activation {
        let (status, data) = try await post("licenses/activate", ["license_key": key, "name": name], test: test)
        switch status {
        case 200, 201: break
        case 403: throw LicenseError.inactive
        case 404: throw LicenseError.notFound
        case 422: throw LicenseError.limitReached
        default: throw LicenseError.server(status)
        }
        return try Self.parseActivation(data)
    }

    /// Whether the key is active, unexpired, and (with `instanceId`) still activated here.
    public func validate(key: String, instanceId: String, test: Bool) async throws -> Bool {
        let (status, data) = try await post("licenses/validate", ["license_key": key, "license_key_instance_id": instanceId], test: test)
        switch status {
        case 200: return try Self.parseValid(data)
        case 403, 404: return false
        default: throw LicenseError.server(status)
        }
    }

    /// Frees this Mac's activation. An instance that's already gone counts as done.
    public func deactivate(key: String, instanceId: String, test: Bool) async throws {
        let (status, _) = try await post("licenses/deactivate", ["license_key": key, "license_key_instance_id": instanceId], test: test)
        switch status {
        case 200...299, 403, 404: return
        default: throw LicenseError.server(status)
        }
    }

    static func parseActivation(_ data: Data) throws -> Activation {
        struct Product: Decodable { let product_id: String?; let name: String? }
        struct Customer: Decodable { let name: String?; let email: String? }
        struct Body: Decodable { let id: String; let product: Product?; let customer: Customer? }
        guard let b = try? JSONDecoder().decode(Body.self, from: data) else { throw LicenseError.server(-1) }
        return Activation(instanceId: b.id, productId: b.product?.product_id, productName: b.product?.name,
                          customerName: b.customer?.name, customerEmail: b.customer?.email)
    }

    static func parseValid(_ data: Data) throws -> Bool {
        struct Body: Decodable { let valid: Bool }
        guard let b = try? JSONDecoder().decode(Body.self, from: data) else { throw LicenseError.server(-1) }
        return b.valid
    }

    private func post(_ path: String, _ body: [String: String], test: Bool) async throws -> (Int, Data) {
        var req = URLRequest(url: Self.host(test: test).appendingPathComponent(path), timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONEncoder().encode(body)
        do {
            let (data, resp) = try await session.data(for: req)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            throw LicenseError.offline(error.localizedDescription)
        }
    }
}
