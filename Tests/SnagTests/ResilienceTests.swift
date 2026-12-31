import XCTest
@testable import Snag

/// Outage behaviour (backend docs/sdk-resilience.md §4): the host app never crashes or blocks, events survive,
/// Retry-After and the remote kill switch are honoured.
final class ResilienceTests: XCTestCase {
    var storage: MemoryStorage!

    override func setUp() { storage = MemoryStorage() }

    private func configure() {
        Snag.configure(appKey: "pk_test_abc",
                       options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600, flushAt: 1000, autoCapture: false),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none)
    }

    private static func healthy(_ r: StubProtocol.Recorded) -> (Int, Any?) {
        switch r.path {
        case "sdk/config": return (200, ["enabled": true, "check_again_in": 21600, "min_flush_interval_seconds": 0])
        case "sdk/session": return (200, sessionJSON())
        case "sdk/identify": return (200, sessionJSON(token: "tok_2", userId: r.body?["user_id"] as? String))
        case "sdk/events": return (202, ["accepted": (r.body?["events"] as? [Any])?.count ?? 0])
        case "sdk/user": return (200, sessionJSON()["user"])
        case "sdk/conversations": return (200, ["data": [], "has_more": false])
        default: return (204, nil)
        }
    }

    private static let disabledConfig: [String: Any] = ["enabled": false, "check_again_in": 3600, "min_flush_interval_seconds": 0]

    /// identify, setTraits, setAttributes and redeemOffer need the API; flush and syncPurchases succeed as no-ops offline.
    private func assertNetworkCallsFailed(_ r: [Result<Void, Error>], file: StaticString = #filePath, line: UInt = #line) {
        for i in [0, 1, 2, 4] {
            if case .success = r[i] { XCTFail("call \(i) should have failed", file: file, line: line) }
        }
    }

    /// Calls every non-UI public entry point and waits for each completion.
    private func exerciseEverything() async -> [Result<Void, Error>] {
        Snag.track("lesson_started", properties: ["n": 1])
        Snag.track("lesson_finished")
        Snag.setPushToken(Data([0xAB, 0xCD]))
        await MainActor.run { Snag.checkForInAppMessages() }
        _ = Snag.unreadCount
        if let store = await MessengerStore.make() { await store.refresh() }
        var results: [Result<Void, Error>] = []
        func collect<T>(_ call: (@escaping @MainActor @Sendable (Result<T, Error>) -> Void) -> Void) async -> Result<Void, Error> {
            await withCheckedContinuation { cont in call { r in cont.resume(returning: r.map { _ in () }) } }
        }
        results.append(await collect { Snag.identify(userId: "u_1", userHash: "h", traits: nil, completion: $0) })
        results.append(await collect { Snag.setTraits(SnagTraits(email: "a@b.co"), completion: $0) })
        results.append(await collect { Snag.setAttributes(["plan": "pro"], completion: $0) })
        results.append(await collect { Snag.flush(completion: $0) })
        results.append(await collect { Snag.redeemOffer("annual_save50", completion: $0) })
        results.append(await collect { Snag.syncPurchases(completion: $0) })
        return results
    }

    private func sentEventNames() -> [String] {
        StubProtocol.requests("sdk/events").filter { _ in true }.flatMap { r in
            ((r.body?["events"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        }
    }

    // §4.1 server unreachable, then back
    func testServerUnreachableNothingCrashesAndEventsArriveOnceWhenBack() async throws {
        StubProtocol.reset { _ in (StubProtocol.unreachable, nil) }
        configure()
        let results = await exerciseEverything()
        assertNetworkCallsFailed(results)
        let core = try XCTUnwrap(Snag.current)
        let queued = await core.queue.count
        XCTAssertEqual(queued, 2, "events stay queued while the server is down")
        XCTAssertTrue(sentEventNames().isEmpty)

        StubProtocol.reset(Self.healthy)
        await core.queue.resetBackoff() // stands in for the backoff delay passing
        let flushed = await core.queue.flush()
        XCTAssertTrue(flushed)
        XCTAssertEqual(sentEventNames().sorted(), ["lesson_finished", "lesson_started"])
        _ = await core.queue.flush()
        XCTAssertEqual(sentEventNames().count, 2, "each event is sent exactly once")
    }

    // §4.1 server erroring (503, no Retry-After)
    func testServerErroringFailsSoftlyWithoutPausing() async throws {
        StubProtocol.reset { r in r.path == "sdk/config" ? (404, nil) : (503, ["error": ["code": "error", "message": "down"]]) }
        configure()
        let results = await exerciseEverything()
        assertNetworkCallsFailed(results)
        let core = try XCTUnwrap(Snag.current)
        XCTAssertNil(core.api.gate.pausedUntil, "a 503 without Retry-After doesn't pause")
        XCTAssertFalse(core.api.gate.isDormant)
        let queued = await core.queue.count
        XCTAssertEqual(queued, 2)
    }

    // §4.2 Retry-After pauses every request, then lets them through
    func testRetryAfterPausesAllRequests() async throws {
        let limited = Locked(true)
        StubProtocol.reset { r in
            if r.path == "sdk/user", limited.get() { return (429, ["error": ["code": "rate_limited", "message": "slow down"]]) }
            return Self.healthy(r)
        }
        StubProtocol.headers.set { r, status in status == 429 ? ["Retry-After": "1"] : [:] }
        configure()
        let opened = await eventually { Snag.currentUser != nil }
        XCTAssertTrue(opened)

        let first: Result<SnagUser, Error> = await withCheckedContinuation { c in Snag.setTraits(SnagTraits(name: "A")) { c.resume(returning: $0) } }
        guard case .failure(SnagError.api(429, "rate_limited", _)) = first else { return XCTFail("expected 429, got \(first)") }
        limited.set(false)

        let before = StubProtocol.requests.count
        let paused: Result<SnagUser, Error> = await withCheckedContinuation { c in Snag.setTraits(SnagTraits(name: "B")) { c.resume(returning: $0) } }
        guard case .failure(SnagError.api(429, "paused", _)) = paused else { return XCTFail("expected paused, got \(paused)") }
        Snag.track("while_paused")
        _ = await eventually { await Snag.current!.queue.count == 1 }
        let flushedWhilePaused = await Snag.current!.queue.flush()
        XCTAssertFalse(flushedWhilePaused)
        XCTAssertEqual(StubProtocol.requests.filter { $0.path != "sdk/config" }.count,
                       StubProtocol.requests.prefix(before).filter { $0.path != "sdk/config" }.count,
                       "no requests while paused")

        try await Task.sleep(nanoseconds: 1_100_000_000)
        let after: Result<SnagUser, Error> = await withCheckedContinuation { c in Snag.setTraits(SnagTraits(name: "C")) { c.resume(returning: $0) } }
        guard case .success = after else { return XCTFail("expected success after the pause, got \(after)") }
        let flushed = await Snag.current!.queue.flush()
        XCTAssertTrue(flushed)
    }

    // §4.3 kill switch: nothing but sdk/config, events still queue, re-enabling flushes them
    func testKillSwitchKeepsSDKQuietUntilReenabled() async throws {
        storage.remoteConfig = SDKRemoteConfig(enabled: false, minFlushInterval: 0, nextCheck: .distantFuture)
        let enabled = Locked(false)
        StubProtocol.reset { r in
            if r.path == "sdk/config" { return enabled.get() ? Self.healthy(r) : (200, Self.disabledConfig) }
            return Self.healthy(r)
        }
        configure()
        let results = await exerciseEverything()
        assertNetworkCallsFailed(results)
        if case .failure(let e) = results[1] { XCTAssertEqual(e as? SnagError, .api(status: 503, code: "sdk_disabled", message: "Snag is paused for this app")) }
        let core = try XCTUnwrap(Snag.current)
        _ = await eventually { !StubProtocol.requests("sdk/config").isEmpty }
        XCTAssertEqual(Set(StubProtocol.requests.map(\.path)), ["sdk/config"], "a dormant SDK only asks for config")
        let queued = await core.queue.count
        XCTAssertEqual(queued, 2)
        let rtRunning = await core.realtime.isConnected
        XCTAssertFalse(rtRunning)

        enabled.set(true)
        await core.refreshConfig(force: true)
        XCTAssertFalse(core.api.gate.isDormant)
        XCTAssertEqual(storage.remoteConfig?.enabled, true)
        let sent = await eventually { self.sentEventNames().count == 2 }
        XCTAssertTrue(sent, "queued events flush once switched back on")
    }

    func testConfigFetchedOnLaunchCanDisable() async throws {
        StubProtocol.reset { r in r.path == "sdk/config" ? (200, Self.disabledConfig) : Self.healthy(r) }
        configure()
        let core = try XCTUnwrap(Snag.current)
        let dormant = await eventually { core.api.gate.isDormant }
        XCTAssertTrue(dormant)
        XCTAssertEqual(storage.remoteConfig?.enabled, false)
    }

    // §4.4 a 503 sdk_disabled mid-session switches the SDK off
    func testMidSessionSdkDisabledGoesDormant() async throws {
        let off = Locked(false)
        StubProtocol.reset { r in
            if off.get(), r.path != "sdk/config" { return (503, ["error": ["code": "sdk_disabled", "message": "paused"]]) }
            return Self.healthy(r)
        }
        StubProtocol.headers.set { _, status in status == 503 ? ["Retry-After": "120"] : [:] }
        configure()
        _ = await eventually { Snag.currentUser != nil }
        off.set(true)
        let r: Result<SnagUser, Error> = await withCheckedContinuation { c in Snag.setTraits(SnagTraits(name: "X")) { c.resume(returning: $0) } }
        guard case .failure = r else { return XCTFail("expected failure") }
        let core = try XCTUnwrap(Snag.current)
        XCTAssertTrue(core.api.gate.isDormant)
        let stored = try XCTUnwrap(storage.remoteConfig)
        XCTAssertFalse(stored.enabled)
        XCTAssertEqual(stored.nextCheck.timeIntervalSinceNow, 120, accuracy: 5)

        let count = StubProtocol.requests.count
        Snag.track("after_disable")
        _ = await core.queue.flush()
        XCTAssertEqual(StubProtocol.requests.count, count, "no network once dormant")
    }

    // §4.5 jitter
    func testBackoffJitterBounds() {
        XCTAssertEqual(EventQueue.backoff(failures: 1, jitter: 0.5), 5)
        XCTAssertEqual(EventQueue.backoff(failures: 1, jitter: 1.0), 10)
        XCTAssertEqual(EventQueue.backoff(failures: 10, jitter: 1.0), 600)
        XCTAssertEqual(EventQueue.backoff(failures: 10, jitter: 0.5), 300)
        XCTAssertEqual(EventQueue.backoff(failures: 1, jitter: 7), 10, "jitter is clamped")
    }

    func testRetryAfterParsing() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(ServiceGate.parseRetryAfter("120", now: now), 120)
        XCTAssertEqual(ServiceGate.parseRetryAfter("Tue, 14 Nov 2023 22:15:20 GMT", now: now), 120)
        XCTAssertNil(ServiceGate.parseRetryAfter("soon", now: now))
        // Swift reads these as numbers; neither is a delay.
        XCTAssertNil(ServiceGate.parseRetryAfter("nan", now: now))
        XCTAssertNil(ServiceGate.parseRetryAfter("inf", now: now))
        XCTAssertNil(ServiceGate.parseRetryAfter("-infinity", now: now))
        XCTAssertEqual(ServiceGate.parseRetryAfter("-5", now: now), 0)
    }

    // The kill switch's Retry-After is the server's to set: no value may crash the app (Int() traps out of range).
    func testKillSwitchSurvivesAnyRetryAfter() {
        for header in ["1e30", "inf", "nan", "-1e30", "99999999999999999999999", "Fri, 31 Dec 9999 23:59:59 GMT", "", "soon"] {
            let gate = ServiceGate()
            let checkAgain = Locked<TimeInterval?>(nil)
            gate.onDisabled = { checkAgain.set($0) }
            gate.observe(status: 503, retryAfter: header, errorCode: "sdk_disabled")
            XCTAssertTrue(gate.isDormant, header)
            let again = checkAgain.get() ?? -1
            XCTAssertTrue((0...ServiceGate.maxPause).contains(again), "\(header) gave \(again)")
            // The same values on an ordinary 503 and 429.
            gate.observe(status: 503, retryAfter: header, errorCode: "error")
            gate.observe(status: 429, retryAfter: header, errorCode: nil)
            XCTAssertLessThanOrEqual(gate.pausedUntil?.timeIntervalSinceNow ?? 0, ServiceGate.maxPause + 5, header)
        }
    }

    // An API error's message is server text that can echo what the user typed: it never goes in the public part.
    func testServerErrorTextIsNotLoggedPublicly() {
        let api = Log.describe(SnagError.api(status: 422, code: "invalid_email", message: "talia@example.com is not a valid email"))
        XCTAssertEqual(api.shown, "Snag API 422 invalid_email")
        XCTAssertEqual(api.hidden, "talia@example.com is not a valid email")
        let network = Log.describe(SnagError.network("offline"))
        XCTAssertEqual(network.shown, "Network error: offline")
        XCTAssertNil(network.hidden)
    }

    func testRetryAfterIsCappedAtAnHour() {
        let gate = ServiceGate()
        gate.observe(status: 503, retryAfter: "99999", errorCode: "error")
        let wait = gate.pausedUntil.map { $0.timeIntervalSinceNow } ?? 0
        XCTAssertEqual(wait, 3600, accuracy: 5)
        XCTAssertNoThrow(try gate.admit("sdk/config"), "config is never paused")
        XCTAssertThrowsError(try gate.admit("sdk/events"))
    }
}
