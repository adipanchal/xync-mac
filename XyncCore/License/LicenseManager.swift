import Combine
import Foundation

/// The trial and the license on this Mac: works out the status, activates, re-checks and deactivates keys.
@MainActor
public final class LicenseManager: ObservableObject {
    @Published public private(set) var status: LicenseStatus
    /// A check (validate) is running.
    @Published public private(set) var checking = false

    private let storage: LicenseStorage
    private let client: DodoLicenseClient
    private let macId: String
    private let macName: () -> String
    private let now: () -> Date
    /// Debug builds also accept keys from Dodo's test mode; release builds only live keys.
    private let allowTestMode: Bool
    private let productIds: Set<String>
    /// An official release (trial and license); otherwise built from source and free.
    private let official: Bool
    private var record: LicenseRecord
    private var timer: Timer?

    public init(storage: LicenseStorage = KeychainLicenseStorage(), client: DodoLicenseClient = DodoLicenseClient(),
                macId: String = macHardwareId(), macName: @escaping () -> String = { Host.current().localizedName ?? "Mac" },
                now: @escaping () -> Date = Date.init, allowTestMode: Bool = LicenseManager.isDebugBuild,
                productIds: Set<String> = LicenseConfig.productIds, official: Bool = LicenseManager.isOfficialBuild) {
        self.storage = storage
        self.client = client
        self.macId = macId
        self.macName = macName
        self.now = now
        self.allowTestMode = allowTestMode
        self.productIds = productIds
        self.official = official
        let t = now()
        if let r = storage.load() {
            record = r
        } else {
            record = LicenseRecord(trialStart: t)
            storage.save(record)
            Log.write("license: trial started")
        }
        status = official ? LicenseStatus.of(record, now: t, macId: macId) : .sourceBuild
        Log.write("license: \(Self.describe(status))")
    }

    /// Built by scripts/release.sh or scripts/make-dmg.sh (`XYNC_OFFICIAL`). Anything else, a build from
    /// source included, is free and never locks.
    public nonisolated static var isOfficialBuild: Bool {
        #if XYNC_OFFICIAL
        return true
        #elseif DEBUG
        // Testing aid: `defaults write com.theadidev.xync.mac XyncOfficialBuild -bool YES` gives a debug build the trial and license.
        return UserDefaults.standard.bool(forKey: "XyncOfficialBuild")
        #else
        return false
        #endif
    }

    public nonisolated static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// Re-works out the status now and then, and re-checks the key once a day.
    public func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    private func tick() {
        guard official else { return }
        refresh()
        if let l = record.license, l.macId == macId, !l.revoked,
           now().timeIntervalSince(l.lastValidated) >= LicenseConfig.checkEvery {
            Task { await check() }
        }
    }

    /// The status from the stored record, and `lastSeen` moved forward (saved at most hourly).
    public func refresh() {
        guard official else { return }
        let t = now()
        if t.timeIntervalSince(record.lastSeen) > 3600 {
            record.lastSeen = t
            storage.save(record)
        }
        var r = record
        #if DEBUG
        // Testing aid: `defaults write com.theadidev.xync.mac XyncTrialOffsetDays -int 15` ends the trial (not saved).
        let offset = UserDefaults.standard.integer(forKey: "XyncTrialOffsetDays")
        if offset != 0 {
            r.trialStart.addTimeInterval(-Double(offset) * 86400)
            r.license?.lastValidated.addTimeInterval(-Double(offset) * 86400)
        }
        #endif
        let s = LicenseStatus.of(r, now: t, macId: macId)
        if s != status {
            Log.write("license: \(Self.describe(s))")
            status = s
        }
    }

    // MARK: - Actions

    /// Activates `key` on this Mac (Dodo `/licenses/activate`, instance named after the Mac).
    public func activate(_ raw: String) async throws {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw LicenseError.empty }
        if productIds.isEmpty && !allowTestMode { throw LicenseError.notConfigured }
        var test = false
        let a: DodoLicenseClient.Activation
        do {
            a = try await client.activate(key: key, name: macName(), test: false)
        } catch LicenseError.notFound where allowTestMode {
            a = try await client.activate(key: key, name: macName(), test: true)
            test = true
        }
        if !productIds.isEmpty, !(a.productId.map(productIds.contains) ?? false) {
            Log.write("license: key is for product \(a.productId ?? "?"), not Xync")
            try? await client.deactivate(key: key, instanceId: a.instanceId, test: test) // give the activation back
            throw LicenseError.wrongProduct
        }
        // a different key that was active here: free its activation (best effort)
        if let old = record.license, old.macId == macId, !old.revoked, old.instanceId != a.instanceId {
            let c = client
            Task.detached { try? await c.deactivate(key: old.key, instanceId: old.instanceId, test: old.testMode) }
        }
        let t = now()
        record.license = LicenseInfo(key: key, instanceId: a.instanceId, macId: macId, productId: a.productId, productName: a.productName,
                                     customerName: a.customerName, customerEmail: a.customerEmail, activatedAt: t, lastValidated: t,
                                     testMode: test)
        storage.save(record)
        Log.write("license: activated\(test ? " (test mode)" : "") for \(a.productName ?? a.productId ?? "?")")
        refresh()
    }

    /// Asks Dodo whether the key still holds (`/licenses/validate`). Offline: nothing changes, and the
    /// license keeps working until the offline grace runs out. Returns false when it couldn't check.
    @discardableResult
    public func check() async -> Bool {
        guard !checking, var l = record.license, l.macId == macId else { return false }
        checking = true
        defer { checking = false }
        do {
            let valid = try await client.validate(key: l.key, instanceId: l.instanceId, test: l.testMode)
            if valid { l.lastValidated = now() }
            l.revoked = !valid
            if record.license?.instanceId == l.instanceId { record.license = l } // not replaced meanwhile
            storage.save(record)
            Log.write("license: checked, \(valid ? "valid" : "no longer valid")")
            refresh()
            return true
        } catch {
            Log.write("license: check failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Frees this Mac's activation (`/licenses/deactivate`) and forgets the key here.
    /// Throws when Dodo can't be reached, so the activation isn't lost.
    public func deactivate() async throws {
        guard let l = record.license else { return }
        if l.macId == macId, !l.revoked {
            try await client.deactivate(key: l.key, instanceId: l.instanceId, test: l.testMode)
        }
        record.license = nil
        storage.save(record)
        Log.write("license: deactivated on this Mac")
        refresh()
    }

    static func describe(_ s: LicenseStatus) -> String {
        switch s {
        case .trial(_, let d): return "trial, \(d) day(s) left"
        case .licensed(let l): return "licensed (\(l.productName ?? l.productId ?? "?"))"
        case .checkNeeded: return "license not checked for \(LicenseConfig.offlineGraceDays) days; locked until it can be"
        case .expired(let l): return l == nil ? "trial over, locked" : "license no longer valid, locked"
        case .sourceBuild: return "built from source, free"
        }
    }
}
