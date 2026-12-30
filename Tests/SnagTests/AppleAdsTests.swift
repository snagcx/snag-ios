import XCTest
@testable import Snag

final class AppleAdsTests: XCTestCase {
    struct StubTokens: AttributionTokenSource {
        let value: String?
        struct NoToken: Error {}
        func token() throws -> String { guard let value else { throw NoToken() }; return value }
    }

    private var storage: MemoryStorage!

    override func setUp() { storage = MemoryStorage() }

    private func handler(tokenStatus: Int) -> (StubProtocol.Recorded) -> (Int, Any?) {
        { r in
            switch r.path {
            case "sdk/session": return (200, sessionJSON())
            case AppleAdsAttribution.path: return (tokenStatus, tokenStatus < 300 ? ["status": "pending"] : ["error": ["code": "bad_request", "message": "no"]])
            default: return (404, ["error": ["code": "not_found", "message": "nope"]])
            }
        }
    }

    private func configure(token: String?, collect: Bool = true, analyticsEnabled: Bool = true) {
        Snag.configure(appKey: "pk_test_ads", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600,
                                                                    observePurchases: false, collectAppleAdsAttribution: collect,
                                                                    analyticsEnabled: analyticsEnabled),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none,
                       attributionTokens: StubTokens(value: token))
    }

    func testSendsTokenOnceAfterSessionOpens() async throws {
        StubProtocol.reset(handler(tokenStatus: 202))
        configure(token: "tok-ads-1")
        let sent = await eventually { self.storage.appleAdsTokenSent }
        XCTAssertTrue(sent)
        let req = try XCTUnwrap(StubProtocol.requests(AppleAdsAttribution.path).first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.body?["token"] as? String, "tok-ads-1")
        XCTAssertEqual(req.headers["X-Snag-User-Token"], "tok_1")

        // A later launch doesn't send it again.
        configure(token: "tok-ads-2")
        _ = await eventually { Snag.currentUser != nil }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(StubProtocol.requests(AppleAdsAttribution.path).count, 1)
    }

    /// Analytics off (`Snag.setAnalyticsEnabled`): no token is fetched; agreeing later in the same launch sends it.
    func testWaitsForAnalyticsConsent() async throws {
        StubProtocol.reset(handler(tokenStatus: 202))
        configure(token: "tok-ads-1", analyticsEnabled: false)
        _ = await eventually { Snag.currentUser != nil }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(StubProtocol.requests(AppleAdsAttribution.path).count, 0)
        XCTAssertNil(storage.appleAdsFirstTry)

        Snag.setAnalyticsEnabled(true)
        let sent = await eventually { self.storage.appleAdsTokenSent }
        XCTAssertTrue(sent)
        XCTAssertEqual(StubProtocol.requests(AppleAdsAttribution.path).count, 1)
    }

    func testServerErrorLeavesItForNextLaunch() async throws {
        StubProtocol.reset(handler(tokenStatus: 500))
        configure(token: "tok-ads-1")
        let tried = await eventually { !StubProtocol.requests(AppleAdsAttribution.path).isEmpty }
        XCTAssertTrue(tried)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(storage.appleAdsTokenSent)
        XCTAssertNotNil(storage.appleAdsFirstTry)
    }

    func testNoTokenSendsNothing() async throws {
        StubProtocol.reset(handler(tokenStatus: 202))
        configure(token: nil)
        _ = await eventually { Snag.currentUser != nil }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(StubProtocol.requests(AppleAdsAttribution.path).isEmpty)
        XCTAssertFalse(storage.appleAdsTokenSent)
    }

    func testOptOut() async throws {
        StubProtocol.reset(handler(tokenStatus: 202))
        configure(token: "tok", collect: false)
        _ = await eventually { Snag.currentUser != nil }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(StubProtocol.requests(AppleAdsAttribution.path).isEmpty)
    }

    func testGivesUpAfterAWeek() async throws {
        StubProtocol.reset(handler(tokenStatus: 202))
        storage.appleAdsFirstTry = Date().addingTimeInterval(-8 * 24 * 3600)
        configure(token: "tok")
        _ = await eventually { Snag.currentUser != nil }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(StubProtocol.requests(AppleAdsAttribution.path).isEmpty)
    }
}
