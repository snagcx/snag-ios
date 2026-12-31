import XCTest
import StoreKit
@testable import Snag

/// Stands in for StoreKit, which can't run on the test host.
final class FakeTransactions: TransactionSource, @unchecked Sendable {
    let entitlements = Locked<[StoreTransaction]>([])
    private let continuation = Locked<AsyncStream<StoreTransaction>.Continuation?>(nil)

    init(_ items: [StoreTransaction] = []) { entitlements.set(items) }

    func currentEntitlements() async -> [StoreTransaction] { entitlements.get() }
    func updates() -> AsyncStream<StoreTransaction> {
        AsyncStream { c in continuation.set(c) }
    }
    var listening: Bool { continuation.get() != nil }
    func push(_ t: StoreTransaction) { continuation.get()?.yield(t) }
}

private let tokenA = "5f0c3a52-8d1e-5b7a-9c2d-0e4f6a8b1c3d"
private let tokenB = "a1b2c3d4-e5f6-5a7b-8c9d-0e1f2a3b4c5d"

private func userSession(eu: String, token: String, appAccountToken: String?, userId: String? = nil) -> [String: Any] {
    var user: [String: Any] = ["id": eu, "user_id": userId as Any? ?? NSNull(), "anonymous": userId == nil,
                               "email": "", "name": "", "avatar_url": "", "attributes": [:]]
    if let appAccountToken { user["app_account_token"] = appAccountToken }
    return ["token": token, "device_id": "dev_1", "unread_count": 0, "settings": [:], "user": user]
}

private func tx(_ id: String, _ prefix: String) -> StoreTransaction { StoreTransaction(transactionId: id, jws: "\(prefix).jws.\(id)") }

final class PurchaseTests: XCTestCase {
    var storage: MemoryStorage!
    /// signed_transaction → HTTP status for sdk/purchases (default 200).
    let purchaseStatus = Locked<[String: Int]>([:])
    /// Snag user id returned by sdk/session.
    let sessionEu = Locked("eu_1")

    override func setUp() {
        storage = MemoryStorage()
        purchaseStatus.set([:])
        sessionEu.set("eu_1")
        let statuses = purchaseStatus
        let eu = sessionEu
        StubProtocol.reset { r in
            switch (r.method, r.path) {
            case (_, "sdk/session"): return (200, userSession(eu: eu.get(), token: "tok_\(eu.get())", appAccountToken: tokenA))
            case (_, "sdk/identify"):
                return (200, userSession(eu: "eu_2", token: "tok_2", appAccountToken: tokenB, userId: r.body?["user_id"] as? String))
            case ("POST", "sdk/purchases"):
                let jws = r.body?["signed_transaction"] as? String ?? ""
                let status = statuses.get()[jws] ?? 200
                if status == 200 { return (200, ["linked": true, "verified": true, "subscription": [:]]) }
                return (status, ["error": ["code": status == 400 ? "invalid_payload" : "server_error", "message": "x"]])
            case ("GET", "sdk/offers/annual_save50"):
                return (200, ["offer_id": "off_1", "key": "annual_save50", "title": "Stay", "product_id": "stillwater.premium.annual",
                              "ios_offer_id": "sw_annual_save50", "price": "$34.99/yr", "was": "$69.99"])
            case ("POST", "sdk/offers/off_1/signature"):
                return (200, ["key_id": "KEY123", "nonce": "8C3F5D7A-1B2C-4D5E-8F90-123456789ABC", "timestamp": 1795480000000,
                              "signature": "c2lnbmF0dXJl", "offer_id": "sw_annual_save50", "product_id": "stillwater.premium.annual"])
            case ("POST", "sdk/offers/off_1/redeemed"): return (204, nil)
            case ("POST", "sdk/events"): return (202, ["accepted": 1])
            case (_, "sdk/inapp"): return (200, ["data": []])
            default: return (404, nil)
            }
        }
    }

    private func configure(_ source: FakeTransactions, observe: Bool = true) {
        Snag.configure(appKey: "pk_test_purchases",
                       options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600, flushAt: 100,
                                            observePurchases: observe),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none, transactions: source)
    }

    /// Purchase posts from this test (filtered by JWS prefix so stragglers from other tests don't count).
    private func posts(_ prefix: String) -> [StubProtocol.Recorded] {
        StubProtocol.requests("sdk/purchases").filter { ($0.body?["signed_transaction"] as? String)?.hasPrefix(prefix + ".") == true }
    }

    private func sync() async {
        let e = expectation(description: "sync")
        Snag.syncPurchases { result in
            if case .failure(let err) = result { XCTFail("\(err)") }
            e.fulfill()
        }
        await fulfillment(of: [e], timeout: 3)
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 300_000_000) }

    func testAppAccountTokenDecodedAndExposed() async throws {
        configure(FakeTransactions())
        let ok = await eventually { Snag.appAccountToken == UUID(uuidString: tokenA) }
        XCTAssertTrue(ok)
        XCTAssertEqual(Snag.currentUser?.appAccountToken, UUID(uuidString: tokenA))

        // Absent or malformed tokens decode as nil without breaking the user.
        let missing = try JSONSerialization.data(withJSONObject: userSession(eu: "eu_x", token: "t", appAccountToken: nil)["user"]!)
        XCTAssertNil(try APIClient.decoder.decode(SnagUser.self, from: missing).appAccountToken)
        let bad = try JSONSerialization.data(withJSONObject: userSession(eu: "eu_x", token: "t", appAccountToken: "nope")["user"]!)
        let user = try APIClient.decoder.decode(SnagUser.self, from: bad)
        XCTAssertEqual(user.id, "eu_x")
        XCTAssertNil(user.appAccountToken)
    }

    func testSessionStartPostsEachEntitlementOnceAndDedupesAcrossSyncsAndLaunches() async throws {
        let source = FakeTransactions([tx("1001", "once"), tx("1002", "once")])
        configure(source)
        let sent = await eventually { self.posts("once").count == 2 }
        XCTAssertTrue(sent)
        let first = posts("once")[0]
        XCTAssertEqual(first.body?["store"] as? String, "app_store")
        XCTAssertEqual(first.headers["X-Snag-User-Token"], "tok_eu_1")
        XCTAssertEqual(Set(posts("once").compactMap { $0.body?["signed_transaction"] as? String }), ["once.jws.1001", "once.jws.1002"])
        XCTAssertEqual(Set(storage.reportedPurchases), ["eu_1:1001", "eu_1:1002"])

        await sync()
        await settle()
        XCTAssertEqual(posts("once").count, 2, "already reported for this user")

        // A new launch with the same persisted storage doesn't re-send either; a new entitlement is sent.
        source.entitlements.set([tx("1001", "once"), tx("1002", "once"), tx("1003", "once")])
        configure(source)
        let third = await eventually { self.posts("once").count == 3 }
        XCTAssertTrue(third)
        await settle()
        XCTAssertEqual(posts("once").last?.body?["signed_transaction"] as? String, "once.jws.1003")
        XCTAssertEqual(posts("once").count, 3)
    }

    func testIdentifyAsDifferentUserRepostsEntitlements() async throws {
        configure(FakeTransactions([tx("2001", "switch")]))
        _ = await eventually { self.posts("switch").count == 1 }
        let e = expectation(description: "identify")
        Snag.identify(userId: "usr_42") { _ in e.fulfill() }
        await fulfillment(of: [e], timeout: 3)
        let again = await eventually { self.posts("switch").count == 2 }
        XCTAssertTrue(again, "eu_2 is a different Snag user, so the purchase is linked again")
        XCTAssertEqual(posts("switch").last?.headers["X-Snag-User-Token"], "tok_2")
        XCTAssertTrue(storage.reportedPurchases.contains("eu_1:2001"))
        XCTAssertTrue(storage.reportedPurchases.contains("eu_2:2001"))
        XCTAssertEqual(Snag.appAccountToken, UUID(uuidString: tokenB))
    }

    func testLogoutAnonymousSessionDoesNotResyncButUpdatesAndRelaunchDo() async throws {
        let source = FakeTransactions([tx("7001", "logout")])
        configure(source)
        _ = await eventually { self.posts("logout").count == 1 }
        let e1 = expectation(description: "identify")
        Snag.identify(userId: "usr_42") { _ in e1.fulfill() }
        await fulfillment(of: [e1], timeout: 3)
        let linked = await eventually { self.storage.reportedPurchases.contains("eu_2:7001") }
        XCTAssertTrue(linked)

        sessionEu.set("eu_3") // the fresh anonymous user logout creates
        let e2 = expectation(description: "logout")
        Snag.logout { _ in e2.fulfill() }
        await fulfillment(of: [e2], timeout: 3)
        XCTAssertEqual(Snag.currentUser?.id, "eu_3")
        await settle()
        XCTAssertEqual(posts("logout").count, 2, "the signed-in user's subscription isn't moved to the anonymous user")
        XCTAssertFalse(storage.reportedPurchases.contains { $0.hasPrefix("eu_3:") })

        // A purchase made while anonymous still links to the anonymous user.
        source.push(tx("7002", "logout"))
        let updated = await eventually { self.storage.reportedPurchases.contains("eu_3:7002") }
        XCTAssertTrue(updated)
        XCTAssertEqual(posts("logout").last?.headers["X-Snag-User-Token"], "tok_eu_3")

        // The next launch syncs as usual.
        configure(source)
        let relaunch = await eventually { self.storage.reportedPurchases.contains("eu_3:7001") }
        XCTAssertTrue(relaunch)
    }

    func testClientErrorIsMarkedReportedButServerErrorRetries() async throws {
        purchaseStatus.set(["errs.jws.bad": 400, "errs.jws.flaky": 503])
        configure(FakeTransactions([tx("bad", "errs"), tx("flaky", "errs")]))
        let tried = await eventually { self.posts("errs").count == 2 }
        XCTAssertTrue(tried)
        await settle()
        XCTAssertTrue(storage.reportedPurchases.contains("eu_1:bad"), "4xx isn't retried")
        XCTAssertFalse(storage.reportedPurchases.contains("eu_1:flaky"), "5xx is retried on the next sync")

        await sync()
        XCTAssertEqual(posts("errs").filter { $0.body?["signed_transaction"] as? String == "errs.jws.bad" }.count, 1)
        XCTAssertEqual(posts("errs").filter { $0.body?["signed_transaction"] as? String == "errs.jws.flaky" }.count, 2)

        purchaseStatus.set([:])
        await sync()
        XCTAssertTrue(storage.reportedPurchases.contains("eu_1:flaky"))
        await sync()
        XCTAssertEqual(posts("errs").filter { $0.body?["signed_transaction"] as? String == "errs.jws.flaky" }.count, 3)
    }

    func testTransactionUpdatesAreReported() async throws {
        let source = FakeTransactions()
        configure(source)
        _ = await eventually { Snag.currentUser != nil && source.listening }
        source.push(tx("3001", "upd"))
        source.push(tx("3001", "upd")) // renewal re-delivery of the same transaction
        let sent = await eventually { self.posts("upd").count == 1 }
        XCTAssertTrue(sent)
        await settle()
        XCTAssertEqual(posts("upd").count, 1)
    }

    func testObservePurchasesOffSkipsAutomaticSyncButManualSyncWorks() async throws {
        let source = FakeTransactions([tx("4001", "off")])
        configure(source, observe: false)
        _ = await eventually { Snag.currentUser != nil }
        await settle()
        XCTAssertTrue(posts("off").isEmpty)
        XCTAssertFalse(source.listening)
        await sync()
        XCTAssertEqual(posts("off").count, 1)
    }

    func testRedeemDefaultsAppAccountTokenAndSyncsAfterPurchase() async throws {
        let source = FakeTransactions()
        configure(source)
        _ = await eventually { Snag.appAccountToken != nil }
        let offer = try await Snag.current!.engagement.offer("annual_save50")

        let received = Locked<SnagOfferPurchase?>(nil)
        Snag.purchaseHandler = { p in
            received.set(p)
            source.entitlements.set([tx("5001", "redeem")]) // the new subscription shows up in StoreKit
            return true
        }
        defer { Snag.purchaseHandler = nil }
        let bought = try await Snag.current!.redeem(offer, appAccountToken: nil)
        XCTAssertTrue(bought)
        XCTAssertEqual(received.get()?.appAccountToken, UUID(uuidString: tokenA))
        let sig = try XCTUnwrap(StubProtocol.requests("sdk/offers/off_1/signature").last)
        XCTAssertEqual(sig.body?["application_username"] as? String, tokenA)
        let synced = await eventually { self.posts("redeem").count == 1 }
        XCTAssertTrue(synced)

        // An explicit token still wins.
        let mine = UUID()
        _ = try await Snag.current!.redeem(offer, appAccountToken: mine)
        XCTAssertEqual(received.get()?.appAccountToken, mine)
    }

    func testPermanentErrorClassificationAndKeyCap() async throws {
        XCTAssertTrue(PurchaseObserver.isPermanent(status: 400, code: "invalid_payload"))
        XCTAssertTrue(PurchaseObserver.isPermanent(status: 400, code: "wrong_app"))
        XCTAssertTrue(PurchaseObserver.isPermanent(status: 401, code: "invalid_signature"))
        XCTAssertFalse(PurchaseObserver.isPermanent(status: 401, code: "not_authenticated"))
        XCTAssertFalse(PurchaseObserver.isPermanent(status: 429, code: "rate_limited"))
        XCTAssertFalse(PurchaseObserver.isPermanent(status: 500, code: "server_error"))

        storage.reportedPurchases = (0..<PurchaseObserver.maxReportedKeys).map { "eu_1:old\($0)" }
        configure(FakeTransactions([tx("6001", "cap")]))
        _ = await eventually { self.storage.reportedPurchases.contains("eu_1:6001") }
        XCTAssertEqual(storage.reportedPurchases.count, PurchaseObserver.maxReportedKeys)
        XCTAssertEqual(storage.reportedPurchases.last, "eu_1:6001")
        XCTAssertFalse(storage.reportedPurchases.contains("eu_1:old0"), "the oldest key is dropped")
    }

    // P1-01: automatic syncs say so; a restore is explicit and re-sends purchases already reported.
    func testAutomaticSyncIsNotExplicitButRestoreIs() async throws {
        let source = FakeTransactions([tx("8001", "restore")])
        configure(source)
        let sent = await eventually { self.posts("restore").count == 1 }
        XCTAssertTrue(sent)
        XCTAssertEqual(posts("restore")[0].body?["explicit"] as? Bool, false)
        let e = expectation(description: "restore")
        Snag.syncPurchases(restore: true) { r in
            if case .failure(let err) = r { XCTFail("\(err)") }
            e.fulfill()
        }
        await fulfillment(of: [e], timeout: 3)
        XCTAssertEqual(posts("restore").count, 2, "a restore re-sends what was already reported")
        XCTAssertEqual(posts("restore")[1].body?["explicit"] as? Bool, true)
    }

    func testExplicitReportFailureIsSurfaced() async throws {
        configure(FakeTransactions())
        let ready = await eventually { Snag.currentUser != nil }
        XCTAssertTrue(ready)
        purchaseStatus.set(["fail.jws.9001": 503])
        let ok = await Snag.current!.purchases.reportExplicitly([tx("9001", "fail")])
        XCTAssertFalse(ok)
        XCTAssertEqual(posts("fail").first?.body?["explicit"] as? Bool, true)
        purchaseStatus.set([:])
        let retried = await Snag.current!.purchases.reportExplicitly([tx("9001", "fail")])
        XCTAssertTrue(retried)
    }


    // A transaction StoreKit couldn't verify is still uploaded (the server checks the JWS), but its price and
    // product type are not read on the device, so it can't move the conversion value.
    func testOnlyVerifiedTransactionsGiveDetails() {
        XCTAssertEqual(StoreKitTransactionSource.verified(VerificationResult<Int>.verified(7)), 7)
        XCTAssertNil(StoreKitTransactionSource.verified(VerificationResult<Int>.unverified(7, .invalidSignature)))
    }
}
