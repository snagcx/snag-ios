import XCTest
@testable import Snag

/// Live realtime round trip: the SDK starts a conversation, an agent replies through the dashboard API, and the
/// reply must arrive over the WebSocket. Needs SNAG_LIVE_API, SNAG_LIVE_KEY, SNAG_LIVE_APP_ID and
/// SNAG_LIVE_AGENT_TOKEN (a dashboard session token).
@MainActor
final class LiveChatTests: XCTestCase {
    func testRealtimeReplyRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let api = env["SNAG_LIVE_API"].flatMap(URL.init(string:)), let key = env["SNAG_LIVE_KEY"],
              let appId = env["SNAG_LIVE_APP_ID"], let agent = env["SNAG_LIVE_AGENT_TOKEN"] else {
            throw XCTSkip("Set SNAG_LIVE_API, SNAG_LIVE_KEY, SNAG_LIVE_APP_ID and SNAG_LIVE_AGENT_TOKEN")
        }
        Snag.configure(appKey: key, options: SnagOptions(apiURL: api, flushInterval: 3600, logLevel: .debug),
                       storage: MemoryStorage(), urlSession: .shared, queueFile: .none)
        let e = expectation(description: "identify")
        Snag.identify(userId: "usr_ios_chat_\(Int(Date().timeIntervalSince1970))", traits: SnagTraits(name: "Chat Tester")) { _ in e.fulfill() }
        await fulfillment(of: [e], timeout: 10)

        let messenger = MessengerStore(core: Snag.current!)
        let connected = await eventually(timeout: 10) { await Snag.current!.realtime.isConnected }
        XCTAssertTrue(connected, "WebSocket didn't connect")

        let store = messenger.conversationStore(for: nil)
        store.setVisible(true)
        store.draft = "Hi! Downloads fail when I'm offline."
        store.send()
        let created = await eventually(timeout: 10) { store.conversationId != nil && store.items.count == 1 }
        XCTAssertTrue(created)
        let convId = try XCTUnwrap(store.conversationId)

        // Agent replies from the dashboard API.
        var req = URLRequest(url: api.appendingPathComponent("v1/apps/\(appId)/conversations/\(convId)/messages"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(agent)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["body": "Sorry about that! Try **Settings → Downloads**."])
        let (_, resp) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 201)

        let arrived = await eventually(timeout: 5) {
            store.items.contains { if case .message(let m) = $0 { return m.author.type == .agent }; return false }
        }
        XCTAssertTrue(arrived, "agent reply didn't arrive over realtime")
        print("LIVE_CONVERSATION_ID=\(convId)")
        await Snag.current!.realtime.stop()
    }
}

/// The socket must stay up while idle (regression for the backend's Redis read-timeout crash).
/// Opt in with SNAG_LIVE_SOAK=1 (takes ~25 s).
@MainActor
final class LiveSoakTests: XCTestCase {
    func testIdleSocketStaysConnected() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["SNAG_LIVE_SOAK"] != nil, let api = env["SNAG_LIVE_API"].flatMap(URL.init(string:)), let key = env["SNAG_LIVE_KEY"] else {
            throw XCTSkip("Set SNAG_LIVE_SOAK=1, SNAG_LIVE_API and SNAG_LIVE_KEY")
        }
        Snag.configure(appKey: key, options: SnagOptions(apiURL: api, flushInterval: 3600),
                       storage: MemoryStorage(), urlSession: .shared, queueFile: .none)
        let drops = Locked(0)
        Snag.current!.bus.subscribe { e in if case .disconnected = e { drops.update { $0 += 1 } } }
        let up = await eventually(timeout: 10) { await Snag.current!.realtime.isConnected }
        XCTAssertTrue(up)
        try await Task.sleep(nanoseconds: 25_000_000_000)
        XCTAssertEqual(drops.get(), 0, "socket dropped while idle")
        let still = await Snag.current!.realtime.isConnected
        XCTAssertTrue(still)
        await Snag.current!.realtime.stop()
    }
}
