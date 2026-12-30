import XCTest
@testable import Snag

/// Install time / install_id, SKAN install registration, and the engine wired to track(), config and StoreKit
/// (backend docs/AD_ATTRIBUTION.md §1, §3.2, §3.3).
final class InstallAttributionTests: XCTestCase {
    var storage: MemoryStorage!
    var updater: RecordingUpdater!
    let skanConfig = Locked<[String: Any]?>(nil)

    override func setUp() {
        storage = MemoryStorage()
        updater = RecordingUpdater()
        skanConfig.set(nil)
        let skan = skanConfig
        StubProtocol.reset { r in
            switch r.path {
            case "sdk/config":
                var body: [String: Any] = ["enabled": true, "check_again_in": 21600, "min_flush_interval_seconds": 0]
                if let s = skan.get() { body["skan"] = s }
                return (200, body)
            case "sdk/session": return (200, sessionJSON(token: "tok_\(UUID().uuidString.prefix(4))"))
            case "sdk/events": return (202, ["accepted": 1])
            case "sdk/conversations": return (200, ["data": [], "has_more": false])
            case "sdk/inapp": return (200, ["data": []])
            default: return (204, nil)
            }
        }
    }

    private func configure(conversionValues: Bool = true, autoCapture: Bool = true, transactions: FakeTransactions? = nil) {
        Snag.configure(appKey: "pk_test_skan",
                       options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600, flushAt: 1000,
                                            observePurchases: transactions != nil, collectAppleAdsAttribution: false,
                                            autoCapture: autoCapture, conversionValues: conversionValues),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none,
                       transactions: transactions, conversionUpdater: updater)
    }

    private let registration = ConversionUpdate(window: 0, fine: 0, coarse: .low, lock: false)

    func testFirstLaunchSetsInstallAndRegisters() throws {
        let before = Date()
        configure()
        let installTime = try XCTUnwrap(storage.installTime)
        XCTAssertGreaterThanOrEqual(installTime, before.addingTimeInterval(-1))
        let id = try XCTUnwrap(storage.installId)
        XCTAssertEqual(id, id.lowercased())
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertFalse(storage.attributionIneligible)
        // Registration is the very first call; the auto-captured first app_opened (fine 0, low) adds nothing.
        XCTAssertEqual(updater.calls.get(), [registration])
        XCTAssertTrue(storage.installRegistered)

        // A later launch keeps the install and doesn't register again.
        configure()
        XCTAssertEqual(storage.installId, id)
        XCTAssertEqual(storage.installTime, installTime)
        // (The second launch's app_opened legitimately raises fine to 3: "app_opened ≥ 2".)
        XCTAssertEqual(updater.calls.get().filter { $0 == registration }.count, 1)
        XCTAssertEqual(updater.calls.get().last?.fine, 3)
    }

    func testFailedRegistrationRetriesInWindowZeroOnly() {
        updater.succeed.set(false)
        configure(autoCapture: false)
        XCTAssertFalse(storage.installRegistered)
        updater.succeed.set(true)
        configure(autoCapture: false)
        XCTAssertEqual(updater.calls.get(), [registration, registration])
        XCTAssertTrue(storage.installRegistered)

        // Past window 0, a never-registered install isn't retried.
        let other = MemoryStorage()
        other.installTime = Date().addingTimeInterval(-49 * 3600)
        other.installId = "x"
        storage = other
        updater.calls.set([])
        configure(autoCapture: false)
        XCTAssertTrue(updater.calls.get().isEmpty)
    }

    func testConversionValuesOffStillRecordsInstall() {
        configure(conversionValues: false)
        XCTAssertNotNil(storage.installTime)
        XCTAssertNotNil(storage.installId)
        Snag.track("trial_started")
        XCTAssertTrue(updater.calls.get().isEmpty)
        XCTAssertNil(Snag.current?.conversions)
    }

    func testAppUsedBeforeSnagIsAnExistingInstall() {
        let now = Date()
        let firstUsed = now.addingTimeInterval(-90 * 86400)
        SnagCore.prepareInstall(storage, now: now, appFirstUsedAt: firstUsed)
        XCTAssertTrue(storage.attributionIneligible)
        XCTAssertTrue(storage.appOpenedBefore) // so the first app_opened is not a first_open
        XCTAssertEqual(storage.installTime, firstUsed)
        XCTAssertNotNil(storage.installId)
    }

    func testAppFirstUsedMomentsAgoIsANewInstall() {
        let now = Date()
        SnagCore.prepareInstall(storage, now: now, appFirstUsedAt: now.addingTimeInterval(-20))
        XCTAssertFalse(storage.attributionIneligible)
        XCTAssertFalse(storage.appOpenedBefore)
        XCTAssertEqual(storage.installTime, now)
    }

    func testAppFirstUsedReadsThePreferencesFileDate() throws {
        XCTAssertNil(SnagCore.appFirstUsedAt(bundleId: "cx.snag.tests.no-such-app-\(UUID().uuidString)"))
        XCTAssertNil(SnagCore.appFirstUsedAt(bundleId: nil))
    }

    func testInstallThatPredatesAttributionIsNotMeasured() {
        storage.anonymousId = "anon_existing" // an earlier SDK version ran on this install
        configure()
        XCTAssertTrue(storage.attributionIneligible)
        XCTAssertNotNil(storage.installId)
        Snag.track("trial_started")
        XCTAssertTrue(updater.calls.get().isEmpty)
    }

    func testInstallIdSurvivesLogout() async throws {
        configure()
        _ = await eventually { Snag.currentUser != nil }
        let id = storage.installId
        let time = storage.installTime
        let anon = storage.anonymousId
        let done = expectation(description: "logout")
        Snag.logout { _ in done.fulfill() }
        await fulfillment(of: [done], timeout: 3)
        XCTAssertNotEqual(storage.anonymousId, anon)
        XCTAssertEqual(storage.installId, id)
        XCTAssertEqual(storage.installTime, time)
        XCTAssertTrue(storage.installRegistered)
    }

    func testDefaultStorageClearIdentityKeepsInstall() throws {
        let suite = "cx.snag.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = DefaultStorage(namespace: "pk_test_install", defaults: defaults)
        let t = Date(timeIntervalSince1970: 1_767_261_600)
        s.installTime = t
        s.installId = "6f1c1e8b-2c3b-4a55-9d34-0a9e2b7c1d11"
        s.installRegistered = true
        s.conversionState = .initial
        s.anonymousId = "anon_1"
        s.userId = "u1"
        s.clearIdentity()
        XCTAssertNil(s.anonymousId)
        XCTAssertNil(s.userId)
        XCTAssertEqual(s.installTime, t)
        XCTAssertEqual(s.installId, "6f1c1e8b-2c3b-4a55-9d34-0a9e2b7c1d11")
        XCTAssertTrue(s.installRegistered)
        XCTAssertEqual(s.conversionState, .initial)
    }

    func testTrackAndInternalEventsFeedTheEngine() {
        configure()
        Snag.onboardingCompleted()            // SDK-internal event
        Snag.paywallViewed("main")            // SDK-internal event
        Snag.track("trial_started")           // app event
        XCTAssertEqual(updater.calls.get().map(\.fine), [0, 1, 2, 5])
        XCTAssertEqual(updater.calls.get().last?.coarse, .medium)
    }

    func testSchemaFromConfigReplacesDefault() async throws {
        skanConfig.set([
            "version": 1, "template": "custom", "currency": "USD", "fx": [:],
            "windows": [
                ["index": 0, "lock_on": "level_up",
                 "fine": [["value": 40, "all": [["event": "level_up", "min_count": 1]], "revenue_min": NSNull(), "revenue_max": NSNull()]],
                 "coarse": [["value": "high", "all": [["event": "level_up", "min_count": 1]], "revenue_min": NSNull(), "revenue_max": NSNull()]]],
                ["index": 1, "lock_on": NSNull(), "coarse": []],
                ["index": 2, "lock_on": NSNull(), "coarse": []],
            ],
        ])
        configure(autoCapture: false)
        let got = await eventually { Snag.current?.remoteConfig.get().skan?.template == "custom" }
        XCTAssertTrue(got)
        XCTAssertEqual(storage.remoteConfig?.skan?.template, "custom") // cached with the remote config
        Snag.track("level_up")
        XCTAssertEqual(updater.calls.get().last, ConversionUpdate(window: 0, fine: 40, coarse: .high, lock: true))
        Snag.track("level_up") // window locked
        XCTAssertEqual(updater.calls.get().count, 2)
    }

    func testStoreKitTransactionsFeedTheEngine() async throws {
        let source = FakeTransactions()
        configure(autoCapture: false, transactions: source)
        let install = try XCTUnwrap(storage.installTime)
        _ = await eventually { source.listening }
        let trial = TransactionDetails(id: "500", originalId: "500", kind: .autoRenewable, purchaseDate: install.addingTimeInterval(1),
                                       revoked: false, introductoryOffer: true, price: 0, currency: "USD")
        source.push(StoreTransaction(transactionId: "500", jws: "skan.jws.500", details: trial))
        source.push(StoreTransaction(transactionId: "500", jws: "skan.jws.500", details: trial))
        let paid = TransactionDetails(id: "501", originalId: "500", kind: .autoRenewable, purchaseDate: install.addingTimeInterval(2),
                                      revoked: false, introductoryOffer: false, price: 59.99, currency: "USD")
        source.push(StoreTransaction(transactionId: "501", jws: "skan.jws.501", details: paid))
        let done = await eventually { self.updater.calls.get().count >= 3 }
        XCTAssertTrue(done)
        try await Task.sleep(nanoseconds: 200_000_000)
        // registration, trial (fine 5, medium), renewal $59.99 → bucket 5 → 45, high
        XCTAssertEqual(updater.calls.get().map(\.fine), [0, 5, 45])
        XCTAssertEqual(updater.calls.get().last?.coarse, .high)
    }
}
