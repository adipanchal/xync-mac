import Security
@testable import XyncCore
import XCTest

/// Trial and license status, and the Dodo Payments client against a stubbed server.
final class LicenseStatusTests: XCTestCase {
    private let day: TimeInterval = 86400
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let mac = "MAC-1"

    private func license(validated: Date, mac: String = "MAC-1", revoked: Bool = false) -> LicenseInfo {
        LicenseInfo(key: "K", instanceId: "lki_1", macId: mac, activatedAt: validated, lastValidated: validated, revoked: revoked)
    }

    func testTrialCountsDown() {
        let r = LicenseRecord(trialStart: start)
        XCTAssertEqual(LicenseStatus.of(r, now: start, macId: mac), .trial(endsAt: start + 14 * day, daysLeft: 14))
        XCTAssertEqual(LicenseStatus.of(r, now: start + 0.5 * day, macId: mac), .trial(endsAt: start + 14 * day, daysLeft: 14))
        XCTAssertEqual(LicenseStatus.of(r, now: start + 13.2 * day, macId: mac), .trial(endsAt: start + 14 * day, daysLeft: 1))
        XCTAssertEqual(LicenseStatus.of(r, now: start + 14 * day, macId: mac), .expired(revoked: nil))
        XCTAssertTrue(LicenseStatus.of(r, now: start + 20 * day, macId: mac).locked)
    }

    func testTurningTheClockBackDoesNotStretchTheTrial() {
        let r = LicenseRecord(trialStart: start, lastSeen: start + 15 * day)
        XCTAssertEqual(LicenseStatus.of(r, now: start + 2 * day, macId: mac), .expired(revoked: nil))
    }

    func testLicenseWorksOfflineForTheGraceThenNeedsACheck() {
        let l = license(validated: start + 1 * day)
        let r = LicenseRecord(trialStart: start, license: l)
        XCTAssertEqual(LicenseStatus.of(r, now: start + 2 * day, macId: mac), .licensed(l))
        XCTAssertEqual(LicenseStatus.of(r, now: start + 31 * day, macId: mac), .licensed(l))
        XCTAssertEqual(LicenseStatus.of(r, now: start + 31.5 * day, macId: mac), .checkNeeded(l))
        XCTAssertTrue(LicenseStatus.of(r, now: start + 40 * day, macId: mac).locked)
    }

    func testRevokedKeyLocksAfterTheTrial() {
        let l = license(validated: start, revoked: true)
        let r = LicenseRecord(trialStart: start, license: l)
        XCTAssertEqual(LicenseStatus.of(r, now: start + 3 * day, macId: mac), .trial(endsAt: start + 14 * day, daysLeft: 11))
        XCTAssertEqual(LicenseStatus.of(r, now: start + 15 * day, macId: mac), .expired(revoked: l))
    }

    func testRecordCopiedToAnotherMacDoesNotCount() {
        let r = LicenseRecord(trialStart: start, license: license(validated: start + 15 * day, mac: "OTHER"))
        XCTAssertEqual(LicenseStatus.of(r, now: start + 15 * day, macId: mac), .expired(revoked: nil))
    }

    func testParsesDodoResponses() throws {
        let body = """
        {"id":"lki_123","business_id":"bus_1","name":"Mac","license_key_id":"lic_1","created_at":"2026-12-05T00:00:00Z",
         "product":{"product_id":"pdt_1","name":"Xync Lifetime"},"customer":{"customer_id":"cus_1","name":"Ada","email":"ada@example.com"}}
        """
        let a = try DodoLicenseClient.parseActivation(Data(body.utf8))
        XCTAssertEqual(a, .init(instanceId: "lki_123", productId: "pdt_1", productName: "Xync Lifetime", customerName: "Ada", customerEmail: "ada@example.com"))
        XCTAssertTrue(try DodoLicenseClient.parseValid(Data(#"{"valid":true}"#.utf8)))
        XCTAssertFalse(try DodoLicenseClient.parseValid(Data(#"{"valid":false}"#.utf8)))
    }
}

/// Answers Dodo requests from `StubDodo.handler`.
final class StubDodo: URLProtocol {
    struct Call { let host: String; let path: String; let body: [String: String] }
    nonisolated(unsafe) static var calls: [Call] = []
    nonisolated(unsafe) static var handler: (Call) -> (Int, String)? = { _ in nil }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
            stream.close()
        }
        let call = Call(host: request.url?.host ?? "", path: request.url?.path ?? "",
                        body: (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:])
        Self.calls.append(call)
        guard let (status, body) = Self.handler(call) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class LicenseManagerTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let storage = MemoryLicenseStorage()

    private func activation(product: String = "pdt_xync", instance: String = "lki_1") -> String {
        #"{"id":"\#(instance)","business_id":"bus","name":"Mac","license_key_id":"lic","created_at":"2026-12-05T00:00:00Z","product":{"product_id":"\#(product)","name":"Xync for Mac – Lifetime"},"customer":{"customer_id":"c","name":"Ada","email":"ada@example.com"}}"#
    }

    private func manager(products: Set<String> = ["pdt_xync"], test: Bool = false) -> LicenseManager {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubDodo.self]
        return LicenseManager(storage: storage, client: DodoLicenseClient(session: URLSession(configuration: config)),
                              macId: "MAC-1", macName: { "Ada's Mac" }, now: { [unowned self] in clock },
                              allowTestMode: test, productIds: products, official: true)
    }

    override func setUp() {
        StubDodo.calls = []
        StubDodo.handler = { _ in nil }
    }

    func testFirstLaunchStartsTheTrial() {
        let m = manager()
        XCTAssertEqual(m.status, .trial(endsAt: clock + 14 * 86400, daysLeft: 14))
        XCTAssertEqual(storage.record?.trialStart, clock)
    }

    func testBuiltFromSourceIsFreeAndNeverLocks() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubDodo.self]
        let m = LicenseManager(storage: storage, client: DodoLicenseClient(session: URLSession(configuration: config)),
                               macId: "MAC-1", now: { [unowned self] in clock }, official: false)
        XCTAssertEqual(m.status, .sourceBuild)
        clock += 400 * 86400 // long after any trial
        m.refresh()
        XCTAssertEqual(m.status, .sourceBuild)
        XCTAssertFalse(m.status.locked)
        XCTAssertTrue(StubDodo.calls.isEmpty)
        XCTAssertNil(storage.record, "Source builds must not start an official trial")
    }

    func testInaccessibleKeychainCanRecoverWithoutStartingAnotherTrial() async throws {
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = LicenseRecord(trialStart: clock - 6 * 86400)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var fields = [kSecValueData as String: try encoder.encode(original)]
        var allowed = false
        let keychain = KeychainLicenseStorage(defaults: defaults, read: {
            allowed ? (errSecSuccess, fields) : (errSecAuthFailed, [:])
        }, write: { updates in
            XCTAssertTrue(allowed)
            for (key, value) in updates { fields[key] = value as? Data }
            return errSecSuccess
        })
        let m = LicenseManager(storage: keychain, now: { [unowned self] in clock }, official: true)
        m.refresh()
        XCTAssertEqual(m.status, .storageUnavailable)
        XCTAssertTrue(m.status.locked)
        allowed = true
        m.retryStorage()
        XCTAssertEqual(m.status, .trial(endsAt: clock + 8 * 86400, daysLeft: 8))
    }

    func testTrialRequiresVerifiedStorageAndCanRetry() {
        let suite = "xync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var fields = [String: Any]()
        var drop = true
        let store = KeychainLicenseStorage(defaults: defaults, read: {
            (fields.isEmpty ? errSecItemNotFound : errSecSuccess, fields)
        }, write: { updates in
            if !drop { fields = updates }
            return errSecSuccess
        })
        let m = LicenseManager(storage: store, now: { [unowned self] in clock }, official: true)
        XCTAssertEqual(m.status, .storageUnavailable)
        drop = false
        m.retryStorage()
        XCTAssertEqual(m.status, .trial(endsAt: clock + 14 * 86400, daysLeft: 14))
    }

    func testActivatingAnAlreadyActiveKeyDoesNotConsumeAnotherSlot() async throws {
        let m = manager()
        let response = activation()
        StubDodo.handler = { _ in (201, response) }
        try await m.activate("SAME")
        try await m.activate(" SAME ")
        XCTAssertEqual(StubDodo.calls.count, 1)
    }

    func testActivateThenTrialEndsAndItStaysLicensed() async throws {
        let m = manager()
        StubDodo.handler = { [self] c in c.path == "/licenses/activate" ? (201, activation()) : nil }
        try await m.activate("  KEY-1 \n")
        XCTAssertEqual(StubDodo.calls.first?.host, "live.dodopayments.com")
        XCTAssertEqual(StubDodo.calls.first?.body, ["license_key": "KEY-1", "name": "Ada's Mac"])
        guard case .licensed(let l) = m.status else { return XCTFail("\(m.status)") }
        XCTAssertEqual(l.instanceId, "lki_1")
        XCTAssertEqual(l.customerEmail, "ada@example.com")
        clock += 20 * 86400
        m.refresh()
        XCTAssertFalse(m.status.locked)
    }

    func testDodoErrorsBecomeClearMessages() async {
        let m = manager()
        for (status, expected) in [(404, LicenseError.notFound), (403, .inactive), (422, .limitReached)] {
            StubDodo.handler = { _ in (status, #"{"message":"no"}"#) }
            do { try await m.activate("K"); XCTFail("activated") } catch { XCTAssertEqual(error as? LicenseError, expected) }
        }
        XCTAssertNil(storage.record?.license)
    }

    func testAKeyFromAnotherProductIsRefusedAndGivenBack() async {
        let m = manager()
        StubDodo.handler = { [self] c in c.path == "/licenses/activate" ? (201, activation(product: "pdt_someone_else")) : (200, "{}") }
        do { try await m.activate("K"); XCTFail("activated") } catch { XCTAssertEqual(error as? LicenseError, .wrongProduct) }
        XCTAssertEqual(StubDodo.calls.map(\.path), ["/licenses/activate", "/licenses/deactivate"])
        XCTAssertEqual(StubDodo.calls.last?.body["license_key_instance_id"], "lki_1")
        XCTAssertNil(storage.record?.license)
    }

    func testReleaseBuildWithoutProductIdsRefusesKeys() async {
        let m = manager(products: [], test: false)
        do { try await m.activate("K"); XCTFail("activated") } catch { XCTAssertEqual(error as? LicenseError, .notConfigured) }
        XCTAssertTrue(StubDodo.calls.isEmpty)
    }

    private let lifetimeTestId = "pdt_0NuPkXatQHJLOaMcpK938"

    func testLiveLifetimeCheckoutAndActivation() async throws {
        let live = "pdt_0NuPowHS7Nf2aluqVfgMi"
        XCTAssertEqual(LicenseConfig.liveCheckout.absoluteString, "https://checkout.dodopayments.com/buy/\(live)?quantity=1")
        #if DEBUG
        XCTAssertTrue(LicenseConfig.productIds.isEmpty)
        XCTAssertEqual(LicenseConfig.buyURL.host, "localhost")
        #else
        XCTAssertEqual(LicenseConfig.productIds, [live])
        XCTAssertTrue(LicenseConfig.testProductIds.isEmpty)
        XCTAssertEqual(LicenseConfig.buyURL, LicenseConfig.liveCheckout)
        #endif
        let m = manager(products: [LicenseConfig.liveProductId])
        let response = activation(product: live)
        StubDodo.handler = { _ in (201, response) }
        try await m.activate("LIVE-KEY")
        XCTAssertEqual(StubDodo.calls.map(\.host), ["live.dodopayments.com"])
        XCTAssertEqual(m.status.license?.productId, live)
        XCTAssertEqual(m.status.license?.testMode, false)
        XCTAssertEqual(manager(products: [live]).status.license?.productId, live)
    }

    func testLiveCheckoutRefusesSandboxProducts() async {
        let m = manager(products: [LicenseConfig.liveProductId])
        let response = activation(product: lifetimeTestId)
        StubDodo.handler = { c in c.path == "/licenses/activate" ? (201, response) : (200, "{}") }
        do { try await m.activate("TEST-KEY"); XCTFail("activated") }
        catch { XCTAssertEqual(error as? LicenseError, .wrongProduct) }
        XCTAssertEqual(StubDodo.calls.map(\.host), ["live.dodopayments.com", "live.dodopayments.com"])
        XCTAssertNil(storage.record?.license)
    }

    #if DEBUG
    func testLifetimeCheckoutActivatesOnlyOnTestHost() async throws {
        let m = manager(products: [], test: true)
        let response = activation(product: lifetimeTestId)
        StubDodo.handler = { _ in (201, response) }
        try await m.activate("TEST-KEY")
        XCTAssertEqual(StubDodo.calls.map(\.host), ["test.dodopayments.com"])
        XCTAssertEqual(m.status.license?.testMode, true)
        XCTAssertEqual(manager(products: [], test: true).status.license?.productId, lifetimeTestId)
        XCTAssertNil(manager(products: [lifetimeTestId], test: false).status.license)
        StubDodo.calls = []
        StubDodo.handler = { _ in (200, #"{"valid":true}"#) }
        let ok1 = await m.check()
        XCTAssertTrue(ok1)
        try await m.deactivate()
        XCTAssertEqual(StubDodo.calls.map(\.host), ["test.dodopayments.com", "test.dodopayments.com"])
    }

    func testDebugBuildFallsBackToTestModeWhenLiveIsConfigured() async throws {
        let m = manager(test: true)
        let response = activation(product: lifetimeTestId)
        StubDodo.handler = { c in c.host == "test.dodopayments.com" ? (201, response) : (404, "{}") }
        try await m.activate("TEST-KEY")
        XCTAssertEqual(StubDodo.calls.map(\.host), ["live.dodopayments.com", "test.dodopayments.com"])
        XCTAssertEqual(m.status.license?.testMode, true)
    }

    func testDebugBuildRefusesOtherTestProducts() async {
        let m = manager(products: [], test: true)
        let response = activation(product: "pdt_other")
        StubDodo.handler = { c in c.path == "/licenses/activate" ? (201, response) : (200, "{}") }
        do { try await m.activate("K"); XCTFail("activated") } catch { XCTAssertEqual(error as? LicenseError, .wrongProduct) }
        XCTAssertEqual(StubDodo.calls.map(\.path), ["/licenses/activate", "/licenses/deactivate"])
        XCTAssertTrue(StubDodo.calls.allSatisfy { $0.host == "test.dodopayments.com" })
        XCTAssertNil(storage.record?.license)
    }
    #endif

    func testRefundedKeyLocksAfterTheTrialAndCheckAgainRestoresIt() async throws {
        let m = manager()
        StubDodo.handler = { [self] _ in (201, activation()) }
        try await m.activate("K")
        clock += 20 * 86400
        StubDodo.handler = { _ in (200, #"{"valid":false}"#) }
        let ok2 = await m.check()
        XCTAssertTrue(ok2)
        XCTAssertEqual(StubDodo.calls.last?.body, ["license_key": "K", "license_key_instance_id": "lki_1"])
        guard case .expired(let l?) = m.status else { return XCTFail("\(m.status)") }
        XCTAssertTrue(l.revoked)
        StubDodo.handler = { _ in (200, #"{"valid":true}"#) }
        let ok3 = await m.check()
        XCTAssertTrue(ok3)
        guard case .licensed = m.status else { return XCTFail("\(m.status)") }
    }

    func testOfflineKeepsTheLicenseUntilTheGraceRunsOut() async throws {
        let m = manager()
        StubDodo.handler = { [self] _ in (201, activation()) }
        try await m.activate("K")
        StubDodo.handler = { _ in nil } // no internet
        clock += 10 * 86400
        let ok4 = await m.check()
        XCTAssertFalse(ok4)
        m.refresh()
        guard case .licensed = m.status else { return XCTFail("\(m.status)") }
        clock += 25 * 86400
        m.refresh()
        guard case .checkNeeded = m.status else { return XCTFail("\(m.status)") }
        StubDodo.handler = { _ in (200, #"{"valid":true}"#) }
        let ok5 = await m.check()
        XCTAssertTrue(ok5)
        guard case .licensed = m.status else { return XCTFail("\(m.status)") }
    }

    func testDeactivateFreesTheActivationButNotWhenOffline() async throws {
        let m = manager()
        StubDodo.handler = { [self] _ in (201, activation()) }
        try await m.activate("K")
        StubDodo.handler = { _ in nil }
        do { try await m.deactivate(); XCTFail("deactivated offline") } catch {}
        XCTAssertNotNil(storage.record?.license, "kept, so the activation isn't lost")
        StubDodo.handler = { _ in (200, "") }
        try await m.deactivate()
        XCTAssertEqual(StubDodo.calls.last?.path, "/licenses/deactivate")
        XCTAssertNil(storage.record?.license)
        XCTAssertEqual(m.status, .trial(endsAt: clock + 14 * 86400, daysLeft: 14))
    }
}

final class KeychainMigrationTests: XCTestCase {
    func testMigratesOnlyAfterVerifiedReadback() throws {
        let suite = "xync-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let record = LicenseRecord(trialStart: date, license: LicenseInfo(key: "synthetic", instanceId: "id",
            macId: "mac", customerEmail: "a@example.invalid", activatedAt: date, lastValidated: date))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(record)
        defaults.set(data, forKey: "licenseRecord")
        var fields = [kSecAttrGeneric as String: data, kSecValueData as String: Data()]
        var dropWrites = true
        let store = KeychainLicenseStorage(defaults: defaults, read: { (errSecSuccess, fields) }, write: { updates in
            if !dropWrites {
                for (k, value) in updates { fields[k] = value as? Data }
            }
            return errSecSuccess
        })
        XCTAssertEqual(store.load(), record)
        XCTAssertEqual(defaults.data(forKey: "licenseRecord"), data)
        XCTAssertEqual(fields[kSecAttrGeneric as String], data)
        dropWrites = false
        XCTAssertEqual(store.load(), record)
        XCTAssertEqual(fields[kSecAttrGeneric as String], Data())
        XCTAssertNil(defaults.object(forKey: "licenseRecord"))
        XCTAssertEqual(store.load(), record)
        XCTAssertTrue(store.save(record))
        XCTAssertNil(defaults.object(forKey: "licenseRecord"))
    }
}
