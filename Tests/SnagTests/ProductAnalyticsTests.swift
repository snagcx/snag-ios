import XCTest
@testable import Snag

final class ProductAnalyticsTests: XCTestCase {
    private var storage: MemoryStorage!

    override func setUp() { storage = MemoryStorage() }

    private func configure(autoCapture: Bool = true) {
        StubProtocol.reset { r in
            switch r.path {
            case "sdk/session": return (200, sessionJSON())
            case "sdk/events": return (202, ["accepted": 1])
            default: return (404, ["error": ["code": "not_found", "message": "nope"]])
            }
        }
        Snag.configure(appKey: "pk_test_pa", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600,
                                                                   observePurchases: false, collectAppleAdsAttribution: false,
                                                                   autoCapture: autoCapture),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none)
    }

    /// Every event sent so far, in order.
    private func sent() -> [[String: Any]] {
        StubProtocol.requests("sdk/events").flatMap { ($0.body?["events"] as? [[String: Any]]) ?? [] }
    }

    private func flushed(_ names: [String]) async -> [[String: Any]] {
        _ = await eventually { Snag.currentUser != nil }
        Snag.flush()
        _ = await eventually { Set(self.sent().compactMap { $0["name"] as? String }).isSuperset(of: names) }
        return sent()
    }

    func testAppOpenedOnFirstLaunchOnly() async throws {
        configure()
        let first = await flushed(["app_opened"])
        let open = try XCTUnwrap(first.first { $0["name"] as? String == "app_opened" })
        XCTAssertEqual((open["properties"] as? [String: Any])?["first_open"] as? Bool, true)
        let ctx = try XCTUnwrap(open["context"] as? [String: Any])
        XCTAssertNotNil(ctx["session_id"] as? String)
        XCTAssertNotNil(ctx["app_version"])
        XCTAssertTrue(storage.appOpenedBefore)

        configure()  // next launch
        let next = await flushed(["app_opened"])
        let open2 = try XCTUnwrap(next.last { $0["name"] as? String == "app_opened" })
        XCTAssertEqual((open2["properties"] as? [String: Any])?["first_open"] as? Bool, false)
        XCTAssertNotEqual((open2["context"] as? [String: Any])?["session_id"] as? String, ctx["session_id"] as? String)
    }

    /// Apps with scenes report the launch as "will enter foreground" too, before the server has answered.
    func testForegroundDuringLaunchKeepsTheSession() async throws {
        configure()
        let core = try XCTUnwrap(Snag.current)
        let launch = core.sessionId.get()
        core.lastOpen.set(nil)
        core.enterForeground()
        XCTAssertEqual(core.sessionId.get(), launch)

        // Offline since launch, back after 30+ minutes: a new session.
        core.lastOpen.set(nil)
        core.analyticsStartedAt.set(Date(timeIntervalSinceNow: -31 * 60))
        core.enterForeground()
        XCTAssertNotEqual(core.sessionId.get(), launch)
        Snag.screen("Last")
        let events = await flushed(["screen_viewed"])
        XCTAssertEqual(events.filter { $0["name"] as? String == "app_opened" }.count, 2)
    }

    func testForegroundAfterThirtyMinutesStartsANewSession() async throws {
        configure()
        let core = try XCTUnwrap(Snag.current)
        _ = await eventually { core.lastOpen.get() != nil }
        let launch = core.sessionId.get()
        core.lastOpen.set(Date(timeIntervalSinceNow: -10 * 60))
        core.enterForeground()
        XCTAssertEqual(core.sessionId.get(), launch)
        core.lastOpen.set(Date(timeIntervalSinceNow: -31 * 60))
        core.analyticsStartedAt.set(Date(timeIntervalSinceNow: -31 * 60))
        core.enterForeground()
        XCTAssertNotEqual(core.sessionId.get(), launch)
    }

    func testAutoCaptureOff() async throws {
        configure(autoCapture: false)
        Snag.screen("Home")
        let events = await flushed(["screen_viewed"])
        XCTAssertFalse(events.contains { $0["name"] as? String == "app_opened" })
        // Session context is still attached.
        XCTAssertNotNil((events.first?["context"] as? [String: Any])?["session_id"] as? String)
    }

    func testScreenOnboardingAndPaywall() async throws {
        configure()
        _ = await eventually { Snag.currentUser != nil }
        Snag.screen("Home")
        Snag.onboardingStep("pick_goal", index: 2)
        Snag.onboardingCompleted()
        Snag.paywallViewed("main", placement: "onboarding")
        try await Task.sleep(nanoseconds: 150_000_000)
        Snag.paywallClosed("main", outcome: .purchased, productId: "pro_annual", placement: "onboarding")
        Snag.purchaseRestored(productId: "pro_annual")
        let events = await flushed(["screen_viewed", "onboarding_step", "onboarding_completed", "paywall_viewed",
                                    "paywall_closed", "purchase_restored"])
        func props(_ n: String) -> [String: Any] {
            (events.first { $0["name"] as? String == n }?["properties"] as? [String: Any]) ?? [:]
        }
        XCTAssertEqual(props("screen_viewed")["screen"] as? String, "Home")
        XCTAssertEqual(props("onboarding_step")["step"] as? String, "pick_goal")
        XCTAssertEqual(props("onboarding_step")["index"] as? Int, 2)
        XCTAssertEqual(props("paywall_viewed")["placement"] as? String, "onboarding")
        let closed = props("paywall_closed")
        XCTAssertEqual(closed["outcome"] as? String, "purchased")
        XCTAssertEqual(closed["product_id"] as? String, "pro_annual")
        XCTAssertGreaterThanOrEqual(closed["seconds"] as? Double ?? 0, 0.1)
        XCTAssertEqual(props("purchase_restored")["product_id"] as? String, "pro_annual")
        // All in one session.
        let sessions = Set(events.compactMap { ($0["context"] as? [String: Any])?["session_id"] as? String })
        XCTAssertEqual(sessions.count, 1)
    }

    func testPaywallClosedWithoutViewHasNoSeconds() async throws {
        configure()
        Snag.paywallClosed("other", outcome: .dismissed)
        let events = await flushed(["paywall_closed"])
        let p = events.first { $0["name"] as? String == "paywall_closed" }?["properties"] as? [String: Any]
        XCTAssertNil(p?["seconds"])
        XCTAssertEqual(p?["outcome"] as? String, "dismissed")
    }

    func testOldQueuedEventsWithoutContextStillDecode() throws {
        let json = #"[{"id":"a","name":"x","properties":{},"timestamp":"2026-01-01T00:00:00Z"}]"#
        let decoded = try APIClient.decoder.decode([QueuedEvent].self, from: Data(json.utf8))
        XCTAssertNil(decoded.first?.context)
    }
}
