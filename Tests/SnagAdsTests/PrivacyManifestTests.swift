import XCTest

/// Parses both privacy manifests from the source tree.
final class PrivacyManifestTests: XCTestCase {
    private func manifest(_ target: String) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Sources/\(target)/PrivacyInfo.xcprivacy"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func types(_ m: [String: Any]) -> [String: [String: Any]] {
        let items = m["NSPrivacyCollectedDataTypes"] as? [[String: Any]] ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0["NSPrivacyCollectedDataType"] as? String ?? "", $0) })
    }

    func testCoreDoesNotTrackAndDeclaresWhatItCollects() throws {
        let m = try manifest("Snag")
        XCTAssertEqual(m["NSPrivacyTracking"] as? Bool, false)
        XCTAssertNil(m["NSPrivacyTrackingDomains"])
        let t = types(m)
        for needed in ["UserID", "DeviceID", "EmailAddress", "Name", "PhoneNumber", "PurchaseHistory", "ProductInteraction",
                       "CustomerSupport", "PhotosorVideos", "OtherUserContent"] {
            XCTAssertNotNil(t["NSPrivacyCollectedDataType" + needed], needed)
        }
        XCTAssertTrue(t.values.allSatisfy { $0["NSPrivacyCollectedDataTypeTracking"] as? Bool == false })
    }

    /// Required-reason APIs the core calls: UserDefaults, system uptime (level play time) and a file creation date
    /// (telling an existing install from a new one).
    func testCoreDeclaresItsRequiredReasonAPIs() throws {
        let apis = try manifest("Snag")["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []
        let reasons = Dictionary(uniqueKeysWithValues: apis.map {
            ($0["NSPrivacyAccessedAPIType"] as? String ?? "", $0["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? [])
        })
        XCTAssertEqual(reasons["NSPrivacyAccessedAPICategoryUserDefaults"], ["CA92.1"])
        XCTAssertEqual(reasons["NSPrivacyAccessedAPICategorySystemBootTime"], ["35F9.1"])
        XCTAssertEqual(reasons["NSPrivacyAccessedAPICategoryFileTimestamp"], ["C617.1"])
    }

    func testSnagAdsDeclaresLinkedTrackingData() throws {
        let t = types(try manifest("SnagAds"))
        // Sent with the current user's session, so linked to them.
        for k in ["DeviceID", "AdvertisingData", "ProductInteraction", "PurchaseHistory"] {
            XCTAssertEqual(t["NSPrivacyCollectedDataType" + k]?["NSPrivacyCollectedDataTypeLinked"] as? Bool, true, k)
        }
    }

    /// TN3181: tracking true needs at least one tracking domain.
    func testTrackingManifestListsADomain() throws {
        let m = try manifest("SnagAds")
        let domains = m["NSPrivacyTrackingDomains"] as? [String] ?? []
        XCTAssertEqual(domains, ["ads.snag.cx"])
        XCTAssertFalse(m["NSPrivacyTracking"] as? Bool == true && domains.isEmpty)
    }
}
