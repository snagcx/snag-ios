import XCTest
@testable import Snag

func messageJSON(id: String, conv: String = "conv_1", author: String = "user", body: String = "hi", clientId: String = "",
                 kind: String = "text", payload: [String: Any] = [:], at: String = "2026-11-23T10:00:00.000Z") -> [String: Any] {
    ["id": id, "conversation_id": conv, "author": ["type": author, "id": author == "agent" ? "tm_1" : NSNull(), "name": author == "agent" ? "Ana" : "Me", "avatar_url": ""],
     "kind": kind, "body": body, "payload": payload, "attachments": [], "client_id": clientId,
     "read_by_user_at": NSNull(), "read_by_agent_at": NSNull(), "created_at": at]
}
func convJSON(id: String = "conv_1", unread: Int = 0) -> [String: Any] {
    ["id": id, "subject": "", "status": "open", "last_message_at": "2026-11-23T10:00:00Z", "last_message_preview": "hi",
     "last_message_author": "user", "unread_count": unread, "csat_rating": NSNull(), "created_at": "2026-11-23T09:00:00Z"]
}

@MainActor
final class ChatTests: XCTestCase {
    private var storage: MemoryStorage!
    private let failSends = Locked(false)

    override func setUp() async throws {
        storage = MemoryStorage()
        let failSends = self.failSends
        StubProtocol.reset { r in
            switch (r.method, r.path) {
            case (_, "sdk/session"): return (200, sessionJSON())
            case ("POST", "sdk/conversations"):
                if failSends.get() { return (503, nil) }
                var c = convJSON(id: "conv_new"); c["message"] = messageJSON(id: "msg_1", conv: "conv_new", body: r.body?["body"] as? String ?? "", clientId: r.body?["client_id"] as? String ?? "")
                return (201, c)
            case ("GET", "sdk/conversations"): return (200, ["data": [convJSON(unread: 2)], "next_cursor": NSNull()])
            case ("GET", "sdk/conversations/conv_1"): return (200, convJSON())
            case ("GET", "sdk/conversations/conv_1/messages"):
                return (200, ["data": [messageJSON(id: "msg_a", author: "agent", body: "Hello!")], "has_more": false])
            case ("POST", "sdk/conversations/conv_1/messages"):
                if failSends.get() { return (503, nil) }
                let cid = r.body?["client_id"] as? String ?? UUID().uuidString
                return (201, messageJSON(id: "msg_\(cid.prefix(8))", body: r.body?["body"] as? String ?? "",
                                         clientId: r.body?["client_id"] as? String ?? "", at: "2026-11-23T10:05:00.000Z"))
            case ("POST", "sdk/attachments"):
                return (201, ["id": "att_1", "filename": "photo.jpg", "content_type": "image/jpeg", "size": 3, "width": NSNull(),
                              "height": NSNull(), "url": "https://files.test/att_1", "created_at": "2026-11-23T10:00:00Z"])
            case (_, "sdk/conversations/conv_1/read"), (_, "sdk/conversations/conv_1/csat"): return (204, nil)
            default: return (404, nil)
            }
        }
        Snag.configure(appKey: "pk_test_chat", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none)
    }

    func testNewConversationIsCreatedOnFirstSendAndPendingIsReplaced() async throws {
        let store = ConversationStore(core: Snag.current!, conversationId: nil)
        XCTAssertTrue(store.isNew)
        store.draft = "My downloads fail offline"
        store.send()
        guard case .pending(let p)? = store.items.first else { return XCTFail("expected an optimistic pending item") }
        XCTAssertEqual(p.state, .sending)
        let done = await eventually { store.conversationId == "conv_new" && store.items.count == 1 }
        XCTAssertTrue(done)
        guard case .message(let m)? = store.items.first else { return XCTFail("pending wasn't replaced") }
        XCTAssertEqual(m.body, "My downloads fail offline")
        XCTAssertEqual(m.clientId, p.id)
        XCTAssertEqual(store.draft, "")
    }

    func testFailedSendCanBeRetried() async throws {
        failSends.set(true)
        let store = ConversationStore(core: Snag.current!, conversationId: "conv_1")
        store.draft = "hello"
        store.send()
        let failed = await eventually {
            if case .pending(let p)? = store.items.last, case .failed = p.state { return true }; return false
        }
        XCTAssertTrue(failed)
        guard case .pending(let p)? = store.items.last else { return XCTFail() }
        failSends.set(false)
        store.retry(p.id)
        let sent = await eventually { if case .message? = store.items.last { return true }; return false }
        XCTAssertTrue(sent)
        // The retry reused the same client id, so the server can de-duplicate.
        let ids = StubProtocol.requests("sdk/conversations/conv_1/messages").filter { $0.method == "POST" }.compactMap { $0.body?["client_id"] as? String }
        XCTAssertEqual(Set(ids), [p.id])
    }

    func testRealtimeEchoOfOwnMessageDoesNotDuplicate() async throws {
        let store = ConversationStore(core: Snag.current!, conversationId: "conv_1")
        await store.load()
        store.draft = "dup check"
        store.send()
        guard case .pending(let p)? = store.items.last else { return XCTFail() }
        // The server's realtime echo can arrive before the POST response.
        let echo = try JSONSerialization.data(withJSONObject: ["v": 1, "type": "message.created",
                                                               "data": messageJSON(id: "msg_\(p.id.prefix(8))", body: "dup check", clientId: p.id, at: "2026-11-23T10:05:00.000Z")])
        await Snag.current!.realtime.handle(echo)
        let settled = await eventually { store.items.allSatisfy { if case .pending = $0 { return false }; return true } }
        XCTAssertTrue(settled)
        try await Task.sleep(nanoseconds: 200_000_000)
        let bodies = store.items.compactMap { if case .message(let m) = $0 { return m.body }; return nil }
        XCTAssertEqual(bodies.filter { $0 == "dup check" }.count, 1, "the realtime echo and the POST response are one message")
    }

    func testAgentReplyTypingAndReadReceiptsFromRealtime() async throws {
        let store = ConversationStore(core: Snag.current!, conversationId: "conv_1")
        await store.load()
        store.setVisible(true)
        let rt = Snag.current!.realtime
        func frame(_ type: String, _ data: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["v": 1, "type": type, "data": data])
        }
        await rt.handle(try frame("typing", ["conversation_id": "conv_1", "typing": true, "author": ["type": "agent", "name": "Ana"]]))
        let typing = await eventually { store.agentTyping == "Ana" }
        XCTAssertTrue(typing)
        await rt.handle(try frame("message.created", messageJSON(id: "msg_b", author: "agent", body: "On it!", at: "2026-11-23T10:07:00.000Z")))
        let got = await eventually { store.items.contains { $0.id == "msg_b" } && store.agentTyping == nil }
        XCTAssertTrue(got)
        let readCall = await eventually { !StubProtocol.requests("sdk/conversations/conv_1/read").isEmpty }
        XCTAssertTrue(readCall, "visible thread marks agent replies read")
        await rt.handle(try frame("conversation.read", ["conversation_id": "conv_1", "by": "agent", "at": "2026-11-23T10:08:00Z"]))
        let read = await eventually { store.readByAgentAt != nil }
        XCTAssertTrue(read)
        // Events for other conversations are ignored.
        await rt.handle(try frame("message.created", messageJSON(id: "msg_other", conv: "conv_2", author: "agent")))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(store.items.contains { $0.id == "msg_other" })
    }

    func testAttachmentUploadsAsMultipartThenSendsId() async throws {
        let store = ConversationStore(core: Snag.current!, conversationId: "conv_1")
        store.send(attachment: DraftAttachment(data: Data([1, 2, 3]), filename: "photo.jpg", mimeType: "image/jpeg"))
        let sent = await eventually { StubProtocol.requests("sdk/conversations/conv_1/messages").contains { $0.method == "POST" } }
        XCTAssertTrue(sent)
        let upload = try XCTUnwrap(StubProtocol.requests("sdk/attachments").first)
        XCTAssertTrue(upload.headers["Content-Type"]?.hasPrefix("multipart/form-data; boundary=") ?? false)
        let post = StubProtocol.requests("sdk/conversations/conv_1/messages").first { $0.method == "POST" }!
        XCTAssertEqual(post.body?["attachment_ids"] as? [String], ["att_1"])
    }

    func testMessengerStoreListsConversationsAndUnread() async throws {
        let store = MessengerStore(core: Snag.current!)
        await store.refresh()
        XCTAssertEqual(store.conversations.map(\.id), ["conv_1"])
        XCTAssertEqual(Snag.unreadCount, 2)
        XCTAssertEqual(store.settings.teamName, "Stillwater")
    }

    func testCSATAndSourcesDecoding() async throws {
        let m = try APIClient.decoder.decode(SnagMessage.self, from: JSONSerialization.data(withJSONObject:
            messageJSON(id: "m", author: "ai", body: "Turn on offline mode", payload: ["sources": [["type": "article", "id": "art_1", "title": "Offline downloads"]], "confidence": 0.9])))
        XCTAssertEqual(m.author.type, .ai)
        XCTAssertEqual(m.sources.first?.title, "Offline downloads")
        let store = ConversationStore(core: Snag.current!, conversationId: "conv_1")
        await store.rate(5, comment: "great")
        XCTAssertEqual(StubProtocol.requests("sdk/conversations/conv_1/csat").first?.body?["rating"] as? Int, 5)
    }

    func testSocketURL() {
        XCTAssertEqual(RealtimeClient.socketURL(base: URL(string: "https://api.snag.cx")!, appKey: "pk_1", token: "t")?.absoluteString,
                       "wss://api.snag.cx/v1/realtime?app_key=pk_1&user_token=t")
        XCTAssertEqual(RealtimeClient.socketURL(base: URL(string: "http://127.0.0.1:8010/")!, appKey: "pk_1", token: "t")?.absoluteString,
                       "ws://127.0.0.1:8010/v1/realtime?app_key=pk_1&user_token=t")
    }

    // A realtime event carries the identity of the connection that delivered it. One that reaches a store after a
    // logout or user switch belongs to the previous user and is not applied.
    func testRealtimeEventsOfAPreviousUserAreNotApplied() async throws {
        let core = Snag.current!
        let home = MessengerStore(core: core)
        await home.refresh()
        let thread = ConversationStore(core: core, conversationId: "conv_1")
        await thread.load()
        let rt = core.realtime
        func frame(_ type: String, _ data: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["v": 1, "type": type, "data": data])
        }
        let now = core.api.generation
        await rt.handle(try frame("message.created", messageJSON(id: "msg_old", author: "agent", body: "For the previous user")), generation: now - 1)
        await rt.handle(try frame("conversation.updated", convJSON(id: "conv_old")), generation: now - 1)
        await rt.handle(try frame("message.created", messageJSON(id: "msg_now", author: "agent", body: "For this user")), generation: now)
        await rt.handle(try frame("conversation.updated", convJSON(id: "conv_now")), generation: now)
        let applied = await eventually { thread.items.contains { $0.id == "msg_now" } && home.conversations.contains { $0.id == "conv_now" } }
        XCTAssertTrue(applied)
        XCTAssertFalse(thread.items.contains { $0.id == "msg_old" })
        XCTAssertFalse(home.conversations.contains { $0.id == "conv_old" })
    }

    // Addresses the server supplies are loaded and opened by the UI: web addresses only.
    func testAttachmentAndAvatarAddressesMustBeWebAddresses() throws {
        func attachment(_ url: Any) -> [String: Any] {
            ["id": "att", "filename": "f.png", "content_type": "image/png", "size": 3, "width": NSNull(), "height": NSNull(), "url": url]
        }
        var json = messageJSON(id: "msg_1", author: "agent")
        json["attachments"] = [attachment("https://files.test/a.png"), attachment("tel:+15550100"), attachment("myapp://settings/delete"),
                               attachment("itms-services://?action=download-manifest&url=https://x.test/m.plist"),
                               attachment("file:///etc/hosts"), attachment(""), attachment(NSNull()), attachment("javascript:alert(1)")]
        json["author"] = ["type": "agent", "id": "tm_1", "name": "Ana", "avatar_url": "myapp://avatar"]
        let m = try APIClient.decoder.decode(SnagMessage.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(m.attachments.count, 8)
        XCTAssertEqual(m.attachments.map { $0.url?.absoluteString }, ["https://files.test/a.png", nil, nil, nil, nil, nil, nil, nil])
        XCTAssertNil(m.author.avatarUrl)
        json["author"] = ["type": "agent", "id": "tm_1", "name": "Ana", "avatar_url": "https://files.test/ana.jpg"]
        let ok = try APIClient.decoder.decode(SnagMessage.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(ok.author.avatarUrl, "https://files.test/ana.jpg")
        XCTAssertNil(WebLink.url("https://"))
        XCTAssertNil(WebLink.url("HTTPS:no-host"))
        XCTAssertNotNil(WebLink.url("HTTPS://files.test/a"))
    }

    // Message text is Markdown. A link stays a link only when it opens a web address and doesn't claim to be another site.
    func testMessageLinksAreWebAddressesOnly() {
        func links(_ body: String) -> [String] { WebLink.markdown(body).runs.compactMap { $0.link?.absoluteString } }
        func text(_ body: String) -> String { String(WebLink.markdown(body).characters) }
        XCTAssertEqual(links("See [our guide](https://snag.cx/docs) for **more**."), ["https://snag.cx/docs"])
        XCTAssertEqual(text("See [our guide](https://snag.cx/docs) for **more**."), "See our guide for more.")
        for body in ["[Call us](tel:+15550100)", "[Update](itms-services://?action=download-manifest&url=https://x.test/m.plist)",
                     "[Open settings](myapp://settings/delete-account)", "[Text us](sms:+15550100)", "[x](javascript:alert(1))"] {
            XCTAssertEqual(links(body), [], body)
        }
        XCTAssertEqual(text("[Call us](tel:+15550100)"), "Call us")
        // The text names one site, the link opens another.
        XCTAssertEqual(links("[https://apple.com/account](https://evil.test/login)"), [])
        XCTAssertEqual(links("[www.apple.com](https://evil.test)"), [])
        XCTAssertEqual(links("[https://www.snag.cx/pricing](https://snag.cx/pricing)"), ["https://snag.cx/pricing"])
        // Plain text and line breaks are kept as written.
        XCTAssertEqual(text("Line one\nLine two"), "Line one\nLine two")
        XCTAssertEqual(text("2 * 3 * 4 = 24"), "2 * 3 * 4 = 24")
    }
}

/// Messenger and in-app state across user changes, and one conversation per first send (review items 10, 11).
@MainActor
final class UserChangeUITests: XCTestCase {
    func testTwoQuickFirstMessagesShareOneConversation() async throws {
        let creates = Locked(0)
        StubProtocol.reset { r in
            switch (r.method, r.path) {
            case (_, "sdk/session"): return (200, sessionJSON())
            case ("POST", "sdk/conversations"):
                creates.update { $0 += 1 }
                Thread.sleep(forTimeInterval: 0.1)
                var c = convJSON(id: "conv_new")
                c["message"] = messageJSON(id: "m1", conv: "conv_new", body: r.body?["body"] as? String ?? "",
                                           clientId: r.body?["client_id"] as? String ?? "")
                return (201, c)
            case ("POST", "sdk/conversations/conv_new/messages"):
                return (201, messageJSON(id: "m2", conv: "conv_new", body: r.body?["body"] as? String ?? "",
                                         clientId: r.body?["client_id"] as? String ?? "", at: "2026-11-23T10:05:00.000Z"))
            default: return (204, nil)
            }
        }
        Snag.configure(appKey: "pk_test_chat", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600),
                       storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .none)
        let store = ConversationStore(core: Snag.current!, conversationId: nil)
        store.draft = "first"; store.send()
        store.draft = "second"; store.send()
        let done = await eventually { store.items.count == 2 && store.items.allSatisfy { if case .message = $0 { return true }; return false } }
        XCTAssertTrue(done)
        XCTAssertEqual(creates.get(), 1)
        XCTAssertEqual(store.conversationId, "conv_new")
        XCTAssertEqual(StubProtocol.requests("sdk/conversations/conv_new/messages").first?.body?["body"] as? String, "second")
    }

    func testLogoutClearsMessengerAndInApp() async throws {
        let presenter = FakePresenter()
        InAppPresenterInstaller.factory = { _ in presenter }
        StubProtocol.reset { r in
            switch (r.method, r.path) {
            case (_, "sdk/session"): return (200, sessionJSON())
            case ("GET", "sdk/inapp"): return (200, ["data": [inappJSON(id: "iam_1"), inappJSON(id: "iam_2")]])
            case ("GET", "sdk/conversations"): return (200, ["data": [convJSON(unread: 2)], "next_cursor": NSNull()])
            case ("GET", "sdk/conversations/conv_1"): return (200, convJSON())
            case ("GET", "sdk/conversations/conv_1/messages"):
                return (200, ["data": [messageJSON(id: "msg_a", author: "agent", body: "Your refund is on its way")], "has_more": false])
            default: return (204, nil)
            }
        }
        Snag.configure(appKey: "pk_test_chat", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600),
                       storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .none)
        let core = Snag.current!
        let shown = await eventually { presenter.shown.count == 1 }
        XCTAssertTrue(shown)
        let home = MessengerStore(core: core)
        await home.refresh()
        XCTAssertEqual(home.conversations.count, 1)
        let thread = ConversationStore(core: core, conversationId: "conv_1")
        await thread.load()
        XCTAssertEqual(thread.items.count, 1)

        Snag.logout()
        let cleared = await eventually { home.conversations.isEmpty && thread.items.isEmpty && thread.conversation == nil }
        XCTAssertTrue(cleared)
        XCTAssertNil(core.inApp.current)
        // The old message's late callback reports nothing and doesn't show the old queue.
        presenter.finish?(.clicked(buttonIndex: 0))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(StubProtocol.requests.filter { $0.path.hasPrefix("sdk/inapp/") && $0.body?["type"] as? String == "clicked" }.count, 0)
        // A thread from the old user won't send.
        thread.draft = "still there?"
        thread.send()
        XCTAssertTrue(thread.items.isEmpty)
    }

    func testInAppReportsOneOutcomeAndSkipsExpiredMessages() async throws {
        let presenter = FakePresenter()
        InAppPresenterInstaller.factory = { _ in presenter }
        StubProtocol.reset { r in
            r.path == "sdk/session" ? (200, sessionJSON()) : r.path == "sdk/inapp" ? (200, ["data": []]) : (204, nil)
        }
        Snag.configure(appKey: "pk_test_chat", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600),
                       storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .none)
        let inApp = Snag.current!.inApp
        let ready = await eventually { inApp.presenter != nil }
        XCTAssertTrue(ready)
        var clock = Date()
        inApp.now = { clock }
        var soon = inappJSON(id: "soon"); soon["expires_at"] = ISO8601DateFormatter().string(from: clock.addingTimeInterval(60))
        inApp.receive([SnagInAppMessage(JSONValue(any: inappJSON(id: "first")).objectValue!)!,
                       SnagInAppMessage(JSONValue(any: soon).objectValue!)!])
        XCTAssertEqual(presenter.shown.map(\.id), ["first"])
        // Two outcomes for one message: only the first counts.
        let finish = presenter.finish
        finish?(.clicked(buttonIndex: 1))
        finish?(.dismissed)
        // "soon" expires while "first" is on screen and the dismiss animation runs.
        clock = clock.addingTimeInterval(120)
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(presenter.shown.map(\.id), ["first"])
        let clicked = await eventually { StubProtocol.requests("sdk/inapp/first/events").contains { $0.body?["type"] as? String == "clicked" } }
        XCTAssertTrue(clicked)
        let all = StubProtocol.requests("sdk/inapp/first/events").compactMap { $0.body?["type"] as? String }
        XCTAssertEqual(all.filter { $0 != "shown" }, ["clicked"])
    }


    func testRealtimeInAppMessageOfAPreviousUserIsNotShown() async throws {
        let presenter = FakePresenter()
        InAppPresenterInstaller.factory = { _ in presenter }
        StubProtocol.reset { r in
            r.path == "sdk/session" ? (200, sessionJSON()) : r.path == "sdk/inapp" ? (200, ["data": []]) : (204, nil)
        }
        Snag.configure(appKey: "pk_test_chat", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600),
                       storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .none)
        let core = Snag.current!
        let ready = await eventually { core.inApp.presenter != nil }
        XCTAssertTrue(ready)
        func frame(_ id: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["v": 1, "type": "inapp.message", "data": inappJSON(id: id)])
        }
        let now = core.api.generation
        await core.realtime.handle(try frame("iam_old"), generation: now - 1)
        await core.realtime.handle(try frame("iam_now"), generation: now)
        let shown = await eventually { !presenter.shown.isEmpty }
        XCTAssertTrue(shown)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(presenter.shown.map(\.id), ["iam_now"])
        XCTAssertFalse(presenter.prefetched.contains("iam_old"))
    }
}
