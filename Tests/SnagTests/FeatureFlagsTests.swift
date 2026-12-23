import XCTest
@testable import Snag

/// Feature flags and remote config (backend docs/FEATURE_FLAGS.md, "SDK public API").
final class FeatureFlagsTests: XCTestCase {
    var storage: MemoryStorage!

    override func setUp() { storage = MemoryStorage() }

    /// What the anonymous user (token tok_1) is served.
    static let anonFlags: [String: Any] = [
        "new_onboarding": ["value": true, "variant": "on"],
        "paywall_copy": ["value": "Start your free week", "variant": "v2"],
        "free_lessons": ["value": 3, "variant": "v1"],
        "price_multiplier": ["value": 1.5, "variant": "v1"],
        "plans": ["value": ["monthly": 9.99, "tiers": [1, 2]], "variant": "v1"],
        "empty": ["value": NSNull(), "variant": "v1"],
        "no_variant": ["value": 1],
    ]
    /// What the identified user (token tok_2) is served.
    static let userFlags: [String: Any] = [
        "new_onboarding": ["value": false, "variant": "off"],
        "pro_only": ["value": "yes", "variant": "v1"],
    ]

    /// Overrides for `sdk/flags`: the flags and etag to serve, or nil for the per-user defaults above.
    let served = Locked<(flags: [String: Any], etag: String)?>(nil)
    let flagsReachable = Locked(true)

    private func handler(_ r: StubProtocol.Recorded) -> (Int, Any?) {
        switch r.path {
        case "sdk/config": return (200, ["enabled": true, "check_again_in": 21600, "min_flush_interval_seconds": 0])
        case "sdk/session": return (200, sessionJSON())
        case "sdk/identify": return (200, sessionJSON(token: "tok_2", userId: r.body?["user_id"] as? String))
        case "sdk/events": return (202, ["accepted": (r.body?["events"] as? [Any])?.count ?? 0])
        case "sdk/flags":
            guard flagsReachable.get() else { return (StubProtocol.unreachable, nil) }
            if let s = served.get() { return (200, ["flags": s.flags, "check_again_in": 300, "etag": s.etag]) }
            let identified = r.headers["X-Snag-User-Token"] == "tok_2"
            return (200, ["flags": identified ? Self.userFlags : Self.anonFlags, "check_again_in": 300,
                          "etag": identified ? "user" : "anon"])
        default: return (204, nil)
        }
    }

    private func configure() {
        Snag.configure(appKey: "pk_test_abc",
                       options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600, flushAt: 1000, autoCapture: false),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none)
    }

    private func refresh() async -> Result<[String: JSONValue], Error> {
        await withCheckedContinuation { c in Snag.refreshFlags { c.resume(returning: $0) } }
    }

    private func exposures() async -> [[String: Any]] {
        _ = await Snag.current!.queue.flush()
        return StubProtocol.requests("sdk/events")
            .flatMap { ($0.body?["events"] as? [[String: Any]]) ?? [] }
            .filter { $0["name"] as? String == FeatureFlags.exposureEvent }
            .compactMap { $0["properties"] as? [String: Any] }
    }

    private func seed(etag: String, flags: [String: FlagsSnapshot.Entry]) {
        storage.anonymousId = "anon_seed"
        storage.flags = FlagsSnapshot(flags: flags, etag: etag, fetchedAt: Date(), checkAgainIn: 300, owner: "anon_seed")
    }

    // MARK: Type match

    func testTypeMatching() async throws {
        StubProtocol.reset(handler)
        configure()
        guard case .success(let all) = await refresh() else { return XCTFail("refresh failed") }
        XCTAssertEqual(all.count, 7)

        XCTAssertTrue(Snag.flag("new_onboarding", default: false))
        XCTAssertFalse(Snag.flag("paywall_copy", default: false), "a string isn't a bool")
        XCTAssertEqual(Snag.config("paywall_copy", default: "x"), "Start your free week")
        XCTAssertEqual(Snag.config("paywall_copy", default: 7), 7)
        XCTAssertEqual(Snag.config("free_lessons", default: 0), 3)
        XCTAssertEqual(Snag.config("free_lessons", default: 0.0), 3.0, "any number converts to Double")
        XCTAssertEqual(Snag.config("free_lessons", default: "x"), "x")
        XCTAssertEqual(Snag.config("free_lessons", default: false), false)
        XCTAssertEqual(Snag.config("price_multiplier", default: 1.0), 1.5)
        XCTAssertEqual(Snag.config("price_multiplier", default: 9), 9, "a fractional number isn't an Int")
        XCTAssertEqual(Snag.config("new_onboarding", default: 0), 0, "a bool isn't a number")
        XCTAssertEqual(Snag.config("plans"), .object(["monthly": .number(9.99), "tiers": .array([.int(1), .int(2)])]))
        XCTAssertEqual(Snag.config("empty"), .null)
        XCTAssertEqual(Snag.config("empty", default: "x"), "x")
        XCTAssertNil(Snag.config("missing"))
        XCTAssertTrue(Snag.flag("missing", default: true))
        XCTAssertEqual(Snag.flagVariant("paywall_copy"), "v2")
        XCTAssertNil(Snag.flagVariant("missing"))
        XCTAssertEqual(Snag.flags["new_onboarding"], .bool(true))

        XCTAssertEqual(Int(flagValue: .number(2.0)), 2)
        XCTAssertNil(Int(flagValue: .number(1e300)))
        XCTAssertNil(Int(flagValue: .string("2")))
        XCTAssertEqual(Double(flagValue: .int(2)), 2.0)
        XCTAssertNil(Double(flagValue: .bool(true)))
        XCTAssertNil(Bool(flagValue: .int(1)))
        XCTAssertNil(String(flagValue: .int(1)))
    }

    // MARK: Cache

    func testCachePersistsAcrossAFreshCore() async throws {
        StubProtocol.reset(handler)
        configure()
        guard case .success = await refresh() else { return XCTFail("refresh failed") }
        let saved = try XCTUnwrap(storage.flags)
        XCTAssertEqual(saved.etag, "anon")
        XCTAssertEqual(saved.owner, storage.anonymousId)

        // Next launch, offline: values are there synchronously, right after configure.
        flagsReachable.set(false)
        configure()
        XCTAssertEqual(Snag.config("paywall_copy", default: "x"), "Start your free week")
        XCTAssertEqual(Snag.config("free_lessons", default: 0), 3)
        guard case .failure = await refresh() else { return XCTFail("expected the fetch to fail") }
        XCTAssertTrue(Snag.flag("new_onboarding", default: false), "a failed fetch keeps the cache")
        XCTAssertEqual(storage.flags, saved)
    }

    func testCacheForAnotherUserIsNotServed() {
        StubProtocol.reset { _ in (StubProtocol.unreachable, nil) }
        seed(etag: "e1", flags: ["new_onboarding": .init(value: true, variant: "on")])
        storage.flags?.owner = "anon_someone_else"
        configure()
        XCTAssertFalse(Snag.flag("new_onboarding", default: false))
        XCTAssertNil(storage.flags)
    }

    func testCacheSavedForTheAnonymousProfileSurvivesTheFirstIdentify() {
        StubProtocol.reset { _ in (StubProtocol.unreachable, nil) }
        seed(etag: "e1", flags: ["new_onboarding": .init(value: true, variant: "on")]) // owner anon_seed
        storage.userId = "usr_1" // identified after the anonymous cache was saved; the refetch never landed
        configure()
        XCTAssertTrue(Snag.flag("new_onboarding", default: false))
        XCTAssertNotNil(storage.flags)
    }

    func testDefaultStorageRoundTrip() throws {
        let suite = "cx.snag.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let snap = FlagsSnapshot(flags: ["a": .init(value: .object(["x": .int(1)]), variant: "v1"), "b": .init(value: .null, variant: nil)],
                                 etag: "e1", fetchedAt: Date(timeIntervalSince1970: 1_700_000_000), checkAgainIn: 300, owner: "usr_1")
        DefaultStorage(namespace: "pk_test_abc", defaults: defaults).flags = snap
        XCTAssertEqual(DefaultStorage(namespace: "pk_test_abc", defaults: defaults).flags, snap)
        XCTAssertNil(DefaultStorage(namespace: "pk_test_other", defaults: defaults).flags, "per app key")
    }

    func testDueAfterCheckAgainIn() {
        let clock = Locked(Date(timeIntervalSince1970: 1_700_000_000))
        let api = APIClient(baseURL: URL(string: "https://api.test")!, appKey: "pk_test_abc", session: StubProtocol.session())
        storage.anonymousId = "anon_seed"
        storage.flags = FlagsSnapshot(flags: [:], etag: "e1", fetchedAt: clock.get(), checkAgainIn: 300, owner: "anon_seed")
        let flags = FeatureFlags(api: api, session: SessionManager(api: api, storage: storage), storage: storage, now: { clock.get() })
        XCTAssertFalse(flags.isDue)
        clock.set(clock.get().addingTimeInterval(299))
        XCTAssertFalse(flags.isDue)
        clock.set(clock.get().addingTimeInterval(1))
        XCTAssertTrue(flags.isDue)
        flags.beginUserChange()
        XCTAssertTrue(flags.isDue, "nothing cached")
    }

    // MARK: Exposure

    func testExposureOncePerKeyPerSession() async throws {
        StubProtocol.reset(handler)
        configure()
        guard case .success = await refresh() else { return XCTFail("refresh failed") }
        let core = try XCTUnwrap(Snag.current)

        _ = Snag.flag("new_onboarding", default: false)
        _ = Snag.flag("new_onboarding", default: false)
        _ = Snag.config("paywall_copy", default: "x")
        _ = Snag.flagVariant("paywall_copy")
        _ = Snag.config("paywall_copy")
        _ = Snag.config("missing")            // not cached: no exposure
        _ = Snag.flag("missing", default: true)
        _ = Snag.flagVariant("missing")
        _ = Snag.flags                        // all values: no exposure
        _ = Snag.config("free_lessons", default: "x")    // type mismatch returns the default: no exposure
        _ = Snag.flag("free_lessons", default: false)
        _ = Snag.flagVariant("no_variant")    // nil: no exposure
        let two = await eventually { await core.queue.count == 2 }
        XCTAssertTrue(two)
        try await Task.sleep(nanoseconds: 100_000_000)
        let stillTwo = await core.queue.count
        XCTAssertEqual(stillTwo, 2)

        _ = Snag.config("no_variant", default: 0) // the value is used: exposed, variant null
        core.beginAnalyticsSession()          // a new session exposes again
        _ = Snag.flag("new_onboarding", default: false)
        let four = await eventually { await core.queue.count == 4 }
        XCTAssertTrue(four)
        try await Task.sleep(nanoseconds: 100_000_000)

        let sent = await exposures()
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(sent.compactMap { $0["flag"] as? String }.sorted(),
                       ["new_onboarding", "new_onboarding", "no_variant", "paywall_copy"])
        XCTAssertTrue(sent.first { $0["flag"] as? String == "no_variant" }?["variant"] is NSNull)
        let paywall = try XCTUnwrap(sent.first { $0["flag"] as? String == "paywall_copy" })
        XCTAssertEqual(paywall["variant"] as? String, "v2")
        XCTAssertEqual(sent.first { $0["flag"] as? String == "new_onboarding" }?["variant"] as? String, "on")
    }

    // MARK: User change

    func testUserChangeClearsValuesButFirstIdentifyKeepsThem() async throws {
        StubProtocol.reset(handler)
        configure()
        guard case .success = await refresh() else { return XCTFail("refresh failed") }
        XCTAssertTrue(Snag.flag("new_onboarding", default: false))
        let anonId = try XCTUnwrap(storage.anonymousId)

        // First identify after an anonymous session: the anonymous profile merges in, so values stay until the refetch.
        let identified = expectation(description: "identify")
        Snag.identify(userId: "usr_1") { _ in identified.fulfill() }
        XCTAssertTrue(Snag.flag("new_onboarding", default: false), "not cleared by the first identify")
        XCTAssertEqual(storage.flags?.owner, anonId)
        await fulfillment(of: [identified], timeout: 3)
        let gotUserValues = await eventually { Snag.config("pro_only", default: "") == "yes" }
        XCTAssertTrue(gotUserValues)
        XCTAssertFalse(Snag.flag("new_onboarding", default: true))
        XCTAssertNil(Snag.config("paywall_copy"), "the refetch replaced the anonymous values")
        XCTAssertEqual(storage.flags?.owner, "usr_1")
        XCTAssertEqual(StubProtocol.requests("sdk/flags").last?.headers["X-Snag-User-Token"], "tok_2")

        // Same user again: values stay while the refetch runs.
        let again = expectation(description: "identify again")
        Snag.identify(userId: "usr_1") { _ in again.fulfill() }
        XCTAssertEqual(Snag.config("pro_only", default: ""), "yes")
        await fulfillment(of: [again], timeout: 3)

        // A different user: cleared as soon as identify is called.
        let switched = expectation(description: "identify another user")
        Snag.identify(userId: "usr_2") { _ in switched.fulfill() }
        XCTAssertNil(Snag.config("pro_only"), "cleared as soon as identify switches users")
        XCTAssertNil(storage.flags)
        await fulfillment(of: [switched], timeout: 3)
        let gotSecondUser = await eventually { self.storage.flags?.owner == "usr_2" }
        XCTAssertTrue(gotSecondUser)

        let loggedOut = expectation(description: "logout")
        Snag.logout { _ in loggedOut.fulfill() }
        XCTAssertNil(Snag.config("pro_only"), "cleared as soon as logout is called")
        await fulfillment(of: [loggedOut], timeout: 3)
        let gotAnonValues = await eventually { Snag.config("paywall_copy", default: "") == "Start your free week" }
        XCTAssertTrue(gotAnonValues)
        XCTAssertNil(Snag.config("pro_only"))
        XCTAssertEqual(storage.flags?.owner, storage.anonymousId)
    }

    // MARK: Kill switch

    func testKillSwitchSkipsFetchAndServesCache() async throws {
        storage.remoteConfig = SDKRemoteConfig(enabled: false, minFlushInterval: 0, nextCheck: .distantFuture)
        seed(etag: "e1", flags: ["new_onboarding": .init(value: true, variant: "on")])
        StubProtocol.reset { [unowned self] r in
            r.path == "sdk/config" ? (200, ["enabled": false, "check_again_in": 3600, "min_flush_interval_seconds": 0]) : self.handler(r)
        }
        configure()
        guard case .failure(let e) = await refresh() else { return XCTFail("a dormant SDK doesn't fetch flags") }
        XCTAssertEqual((e as? SnagError).map { if case .api(_, let code, _) = $0 { return code }; return "" }, "sdk_disabled")
        XCTAssertTrue(StubProtocol.requests("sdk/flags").isEmpty)
        XCTAssertTrue(Snag.flag("new_onboarding", default: false), "reads still come from the cache")
        XCTAssertEqual(Snag.config("missing", default: 5), 5)
    }

    // MARK: Listeners

    func testListenerFiresOnlyWhenTheEtagChanges() async throws {
        seed(etag: "e1", flags: ["paywall_copy": .init(value: "A", variant: "v1")])
        served.set((["paywall_copy": ["value": "A", "variant": "v1"]], "e1"))
        StubProtocol.reset(handler)
        let calls = Locked<[[String: JSONValue]]>([])
        let listener = Snag.onFlagsChanged { flags in calls.update { $0.append(flags) } }
        defer { listener.cancel() }

        configure() // loads e1 from disk: not a change
        XCTAssertEqual(Snag.config("paywall_copy", default: ""), "A")
        _ = await eventually { Snag.currentUser != nil } // the session-start fetch (e1 again)
        guard case .success = await refresh() else { return XCTFail("refresh failed") }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(StubProtocol.requests("sdk/flags").isEmpty)
        XCTAssertTrue(calls.get().isEmpty, "same etag: no call")

        served.set((["paywall_copy": ["value": "B", "variant": "v2"]], "e2"))
        guard case .success = await refresh() else { return XCTFail("refresh failed") }
        let fired = await eventually { calls.get().count == 1 }
        XCTAssertTrue(fired)
        XCTAssertEqual(calls.get().first?["paywall_copy"], .string("B"))
        XCTAssertEqual(Snag.config("paywall_copy", default: ""), "B")

        guard case .success = await refresh() else { return XCTFail("refresh failed") }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(calls.get().count, 1, "e2 again: no call")

        listener.cancel()
        served.set((["paywall_copy": ["value": "C", "variant": "v3"]], "e3"))
        guard case .success = await refresh() else { return XCTFail("refresh failed") }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(calls.get().count, 1, "a cancelled listener isn't called")
        XCTAssertEqual(Snag.config("paywall_copy", default: ""), "C")
    }
}
