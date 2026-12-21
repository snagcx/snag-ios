import XCTest
@testable import Snag

final class AdRevenueTests: XCTestCase {
    func testPropertiesKeepExactDecimals() throws {
        let props = try XCTUnwrap(Snag.adRevenueProperties(
            value: Decimal(string: "0.000123")!, currency: "usd", precision: .publisherProvided, network: "admob",
            format: "rewarded", adUnitId: "ca-app-pub-1/2", placement: ""))
        XCTAssertEqual(props["value"], .string("0.000123"))
        XCTAssertEqual(props["currency"], .string("USD"))
        XCTAssertEqual(props["precision"], .string("publisher_provided"))
        XCTAssertEqual(props["ad_unit_id"], .string("ca-app-pub-1/2"))
        XCTAssertNil(props["placement"])
        XCTAssertEqual(Snag.plainDecimal(Decimal(string: "2.50")!), "2.5")
        XCTAssertEqual(Snag.plainDecimal(NSDecimalNumber(string: "0.0000001").decimalValue), "0.0000001")
    }

    func testRejectsUnusableValues() {
        XCTAssertNil(Snag.adRevenueProperties(value: 0, currency: "USD", precision: .unknown, network: "admob",
                                              format: "banner", adUnitId: nil, placement: nil))
        XCTAssertNil(Snag.adRevenueProperties(value: Decimal(string: "0.01")!, currency: "", precision: .unknown,
                                              network: "admob", format: "banner", adUnitId: nil, placement: nil))
    }

    func testAdMobPrecisionMapping() {
        XCTAssertEqual(AdRevenuePrecision(adMobRawValue: 0), .unknown)
        XCTAssertEqual(AdRevenuePrecision(adMobRawValue: 1), .estimated)
        XCTAssertEqual(AdRevenuePrecision(adMobRawValue: 2), .publisherProvided)
        XCTAssertEqual(AdRevenuePrecision(adMobRawValue: 3), .precise)
    }
}
