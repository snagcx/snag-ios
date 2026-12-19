import XCTest
@testable import Snag

/// Runs against a real Snag API when SNAG_LIVE_API and SNAG_LIVE_KEY are set, e.g.
/// `SNAG_LIVE_API=http://127.0.0.1:8010 SNAG_LIVE_KEY=pk_… swift test --filter LiveAPITests`
final class LiveAPITests: XCTestCase {
    func testSessionIdentifyTrackAndPushAgainstRealAPI() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let api = env["SNAG_LIVE_API"].flatMap(URL.init(string:)), let key = env["SNAG_LIVE_KEY"] else {
            throw XCTSkip("Set SNAG_LIVE_API and SNAG_LIVE_KEY to run against a live API")
        }
        let storage = MemoryStorage()
        Snag.configure(appKey: key, options: SnagOptions(apiURL: api, flushInterval: 3600, logLevel: .debug),
                       storage: storage, urlSession: .shared, queueFile: .none)
        let opened = await eventually(timeout: 10) { Snag.currentUser != nil }
        XCTAssertTrue(opened, "session didn't open")
        XCTAssertEqual(Snag.currentUser?.anonymous, true)

        let userId = env["SNAG_LIVE_USER"] ?? "usr_ios_live_\(Int(Date().timeIntervalSince1970))"
        let e = expectation(description: "identify")
        let result = Locked<Result<SnagUser, Error>?>(nil)
        Snag.identify(userId: userId, traits: SnagTraits(email: "ios.live@example.com", name: "iOS Live", attributes: ["plan": "annual", "streak": 3])) {
            result.set($0); e.fulfill()
        }
        await fulfillment(of: [e], timeout: 10)
        let user = try XCTUnwrap(result.get()).get()
        XCTAssertEqual(user.userId, userId)
        XCTAssertEqual(user.email, "ios.live@example.com")

        Snag.track("session_completed", properties: ["minutes": 10, "kind": "body_scan"])
        Snag.track("paywall_viewed")
        _ = await eventually { await Snag.current!.queue.count == 2 }
        let flushed = await Snag.current!.queue.flush()
        XCTAssertTrue(flushed)

        Snag.setPushToken(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        let pushed = await eventually(timeout: 5) { storage.pushToken != nil }
        XCTAssertTrue(pushed)
        try await Task.sleep(nanoseconds: 500_000_000)
        print("LIVE_USER_ID=\(userId)")
    }
}
