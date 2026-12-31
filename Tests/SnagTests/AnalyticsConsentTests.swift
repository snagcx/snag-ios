import XCTest
@_spi(SnagAds) @testable import Snag

/// `Snag.setAnalyticsEnabled` and `SnagOptions.analyticsEnabled`: the user's analytics and ads choice.
final class AnalyticsConsentTests: XCTestCase {
    private var storage: MemoryStorage!

    override func setUp() { storage = MemoryStorage() }

    private func configure(analyticsEnabled: Bool = true) {
        StubProtocol.reset { r in
            switch r.path {
            case "sdk/session": return (200, sessionJSON())
            case "sdk/events": return (202, ["accepted": 1])
            case "sdk/attribution": return (200, [:])
            default: return (404, ["error": ["code": "not_found", "message": "nope"]])
            }
        }
        Snag.configure(appKey: "pk_test_consent", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600,
                                                                        observePurchases: false, collectAppleAdsAttribution: false,
                                                                        analyticsEnabled: analyticsEnabled),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none)
    }

    private func sent() -> [String] {
        StubProtocol.requests("sdk/events").flatMap { ($0.body?["events"] as? [[String: Any]]) ?? [] }.compactMap { $0["name"] as? String }
    }

    private func settle() async {
        _ = await eventually { Snag.currentUser != nil }
        Snag.flush()
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    func testNothingIsCollectedUntilTheUserAgrees() async throws {
        configure(analyticsEnabled: false)
        XCTAssertFalse(Snag.isAnalyticsEnabled)
        Snag.track("before_consent")
        Snag.screen("Home")
        Snag.setAttribution(["network": "meta"], provider: .custom)
        await settle()
        XCTAssertEqual(sent(), [])
        XCTAssertEqual(StubProtocol.requests("sdk/attribution").count, 0)
        // The session still opens: support, messages and flags keep working.
        XCTAssertEqual(StubProtocol.requests("sdk/session").count, 1)
        XCTAssertFalse(storage.appOpenedBefore)

        Snag.setAnalyticsEnabled(true)
        XCTAssertTrue(Snag.isAnalyticsEnabled)
        Snag.track("after_consent")
        Snag.flush()
        _ = await eventually { self.sent().contains("after_consent") }
        // This launch's open is recorded now, as the first one; nothing from before consent is.
        XCTAssertEqual(Set(sent()), ["app_opened", "after_consent"])
        XCTAssertEqual(storage.analyticsChoice, true)
    }

    func testOptingOutStopsEventsAndDeletesWhatWasWaiting() async throws {
        configure()
        XCTAssertTrue(Snag.isAnalyticsEnabled)
        _ = await eventually { Snag.currentUser != nil }
        Snag.flush()
        _ = await eventually { self.sent().contains("app_opened") }
        Snag.track("queued_then_withdrawn")
        Snag.setAnalyticsEnabled(false)
        Snag.track("after_opt_out")
        Snag.trackAdRevenue(value: 0.01, currency: "USD", format: "banner")
        await settle()
        XCTAssertEqual(sent(), ["app_opened"])
        XCTAssertEqual(storage.analyticsChoice, false)
    }

    /// A flush asked for right after opting out must not send what was queued just before it.
    func testAFlushRightAfterOptingOutSendsNothing() async throws {
        configure()
        _ = await eventually { Snag.currentUser != nil }
        Snag.flush()
        _ = await eventually { self.sent().contains("app_opened") }
        let core = try XCTUnwrap(Snag.current)
        for i in 0..<20 {
            Snag.track("queued_\(i)")
            Snag.setAnalyticsEnabled(false)
            _ = await core.queue.flush(force: true)
            Snag.setAnalyticsEnabled(true)
        }
        Snag.setAnalyticsEnabled(false)
        await settle()
        XCTAssertEqual(sent().filter { $0.hasPrefix("queued_") }, [])
    }

    /// Off and back on in the same session: events resume, and the session keeps its one `app_opened`.
    func testOffThenOnAddsNoSecondAppOpened() async throws {
        configure()
        _ = await eventually { Snag.currentUser != nil }
        Snag.setAnalyticsEnabled(false)
        Snag.setAnalyticsEnabled(true)
        Snag.track("after_back_on")
        Snag.flush()
        _ = await eventually { self.sent().contains("after_back_on") }
        XCTAssertEqual(sent().filter { $0 == "app_opened" }.count, 1)
    }

    func testTheChoiceIsRememberedAndBeatsTheOption() async throws {
        storage.analyticsChoice = false
        configure(analyticsEnabled: true) // next launch, default options
        XCTAssertFalse(Snag.isAnalyticsEnabled)
        Snag.track("still_off")
        await settle()
        XCTAssertEqual(sent(), [])
    }

    func testNoConversionValuesWhileOff() {
        final class Recorder: ConversionValueUpdater, @unchecked Sendable {
            var updates = 0
            func update(_ update: ConversionUpdate, completion: @escaping @Sendable (Bool) -> Void) { updates += 1; completion(true) }
        }
        let on = Locked(false)
        let recorder = Recorder()
        storage.installTime = Date()
        let engine = ConversionValueEngine(storage: storage, updater: recorder, schema: { SkanSchema.bundledDefault }, allowed: { on.get() })
        engine.registerInstallIfNeeded()
        engine.signal("trial_started")
        XCTAssertEqual(recorder.updates, 0)
        on.set(true)
        engine.registerInstallIfNeeded()
        XCTAssertEqual(recorder.updates, 1)
    }


    // While analytics is off the ad context is not sent, and the caller is told so: a silent return would let
    // SnagAds record a tracking opt-out as delivered and skip it for 24 hours.
    func testAdContextIsRefusedWhileOff() async throws {
        configure(analyticsEnabled: false)
        _ = await eventually { Snag.currentUser != nil }
        do {
            try await SnagAdsBridge.sendAdContext(["tracking_allowed": false])
            XCTFail("reported as sent")
        } catch {
            guard case SnagError.api(_, let code, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(code, "analytics_off")
        }
        XCTAssertEqual(StubProtocol.requests("sdk/ad-context").count, 0)
    }
}
