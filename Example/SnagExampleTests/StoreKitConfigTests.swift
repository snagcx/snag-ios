import StoreKit
import StoreKitTest
import XCTest
@testable import Snag

/// Validates Stillwater.storekit and runs a real StoreKit 2 purchase through the SDK's purchaser.
@MainActor
final class StoreKitConfigTests: XCTestCase {
    var session: SKTestSession!

    override func setUp() async throws {
        session = try SKTestSession(configurationFileNamed: "Stillwater")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        // StoreKit testing needs a moment after the session starts; earlier requests return no products.
        try await Task.sleep(nanoseconds: 3_000_000_000)
    }

    func testProductsAndPromotionalOffersMatchTheSeededSnagOffers() async throws {
        let products = try await Product.products(for: ["stillwater.premium.annual", "stillwater.premium.monthly"])
        XCTAssertEqual(Set(products.map(\.id)), ["stillwater.premium.annual", "stillwater.premium.monthly"])
        let annual = try XCTUnwrap(products.first { $0.id == "stillwater.premium.annual" })
        XCTAssertEqual(annual.price, Decimal(string: "69.99"))
        let promoIds = Set(annual.subscription?.promotionalOffers.compactMap(\.id) ?? [])
        // The ids the dashboard's offers point at (seed_demo: annual_save50 → sw_annual_save50, winback_40 → sw_winback_40).
        XCTAssertEqual(promoIds, ["sw_annual_save50", "sw_winback_40"])
        XCTAssertEqual(annual.subscription?.promotionalOffers.first { $0.id == "sw_annual_save50" }?.price, Decimal(string: "34.99"))
    }

    func testPlainOfferPurchaseGoesThroughStoreKitAndFinishes() async throws {
        // An offer without a promotional offer id is a plain product purchase (no signature needed).
        let offer = SnagOffer(["offer_id": "off_x", "key": "monthly_plain", "product_id": "stillwater.premium.monthly"])
        let bought = try await StoreKitPurchaser.purchase(SnagOfferPurchase(offer: offer, signature: nil, appAccountToken: UUID()))
        XCTAssertNotNil(bought)
        var entitled = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let t) = result, t.productID == "stillwater.premium.monthly" { entitled = true }
        }
        XCTAssertTrue(entitled, "the purchase should be an active entitlement")
    }

    func testMissingProductGivesAClearError() async throws {
        let offer = SnagOffer(["offer_id": "off_y", "product_id": "stillwater.does.not.exist"])
        do {
            _ = try await StoreKitPurchaser.purchase(SnagOfferPurchase(offer: offer, signature: nil, appAccountToken: nil))
            XCTFail("expected product_not_found")
        } catch SnagError.api(_, let code, _) {
            XCTAssertEqual(code, "product_not_found")
        }
    }
}
