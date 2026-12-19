import XCTest
@testable import Snag

/// Live engagement endpoints against a seeded API (`seed_demo`). Needs SNAG_LIVE_API and SNAG_LIVE_KEY.
@MainActor
final class LiveEngagementTests: XCTestCase {
    func testCancelFlowOfferHelpAndInAppAgainstRealAPI() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let api = env["SNAG_LIVE_API"].flatMap(URL.init(string:)), let key = env["SNAG_LIVE_KEY"] else {
            throw XCTSkip("Set SNAG_LIVE_API and SNAG_LIVE_KEY")
        }
        InAppPresenterInstaller.factory = { _ in FakePresenter() }
        Snag.configure(appKey: key, options: SnagOptions(apiURL: api, flushInterval: 3600),
                       storage: MemoryStorage(), urlSession: .shared, queueFile: .none)
        let e = expectation(description: "identify")
        Snag.identify(userId: "usr_ios_engage_\(Int(Date().timeIntervalSince1970))") { _ in e.fulfill() }
        await fulfillment(of: [e], timeout: 10)
        let core = Snag.current!

        let flow = try await core.engagement.cancelFlow()
        XCTAssertTrue(flow.reasons.contains { $0.key == "too_expensive" })
        let (rid, response) = try await core.engagement.submitCancelReason("too_expensive", comment: "live test")
        guard case .offer(let offer) = response, let rid else { return XCTFail("seeded flow should answer with an offer, got \(response)") }
        XCTAssertEqual(offer.key, "annual_save50")
        XCTAssertEqual(offer.price, "$34.99/yr")
        try await core.engagement.cancelOutcome(responseId: rid, accepted: false)

        // Signing needs the App Store Connect key, which a dev workspace doesn't have: the error must be clear.
        do {
            _ = try await core.engagement.signature(offerId: offer.id, appAccountToken: nil)
            XCTFail("expected iap_key_missing")
        } catch SnagError.api(_, let code, _) {
            XCTAssertEqual(code, "iap_key_missing")
        }

        let home = try await core.engagement.helpHome()
        XCTAssertFalse(home.popular.isEmpty)
        let hits = try await core.engagement.searchArticles("cancel")
        XCTAssertTrue(hits.contains { $0.title.contains("Cancel") })
        let article = try await core.engagement.article(hits[0].id)
        XCTAssertTrue(article.body.contains("Subscriptions"))
        try await core.engagement.articleFeedback(article.id, helpful: true)

        let pending = try await core.engagement.pendingInApp()
        XCTAssertTrue(pending.isEmpty, "a brand-new user has no in-app messages")
    }
}
