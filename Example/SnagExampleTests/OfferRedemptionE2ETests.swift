import StoreKit
import StoreKitTest
import XCTest
@testable import Snag

/// End to end: the SDK asks the Snag API to sign a promotional offer, StoreKit testing verifies the signature with the
/// key in Stillwater.storekit, the purchase completes, and the API records `offer_redeemed`.
/// Setup: `seed_demo --storekit ../ios-sdk/Example/SnagExample/Stillwater.storekit`, then run with
/// `TEST_RUNNER_SNAG_API_URL=http://127.0.0.1:8010 TEST_RUNNER_SNAG_APP_KEY=pk_… xcodebuild test …`.
@MainActor
final class OfferRedemptionE2ETests: XCTestCase {
    func testSignedPromotionalOfferPurchase() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let api = env["SNAG_API_URL"].flatMap(URL.init(string:)), let key = env["SNAG_APP_KEY"], !key.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_SNAG_API_URL and TEST_RUNNER_SNAG_APP_KEY")
        }
        let session = try SKTestSession(configurationFileNamed: "Stillwater")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        try await Task.sleep(nanoseconds: 3_000_000_000)

        Snag.configure(appKey: key, options: SnagOptions(apiURL: api, logLevel: .debug))
        let identified = expectation(description: "identify")
        Snag.identify(userId: "usr_ios_offer_\(Int(Date().timeIntervalSince1970))") { _ in identified.fulfill() }
        await fulfillment(of: [identified], timeout: 15)

        // Promotional offers are for existing or lapsed subscribers (like a cancel-save offer): subscribe first.
        let monthly = SnagOffer(["offer_id": "plain", "product_id": "stillwater.premium.monthly"])
        let subscribed = try await StoreKitPurchaser.purchase(SnagOfferPurchase(offer: monthly, signature: nil, appAccountToken: nil))
        XCTAssertNotNil(subscribed)

        let done = expectation(description: "redeem")
        let result = Locked<Result<Bool, Error>?>(nil)
        Snag.redeemOffer("annual_save50") { r in result.set(r); done.fulfill() }
        await fulfillment(of: [done], timeout: 60)
        let bought = try XCTUnwrap(result.get()).get()
        XCTAssertTrue(bought, "StoreKit should accept the Snag-signed promotional offer")

        var offerTransaction: Transaction?
        for await r in Transaction.currentEntitlements {
            if case .verified(let t) = r, t.productID == "stillwater.premium.annual" { offerTransaction = t }
        }
        let t = try XCTUnwrap(offerTransaction)
        if #available(iOS 17.2, *) {
            XCTAssertEqual(t.offer?.id, "sw_annual_save50")
            XCTAssertEqual(t.offer?.type, .promotional)
        } else {
            XCTAssertEqual(t.offerID, "sw_annual_save50")
        }
        print("E2E_USER=\(Snag.currentUser?.userId ?? "")")
    }
}
