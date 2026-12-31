import StoreKit
import StoreKitTest
import XCTest
@testable import Snag

/// End to end: the app buys with StoreKit itself, then reports the purchase the way the React Native and Flutter
/// wrappers do (`Transaction.latest(for:)` → `Snag.report(transaction:)`), and the API links it to the user.
/// The API must accept Xcode-signed transactions (`APPLE_VERIFY_JWS=false`) and the app's bundle id must be the
/// example's. Run with `TEST_RUNNER_SNAG_API_URL=… TEST_RUNNER_SNAG_APP_KEY=pk_… xcodebuild test …`.
@MainActor
final class ReportPurchaseE2ETests: XCTestCase {
    private let productId = "stillwater.premium.monthly"

    func testReportingTheLatestTransactionLinksThePurchase() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let api = env["SNAG_API_URL"].flatMap(URL.init(string:)), let key = env["SNAG_APP_KEY"], !key.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_SNAG_API_URL and TEST_RUNNER_SNAG_APP_KEY")
        }
        let session = try SKTestSession(configurationFileNamed: "Stillwater")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        try await Task.sleep(nanoseconds: 3_000_000_000)

        // Automatic reporting is off, so the only report is the explicit one below.
        Snag.configure(appKey: key, options: SnagOptions(apiURL: api, logLevel: .debug, observePurchases: false))
        let identified = expectation(description: "identify")
        let userId = "usr_ios_report_\(Int(Date().timeIntervalSince1970))"
        Snag.identify(userId: userId) { _ in identified.fulfill() }
        await fulfillment(of: [identified], timeout: 15)

        // Nothing bought yet: the wrappers answer `no_transaction` here.
        let before = await Transaction.latest(for: productId)
        XCTAssertNil(before, "No transaction before the purchase")

        // The app's own purchase, not Snag's.
        let products = try await Product.products(for: [productId])
        let product = try XCTUnwrap(products.first)
        let options: Set<Product.PurchaseOption> = Snag.appAccountToken.map { [.appAccountToken($0)] } ?? []
        guard case .success(let bought) = try await product.purchase(options: options) else {
            return XCTFail("The StoreKit test purchase didn't complete")
        }
        let boughtId = try bought.payloadValue.id

        // What the wrappers do.
        let found = await Transaction.latest(for: productId)
        let latest = try XCTUnwrap(found, "The App Store's latest transaction for the product")
        XCTAssertEqual(try latest.payloadValue.id, boughtId, "latest(for:) is the purchase just made")

        let reported = expectation(description: "report")
        let result = Locked<Result<Void, Error>?>(nil)
        Snag.report(transaction: latest) { r in result.set(r); reported.fulfill() }
        await fulfillment(of: [reported], timeout: 30)
        XCTAssertNoThrow(try XCTUnwrap(result.get()).get(), "Snag accepted the purchase")

        print("E2E_REPORT_USER=\(userId) TRANSACTION=\(boughtId)")
        try await bought.payloadValue.finish()
    }
}
