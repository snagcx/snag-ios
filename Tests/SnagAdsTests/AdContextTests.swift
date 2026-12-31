import XCTest
@testable import SnagAds

private final class MemoryAdsStore: AdsStore, @unchecked Sendable {
    var trackingAllowed = true
    var lastContextKey: String?
    var lastContextAt: Date?
}

private final class Box<T>: @unchecked Sendable {
    private var v: T
    private let lock = NSLock()
    init(_ v: T) { self.v = v }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return v }
    func set(_ n: T) { lock.lock(); v = n; lock.unlock() }
}

final class AdContextTests: XCTestCase {
    private func inputs(att: ATTStatus, idfa: String? = "6D92078A-8246-4BA4-AE5B-76104861E7DC",
                        idfv: String? = "B9E1A0C2-1111-2222-3333-444455556666") -> AdContext.Inputs {
        AdContext.Inputs(installId: "6f1c1e8b-2c3b-4a55-9d34-0a9e2b7c1d11", idfv: idfv, rawIDFA: idfa, attStatus: att,
                         trackingAllowed: true, bundleId: "com.example.app", appVersion: "2.4.0", appBuild: "311",
                         osVersion: "18.6", deviceModel: "iPhone15,2", locale: "en_US", tzAbbrev: "CST",
                         deviceTz: "America/Chicago", screenW: 393, screenH: 852, screenScale: 3, cpuCores: 6)
    }

    private func json(_ c: AdContext) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as? [String: Any])
    }

    func testIDFAOnlyWhenAuthorized() {
        XCTAssertEqual(AdContext.make(inputs(att: .authorized)).idfa, "6D92078A-8246-4BA4-AE5B-76104861E7DC")
        for att in [ATTStatus.denied, .restricted, .notDetermined, .notApplicable] {
            XCTAssertNil(AdContext.make(inputs(att: att)).idfa, att.rawValue)
        }
    }

    func testZeroIDFAOmitted() {
        XCTAssertNil(AdContext.make(inputs(att: .authorized, idfa: AdContext.zeroIDFA)).idfa)
        XCTAssertNil(AdContext.make(inputs(att: .authorized, idfa: "")).idfa)
    }

    func testBodyShape() throws {
        let body = try json(AdContext.make(inputs(att: .authorized, idfa: nil, idfv: nil)))
        XCTAssertEqual(body["install_id"] as? String, "6f1c1e8b-2c3b-4a55-9d34-0a9e2b7c1d11")
        XCTAssertTrue(body["idfv"] is NSNull)
        XCTAssertTrue(body["idfa"] is NSNull)
        XCTAssertEqual(body["att_status"] as? String, "authorized")
        XCTAssertEqual(body["tracking_allowed"] as? Bool, true)
        XCTAssertEqual(body["bundle_id"] as? String, "com.example.app")
        XCTAssertEqual(body["app_version"] as? String, "2.4.0")
        XCTAssertEqual(body["app_build"] as? String, "311")
        XCTAssertEqual(body["os_version"] as? String, "18.6")
        XCTAssertEqual(body["device_model"] as? String, "iPhone15,2")
        XCTAssertEqual(body["locale"] as? String, "en_US")
        XCTAssertEqual(body["tz_abbrev"] as? String, "CST")
        XCTAssertEqual(body["device_tz"] as? String, "America/Chicago")
        XCTAssertEqual(body["screen_w"] as? Int, 393)
        XCTAssertEqual(body["screen_h"] as? Int, 852)
        XCTAssertEqual(body["screen_scale"] as? Double, 3)
        XCTAssertEqual(body["cpu_cores"] as? Int, 6)
        XCTAssertEqual(Set(body.keys).count, 17)
        for banned in ["carrier", "disk", "storage", "uptime", "ip"] {
            XCTAssertFalse(body.keys.contains { $0.contains(banned) }, banned)
        }
        XCTAssertEqual(try json(AdContext.make(inputs(att: .notDetermined)))["att_status"] as? String, "not_determined")
        XCTAssertEqual(try json(AdContext.make(inputs(att: .notApplicable)))["att_status"] as? String, "not_applicable")
    }

    // Without ATT, or with the in-app setting off, only the status goes out: no IDFV, IDFA or device details.
    func testOnlyTheStatusWithoutPermissionToTrack() throws {
        var optedOut = inputs(att: .authorized)
        optedOut.trackingAllowed = false
        for i in [inputs(att: .denied), inputs(att: .restricted), inputs(att: .notDetermined), inputs(att: .notApplicable), optedOut] {
            let body = try json(AdContext.make(i))
            XCTAssertEqual(Set(body.keys), ["install_id", "att_status", "tracking_allowed"], i.attStatus.rawValue)
        }
        XCTAssertEqual(try json(AdContext.make(optedOut))["tracking_allowed"] as? Bool, false)
        XCTAssertEqual(Set(try json(AdContext.make(inputs(att: .authorized))).keys).count, 17)
    }

    /// Only bodies with identifiers go to the tracking host (blocked by iOS without ATT).
    func testOnlyIdentifierBodiesAreTracking() {
        var optedOut = inputs(att: .authorized)
        optedOut.trackingAllowed = false
        XCTAssertTrue(AdContext.make(inputs(att: .authorized)).isTracking)
        for i in [inputs(att: .denied), inputs(att: .notDetermined), optedOut] {
            XCTAssertFalse(AdContext.make(i).isTracking, i.attStatus.rawValue)
        }
    }

    func testOSVersionIsNumeric() {
        XCTAssertEqual(AdContext.osVersionString(OperatingSystemVersion(majorVersion: 18, minorVersion: 6, patchVersion: 0)), "18.6")
        XCTAssertEqual(AdContext.osVersionString(OperatingSystemVersion(majorVersion: 17, minorVersion: 4, patchVersion: 1)), "17.4.1")
    }

    func testResendDedupe() async {
        let store = MemoryAdsStore()
        let clock = Box(Date(timeIntervalSince1970: 1_767_261_600))
        let sent = Box<[AdContext]>([])
        let fail = Box(false)
        let reporter = AdContextReporter(store: store, now: { clock.get() }) { ctx in
            if fail.get() { throw URLError(.notConnectedToInternet) }
            sent.set(sent.get() + [ctx])
        }
        let a = AdContext.make(inputs(att: .denied))
        var sentNow = await reporter.report(a, deviceId: "dev_1")
        XCTAssertTrue(sentNow)
        // Identical and fresh: skipped.
        sentNow = await reporter.report(a, deviceId: "dev_1")
        XCTAssertFalse(sentNow)
        clock.set(clock.get().addingTimeInterval(23 * 3600))
        sentNow = await reporter.report(a, deviceId: "dev_1")
        XCTAssertFalse(sentNow)
        // Changed (ATT granted): sent.
        let b = AdContext.make(inputs(att: .authorized))
        sentNow = await reporter.report(b, deviceId: "dev_1")
        XCTAssertTrue(sentNow)
        // Identical but 24 h old: sent again.
        clock.set(clock.get().addingTimeInterval(24 * 3600))
        sentNow = await reporter.report(b, deviceId: "dev_1")
        XCTAssertTrue(sentNow)
        // A new Snag device (after logout) needs it even when the body is the same.
        sentNow = await reporter.report(b, deviceId: "dev_2")
        XCTAssertTrue(sentNow)
        XCTAssertEqual(sent.get().count, 4)

        // A failed send isn't remembered, so the next call retries.
        var c = AdContext.make(inputs(att: .authorized))
        c.trackingAllowed = false
        fail.set(true)
        sentNow = await reporter.report(c, deviceId: "dev_2")
        XCTAssertFalse(sentNow)
        fail.set(false)
        sentNow = await reporter.report(c, deviceId: "dev_2")
        XCTAssertTrue(sentNow)
        XCTAssertEqual(sent.get().last?.trackingAllowed, false)
    }

    func testTrackingAllowedPersistsAndDefaultsTrue() throws {
        let suite = "cx.snag.ads.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(DefaultAdsStore(defaults: defaults).trackingAllowed)
        DefaultAdsStore(defaults: defaults).trackingAllowed = false
        XCTAssertFalse(DefaultAdsStore(defaults: defaults).trackingAllowed)
    }


    // An opt-out reported while a full context is being sent goes out after it, not alongside it, so the server
    // ends with the opt-out, and it is the body remembered as accepted.
    func testNewerBodyIsSentAfterTheOneInFlight() async {
        let store = MemoryAdsStore()
        let started = Box<[Bool]>([]) // isTracking of each send, in the order they began
        let finished = Box(0)
        let release = Box(false)
        let reporter = AdContextReporter(store: store) { ctx in
            let first = started.get().isEmpty
            started.set(started.get() + [ctx.isTracking])
            if first { while !release.get() { try? await Task.sleep(nanoseconds: 5_000_000) } }
            finished.set(finished.get() + 1)
        }
        let full = AdContext.make(inputs(att: .authorized))
        var off = inputs(att: .authorized)
        off.trackingAllowed = false
        let optOut = AdContext.make(off)
        XCTAssertFalse(optOut.isTracking)

        let first = Task { await reporter.report(full, deviceId: "dev_1") }
        while started.get().isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        let queued = await reporter.report(optOut, deviceId: "dev_1")
        XCTAssertFalse(queued, "waits for the body in flight")
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(started.get(), [true], "nothing else is sent while the first is in flight")
        release.set(true)
        _ = await first.value
        XCTAssertEqual(started.get(), [true, false])
        XCTAssertEqual(finished.get(), 2)
        XCTAssertEqual(store.lastContextKey, optOut.dedupeKey(deviceId: "dev_1"))
    }

    // A status-only body (an opt-out) that fails is sent again by itself; a full context waits for the next event.
    func testFailedOptOutIsSentAgain() async {
        let store = MemoryAdsStore()
        let pauses = Box<[TimeInterval]>([])
        let failures = Box(2)
        let sent = Box<[AdContext]>([])
        let reporter = AdContextReporter(store: store, pause: { pauses.set(pauses.get() + [$0]) }) { ctx in
            if failures.get() > 0 { failures.set(failures.get() - 1); throw URLError(.notConnectedToInternet) }
            sent.set(sent.get() + [ctx])
        }
        let optOut = AdContext.make(inputs(att: .denied))
        let accepted = await reporter.report(optOut, deviceId: "dev_1")
        XCTAssertFalse(accepted)
        for _ in 0..<200 where sent.get().isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(sent.get(), [optOut])
        XCTAssertEqual(pauses.get(), [15, 60])
        XCTAssertEqual(store.lastContextKey, optOut.dedupeKey(deviceId: "dev_1"))

        // It gives up after the last delay, and a full context is never retried by itself.
        pauses.set([]); failures.set(100)
        let other = AdContext.make(inputs(att: .restricted))
        _ = await reporter.report(other, deviceId: "dev_1")
        for _ in 0..<200 where pauses.get().count < AdContextReporter.retryDelays.count { try? await Task.sleep(nanoseconds: 10_000_000) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(pauses.get(), AdContextReporter.retryDelays)
        pauses.set([])
        _ = await reporter.report(AdContext.make(inputs(att: .authorized)), deviceId: "dev_1")
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(pauses.get(), [])
    }
}
