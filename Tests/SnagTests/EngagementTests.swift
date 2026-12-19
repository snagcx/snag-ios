import XCTest
@testable import Snag

@MainActor
final class FakePresenter: InAppPresenting {
    var shown: [SnagInAppMessage] = []
    var prefetched: [String] = []
    var finish: (@MainActor (InAppOutcome) -> Void)?
    func present(_ message: SnagInAppMessage, finish: @escaping @MainActor (InAppOutcome) -> Void) {
        shown.append(message)
        self.finish = finish
    }
    func dismissCurrent() {}
    func prefetch(_ message: SnagInAppMessage) { prefetched.append(message.id) }
}

func inappJSON(id: String, format: String = "modal", content: [String: Any] = [:]) -> [String: Any] {
    ["id": id, "format": format, "source": "workflow", "delivery_id": "dlv_\(id)", "status": "pending",
     "expires_at": "2099-01-01T00:00:00Z", "created_at": "2026-11-23T10:00:00Z",
     "content": content.isEmpty ? ["title": "Keep your streak", "body": "Ten minutes, then sleep.",
                                   "buttons": [["label": "Start session", "action": "Deep link", "link": "stillwater://session"],
                                               ["label": "Not now", "action": "Dismiss", "link": ""]]] : content]
}

@MainActor
final class EngagementTests: XCTestCase {
    var presenter: FakePresenter!

    override func setUp() async throws {
        presenter = FakePresenter()
        let p = presenter!
        InAppPresenterInstaller.factory = { _ in p }
        StubProtocol.reset { r in
            switch (r.method, r.path) {
            case (_, "sdk/session"): return (200, sessionJSON())
            case ("GET", "sdk/inapp"): return (200, ["data": [inappJSON(id: "iam_1"), inappJSON(id: "iam_2", format: "banner")]])
            case ("POST", _) where r.path.hasPrefix("sdk/inapp/"): return (204, nil)
            case ("POST", "sdk/events"): return (202, ["accepted": 1])
            case ("GET", "sdk/cancel-flow"):
                return (200, ["enabled": true, "title": "Before you go", "subtitle": "Why?",
                              "reasons": [["key": "too_expensive", "label": "It's too expensive"], ["key": "other", "label": "Something else"]]])
            case ("POST", "sdk/cancel-flow/responses"):
                return (200, ["response_id": 7, "response": ["kind": "offer", "offer": [
                    "offer_id": "off_1", "key": "annual_save50", "title": "Stay for half price", "body": "Keep your streak.",
                    "cta": "Redeem offer", "price": "$34.99/yr", "was": "$69.99", "product_id": "stillwater.premium.annual",
                    "ios_offer_id": "sw_annual_save50", "offer_type": "promotional"]]])
            case ("POST", "sdk/cancel-flow/responses/7/outcome"): return (204, nil)
            case ("GET", "sdk/offers/annual_save50"):
                return (200, ["offer_id": "off_1", "key": "annual_save50", "title": "Stay", "product_id": "stillwater.premium.annual",
                              "ios_offer_id": "sw_annual_save50", "price": "$34.99/yr", "was": "$69.99"])
            case ("POST", "sdk/offers/off_1/signature"):
                return (200, ["key_id": "KEY123", "nonce": "8C3F5D7A-1B2C-4D5E-8F90-123456789ABC", "timestamp": 1795480000000,
                              "signature": "c2lnbmF0dXJl", "offer_id": "sw_annual_save50", "product_id": "stillwater.premium.annual"])
            case ("POST", "sdk/offers/off_1/redeemed"): return (204, nil)
            case ("GET", "sdk/help"):
                return (200, ["collections": [["id": "col_1", "name": "Billing", "icon": NSNull(), "position": 0, "article_count": 2, "created_at": "2026-11-01T00:00:00Z"]],
                              "popular": [["id": "art_1", "collection_id": "col_1", "title": "Cancel your plan", "excerpt": "Open Settings…", "updated_at": "2026-11-01T00:00:00Z"]]])
            default: return (404, nil)
            }
        }
        Snag.configure(appKey: "pk_test_engage", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600, flushAt: 1),
                       storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .none)
    }

    override func tearDown() async throws {
        Platform.openURLHook = nil
        Platform.openMessengerHook = nil
    }

    func testParsesFormatsButtonsAndOffer() throws {
        let m = try XCTUnwrap(SnagInAppMessage(JSONValue(any: inappJSON(id: "a")).objectValue!))
        XCTAssertEqual(m.format, .modal)
        XCTAssertEqual(m.buttons.count, 2)
        XCTAssertEqual(m.buttons[0].action, .deepLink(URL(string: "stillwater://session")))
        XCTAssertEqual(m.buttons[1].action, .dismiss)
        let offer = try XCTUnwrap(SnagInAppMessage(JSONValue(any: inappJSON(id: "b", format: "offer", content: [
            "offer_id": "off_1", "title": "Half price", "price": "$34.99", "was": "$69.99", "product_id": "p", "ios_offer_id": "o"])).objectValue!))
        XCTAssertEqual(offer.offer?.price, "$34.99")
        XCTAssertEqual(offer.offer?.iosOfferId, "o")
        let legacy = try XCTUnwrap(SnagInAppMessage(JSONValue(any: inappJSON(id: "c", content: ["title": "T", "button": "Go", "buttons": [["label": "See plans", "action": "Open paywall", "paywall": "annual_v3"]]])).objectValue!))
        XCTAssertEqual(legacy.buttons.first?.action, .paywall("annual_v3"))
        let survey = try XCTUnwrap(SnagInAppMessage(JSONValue(any: inappJSON(id: "d", format: "survey", content: ["question": "How likely…?", "question_type": "nps"])).objectValue!))
        XCTAssertEqual(survey.survey?.kind, .nps)
    }

    func testQueueShowsOneAtATimeAndReportsEvents() async throws {
        let ok = await eventually { self.presenter.shown.count == 1 }
        XCTAssertTrue(ok, "the first pending message is shown after the session opens")
        XCTAssertEqual(presenter.shown.first?.id, "iam_1")
        let shown = await eventually { StubProtocol.requests("sdk/inapp/iam_1/events").contains { $0.body?["type"] as? String == "shown" } }
        XCTAssertTrue(shown)

        var opened: URL?
        Platform.openURLHook = { opened = $0 }
        presenter.finish?(.clicked(buttonIndex: 0))
        XCTAssertEqual(opened, URL(string: "stillwater://session"))
        let clicked = await eventually {
            StubProtocol.requests("sdk/inapp/iam_1/events").contains { $0.body?["type"] as? String == "clicked" && $0.body?["button_index"] as? Int == 0 }
        }
        XCTAssertTrue(clicked)
        let second = await eventually { self.presenter.shown.count == 2 }
        XCTAssertTrue(second, "the next message follows after the first closes")
        XCTAssertEqual(presenter.shown.last?.format, .banner)

        // Realtime duplicates of an already-queued message are ignored.
        Snag.current!.inApp.receive([SnagInAppMessage(JSONValue(any: inappJSON(id: "iam_1")).objectValue!)!])
        presenter.finish?(.dismissed)
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(presenter.shown.count, 2)
    }

    func testImageFormatParsingAndRules() throws {
        let btn = { (l: String, a: String) -> [String: Any] in ["label": l, "action": a, "link": a == "Deep link" ? "myapp://sale" : ""] }
        let m = try XCTUnwrap(SnagInAppMessage(JSONValue(any: inappJSON(id: "img", format: "image", content: [
            "title": "Cyber Monday", "image_url": "https://cdn.example.com/sale.png", "image_width": 1080, "image_height": 1600,
            "buttons": [btn("Close", "Dismiss"), btn("Shop now", "Deep link")]])).objectValue!))
        XCTAssertEqual(m.format, .image)
        XCTAssertEqual(m.imageSize, CGSize(width: 1080, height: 1600))
        XCTAssertEqual(m.imageTapButtonIndex, 1, "tapping the picture runs the first non-dismiss button")
        XCTAssertEqual(m.imagePrimaryButtonIndex, 1)
        XCTAssertFalse(m.imageShowsCloseButton, "a Close button already exists")

        let bare = try XCTUnwrap(SnagInAppMessage(JSONValue(any: inappJSON(id: "img2", format: "image", content: [
            "title": "Sale", "image_url": "https://cdn.example.com/s.png", "image_width": 0,
            "buttons": [btn("Shop", "Deep link"), btn("Later", "Open chat")]])).objectValue!))
        XCTAssertNil(bare.imageSize, "missing or zero sizes are ignored")
        XCTAssertEqual(bare.imageTapButtonIndex, 0)
        XCTAssertEqual(bare.imagePrimaryButtonIndex, 1)
        XCTAssertTrue(bare.imageShowsCloseButton, "no Dismiss button, so the X is shown")

        let onlyClose = try XCTUnwrap(SnagInAppMessage(JSONValue(any: inappJSON(id: "img3", format: "image", content: [
            "title": "Sale", "image_url": "https://cdn.example.com/s.png", "buttons": [btn("Close", "Dismiss")]])).objectValue!))
        XCTAssertNil(onlyClose.imageTapButtonIndex, "nothing to run: tapping the picture does nothing")
    }

    func testMessagesArePrefetchedOnArrival() async throws {
        let ok = await eventually { self.presenter.shown.count == 1 }
        XCTAssertTrue(ok)
        XCTAssertEqual(presenter.prefetched, ["iam_1", "iam_2"], "every message is prefetched when it is queued, not when shown")
    }

    #if canImport(UIKit)
    func testImageLoaderSharesDownloadsAndCapsTheWait() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let loader = ImageLoader()
        loader.session = URLSession(configuration: config)
        // A 1×1 PNG.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        StubProtocol.raw.set { r in
            switch r.url?.path { case "/img.png": return (200, png); case "/hung.png": return (-1, Data()); default: return nil }
        }
        let url = URL(string: "https://cdn.example.com/img.png")!
        async let a = loader.load(url)
        async let b = loader.load(url)
        let (ia, ib) = await (a, b)
        XCTAssertNotNil(ia); XCTAssertNotNil(ib)
        XCTAssertNotNil(loader.cached(url))

        let slow = URL(string: "https://cdn.example.com/hung.png")!
        let start = Date()
        await loader.waitFor(slow, timeout: 0.3)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertNil(loader.cached(slow))
    }
    #endif

    func testPausedAndFilteredMessagesWait() async throws {
        _ = await eventually { self.presenter.shown.count == 1 }
        presenter.finish?(.dismissed)
        Snag.inAppMessagesPaused = true
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(presenter.shown.count, 1, "paused: the banner waits")
        Snag.inAppMessagesPaused = false
        let resumed = await eventually { self.presenter.shown.count == 2 }
        XCTAssertTrue(resumed)
    }

    func testPaywallAndChatActions() async throws {
        _ = await eventually { self.presenter.shown.count == 1 }
        var placement: String?? = .none
        Snag.onPaywallRequested = { p in placement = .some(p) }
        Snag.current!.inApp.perform(.paywall("annual_v3"), message: nil)
        XCTAssertEqual(placement, .some("annual_v3"))
        var chat = false
        Platform.openMessengerHook = { chat = true }
        Snag.current!.inApp.perform(.openChat, message: nil)
        XCTAssertTrue(chat)
        var handled: URL?
        Snag.onDeepLink = { url in handled = url; return true }
        var opened = false
        Platform.openURLHook = { _ in opened = true }
        Snag.current!.inApp.perform(.deepLink(URL(string: "stillwater://x")), message: nil)
        XCTAssertEqual(handled, URL(string: "stillwater://x"))
        XCTAssertFalse(opened, "the app handled the link")
    }

    func testSurveyAnswerIsReportedAndTracked() async throws {
        Snag.current!.inApp.receive([SnagInAppMessage(JSONValue(any: inappJSON(id: "iam_s", format: "survey", content: ["question": "Recommend us?", "question_type": "nps"])).objectValue!)!])
        // Order depends on whether the launch fetch or this push lands first: dismiss others until the survey shows.
        for _ in 0..<4 {
            _ = await eventually { Snag.current!.inApp.current != nil }
            if Snag.current!.inApp.current?.id == "iam_s" { break }
            presenter.finish?(.dismissed)
            _ = await eventually { Snag.current!.inApp.current?.id != nil && self.presenter.shown.count > 0 }
            try await Task.sleep(nanoseconds: 700_000_000)
        }
        XCTAssertEqual(Snag.current!.inApp.current?.id, "iam_s")
        presenter.finish?(.answered(index: 9, value: "9", comment: "Love the sleep stories"))
        let tracked = await eventually {
            StubProtocol.requests("sdk/events").contains { r in
                ((r.body?["events"] as? [[String: Any]]) ?? []).contains { e in
                    e["name"] as? String == "survey_answered" && (e["properties"] as? [String: Any])?["score"] as? Int == 9
                }
            }
        }
        XCTAssertTrue(tracked)
        let clicked = StubProtocol.requests("sdk/inapp/iam_s/events").contains { $0.body?["button_index"] as? Int == 9 }
        XCTAssertTrue(clicked)
    }

    func testCancelFlowOfferAndSignedRedemptionViaHandler() async throws {
        let api = Snag.current!.engagement
        let flow = try await api.cancelFlow()
        XCTAssertEqual(flow.reasons.map(\.key), ["too_expensive", "other"])
        let (rid, response) = try await api.submitCancelReason("too_expensive", comment: "")
        XCTAssertEqual(rid, 7)
        guard case .offer(let offer) = response else { return XCTFail("expected an offer") }
        XCTAssertEqual(offer.iosOfferId, "sw_annual_save50")

        let received = Locked<SnagOfferPurchase?>(nil)
        Snag.purchaseHandler = { p in received.set(p); return true }
        defer { Snag.purchaseHandler = nil }
        let bought = try await Snag.current!.redeem(offer, appAccountToken: nil)
        XCTAssertTrue(bought)
        let sig = try XCTUnwrap(received.get()?.signature)
        XCTAssertEqual(sig.keyId, "KEY123")
        XCTAssertEqual(sig.offerId, "sw_annual_save50")
        XCTAssertEqual(sig.nonce, UUID(uuidString: "8C3F5D7A-1B2C-4D5E-8F90-123456789ABC"))
        XCTAssertFalse(StubProtocol.requests("sdk/offers/off_1/redeemed").isEmpty)
    }

    func testHelpHomeAndMarkdownBlocks() async throws {
        let home = try await Snag.current!.engagement.helpHome()
        XCTAssertEqual(home.collections.first?.articleCount, 2)
        XCTAssertEqual(home.popular.first?.title, "Cancel your plan")
    }
}

extension JSONValue {
    var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
}
