import SwiftUI
import UIKit
import XCTest
@testable import Snag

/// A banner sits in its own window over the app. Touches on the banner must go to it, and touches anywhere else
/// must fall through to the app. UIKit decides which window gets a touch by calling `hitTest` on each, top down.
@MainActor
final class BannerTouchTests: XCTestCase {
    private func message(_ format: String) throws -> SnagInAppMessage {
        try XCTUnwrap(SnagInAppMessage([
            "id": .string("msg_\(format)"), "format": .string(format),
            "content": .object(["title": .string("Your streak is waiting"), "body": .string("Two minutes keeps it alive."),
                                "buttons": .array([.object(["label": .string("Open"), "action": .string("dismiss")])])]),
        ]))
    }

    private func present(_ format: String) async throws -> (OverlayInAppPresenter, PassthroughWindow) {
        Snag.configure(appKey: "pk_test_bannertouch", options: SnagOptions(apiURL: URL(string: "http://127.0.0.1:9")!, logLevel: .none))
        let core = try XCTUnwrap(Snag.requireCore())
        let presenter = OverlayInAppPresenter(core: core)
        presenter.present(try message(format)) { _ in }
        try await Task.sleep(nanoseconds: 1_200_000_000) // slide-in animation and layout
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return (presenter, try XCTUnwrap(windows.compactMap { $0 as? PassthroughWindow }.first))
    }

    func testTouchesOnTheBannerReachItAndTheRestFallThrough() async throws {
        let (presenter, window) = try await present("banner")
        defer { presenter.dismissCurrent() }
        // The banner tells the window where its card is: at the top of the safe area, not where the slide-in starts.
        XCTAssertFalse(window.bannerFrame.isNull, "the banner must report its frame")
        XCTAssertEqual(window.bannerFrame.minY, 0, accuracy: 1)
        XCTAssertLessThan(window.bannerFrame.height, 200)
        let onBanner = CGPoint(x: window.bounds.midX, y: window.safeAreaInsets.top + 30)
        XCTAssertNotNil(window.hitTest(onBanner, with: nil), "a tap on the banner must reach the banner")
        for y in [window.bounds.height * 0.5, window.bounds.height * 0.9] {
            XCTAssertNil(window.hitTest(CGPoint(x: window.bounds.midX, y: y), with: nil), "a tap below the banner must reach the app")
        }
        // The strip beside the banner's rounded card (its 10-point side margin) belongs to the app too.
        XCTAssertNil(window.hitTest(CGPoint(x: 2, y: window.safeAreaInsets.top + 30), with: nil))
    }

    func testAModalTakesEveryTouch() async throws {
        let (presenter, window) = try await present("modal")
        defer { presenter.dismissCurrent() }
        XCTAssertNotNil(window.hitTest(CGPoint(x: window.bounds.midX, y: window.bounds.height * 0.9), with: nil))
        XCTAssertNotNil(window.hitTest(CGPoint(x: window.bounds.midX, y: window.bounds.midY), with: nil))
    }
}
