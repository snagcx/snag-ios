import XCTest
@testable import Snag

func referralInfoJSON(enabled: Bool = true, rewards: [[String: Any]] = []) -> [String: Any] {
    ["enabled": enabled, "code": enabled ? "K7XQ2MPA" : NSNull(), "url": enabled ? "https://snag.cx/r/K7XQ2MPA" : NSNull(),
     "share_text": enabled ? "I use Stillwater. Get it with my invite and we both get a reward: https://snag.cx/r/K7XQ2MPA" : "",
     "invitee_reward": ["kind": "offer_code", "label": "1 month free"],
     "referrer_reward": ["kind": "custom", "label": "100 coins"],
     "invited": 3, "qualified": 1, "referred_by": NSNull(), "rewards": rewards,
     "some_future_field": ["nested": true]]
}

func rewardJSON(id: String, kind: String, status: String = "ready", payload: [String: Any]) -> [String: Any] {
    ["id": id, "role": "referrer", "kind": kind, "label": "1 month free", "status": status, "platform": "ios",
     "payload": payload, "created_at": "2026-12-16T10:20:30.123456Z", "delivered_at": NSNull(), "redeemed_at": NSNull(),
     "unknown_extra": 1]
}

@MainActor
final class ReferralTests: XCTestCase {
    /// What the stub answers to `…/claim`.
    static let claimAnswer = Locked<[String: Any]>(["claimed": true, "status": "ready"])

    override func setUp() async throws {
        ReferralTests.claimAnswer.set(["claimed": true, "status": "ready"])
        StubProtocol.reset { r in
            switch (r.method, r.path) {
            case (_, "sdk/session"): return (200, sessionJSON())
            case ("GET", "sdk/inapp"): return (200, ["data": []])
            case ("POST", "sdk/events"): return (202, ["accepted": 1])
            case ("GET", "sdk/referrals"): return (200, referralInfoJSON())
            case ("POST", "sdk/referrals/claim"):
                let code = r.body?["code"] as? String ?? ""
                if code == "SELFCODE" { return (200, ["status": "rejected", "reject_reason": "self", "reward": NSNull()]) }
                return (200, ["status": "claimed", "reject_reason": "",
                              "reward": rewardJSON(id: "rwd_inv", kind: "offer_code",
                                                   payload: ["code": "FREEMONTH1", "redeem_url": "https://apps.apple.com/redeem?ctx=offercodes&id=123&code=FREEMONTH1"])])
            case ("POST", _) where r.path.hasPrefix("sdk/referrals/rewards/") && r.path.hasSuffix("/claim"):
                return (200, ReferralTests.claimAnswer.get())
            case ("POST", _) where r.path.hasPrefix("sdk/referrals/rewards/"): return (204, nil)
            case ("GET", "sdk/offers/ofr_1"):
                return (200, ["offer_id": "ofr_1", "key": "friend_month", "title": "A month on us", "product_id": "stillwater.premium.monthly",
                              "ios_offer_id": "", "price": "$0", "was": "$9.99"])
            case ("POST", "sdk/offers/ofr_1/redeemed"): return (204, nil)
            default: return (404, nil)
            }
        }
        Snag.configure(appKey: "pk_test_referrals", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600, flushAt: 100),
                       storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .none)
    }

    override func tearDown() async throws {
        Platform.openURLHook = nil
        Snag.referrals.onCustomReward = nil
        Snag.referrals.onCustomRewardAsync = nil
        Snag.purchaseHandler = nil
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: Any) throws -> T {
        try APIClient.decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }

    // MARK: Decoding

    func testDecodesInfoAndIgnoresUnknownFields() throws {
        let info = try decode(SnagReferralInfo.self, referralInfoJSON(rewards: [
            rewardJSON(id: "rwd_1", kind: "offer_code", payload: ["code": "ABC123", "redeem_url": "https://apps.apple.com/redeem?ctx=offercodes&id=1&code=ABC123"]),
            rewardJSON(id: "rwd_2", kind: "offer", status: "delivered", payload: ["offer_id": "ofr_1", "key": "friend_month", "title": "A month on us"]),
            rewardJSON(id: "rwd_3", kind: "custom", status: "waiting_for_code", payload: ["value": "coins:100"]),
            rewardJSON(id: "rwd_4", kind: "streak_freeze", status: "brand_new_status", payload: [:]),
            ["no_id": true], // malformed rows are skipped, not fatal
        ]))
        XCTAssertTrue(info.enabled)
        XCTAssertEqual(info.code, "K7XQ2MPA")
        XCTAssertEqual(info.url, URL(string: "https://snag.cx/r/K7XQ2MPA"))
        XCTAssertTrue(info.shareText.hasSuffix("https://snag.cx/r/K7XQ2MPA"))
        XCTAssertEqual(info.inviteeReward, SnagReferralRewardSummary(kind: "offer_code", label: "1 month free"))
        XCTAssertEqual(info.referrerReward.kind, "custom")
        XCTAssertEqual(info.invited, 3)
        XCTAssertEqual(info.qualified, 1)
        XCTAssertNil(info.referredBy)
        XCTAssertEqual(info.rewards.map(\.id), ["rwd_1", "rwd_2", "rwd_3", "rwd_4"])

        let code = info.rewards[0]
        XCTAssertEqual(code.code, "ABC123")
        XCTAssertEqual(code.redeemURL?.host, "apps.apple.com")
        XCTAssertNil(code.offerId)
        XCTAssertEqual(code.role, "referrer")
        XCTAssertEqual(code.createdAt.timeIntervalSince1970, ISO8601.parse("2026-12-16T10:20:30.123Z")!.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertTrue(code.isRedeemable)
        XCTAssertEqual(info.rewards[1].offerId, "ofr_1")
        XCTAssertTrue(info.rewards[1].isRedeemable)
        XCTAssertEqual(info.rewards[2].value, "coins:100")
        XCTAssertFalse(info.rewards[2].isRedeemable)
        XCTAssertEqual(info.rewards[3].kind, "streak_freeze", "unknown kinds are kept as raw strings")
        XCTAssertEqual(info.rewards[3].status, "brand_new_status")
    }

    func testDecodesProgramOff() throws {
        let info = try decode(SnagReferralInfo.self, ["enabled": false, "code": NSNull(), "url": NSNull(), "share_text": "",
                                                       "invitee_reward": ["kind": "none", "label": ""], "referrer_reward": ["kind": "none", "label": ""],
                                                       "invited": 0, "qualified": 0, "referred_by": "FRIEND22", "rewards": []])
        XCTAssertFalse(info.enabled)
        XCTAssertNil(info.code)
        XCTAssertNil(info.url)
        XCTAssertNil(info.shareMessage)
        XCTAssertEqual(info.referredBy, "FRIEND22")
        // Even a bare object decodes.
        let empty = try decode(SnagReferralInfo.self, [String: Any]())
        XCTAssertFalse(empty.enabled)
        XCTAssertEqual(empty.inviteeReward.kind, "none")
    }

    func testDecodesClaimResults() throws {
        let rejected = try decode(SnagReferralClaimResult.self, ["status": "rejected", "reject_reason": "not_new", "reward": NSNull()])
        XCTAssertEqual(rejected.status, "rejected")
        XCTAssertEqual(rejected.rejectReason, "not_new")
        XCTAssertNil(rejected.reward)
        let claimed = try decode(SnagReferralClaimResult.self, ["status": "claimed", "reject_reason": "", "extra": 1,
                                                                "reward": rewardJSON(id: "rwd_9", kind: "custom", payload: ["value": "vip"])])
        XCTAssertNil(claimed.rejectReason, "an empty reason means not rejected")
        XCTAssertEqual(claimed.reward?.value, "vip")
    }

    // MARK: Links and codes

    func testCodeNormalization() {
        XCTAssertEqual(SnagReferrals.normalize("  k7xq2mpa \n"), "K7XQ2MPA")
        XCTAssertEqual(SnagReferrals.normalize("k7xq-2mpa"), "K7XQ2MPA")
        XCTAssertEqual(SnagReferrals.normalize("ÄBC 12"), "BC12")
        XCTAssertEqual(SnagReferrals.normalize(String(repeating: "A", count: 30)).count, 16)
        XCTAssertEqual(SnagReferrals.normalize(" - "), "")
    }

    func testLinkParsing() {
        let a = { (s: String) in SnagReferrals.action(for: URL(string: s)!) }
        XCTAssertEqual(a("https://snag.cx/r/k7xq2mpa"), .claim("K7XQ2MPA"))
        XCTAssertEqual(a("https://www.snag.cx/r/K7XQ2MPA/"), .claim("K7XQ2MPA"))
        XCTAssertEqual(a("https://snag.cx/r/K7XQ2MPA?utm_source=x"), .claim("K7XQ2MPA"))
        XCTAssertNil(a("https://snag.cx/r/"))
        XCTAssertNil(a("https://snag.cx/pricing"))
        XCTAssertNil(a("https://example.com/r/K7XQ2MPA"), "other sites' /r/ paths aren't ours")
        XCTAssertEqual(a("myapp://referral?snag_ref=k7xq2mpa"), .claim("K7XQ2MPA"))
        XCTAssertEqual(a("https://myapp.example/welcome?a=1&snag_ref=K7XQ2MPA"), .claim("K7XQ2MPA"))
        XCTAssertNil(a("myapp://referral?snag_ref="))
        XCTAssertEqual(a("snag://referrals"), .presentSheet)
        XCTAssertEqual(a("SNAG://referrals/"), .presentSheet)
        XCTAssertEqual(a("snag://referrals?code=k7xq2mpa"), .claim("K7XQ2MPA"))
        XCTAssertEqual(a("snag://referrals?code="), .presentSheet)
        XCTAssertNil(a("snag://messenger"))
        XCTAssertNil(a("myapp://referral?code=K7XQ2MPA"), "only snag_ref marks a code in the app's own links")
        XCTAssertNil(a("myapp://home"))
    }

    func testHandleClaimsInTheBackground() async throws {
        XCTAssertFalse(Snag.referrals.handle(url: URL(string: "myapp://home")!))
        XCTAssertTrue(Snag.referrals.handle(url: URL(string: "https://snag.cx/r/k7xq2mpa")!))
        let sent = await eventually { !StubProtocol.requests("sdk/referrals/claim").isEmpty }
        XCTAssertTrue(sent)
        let body = try XCTUnwrap(StubProtocol.requests("sdk/referrals/claim").first?.body)
        XCTAssertEqual(body["code"] as? String, "K7XQ2MPA")
        XCTAssertEqual(body["source"] as? String, "link")
    }

    // MARK: API

    func testInfoAndClaimRequests() async throws {
        let info = try await Snag.referrals.info()
        XCTAssertEqual(info.code, "K7XQ2MPA")
        XCTAssertEqual(StubProtocol.requests("sdk/referrals").first?.method, "GET")

        let r = try await Snag.referrals.claim(code: "  friend-22 ")
        XCTAssertEqual(r.status, "claimed")
        XCTAssertEqual(r.reward?.code, "FREEMONTH1")
        let body = try XCTUnwrap(StubProtocol.requests("sdk/referrals/claim").last?.body)
        XCTAssertEqual(body as NSDictionary, ["code": "FRIEND22", "source": "manual"] as NSDictionary)

        let rejected = try await Snag.referrals.claim(code: "selfcode", source: .link)
        XCTAssertEqual(rejected.rejectReason, "self")
        XCTAssertEqual(SnagReferrals.message(forRejectReason: rejected.rejectReason), "You can’t use your own code.")

        do {
            _ = try await Snag.referrals.claim(code: " -- ")
            XCTFail("an empty code is rejected without a request")
        } catch SnagError.api(_, let code, _) {
            XCTAssertEqual(code, "invalid_code")
        }
        XCTAssertEqual(StubProtocol.requests("sdk/referrals/claim").count, 2)
    }

    func testRedeemOfferCodeOpensStoreAndReports() async throws {
        let reward = try decode(SnagReferralReward.self, rewardJSON(id: "rwd_1", kind: "offer_code",
            payload: ["code": "ABC123", "redeem_url": "https://apps.apple.com/redeem?ctx=offercodes&id=1&code=ABC123"]))
        var opened: URL?
        Platform.openURLHook = { opened = $0 }
        let ok = try await Snag.referrals.perform(reward)
        XCTAssertTrue(ok)
        XCTAssertEqual(opened, reward.redeemURL)
        let reported = await eventually { !StubProtocol.requests("sdk/referrals/rewards/rwd_1/redeemed").isEmpty }
        XCTAssertTrue(reported)
    }

    func testCustomRewardIsClaimedOnTheServerBeforeItIsGranted() async throws {
        let custom = try decode(SnagReferralReward.self, rewardJSON(id: "rwd_k", kind: "custom", payload: ["value": "coins:100"]))
        let grants = Locked(0)
        Snag.referrals.onCustomReward = { _ in grants.set(grants.get() + 1); return true }

        // Someone else holds it (a second tap or another device), or it was already redeemed: nothing is granted.
        ReferralTests.claimAnswer.set(["claimed": false, "status": "ready"])
        let busy = try await Snag.referrals.perform(custom)
        XCTAssertFalse(busy)
        ReferralTests.claimAnswer.set(["claimed": false, "status": "redeemed"])
        let done = try await Snag.referrals.perform(custom)
        XCTAssertFalse(done)
        XCTAssertEqual(grants.get(), 0)
        XCTAssertEqual(StubProtocol.requests("sdk/referrals/rewards/rwd_k/redeemed").count, 0)

        // Ours: claimed first, then granted, then reported.
        ReferralTests.claimAnswer.set(["claimed": true, "status": "ready"])
        let ok = try await Snag.referrals.perform(custom)
        XCTAssertTrue(ok)
        XCTAssertEqual(grants.get(), 1)
        XCTAssertEqual(StubProtocol.requests("sdk/referrals/rewards/rwd_k/claim").count, 3)
        let reported = await eventually { StubProtocol.requests("sdk/referrals/rewards/rwd_k/redeemed").count == 1 }
        XCTAssertTrue(reported)

        // The app said no: the claim is given back so the user can try again.
        Snag.referrals.onCustomReward = { _ in false }
        let declined = try await Snag.referrals.perform(custom)
        XCTAssertFalse(declined)
        let released = await eventually { StubProtocol.requests("sdk/referrals/rewards/rwd_k/release").count == 1 }
        XCTAssertTrue(released)

        // An async handler is used when set.
        Snag.referrals.onCustomRewardAsync = { r in
            try? await Task.sleep(nanoseconds: 20_000_000)
            return r.value == "coins:100"
        }
        let waited = try await Snag.referrals.perform(custom)
        XCTAssertTrue(waited)
    }

    func testRedeemCustomAndWaiting() async throws {
        let custom = try decode(SnagReferralReward.self, rewardJSON(id: "rwd_c", kind: "custom", payload: ["value": "coins:100"]))
        // No handler: nothing is reported.
        let none = try await Snag.referrals.perform(custom)
        XCTAssertFalse(none)
        var granted: String?
        Snag.referrals.onCustomReward = { r in granted = r.value; return true }
        let ok = try await Snag.referrals.perform(custom)
        XCTAssertTrue(ok)
        XCTAssertEqual(granted, "coins:100")
        let reported = await eventually { StubProtocol.requests("sdk/referrals/rewards/rwd_c/redeemed").count == 1 }
        XCTAssertTrue(reported)

        let waiting = try decode(SnagReferralReward.self, rewardJSON(id: "rwd_w", kind: "offer_code", status: "waiting_for_code", payload: [:]))
        let skipped = try await Snag.referrals.perform(waiting)
        XCTAssertFalse(skipped)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(StubProtocol.requests("sdk/referrals/rewards/rwd_w/redeemed").isEmpty)
    }

    func testRedeemOfferUsesOfferFlow() async throws {
        let reward = try decode(SnagReferralReward.self, rewardJSON(id: "rwd_o", kind: "offer", payload: ["offer_id": "ofr_1", "key": "friend_month"]))
        let bought = Locked<String?>(nil)
        Snag.purchaseHandler = { p in bought.set(p.offer.productId); return true }
        let ok = try await Snag.referrals.perform(reward)
        XCTAssertTrue(ok)
        XCTAssertEqual(bought.get(), "stillwater.premium.monthly")
        XCTAssertFalse(StubProtocol.requests("sdk/offers/ofr_1/redeemed").isEmpty)
        let reported = await eventually { !StubProtocol.requests("sdk/referrals/rewards/rwd_o/redeemed").isEmpty }
        XCTAssertTrue(reported)
    }

    func testMarkShownReportsReadyRewardsOnly() async throws {
        let ready = try decode(SnagReferralReward.self, rewardJSON(id: "rwd_r", kind: "custom", payload: [:]))
        let shown = try decode(SnagReferralReward.self, rewardJSON(id: "rwd_d", kind: "custom", status: "delivered", payload: [:]))
        Snag.referrals.markShown(ready)
        Snag.referrals.markShown(shown)
        let reported = await eventually { !StubProtocol.requests("sdk/referrals/rewards/rwd_r/delivered").isEmpty }
        XCTAssertTrue(reported)
        XCTAssertTrue(StubProtocol.requests("sdk/referrals/rewards/rwd_d/delivered").isEmpty)
    }

    func testInAppButtonRoutesReferralLinksBeforeOnDeepLink() async throws {
        var deepLinked: [URL] = []
        Snag.onDeepLink = { deepLinked.append($0); return true }
        defer { Snag.onDeepLink = nil }
        let inApp = Snag.current!.inApp
        inApp.perform(.deepLink(URL(string: "snag://referrals?code=friend22")), message: nil)
        let claimed = await eventually { StubProtocol.requests("sdk/referrals/claim").contains { $0.body?["code"] as? String == "FRIEND22" } }
        XCTAssertTrue(claimed)
        XCTAssertTrue(deepLinked.isEmpty, "snag://referrals links never reach onDeepLink")
        inApp.perform(.deepLink(URL(string: "stillwater://session")), message: nil)
        XCTAssertEqual(deepLinked, [URL(string: "stillwater://session")!])
    }
}
