import Combine
import Foundation

/// The trial and the license on this Mac: works out the status, activates, re-checks and deactivates keys.
@MainActor
public final class LicenseManager: ObservableObject {
    @Published public private(set) var status: LicenseStatus
    /// A check (validate) is running.
    @Published public private(set) var checking = false
    private var changing = false

    private let storage: LicenseStorage
    private let client: DodoLicenseClient
    private let macId: String
    private let macName: () -> String
    private let now: () -> Date
    private let productIds: Set<String>
    private let testProductIds: Set<String>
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
        self.testProductIds = allowTestMode ? LicenseConfig.testProductIds : []
        self.productIds = productIds
        self.official = official
        record = LicenseRecord(trialStart: now())
        status = .sourceBuild
        if official { loadRecord() }
    }

    public func retryStorage() {
        guard status == .storageUnavailable else { return }
        loadRecord()
        tick()
    }

    private func loadRecord() {
        let t = now()
        if var r = storage.load() {
            // Older builds shared the Keychain and allowed arbitrary test products.
            if let saved = r.license {
                let allowed = saved.testMode ? testProductIds : productIds
                if !allowed.contains(saved.productId ?? "") { r.license = nil }
            }
            record = r
        } else {
            record = LicenseRecord(trialStart: t)
            guard storage.save(record) else {
                status = .storageUnavailable
                return
            }
            Log.write("license: trial started")
        }
        status = LicenseStatus.of(record, now: t, macId: macId)
        Log.write("license: \(Self.describe(status))")
    }

    /// Built by scripts/release.sh (`XYNC_OFFICIAL`). Anything else, a build from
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
        guard official, status != .storageUnavailable else { return }
        refresh()
        if let l = record.license, l.macId == macId, !l.revoked,
           now().timeIntervalSince(l.lastValidated) >= LicenseConfig.checkEvery {
            Task { await check() }
        }
    }

    /// The status from the stored record, and `lastSeen` moved forward (saved at most hourly).
    public func refresh() {
        guard official, status != .storageUnavailable else { return }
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
        guard official else { throw LicenseError.notConfigured }
        guard status != .storageUnavailable else { throw LicenseError.storageUnavailable }
        guard !changing, !checking else { throw LicenseError.busy }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw LicenseError.empty }
        guard !productIds.isEmpty || !testProductIds.isEmpty else { throw LicenseError.notConfigured }
        if case .licensed(let saved) = status, saved.key == key { return }
        changing = true
        defer { changing = false }
        var test = productIds.isEmpty
        let a: DodoLicenseClient.Activation
        do {
            a = try await client.activate(key: key, name: macName(), test: test)
        } catch LicenseError.notFound where !test && !testProductIds.isEmpty {
            a = try await client.activate(key: key, name: macName(), test: true)
            test = true
        }
        let allowed = test ? testProductIds : productIds
        if !allowed.contains(a.productId ?? "") {
            Log.write("license: key is for product \(a.productId ?? "?"), not Xync")
            try? await client.deactivate(key: key, instanceId: a.instanceId, test: test) // give the activation back
            throw LicenseError.wrongProduct
        }
        var next = record
        let t = now()
        next.license = LicenseInfo(key: key, instanceId: a.instanceId, macId: macId, productId: a.productId, productName: a.productName,
                                     customerName: a.customerName, customerEmail: a.customerEmail, activatedAt: t, lastValidated: t,
                                     testMode: test)
        guard storage.save(next) else {
            if record.license?.instanceId != a.instanceId {
                try? await client.deactivate(key: key, instanceId: a.instanceId, test: test)
            }
            throw LicenseError.storageUnavailable
        }
        // a different key that was active here: free its activation (best effort)
        if let old = record.license, old.macId == macId, !old.revoked, old.instanceId != a.instanceId {
            let c = client
            Task.detached { try? await c.deactivate(key: old.key, instanceId: old.instanceId, test: old.testMode) }
        }
        record = next
        Log.write("license: activated\(test ? " (test mode)" : "") for \(a.productName ?? a.productId ?? "?")")
        refresh()
    }

    /// Asks Dodo whether the key still holds (`/licenses/validate`). Offline: nothing changes, and the
    /// license keeps working until the offline grace runs out. Returns false when it couldn't check.
    @discardableResult
    public func check() async -> Bool {
        guard !changing, !checking, var l = record.license, l.macId == macId else { return false }
        checking = true
        defer { checking = false }
        do {
            let valid = try await client.validate(key: l.key, instanceId: l.instanceId, test: l.testMode)
            if valid { l.lastValidated = now() }
            l.revoked = !valid
            record.license = l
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
        guard !changing, !checking else { throw LicenseError.busy }
        guard let l = record.license else { return }
        changing = true
        defer { changing = false }
        if l.macId == macId, !l.revoked {
            try await client.deactivate(key: l.key, instanceId: l.instanceId, test: l.testMode)
        }
        record.license = nil
        guard storage.save(record) else { refresh(); throw LicenseError.storageUnavailable }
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
        case .storageUnavailable: return "Keychain unavailable"
        }
    }
}
