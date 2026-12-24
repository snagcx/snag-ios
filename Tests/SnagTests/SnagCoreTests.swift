import XCTest
@testable import Snag

final class SnagCoreTests: XCTestCase {
    var storage: MemoryStorage!

    override func setUp() {
        storage = MemoryStorage()
    }

    private func configure(flushAt: Int = 100, queueFile: Snag.QueueFile = .none) {
        Snag.configure(appKey: "pk_test_abc", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600, flushAt: flushAt, autoCapture: false),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: queueFile)
    }

    private func defaultHandler(_ r: StubProtocol.Recorded) -> (Int, Any?) {
        switch r.path {
        case "sdk/session": return (200, sessionJSON())
        case "sdk/identify": return (200, sessionJSON(token: "tok_2", userId: r.body?["user_id"] as? String))
        case "sdk/events": return (202, ["accepted": (r.body?["events"] as? [Any])?.count ?? 0])
        case "sdk/push-token": return (204, nil)
        case "sdk/user": return (200, sessionJSON()["user"])
        default: return (404, ["error": ["code": "not_found", "message": "nope"]])
        }
    }

    func testConfigureOpensSessionWithDeviceInfo() async throws {
        StubProtocol.reset(defaultHandler)
        configure()
        let ok = await eventually { Snag.currentUser != nil }
        XCTAssertTrue(ok)
        let req = try XCTUnwrap(StubProtocol.requests("sdk/session").first)
        XCTAssertEqual(req.headers["X-Snag-App-Key"], "pk_test_abc")
        XCTAssertNil(req.headers["X-Snag-User-Token"])
        let anon = try XCTUnwrap(req.body?["anonymous_id"] as? String)
        XCTAssertTrue(anon.hasPrefix("anon_"))
        XCTAssertEqual(storage.anonymousId, anon)
        let device = try XCTUnwrap(req.body?["device"] as? [String: Any])
        XCTAssertEqual(device["platform"] as? String, "ios")
        XCTAssertEqual(device["sdk_version"] as? String, Snag.sdkVersion)
        XCTAssertTrue(["store", "test", "debug"].contains(device["build_type"] as? String ?? ""))
        XCTAssertEqual(storage.tokens[anon], "tok_1")
        XCTAssertEqual(storage.deviceId, "dev_1")
    }

    func testRejectsSecretKey() {
        Snag.configure(appKey: "sk_live_oops", options: SnagOptions(), storage: storage, urlSession: StubProtocol.session(), queueFile: .none)
        // The previous instance (if any) stays; a secret key never becomes the active configuration.
        XCTAssertNotEqual(Snag.current?.api.appKey, "sk_live_oops")
    }

    func testTrackBatchesAndSendsWithTokenAndClientIds() async throws {
        StubProtocol.reset(defaultHandler)
        configure(flushAt: 3)
        Snag.track("session_completed", properties: ["minutes": 10, "kind": "body_scan"])
        Snag.track("paywall_viewed")
        Snag.track("snag_reserved") // rejected locally
        Snag.track("bad/name")      // rejected locally
        Snag.track("offer_viewed", properties: ["offer": "annual_save50"])
        // The session opening can flush after the first event, so they may arrive in more than one batch.
        let uploaded = { StubProtocol.requests("sdk/events").flatMap { ($0.body?["events"] as? [[String: Any]]) ?? [] } }
        let sent = await eventually { uploaded().count >= 3 }
        XCTAssertTrue(sent)
        XCTAssertEqual(Set(StubProtocol.requests("sdk/events").map { $0.headers["X-Snag-User-Token"] }), ["tok_1"])
        let events = uploaded()
        XCTAssertEqual(events.map { $0["name"] as? String }, ["session_completed", "paywall_viewed", "offer_viewed"])
        XCTAssertEqual((events[0]["properties"] as? [String: Any])?["minutes"] as? Int, 10)
        XCTAssertEqual(Set(events.compactMap { $0["id"] as? String }).count, 3)
        XCTAssertNotNil(events[0]["timestamp"] as? String)
        let drained = await eventually { await Snag.current!.queue.count == 0 }
        XCTAssertTrue(drained)
    }

    func testEventsSurviveOfflineAndPersistToDisk() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("snag-test-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        StubProtocol.reset { r in r.path == "sdk/session" ? (200, sessionJSON()) : (503, nil) }
        configure(queueFile: .custom(file))
        Snag.track("a"); Snag.track("b")
        _ = await eventually { await Snag.current!.queue.count == 2 }
        let flushed = await Snag.current!.queue.flush()
        XCTAssertFalse(flushed)
        let saved = try APIClient.decoder.decode([QueuedEvent].self, from: Data(contentsOf: file))
        XCTAssertEqual(saved.map(\.name), ["a", "b"])

        // A new launch reloads the queue and delivers it once the API is back.
        StubProtocol.reset(defaultHandler)
        configure(queueFile: .custom(file))
        let count = await Snag.current!.queue.count
        XCTAssertEqual(count, 2)
        let ok = await Snag.current!.queue.flush()
        XCTAssertTrue(ok)
        let names = (StubProtocol.requests("sdk/events").first?.body?["events"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["a", "b"])
    }

    func testRejectedBatchIsDropped() async {
        StubProtocol.reset { r in
            r.path == "sdk/session" ? (200, sessionJSON())
                : (400, ["error": ["code": "validation_error", "message": "bad"]])
        }
        configure()
        Snag.track("a")
        _ = await eventually { await Snag.current!.queue.count == 1 }
        _ = await Snag.current!.queue.flush()
        let count = await Snag.current!.queue.count
        XCTAssertEqual(count, 0)
        XCTAssertFalse(StubProtocol.requests("sdk/events").isEmpty) // it was sent and rejected, not lost unsent
    }

    func testExpiredTokenReopensSessionAndRetries() async throws {
        let calls = Locked(0)
        StubProtocol.reset { r in
            switch r.path {
            case "sdk/session":
                let n = calls.update { c -> Int in c += 1; return c }
                return (200, sessionJSON(token: "tok_\(n)"))
            case "sdk/events":
                return r.headers["X-Snag-User-Token"] == "tok_1"
                    ? (401, ["error": ["code": "not_authenticated", "message": "Invalid or expired user token"]])
                    : (202, ["accepted": 1])
            default: return (404, nil)
            }
        }
        configure()
        _ = await eventually { Snag.currentUser != nil }
        Snag.track("a")
        _ = await eventually { await Snag.current!.queue.count == 1 }
        let ok = await Snag.current!.queue.flush()
        XCTAssertTrue(ok)
        XCTAssertEqual(StubProtocol.requests("sdk/session").count, 2)
        XCTAssertEqual(StubProtocol.requests("sdk/events").last?.headers["X-Snag-User-Token"], "tok_2")
    }

    func testIdentifyStoresUserAndSendsHashAndTraits() async throws {
        StubProtocol.reset(defaultHandler)
        configure()
        let exp = expectation(description: "identify")
        Snag.identify(userId: "usr_42", userHash: "abc123", traits: SnagTraits(email: "a@b.com", attributes: ["plan": "annual"])) { result in
            XCTAssertEqual(try? result.get().userId, "usr_42")
            exp.fulfill()
        }
        await fulfillment(of: [exp], timeout: 3)
        let body = try XCTUnwrap(StubProtocol.requests("sdk/identify").first?.body)
        XCTAssertEqual(body["user_id"] as? String, "usr_42")
        XCTAssertEqual(body["user_hash"] as? String, "abc123")
        XCTAssertEqual((body["traits"] as? [String: Any])?["email"] as? String, "a@b.com")
        XCTAssertEqual(storage.userId, "usr_42")
        XCTAssertEqual(storage.userHash, "abc123")
        XCTAssertEqual(Snag.current?.api.userToken, "tok_2")
    }

    func testSwitchingUsersResetsAnonymousIdentity() async throws {
        StubProtocol.reset(defaultHandler)
        configure()
        let e1 = expectation(description: "first")
        Snag.identify(userId: "usr_1") { _ in e1.fulfill() }
        await fulfillment(of: [e1], timeout: 3)
        let firstAnon = storage.anonymousId
        let e2 = expectation(description: "second")
        Snag.identify(userId: "usr_2") { _ in e2.fulfill() }
        await fulfillment(of: [e2], timeout: 3)
        XCTAssertNotEqual(storage.anonymousId, firstAnon)
        XCTAssertEqual(storage.userId, "usr_2")
    }

    func testLogoutDetachesPushAndStartsNewAnonymousUser() async throws {
        StubProtocol.reset(defaultHandler)
        configure()
        Snag.setPushToken(Data([0xde, 0xad, 0xbe, 0xef]))
        let registered = await eventually { StubProtocol.requests("sdk/push-token").contains { $0.method == "PUT" } }
        XCTAssertTrue(registered)
        let put = StubProtocol.requests("sdk/push-token").first { $0.method == "PUT" }!
        XCTAssertEqual(put.body?["push_token"] as? String, "deadbeef")
        XCTAssertEqual(put.body?["provider"] as? String, "apns")

        let e1 = expectation(description: "identify")
        Snag.identify(userId: "usr_1") { _ in e1.fulfill() }
        await fulfillment(of: [e1], timeout: 3)
        let anonBefore = storage.anonymousId

        let e2 = expectation(description: "logout")
        Snag.logout { _ in e2.fulfill() }
        await fulfillment(of: [e2], timeout: 3)
        let pushCalls = StubProtocol.requests("sdk/push-token").map(\.method)
        XCTAssertTrue(pushCalls.contains("DELETE"))
        XCTAssertEqual(pushCalls.last, "PUT") // token re-registered for the new anonymous user
        XCTAssertNil(storage.userId)
        XCTAssertNotEqual(storage.anonymousId, anonBefore)
        let lastSession = StubProtocol.requests("sdk/session").last!
        XCTAssertNil(lastSession.body?["user_id"] as? String)
    }

    func testNotificationParsingAndOpenReceipt() async throws {
        StubProtocol.reset { r in r.path == "sdk/session" ? (200, sessionJSON()) : (204, nil) }
        configure()
        XCTAssertFalse(Snag.handleNotification(["aps": ["alert": "hi"]]))
        let opened = expectation(description: "opened")
        Snag.onNotificationOpened = { n in
            XCTAssertEqual(n.kind, .reply)
            XCTAssertEqual(n.conversationId, "conv_1")
            opened.fulfill()
        }
        let userInfo: [AnyHashable: Any] = ["aps": ["alert": ["title": "Ana", "body": "Hi"]],
                                            "snag": ["type": "reply", "conversation_id": "conv_1", "message_id": "msg_1", "delivery_id": "dlv_9"]]
        XCTAssertTrue(Snag.isSnagNotification(userInfo))
        XCTAssertTrue(Snag.handleNotification(userInfo))
        await fulfillment(of: [opened], timeout: 3)
        let receipt = await eventually { !StubProtocol.requests("sdk/deliveries/dlv_9/opened").isEmpty }
        XCTAssertTrue(receipt)
    }

    func testJSONValueLiteralsAndAnyBridge() throws {
        let v: JSONValue = ["a": 1, "b": [true, "x", 2.5], "c": nil]
        let data = try JSONEncoder().encode(v)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: data), v)
        XCTAssertEqual(JSONValue(any: ["n": 3, "s": "t"] as [String: Any]), ["n": 3, "s": "t"])
    }
}
