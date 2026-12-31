import XCTest
@testable import Snag

/// Event delivery (docs/EVENT_DELIVERY.md): flush results, bad values and how rejected batches are handled.
final class EventDeliveryTests: XCTestCase {
    var storage: MemoryStorage!
    /// What the stub answers for sdk/events: nil = accept (rejecting any batch with an event named "bad" with 400).
    let eventsStatus = Locked<Int?>(nil)
    let accepted = Locked<[[String: Any]]>([])
    /// What the stub's sdk/config asks for as `min_flush_interval_seconds`.
    let minInterval = Locked<Double>(0)

    override func setUp() {
        storage = MemoryStorage()
        eventsStatus.set(nil)
        accepted.set([])
        minInterval.set(0)
        StubProtocol.reset { [eventsStatus, accepted, minInterval] r in
            switch r.path {
            case "sdk/session": return (200, sessionJSON())
            case "sdk/config":
                return (200, ["enabled": true, "check_again_in": 21600, "min_flush_interval_seconds": minInterval.get()])
            case "sdk/flags": return (200, ["flags": [:], "etag": "e"])
            case "sdk/events":
                let events = (r.body?["events"] as? [[String: Any]]) ?? []
                if let s = eventsStatus.get() { return (s, s == StubProtocol.unreachable ? nil : ["error": ["code": "x", "message": "x"]]) }
                if events.contains(where: { $0["name"] as? String == "bad" }) {
                    return (400, ["error": ["code": "invalid_event", "message": "bad event"]])
                }
                accepted.update { $0 += events }
                return (202, ["accepted": events.count])
            default: return (204, nil)
            }
        }
    }

    private func configure(_ options: SnagOptions? = nil, queueFile: Snag.QueueFile = .none) {
        Snag.configure(appKey: "pk_test_abc",
                       options: options ?? SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600, flushAt: 1000,
                                                       observePurchases: false, autoCapture: false),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: queueFile)
    }

    private func flush() async -> Result<Void, Error> {
        await withCheckedContinuation { c in Snag.flush { c.resume(returning: $0) } }
    }

    private var names: [String] { accepted.get().compactMap { $0["name"] as? String } }

    // T14: an event tracked right before flush() is part of it, and success means delivered.
    func testTrackThenFlushDeliversAndReportsSuccess() async throws {
        configure()
        Snag.track("purchase_completed")
        let r = await flush()
        XCTAssertNoThrow(try r.get())
        XCTAssertEqual(names, ["purchase_completed"])
    }

    // T13: flush while the server can't be reached reports failure, and keeps the event.
    func testFlushDuringNetworkFailureReportsFailureAndKeepsEvents() async throws {
        configure()
        eventsStatus.set(StubProtocol.unreachable)
        Snag.track("offline_event")
        let r = await flush()
        XCTAssertThrowsError(try r.get())
        let kept = await Snag.current!.queue.count
        XCTAssertEqual(kept, 1)
        eventsStatus.set(nil)
        let again = await flush() // an explicit flush retries now, ignoring the client's backoff
        XCTAssertNoThrow(try again.get())
        XCTAssertEqual(names, ["offline_event"])
    }

    // The server's minimum upload interval spaces a backlog out: one batch per interval on automatic flushes.
    func testABacklogIsSentOneBatchPerMinimumInterval() async throws {
        minInterval.set(3600)
        configure()
        let core = Snag.current!, queue = core.queue
        // The interval comes with the config fetched at launch.
        for _ in 0..<300 where core.remoteConfig.get().minFlushInterval != 3600 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(core.remoteConfig.get().minFlushInterval, 3600)
        await queue.setMinFlushInterval(3600)
        for i in 0..<250 { Snag.track("e\(i)") }
        let first = await queue.flush()
        XCTAssertFalse(first) // more is waiting
        // One batch went out (the launch flush may have taken it while the events were still being tracked).
        let sent = names.count
        XCTAssertTrue(sent > 0 && sent <= 100, "\(sent)")
        let second = await queue.flush() // inside the interval: nothing more goes out
        XCTAssertFalse(second)
        XCTAssertEqual(names.count, sent)
        let r = await flush() // asked for by the app: everything, now
        XCTAssertNoThrow(try r.get())
        XCTAssertEqual(names.count, 250)
        XCTAssertEqual(Set(names).count, 250)
    }

    // Without a minimum interval a backlog still drains in one flush.
    func testABacklogDrainsInOneFlushWithoutAMinimumInterval() async throws {
        configure()
        for i in 0..<250 { Snag.track("e\(i)") }
        let done = await Snag.current!.queue.flush()
        XCTAssertTrue(done)
        XCTAssertEqual(names.count, 250)
    }

    // Concurrent flush callers get the same, accurate result.
    func testConcurrentFlushCallersShareTheResult() async throws {
        configure()
        for i in 0..<5 { Snag.track("e\(i)") }
        async let a = flush()
        async let b = flush()
        let (ra, rb) = await (a, b)
        XCTAssertNoThrow(try ra.get())
        XCTAssertNoThrow(try rb.get())
        XCTAssertEqual(Set(names), Set((0..<5).map { "e\($0)" }))
    }

    // T15: one invalid event in a batch of 100 doesn't take the other 99 with it.
    func testOneInvalidEventDoesNotDropItsNeighbours() async throws {
        configure()
        for i in 0..<100 { Snag.track(i == 37 ? "bad" : "ok_\(i)") }
        _ = await flush()
        XCTAssertEqual(names.count, 99)
        XCTAssertFalse(names.contains("bad"))
        let left = await Snag.current!.queue.count
        XCTAssertEqual(left, 0)
        // ordering kept
        XCTAssertEqual(names, (0..<100).filter { $0 != 37 }.map { "ok_\($0)" })
    }

    // T16: 408 is temporary: nothing is dropped.
    func testRequestTimeoutKeepsTheBatch() async throws {
        configure()
        eventsStatus.set(408)
        for i in 0..<3 { Snag.track("e\(i)") }
        let r = await flush()
        XCTAssertThrowsError(try r.get())
        let kept = await Snag.current!.queue.count
        XCTAssertEqual(kept, 3)
    }

    // T17: 413 splits the batch instead of dropping it.
    func testOversizedBatchIsSplit() async throws {
        let calls = Locked(0)
        StubProtocol.reset { [accepted] r in
            switch r.path {
            case "sdk/session": return (200, sessionJSON())
            case "sdk/events":
                let events = (r.body?["events"] as? [[String: Any]]) ?? []
                calls.update { $0 += 1 }
                if events.count > 25 { return (413, ["error": ["code": "too_large", "message": "too large"]]) }
                accepted.update { $0 += events }
                return (202, ["accepted": events.count])
            default: return (204, nil)
            }
        }
        configure()
        for i in 0..<100 { Snag.track("e\(i)") }
        let r = await flush()
        XCTAssertNoThrow(try r.get())
        XCTAssertEqual(names.count, 100)
    }

    // Permanent rejections (e.g. 404) drop the batch so it can't block the queue forever.
    func testPermanentRejectionDoesNotBlockTheQueue() async throws {
        configure()
        eventsStatus.set(404)
        Snag.track("e1")
        _ = await flush()
        let left = await Snag.current!.queue.count
        XCTAssertEqual(left, 0)
    }

    // T19: NaN and infinity, nested too, become null; the event and its neighbours are delivered, and the saved
    // queue stays readable.
    func testNonFiniteNumbersBecomeNull() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("q-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        configure(queueFile: .custom(file))
        eventsStatus.set(StubProtocol.unreachable)
        Snag.track("calc", properties: ["value": .number(.nan), "nested": ["inf": .number(.infinity), "list": [.number(-.infinity), 2]]])
        Snag.track("normal", properties: ["n": 1])
        _ = await flush()
        let saved = try APIClient.decoder.decode([QueuedEvent].self, from: Data(contentsOf: file))
        XCTAssertEqual(saved.map(\.name), ["calc", "normal"])
        eventsStatus.set(nil)
        _ = await flush()
        XCTAssertEqual(names, ["calc", "normal"])
        let calc = try XCTUnwrap(accepted.get().first)
        let props = try XCTUnwrap(calc["properties"] as? [String: Any])
        XCTAssertTrue(props["value"] is NSNull)
        let nested = try XCTUnwrap(props["nested"] as? [String: Any])
        XCTAssertTrue(nested["inf"] is NSNull)
        XCTAssertTrue((nested["list"] as? [Any])?.first is NSNull)
    }

    // T20: integer conversion never traps.
    func testOutOfRangeNumbersHaveNoIntValue() {
        XCTAssertNil(JSONValue.number(.nan).intValue)
        XCTAssertNil(JSONValue.number(.infinity).intValue)
        XCTAssertNil(JSONValue.number(-.infinity).intValue)
        XCTAssertNil(JSONValue.number(1e30).intValue)
        XCTAssertNil(JSONValue.number(-1e30).intValue)
        XCTAssertEqual(JSONValue.number(41.9).intValue, 41)
        XCTAssertEqual(JSONValue.int(Int.max).intValue, Int.max)
    }

    // Invalid numeric configuration doesn't crash.
    func testInvalidConfigurationIsTolerated() async throws {
        configure(SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: .nan, flushAt: 0, maxQueuedEvents: -5,
                              observePurchases: false, autoCapture: false))
        Snag.track("still_works")
        let r = await flush()
        XCTAssertNoThrow(try r.get())
        XCTAssertEqual(names, ["still_works"])
    }

    // T27: a corrupted queue file is ignored rather than crashing, and new events still save.
    func testCorruptedQueueFileIsIgnored() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("{not json".utf8).write(to: file)
        configure(queueFile: .custom(file))
        Snag.track("after_corruption")
        let r = await flush()
        XCTAssertNoThrow(try r.get())
        XCTAssertEqual(names, ["after_corruption"])
    }
}

/// Ids and search text in URLs (review item 6): never a crash, never a changed or truncated value.
final class URLEncodingTests: XCTestCase {
    let api = APIClient(baseURL: URL(string: "https://api.test")!, appKey: "pk_test")

    func testTrackingHost() throws {
        let prod = APIClient(baseURL: URL(string: "https://api.snag.cx")!, appKey: "pk_test")
        XCTAssertEqual(try prod.url("sdk/ad-context", base: prod.trackingBaseURL).absoluteString,
                       "https://ads.snag.cx/v1/sdk/ad-context")
        XCTAssertEqual(try prod.url("sdk/ad-context").absoluteString, "https://api.snag.cx/v1/sdk/ad-context")
        // A custom API URL (tests, self-hosting) serves both.
        XCTAssertEqual(api.trackingBaseURL, URL(string: "https://api.test")!)
    }

    func testIdsStayOneSegment() throws {
        for id in ["annual save", "a/b", "what?", "x#y", "café-ü", "日本", "100%"] {
            let u = try api.url("sdk/offers/\(id.pathSegment)/signature")
            let parts = u.absoluteString.components(separatedBy: "/")
            XCTAssertEqual(parts.suffix(2).first.flatMap { $0.removingPercentEncoding }, id, id)
            XCTAssertEqual(u.pathComponents.suffix(2).first, id, id)
        }
    }

    func testSearchTextSurvivesIntact() throws {
        for q in ["billing & refunds", "c++", "a=b", "50% off #1"] {
            let u = try api.url("sdk/help/articles?q=\(q.queryValue)")
            let item = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first
            XCTAssertEqual(item?.name, "q")
            // URLComponents leaves "+" alone; servers read "+" in a query as a space, so it must arrive as %2B.
            XCTAssertEqual(item?.value, q)
            if q.contains("+") { XCTAssertTrue(u.absoluteString.contains("%2B")) }
        }
    }

    func testOfferIdWithASpaceGoesOutWithoutCrashing() async throws {
        StubProtocol.reset { r in
            switch r.path {
            case "sdk/session": return (200, sessionJSON())
            default: return (200, ["id": "x"])
            }
        }
        let storage = MemoryStorage()
        Snag.configure(appKey: "pk_test_abc", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600,
                                                                   observePurchases: false, autoCapture: false),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none)
        let core = try XCTUnwrap(Snag.current)
        try? await core.engagement.redeemed(offerId: "annual save")
        let hit = await eventually { StubProtocol.requests.contains { $0.path == "sdk/offers/annual save/redeemed" } }
        XCTAssertTrue(hit)
    }
}
