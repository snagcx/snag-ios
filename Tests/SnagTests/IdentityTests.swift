import XCTest
@testable import Snag

/// Identity lifecycle (docs/IDENTITY_LIFECYCLE.md): user switches, logout, late responses and event ownership.
/// The stub issues a token that names its identity ("s:<anonymous id>" for a session, "u:<user id>" after
/// identify), so every request shows whose credentials it went out with.
final class IdentityTests: XCTestCase {
    var storage: MemoryStorage!
    let offline = Locked<Set<String>>([])
    /// Uploads the stub accepted: (event name, token).
    let accepted = Locked<[(String, String)]>([])

    override func setUp() {
        storage = MemoryStorage()
        offline.set([])
        accepted.set([])
    }

    private func configure(queueFile: Snag.QueueFile = .none) {
        Snag.configure(appKey: "pk_test_abc", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600,
                                                                   flushAt: 1000, observePurchases: false, autoCapture: false),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: queueFile)
    }

    private func handler(_ r: StubProtocol.Recorded) -> (Int, Any?) {
        if offline.get().contains(r.path) || offline.get().contains("*") { return (StubProtocol.unreachable, nil) }
        switch r.path {
        case "sdk/session":
            let anon = r.body?["anonymous_id"] as? String ?? "?"
            let uid = r.body?["user_id"] as? String
            return (200, sessionJSON(token: "s:\(anon)" + (uid.map { ":\($0)" } ?? ""), userId: uid))
        case "sdk/identify":
            let uid = r.body?["user_id"] as? String ?? "?"
            return (200, sessionJSON(token: "u:\(uid)", userId: uid))
        case "sdk/events":
            let names = ((r.body?["events"] as? [[String: Any]]) ?? []).map { $0["name"] as? String ?? "?" }
            accepted.update { $0 += names.map { ($0, r.headers["X-Snag-User-Token"] ?? "none") } }
            return (202, ["accepted": names.count])
        case "sdk/push-token", "sdk/flags": return r.path == "sdk/flags" ? (200, ["flags": [:], "etag": "e"]) : (204, nil)
        default: return (404, ["error": ["code": "not_found", "message": "nope"]])
        }
    }

    private func identify(_ id: String) async -> Result<SnagUser, Error> {
        await withCheckedContinuation { c in Snag.identify(userId: id) { c.resume(returning: $0) } }
    }

    private func logout() async -> Result<Void, Error> {
        await withCheckedContinuation { c in Snag.logout { c.resume(returning: $0) } }
    }

    private func flush() async -> Result<Void, Error> {
        await withCheckedContinuation { c in Snag.flush { c.resume(returning: $0) } }
    }

    /// name → the token of each accepted upload of it.
    private func uploads() -> [String: [String]] {
        var out: [String: [String]] = [:]
        for (name, token) in accepted.get() { out[name, default: []].append(token) }
        return out
    }

    /// name → tokens of every attempt, accepted or not.
    private func attempts() -> [String: [String]] {
        var out: [String: [String]] = [:]
        for r in StubProtocol.requests("sdk/events") {
            for e in (r.body?["events"] as? [[String: Any]]) ?? [] {
                out[e["name"] as? String ?? "?", default: []].append(r.headers["X-Snag-User-Token"] ?? "none")
            }
        }
        return out
    }

    private func settle() async { _ = await eventually { Snag.current?.api.userToken != nil } }

    // T01, T05: A's events queued offline are never sent with B's token.
    func testOfflineEventsOfOneUserNeverGoOutAsTheNext() async throws {
        StubProtocol.reset(handler)
        configure()
        _ = await identify("A")
        offline.set(["sdk/events"])
        Snag.track("a1"); Snag.track("a2")
        _ = await flush()
        _ = await identify("B")
        Snag.track("b1")
        offline.set([])
        _ = await flush()
        let sent = await eventually { self.uploads()["b1"] != nil && self.uploads()["a2"] != nil }
        XCTAssertTrue(sent)
        let u = uploads()
        XCTAssertEqual(Set(u["a1"]! + u["a2"]!), ["u:A"])
        XCTAssertEqual(Set(u["b1"]!), ["u:B"])
        // the retired token is forgotten once its events are out
        XCTAssertTrue(storage.retiredIdentities.isEmpty)
    }

    // Anonymous events still merge into the user that session identifies as.
    func testAnonymousEventsGoOutWithTheIdentifiedSession() async throws {
        StubProtocol.reset(handler)
        configure()
        await settle()
        offline.set(["sdk/events"])
        Snag.track("before_login")
        _ = await flush()
        _ = await identify("A")
        offline.set([])
        _ = await flush()
        let sent = await eventually { self.uploads()["before_login"] != nil }
        XCTAssertTrue(sent)
        // Sent with the anonymous session's token, which the server merged into A.
        XCTAssertEqual(uploads()["before_login"], ["u:A"])
    }

    // T02: logout while the launch session is still opening; the late response doesn't come back as current.
    func testLogoutWhileTheLaunchSessionIsOpening() async throws {
        StubProtocol.reset(handler)
        let held = StubProtocol.Hold()
        let first = Locked(true)
        StubProtocol.holds.set { r in
            guard r.path == "sdk/session" else { return nil }
            return first.update { f -> StubProtocol.Hold? in defer { f = false }; return f ? held : nil }
        }
        configure()
        let launchAnon = try XCTUnwrap(storage.anonymousId)
        let arrived = await held.waitUntilArrived()
        XCTAssertTrue(arrived)
        let done = expectation(description: "logout")
        Snag.logout { _ in done.fulfill() }
        let newAnon = try XCTUnwrap(storage.anonymousId)
        XCTAssertNotEqual(newAnon, launchAnon)
        held.release()
        await fulfillment(of: [done], timeout: 3)
        _ = await eventually { Snag.current?.api.userToken == "s:\(newAnon)" }
        XCTAssertEqual(Snag.current?.api.userToken, "s:\(newAnon)")
        XCTAssertEqual(storage.anonymousId, newAnon)
        XCTAssertNil(Snag.currentUser?.userId)
    }

    // A session.ready() that lands in the middle of a logout must not adopt the previous user's saved token.
    func testReadyDuringLogoutNeverAdoptsThePreviousUsersToken() async throws {
        StubProtocol.reset(handler)
        configure()
        _ = await eventually { Snag.current?.api.userToken != nil }
        let core = try XCTUnwrap(Snag.current)
        let oldAnon = try XCTUnwrap(storage.anonymousId)
        let oldToken = try XCTUnwrap(storage.userToken(for: oldAnon))
        let got = Locked<String?>(nil)
        let finished = DispatchSemaphore(value: 0)
        storage.onRetire = {
            Task.detached { got.set(try? await core.session.ready()); finished.signal() }
            _ = finished.wait(timeout: .now() + 0.3) // the gap a concurrent caller had between the two steps
        }
        _ = await logout()
        _ = await eventually { got.get() != nil }
        let newAnon = try XCTUnwrap(storage.anonymousId)
        XCTAssertNotEqual(newAnon, oldAnon)
        XCTAssertNotEqual(got.get(), oldToken)
        XCTAssertEqual(core.api.userToken, "s:\(newAnon)")
    }

    // T03: identify A, then B while A's request is in flight; A's answer arrives last and is discarded.
    func testLateIdentifyResponseCantOverwriteTheNewerUser() async throws {
        StubProtocol.reset(handler)
        configure()
        await settle()
        let held = StubProtocol.Hold()
        StubProtocol.holds.set { r in r.path == "sdk/identify" && r.body?["user_id"] as? String == "A" ? held : nil }
        let a = expectation(description: "A"), b = expectation(description: "B")
        let resultA = Locked<Result<SnagUser, Error>?>(nil)
        Snag.identify(userId: "A") { resultA.set($0); a.fulfill() }
        let arrived = await held.waitUntilArrived()
        XCTAssertTrue(arrived)
        Snag.identify(userId: "B") { _ in b.fulfill() }
        XCTAssertEqual(storage.userId, "B") // decided in call order, synchronously
        held.release()
        await fulfillment(of: [a, b], timeout: 5, enforceOrder: true)
        XCTAssertThrowsError(try resultA.get()?.get()) // A's late answer was discarded
        XCTAssertEqual(storage.userId, "B")
        XCTAssertEqual(Snag.current?.api.userToken, "u:B")
        XCTAssertEqual(Snag.currentUser?.userId, "B")
    }

    // Two identify calls back to back: the first gives up without a request, the second wins.
    func testBackToBackIdentifyCallsEndAsTheLastOne() async throws {
        StubProtocol.reset(handler)
        configure()
        await settle()
        let a = expectation(description: "A"), b = expectation(description: "B")
        Snag.identify(userId: "A") { _ in a.fulfill() }
        Snag.identify(userId: "B") { _ in b.fulfill() }
        await fulfillment(of: [a, b], timeout: 5, enforceOrder: true)
        XCTAssertEqual(storage.userId, "B")
        XCTAssertEqual(Snag.current?.api.userToken, "u:B")
        XCTAssertFalse(StubProtocol.requests("sdk/identify").contains { $0.body?["user_id"] as? String == "A" })
    }

    // T30: logout then identify without waiting: B is signed in, and the logout didn't undo it.
    func testLogoutThenIdentifyWithoutWaiting() async throws {
        StubProtocol.reset(handler)
        configure()
        _ = await identify("A")
        let l = expectation(description: "logout"), i = expectation(description: "identify")
        Snag.logout { _ in l.fulfill() }
        Snag.identify(userId: "B") { _ in i.fulfill() }
        await fulfillment(of: [l, i], timeout: 5, enforceOrder: true)
        XCTAssertEqual(storage.userId, "B")
        XCTAssertEqual(Snag.currentUser?.userId, "B")
        XCTAssertTrue(Snag.current?.api.userToken?.contains("B") ?? false)
    }

    // Logout works offline: the local identity changes at once and the old user is gone from memory.
    func testLogoutWhileOffline() async throws {
        StubProtocol.reset(handler)
        configure()
        _ = await identify("A")
        XCTAssertEqual(Snag.currentUser?.userId, "A")
        offline.set(["*"])
        let anonBefore = storage.anonymousId
        let done = expectation(description: "logout")
        Snag.logout { _ in done.fulfill() }
        XCTAssertNil(Snag.currentUser)
        XCTAssertNil(storage.userId)
        XCTAssertEqual(Snag.unreadCount, 0)
        XCTAssertNotEqual(storage.anonymousId, anonBefore)
        XCTAssertNil(Snag.current?.api.userToken)
        await fulfillment(of: [done], timeout: 5)
        XCTAssertNil(storage.userId)
    }

    // deleteUser erases on the server, drops the erased user's queued events, and starts a new anonymous user.
    func testDeleteUserErasesAndDropsTheirQueuedEvents() async throws {
        let deleted = Locked<[String]>([])
        StubProtocol.reset { r in
            if r.path == "sdk/user/delete" {
                deleted.update { $0.append(r.headers["X-Snag-User-Token"] ?? "none") }
                return (204, nil)
            }
            return self.handler(r)
        }
        configure()
        _ = await identify("A")
        offline.set(["sdk/events"])
        Snag.track("before_delete")
        let anonBefore = storage.anonymousId
        let done: Result<Void, Error> = await withCheckedContinuation { c in Snag.deleteUser { c.resume(returning: $0) } }
        if case .failure(let e) = done { XCTFail("deleteUser failed: \(e)") }
        XCTAssertEqual(deleted.get(), ["u:A"])
        XCTAssertNil(storage.userId)
        XCTAssertNotEqual(storage.anonymousId, anonBefore)
        XCTAssertFalse(storage.retiredIdentities.contains { $0.anonymousId == anonBefore })
        offline.set([])
        _ = await flush()
        XCTAssertNil(uploads()["before_delete"], "an erased user's events must not be sent")
    }

    // deleteUser erases the user who was current when it was called, even if logout() follows before it runs.
    func testDeleteUserFollowedByLogoutErasesTheUserWhoAsked() async throws {
        let deleted = Locked<[String]>([])
        StubProtocol.reset { r in
            if r.path == "sdk/user/delete" {
                deleted.update { $0.append(r.headers["X-Snag-User-Token"] ?? "none") }
                return (204, nil)
            }
            return self.handler(r)
        }
        configure()
        _ = await identify("A")
        let anonA = try XCTUnwrap(storage.anonymousId)
        // An earlier identity call is still on the network, so deleteUser waits behind it while logout runs at once.
        let held = StubProtocol.Hold()
        let first = Locked(true)
        StubProtocol.holds.set { r in
            guard r.path == "sdk/identify" else { return nil }
            return first.update { f -> StubProtocol.Hold? in defer { f = false }; return f ? held : nil }
        }
        Snag.identify(userId: "A")
        let arrived = await held.waitUntilArrived()
        XCTAssertTrue(arrived)
        let done = expectation(description: "deleteUser")
        let result = Locked<Result<Void, Error>?>(nil)
        Snag.deleteUser { r in result.set(r); done.fulfill() }
        Snag.logout()
        held.release()
        await fulfillment(of: [done], timeout: 5)
        if case .failure(let e)? = result.get() { XCTFail("deleteUser failed: \(e)") }
        XCTAssertEqual(deleted.get(), ["u:A"])
        XCTAssertFalse(storage.retiredIdentities.contains { $0.anonymousId == anonA })
        XCTAssertNil(storage.userToken(for: anonA))
        XCTAssertNil(storage.userId)
    }

    // When Snag can't be reached, deleteUser fails and nothing changes locally: the app can call it again.
    func testDeleteUserOfflineChangesNothing() async throws {
        StubProtocol.reset(handler)
        configure()
        _ = await identify("A")
        offline.set(["sdk/user/delete"])
        let done: Result<Void, Error> = await withCheckedContinuation { c in Snag.deleteUser { c.resume(returning: $0) } }
        if case .success = done { XCTFail("expected deleteUser to fail offline") }
        XCTAssertEqual(storage.userId, "A")
    }

    // An identify made offline completes on the next launch, without another call.
    func testOfflineIdentifyCompletesOnTheNextLaunch() async throws {
        StubProtocol.reset(handler)
        configure()
        await settle()
        offline.set(["sdk/identify"])
        if case .success = await identify("A") { XCTFail("expected the offline identify to fail") }
        XCTAssertEqual(storage.userId, "A")
        XCTAssertEqual(storage.pendingIdentify?.userId, "A")
        offline.set([])
        configure() // relaunch, same storage
        let identified = await eventually { Snag.currentUser?.userId == "A" }
        XCTAssertTrue(identified)
        XCTAssertEqual(StubProtocol.requests("sdk/session").last?.body?["user_id"] as? String, "A")
        XCTAssertNil(storage.pendingIdentify)
    }

    // A refused hash doesn't leave the app without a session: it continues anonymously.
    func testSavedLoginWithABadHashFallsBackToAnonymous() async throws {
        StubProtocol.reset { r in
            if r.path == "sdk/session", r.body?["user_id"] != nil {
                return (401, ["error": ["code": "identity_verification_failed", "message": "bad hash"]])
            }
            return self.handler(r)
        }
        storage.anonymousId = "anon_saved"
        storage.userId = "A"
        storage.userHash = "wrong"
        configure()
        let opened = await eventually { Snag.current?.api.userToken == "s:anon_saved" }
        XCTAssertTrue(opened)
        XCTAssertNil(storage.userId)
    }

    // T28: switching users moves push from A to B.
    func testPushTokenMovesFromTheOldUserToTheNew() async throws {
        StubProtocol.reset(handler)
        configure()
        Snag.setPushToken(Data([0xab, 0xcd]))
        _ = await identify("A")
        _ = await identify("B")
        let moved = await eventually {
            StubProtocol.requests("sdk/push-token").contains { $0.method == "PUT" && $0.headers["X-Snag-User-Token"] == "u:B" }
        }
        XCTAssertTrue(moved)
        let delete = StubProtocol.requests("sdk/push-token").first { $0.method == "DELETE" }
        XCTAssertEqual(delete?.headers["X-Snag-User-Token"], "u:A")
    }

    // T29: a retired user's token is rejected: their events are dropped, never re-sent under the current user.
    func testRetiredUsersEventsAreNeverReplayedUnderTheCurrentUser() async throws {
        StubProtocol.reset { r in
            if r.path == "sdk/events", r.headers["X-Snag-User-Token"] == "u:A", !self.offline.get().contains("sdk/events") {
                return (401, ["error": ["code": "unauthorized", "message": "expired"]])
            }
            return self.handler(r)
        }
        configure()
        _ = await identify("A")
        offline.set(["sdk/events"])
        Snag.track("a1")
        _ = await flush()
        _ = await logout()
        offline.set([])
        Snag.track("anon1")
        _ = await flush()
        let done = await eventually { self.uploads()["anon1"] != nil }
        XCTAssertTrue(done)
        let u = uploads()
        XCTAssertNil(u["a1"]) // never accepted under anyone else
        XCTAssertEqual(Set(attempts()["a1"] ?? []), ["u:A"]) // tried with A's token only, then dropped
        let count = await Snag.current!.queue.count
        XCTAssertEqual(count, 0)
        XCTAssertTrue(storage.retiredIdentities.isEmpty)
        XCTAssertNil(storage.tokens.keys.first { k in !k.isEmpty && k != storage.anonymousId && storage.tokens[k]?.hasPrefix("u:A") == true })
    }

    // T24: a queue saved by an older version (no owner) goes out as the identity stored at launch.
    func testLegacyQueueEventsBelongToTheStoredIdentity() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-\(UUID().uuidString).json")
        let legacy = #"[{"id":"e1","name":"old_event","properties":{},"timestamp":"2026-12-01T10:00:00.000Z"}]"#
        try Data(legacy.utf8).write(to: file)
        storage.anonymousId = "anon_legacy"
        storage.tokens["anon_legacy"] = "u:Legacy"
        StubProtocol.reset(handler)
        configure(queueFile: .custom(file))
        _ = await flush()
        let sent = await eventually { self.uploads()["old_event"] != nil }
        XCTAssertTrue(sent)
        // Sent as the stored identity: with its saved token, or with the launch session's new token for the same
        // anonymous id if that session finished first (a race, and both are the same person). Never another user's.
        let token = uploads()["old_event"]?.first ?? ""
        XCTAssertTrue(token == "u:Legacy" || token == "s:anon_legacy", token)
        try? FileManager.default.removeItem(at: file)
    }

    // A batch the server rejects is split and sent again. If the user logs out while the rejected request is in
    // flight, the halves still go out as the user who tracked them, never as the next one.
    func testSplitResendAfterLogoutStaysWithTheUserWhoTracked() async throws {
        let hold = StubProtocol.Hold()
        let held = Locked(false)
        StubProtocol.reset { r in
            if r.path == "sdk/events", ((r.body?["events"] as? [Any]) ?? []).count > 1 {
                return (400, ["error": ["code": "invalid_event", "message": "one of these is bad"]])
            }
            return self.handler(r)
        }
        configure()
        _ = await identify("A")
        StubProtocol.holds.set { r in
            guard r.path == "sdk/events", held.update({ v -> Bool in let first = !v; v = true; return first }) else { return nil }
            return hold
        }
        Snag.track("a1"); Snag.track("a2")
        let flushed = expectation(description: "flush")
        Snag.flush { _ in flushed.fulfill() }
        let arrived = await hold.waitUntilArrived()
        XCTAssertTrue(arrived)
        let loggedOut = expectation(description: "logout")
        Snag.logout { _ in loggedOut.fulfill() }
        hold.release()
        await fulfillment(of: [flushed, loggedOut], timeout: 5)
        let sent = await eventually { self.uploads()["a1"] != nil && self.uploads()["a2"] != nil }
        XCTAssertTrue(sent)
        XCTAssertEqual(Set(attempts()["a1"] ?? []), ["u:A"])
        XCTAssertEqual(Set(attempts()["a2"] ?? []), ["u:A"])
    }

    // A request made for one identity is not sent once that identity is gone.
    func testRequestBoundToAnIdentityIsNotSentAfterItChanges() async throws {
        StubProtocol.reset(handler)
        configure()
        _ = await identify("A")
        let core = try XCTUnwrap(Snag.current)
        let asA = core.api.generation
        _ = await logout()
        await settle()
        let before = StubProtocol.requests.count
        do {
            let _: Empty = try await core.api.send("POST", "sdk/events", body: ["events": [String]()], generation: asA)
            XCTFail("sent under the next identity")
        } catch { XCTAssertTrue(error is IdentityChanged, "\(error)") }
        do {
            _ = try await core.chat.start(body: "written by the previous user", attachmentIds: [], clientId: "c1", generation: asA)
            XCTFail("sent under the next identity")
        } catch { XCTAssertTrue(error is IdentityChanged, "\(error)") }
        do {
            _ = try await core.chat.upload(data: Data([1]), filename: "a.png", mimeType: "image/png", generation: asA)
            XCTFail("sent under the next identity")
        } catch { XCTAssertTrue(error is IdentityChanged, "\(error)") }
        XCTAssertEqual(StubProtocol.requests.count, before)
    }

    // A re-identify the server refuses clears the saved id but leaves that user's session open. Identifying someone
    // else afterwards is still a user switch: it never goes out on the first user's session.
    func testIdentifyAfterARefusedReIdentifyIsStillASwitch() async throws {
        let refuse = Locked(false)
        StubProtocol.reset { r in
            if r.path == "sdk/identify", refuse.get(), r.body?["user_id"] as? String == "A" {
                return (422, ["error": ["code": "invalid_hash", "message": "bad hash"]])
            }
            return self.handler(r)
        }
        configure()
        _ = await identify("A")
        let anonA = storage.anonymousId
        refuse.set(true)
        let again = await identify("A")
        XCTAssertThrowsError(try again.get())
        XCTAssertNil(storage.userId)
        XCTAssertEqual(Snag.current?.api.userToken, "u:A")

        let b = await identify("B")
        XCTAssertEqual(try b.get().userId, "B")
        XCTAssertNotEqual(storage.anonymousId, anonA)
        let asB = StubProtocol.requests("sdk/identify").filter { $0.body?["user_id"] as? String == "B" }
        XCTAssertFalse(asB.isEmpty)
        XCTAssertFalse(asB.contains { $0.headers["X-Snag-User-Token"] == "u:A" })
        Snag.track("b1")
        _ = await flush()
        XCTAssertEqual(uploads()["b1"], ["u:B"])
    }

    // An offline logout can't detach push or open the next session. When a session next opens (here for a flush),
    // the token is registered for it, which takes it away from the user who logged out.
    func testOfflineLogoutMovesPushWhenTheNextSessionOpens() async throws {
        StubProtocol.reset(handler)
        configure()
        Snag.setPushToken(Data([0xab, 0xcd]))
        _ = await identify("A")
        offline.set(["*"])
        let out = await logout()
        XCTAssertThrowsError(try out.get())
        offline.set([])
        let anon = try XCTUnwrap(storage.anonymousId)
        Snag.track("after_logout")
        _ = await flush()
        let moved = await eventually {
            StubProtocol.requests("sdk/push-token").contains { $0.method == "PUT" && $0.headers["X-Snag-User-Token"] == "s:\(anon)" }
        }
        XCTAssertTrue(moved)
    }

    // With analytics off nothing is left to send for a signed-out user, so their saved session token is deleted.
    func testSignedOutUsersTokensAreDeletedWhileAnalyticsIsOff() async throws {
        StubProtocol.reset(handler)
        configure()
        _ = await identify("A")
        let anonA = try XCTUnwrap(storage.anonymousId)
        XCTAssertNotNil(storage.userToken(for: anonA))
        Snag.setAnalyticsEnabled(false)
        _ = await logout()
        let pruned = await eventually { self.storage.retiredIdentities.isEmpty && self.storage.userToken(for: anonA) == nil }
        XCTAssertTrue(pruned)

        // Switched off after the logout, with the signed-out user's events still queued: both go.
        Snag.setAnalyticsEnabled(true)
        _ = await identify("B")
        let anonB = try XCTUnwrap(storage.anonymousId)
        offline.set(["sdk/events"])
        Snag.track("b1")
        _ = await flush()
        _ = await logout()
        XCTAssertEqual(storage.retiredIdentities.map(\.anonymousId), [anonB])
        Snag.setAnalyticsEnabled(false)
        let gone = await eventually { self.storage.retiredIdentities.isEmpty && self.storage.userToken(for: anonB) == nil }
        XCTAssertTrue(gone)
        offline.set([])
        XCTAssertNil(uploads()["b1"])
    }
}

/// The identity hash is a credential: Keychain, not UserDefaults (review item 9).
final class IdentityStorageTests: XCTestCase {
    func testUserHashMovesFromUserDefaultsToTheKeychain() throws {
        let suite = "snag-hash-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ns = "pk_test_\(UUID().uuidString.prefix(4))"
        let key = "snag.\(ns.suffix(12)).user_hash"
        defaults.set("legacy_hash", forKey: key) // written by 0.2.1
        let s = DefaultStorage(namespace: ns, defaults: defaults)
        defer { s.userHash = nil }
        XCTAssertEqual(s.userHash, "legacy_hash")
        guard defaults.string(forKey: key) == nil else {
            throw XCTSkip("No Keychain access in this test environment; the hash stays in UserDefaults by design")
        }
        XCTAssertEqual(DefaultStorage(namespace: ns, defaults: defaults).userHash, "legacy_hash")
        s.userHash = "new_hash"
        XCTAssertNil(defaults.string(forKey: key))
        XCTAssertEqual(DefaultStorage(namespace: ns, defaults: defaults).userHash, "new_hash")
        s.userHash = nil
        XCTAssertNil(DefaultStorage(namespace: ns, defaults: defaults).userHash)
    }
}
