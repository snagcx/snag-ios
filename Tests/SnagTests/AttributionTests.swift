import XCTest
@testable import Snag

final class AttributionTests: XCTestCase {
    private var storage: MemoryStorage!

    override func setUp() { storage = MemoryStorage() }

    private func handler(status: Int) -> (StubProtocol.Recorded) -> (Int, Any?) {
        { r in
            switch r.path {
            case "sdk/session": return (200, sessionJSON())
            case AttributionReporter.path:
                return (status, status < 300 ? ["channel": "meta", "saved": true]
                                             : ["error": ["code": "bad_request", "message": "no"]])
            default: return (404, ["error": ["code": "not_found", "message": "nope"]])
            }
        }
    }

    /// A launch: configures the SDK with this test's storage, so persisted state carries over between calls.
    private func launch() async {
        Snag.configure(appKey: "pk_test_attr", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600,
                                                                     observePurchases: false, collectAppleAdsAttribution: false,
                                                                     autoCapture: false),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none)
        _ = await eventually { Snag.currentUser != nil }
    }

    private var sent: [StubProtocol.Recorded] { StubProtocol.requests(AttributionReporter.path) }

    private let conversion: [AnyHashable: Any] = [
        "af_status": "Non-organic", "media_source": "Facebook Ads", "campaign": "Spring",
        "is_first_launch": true, "cost_cents_USD": 1.5, "retargeting_conversion_type": NSNull(),
        "install_time": Date(timeIntervalSince1970: 0), "nested": ["ids": [1, "two"]] as [String: Any],
    ]

    func testSendsProviderAndJSONData() async throws {
        StubProtocol.reset(handler(status: 202))
        await launch()
        Snag.setAttribution(conversion, provider: .appsFlyer)
        let done = await eventually { !self.storage.attributionSent.isEmpty }
        XCTAssertTrue(done)
        let req = try XCTUnwrap(sent.first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.headers["X-Snag-User-Token"], "tok_1")
        XCTAssertEqual(req.body?["provider"] as? String, "appsflyer")
        let data = try XCTUnwrap(req.body?["data"] as? [String: Any])
        XCTAssertEqual(data["media_source"] as? String, "Facebook Ads")
        XCTAssertEqual(data["is_first_launch"] as? Bool, true)
        XCTAssertEqual(data["cost_cents_USD"] as? Double, 1.5)
        XCTAssertTrue(data["retargeting_conversion_type"] is NSNull)
        XCTAssertEqual(data["install_time"] as? String, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual((data["nested"] as? [String: Any])?["ids"] as? [AnyHashable], [1, "two"])
        XCTAssertTrue(storage.attributionPending.isEmpty)
    }

    func testIdenticalPayloadIsSentOncePerInstall() async throws {
        StubProtocol.reset(handler(status: 202))
        await launch()
        Snag.setAttribution(conversion, provider: .appsFlyer)
        _ = await eventually { self.sent.count == 1 && !self.storage.attributionSent.isEmpty }
        Snag.setAttribution(conversion, provider: .appsFlyer)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(sent.count, 1)

        // Next launch, the provider calls back with the same answer again: still skipped.
        await launch()
        Snag.setAttribution(conversion, provider: .appsFlyer)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(sent.count, 1)

        // A different payload, or the same one from another provider, is new.
        Snag.setAttribution(["network": "tiktok"], provider: .custom)
        Snag.setAttribution(conversion, provider: .branch)
        let more = await eventually { self.sent.count == 3 }
        XCTAssertTrue(more)
        XCTAssertEqual(Set(sent.compactMap { $0.body?["provider"] as? String }), ["appsflyer", "custom", "branch"])
    }

    func testServerErrorKeepsItForTheNextLaunch() async throws {
        StubProtocol.reset(handler(status: 500))
        await launch()
        Snag.setAttribution(["network": "meta", "campaign_id": "123"], provider: .custom)
        let tried = await eventually { !self.sent.isEmpty }
        XCTAssertTrue(tried)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(storage.attributionPending.map(\.provider), ["custom"])
        XCTAssertTrue(storage.attributionSent.isEmpty)

        // Relaunch with the server back: the pending payload goes out without the app calling again.
        StubProtocol.reset(handler(status: 202))
        await launch()
        let resent = await eventually { self.storage.attributionPending.isEmpty && !self.storage.attributionSent.isEmpty }
        XCTAssertTrue(resent)
        let req = try XCTUnwrap(sent.first)
        XCTAssertEqual(req.body?["provider"] as? String, "custom")
        XCTAssertEqual((req.body?["data"] as? [String: Any])?["campaign_id"] as? String, "123")
    }

    func testNetworkErrorKeepsItPending() async throws {
        StubProtocol.reset { r in r.path == "sdk/session" ? (200, sessionJSON()) : (StubProtocol.unreachable, nil) }
        await launch()
        Snag.setAttribution(["network": "meta"], provider: .custom)
        _ = await eventually { !self.sent.isEmpty }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(storage.attributionPending.count, 1)
    }

    func testClientErrorDropsIt() async throws {
        StubProtocol.reset(handler(status: 400))
        await launch()
        Snag.setAttribution(["network": "meta"], provider: .custom)
        _ = await eventually { !self.sent.isEmpty }
        let dropped = await eventually { self.storage.attributionPending.isEmpty }
        XCTAssertTrue(dropped)
        XCTAssertTrue(storage.attributionSent.isEmpty)

        // Not retried on the next launch.
        StubProtocol.reset(handler(status: 202))
        await launch()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(sent.isEmpty)
    }

    func testOversizedPayloadIsDropped() async throws {
        StubProtocol.reset(handler(status: 202))
        await launch()
        Snag.setAttribution(["blob": String(repeating: "x", count: 17_000)], provider: .custom)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(storage.attributionPending.isEmpty)
    }

    func testDedupeKeyIgnoresKeyOrder() throws {
        let a = try JSONEncoder.sorted.encode(AttributionReporter.json(["a": 1, "b": ["y": 2, "x": 1]] as [String: Any]))
        let b = try JSONEncoder.sorted.encode(AttributionReporter.json(["b": ["x": 1, "y": 2], "a": 1] as [String: Any]))
        XCTAssertEqual(AttributionReporter.key(provider: "adjust", canonicalData: a),
                       AttributionReporter.key(provider: "adjust", canonicalData: b))
        XCTAssertNotEqual(AttributionReporter.key(provider: "adjust", canonicalData: a),
                          AttributionReporter.key(provider: "branch", canonicalData: a))
    }

    func testConvertsNonJSONValues() {
        let optional: String? = nil
        let v = AttributionReporter.json([
            "flag": NSNumber(value: true), "one": NSNumber(value: 1), "url": URL(string: "https://x.test/a")!,
            "missing": optional as Any, 7: "int key", "nan": Double.nan,
        ] as [AnyHashable: Any])
        XCTAssertEqual(v["flag"], .bool(true))
        XCTAssertEqual(v["one"], .int(1))
        XCTAssertEqual(v["url"], .string("https://x.test/a"))
        XCTAssertEqual(v["missing"], .null)
        XCTAssertEqual(v["7"], .string("int key"))
        XCTAssertEqual(v["nan"], .string("nan"))
    }
}

private extension JSONEncoder {
    static let sorted: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()
}
