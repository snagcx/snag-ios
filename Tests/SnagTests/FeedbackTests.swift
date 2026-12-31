import XCTest
@testable import Snag

func feedbackItemJSON(id: String, kind: String = "idea", title: String, status: String = "open", votes: Any = 0,
                      voted: Bool = false, mine: Bool = false, createdAt: String = "2026-12-31T10:00:00Z",
                      note: String = "") -> [String: Any] {
    ["id": id, "kind": kind, "title": title, "body": "", "status": status, "note": note, "votes": votes, "voted": voted,
     "mine": mine, "created_at": createdAt, "some_future_field": ["nested": true]]
}

func feedbackBoardJSON(enabled: Bool = true, showVotes: Bool = true) -> [String: Any] {
    guard enabled else { return ["enabled": false, "show_votes": true, "ideas": [], "issues": []] }
    return ["enabled": true, "show_votes": showVotes, "future_setting": 7,
            "ideas": [
                feedbackItemJSON(id: "fb_1", title: "Offline lessons", status: "planned", votes: 12),
                feedbackItemJSON(id: "fb_2", title: "Dark mode", votes: 4, voted: true),
            ],
            "issues": [
                feedbackItemJSON(id: "fb_9", kind: "issue", title: "Recording stops early", status: "fix_coming", votes: 23,
                                 note: "Fix coming in 3.2.2"),
            ]]
}

@MainActor
final class FeedbackTests: XCTestCase {
    /// What the stub answers to a vote or an unvote (status, body).
    static let voteAnswer = Locked<(Int, [String: Any]?)>((200, nil))
    static let ideaAnswer = Locked<(Int, [String: Any]?)>((201, nil))
    static let boardAnswer = Locked<[String: Any]>(feedbackBoardJSON())

    override func setUp() async throws {
        FeedbackTests.voteAnswer.set((200, nil))
        FeedbackTests.ideaAnswer.set((201, nil))
        FeedbackTests.boardAnswer.set(feedbackBoardJSON())
        StubProtocol.reset { r in
            switch (r.method, r.path) {
            case (_, "sdk/session"): return (200, sessionJSON())
            case ("GET", "sdk/inapp"): return (200, ["data": []])
            case ("POST", "sdk/events"): return (202, ["accepted": 1])
            case ("GET", "sdk/feedback"): return (200, FeedbackTests.boardAnswer.get())
            case ("POST", "sdk/feedback/ideas"):
                let (status, body) = FeedbackTests.ideaAnswer.get()
                if let body { return (status, body) }
                return (201, feedbackItemJSON(id: "fb_new", title: r.body?["title"] as? String ?? "", status: "pending",
                                              votes: 1, voted: true, mine: true))
            case ("POST", "sdk/feedback/problems"): return (201, ["conversation_id": "conv_1"])
            case ("POST", "sdk/attachments"):
                return (201, ["id": "att_1", "filename": "shot.jpg", "content_type": "image/jpeg", "size": 3,
                              "url": "https://files.test/shot.jpg"])
            case (_, _) where r.path.hasPrefix("sdk/feedback/") && r.path.hasSuffix("/vote"):
                let (status, body) = FeedbackTests.voteAnswer.get()
                if let body { return (status, body) }
                if status != 200 { return (status, ["error": ["code": "not_found", "message": "No such item"]]) }
                let id = r.path.split(separator: "/")[2]
                return (200, ["id": String(id), "votes": r.method == "POST" ? 13 : 11, "voted": r.method == "POST"])
            default: return (404, nil)
            }
        }
        Snag.configure(appKey: "pk_test_feedback", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600, flushAt: 100),
                       storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .none)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: Any) throws -> T {
        try APIClient.decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func loadedModel() async throws -> FeedbackModel {
        let core = try XCTUnwrap(Snag.current)
        let model = FeedbackModel(core: core, context: FeedbackContext(appVersion: "3.2.1", os: "iOS 26.2", device: "iPhone16,1",
                                                                       screen: nil, locale: "en-US"))
        await model.load()
        XCTAssertEqual(model.state, .loaded)
        return model
    }

    private func idea(_ id: String, _ title: String, status: String = "open", votes: Int? = 0, voted: Bool = false,
                      day: Int = 1) -> FeedbackItem {
        FeedbackItem(id: id, title: title, status: status, votes: votes, voted: voted,
                     createdAt: ISO8601.parse("2026-12-\(String(format: "%02d", day))T10:00:00Z"))
    }

    // MARK: Decoding

    func testDecodesBoardAndIgnoresUnknownFields() throws {
        var json = feedbackBoardJSON()
        json["ideas"] = (json["ideas"] as! [[String: Any]]) + [["no_id": true]] // malformed rows are skipped, not fatal
        let board = try decode(FeedbackBoard.self, json)
        XCTAssertTrue(board.enabled)
        XCTAssertTrue(board.showVotes)
        XCTAssertEqual(board.ideas.map(\.id), ["fb_1", "fb_2"])
        let first = board.ideas[0]
        XCTAssertEqual(first.kind, "idea")
        XCTAssertEqual(first.title, "Offline lessons")
        XCTAssertEqual(first.status, "planned")
        XCTAssertEqual(first.votes, 12)
        XCTAssertFalse(first.voted)
        XCTAssertFalse(first.mine)
        XCTAssertEqual(first.createdAt, ISO8601.parse("2026-12-31T10:00:00Z"))
        XCTAssertTrue(board.ideas[1].voted)
        let issue = try XCTUnwrap(board.issues.first)
        XCTAssertEqual(issue.kind, "issue")
        XCTAssertEqual(issue.note, "Fix coming in 3.2.2")
        XCTAssertEqual(issue.votes, 23)
    }

    func testDecodesNullVotesAndMissingFields() throws {
        let board = try decode(FeedbackBoard.self, [
            "enabled": true, "show_votes": false,
            "ideas": [feedbackItemJSON(id: "fb_1", title: "Offline lessons", votes: NSNull()), ["id": "fb_2"]],
        ] as [String: Any])
        XCTAssertFalse(board.showVotes)
        XCTAssertNil(board.ideas[0].votes)
        XCTAssertEqual(board.ideas[1].title, "")
        XCTAssertNil(board.ideas[1].votes)
        XCTAssertNil(board.ideas[1].createdAt)
        XCTAssertEqual(board.issues, [])
    }

    func testBoardThatSaysNothingIsOff() throws {
        let board = try decode(FeedbackBoard.self, [String: Any]())
        XCTAssertFalse(board.enabled)
        XCTAssertEqual(board.ideas, [])
    }

    func testDecodesVoteWithNullCount() throws {
        let vote = try decode(FeedbackVote.self, ["id": "fb_1", "votes": NSNull(), "voted": true, "extra": 1] as [String: Any])
        XCTAssertEqual(vote.id, "fb_1")
        XCTAssertNil(vote.votes)
        XCTAssertTrue(vote.voted)
    }

    // MARK: Similar ideas

    func testSimilarIdeasShareAWordOfFourLetters() {
        let ideas = [
            idea("a", "Offline lessons"), idea("b", "Dark mode"), idea("c", "Lessons for kids"),
            idea("d", "Download lessons for offline use"), idea("e", "Add a map"),
        ]
        // Most shared words first, then the board's order.
        XCTAssertEqual(FeedbackModel.similarIdeas(to: "offline LESSONS please", in: ideas).map(\.id), ["a", "d", "c"])
        XCTAssertEqual(FeedbackModel.similarIdeas(to: "A dark theme", in: ideas).map(\.id), ["b"])
        // "map" and "add" are too short to count; so is anything typed so far.
        XCTAssertEqual(FeedbackModel.similarIdeas(to: "add map", in: ideas), [])
        XCTAssertEqual(FeedbackModel.similarIdeas(to: "", in: ideas), [])
        XCTAssertEqual(FeedbackModel.similarIdeas(to: "off", in: ideas), [])
        // Whole words only.
        XCTAssertEqual(FeedbackModel.similarIdeas(to: "less", in: ideas), [])
    }

    func testSimilarIdeasAreCappedAndSkipIdeasThatCantBeVotedOn() {
        var ideas = (1...5).map { idea("i\($0)", "Lessons part \($0)") }
        XCTAssertEqual(FeedbackModel.similarIdeas(to: "lessons", in: ideas).map(\.id), ["i1", "i2", "i3"])
        ideas[0].status = "shipped"
        ideas[1].status = "pending"
        XCTAssertEqual(FeedbackModel.similarIdeas(to: "lessons", in: ideas).map(\.id), ["i3", "i4", "i5"])
    }

    // MARK: Filters

    private var sample: [FeedbackItem] {
        [
            idea("top", "Offline lessons", status: "planned", votes: 12, day: 3),
            idea("ship", "Widgets", status: "shipped", votes: 9, day: 9),
            idea("prog", "Dark mode", status: "in_progress", votes: 4, voted: true, day: 5),
            idea("open", "Streak freeze", votes: 4, day: 7),
            idea("mine", "Apple Watch app", status: "pending", votes: 1, voted: true, day: 10),
        ]
    }

    func testTopLeavesOutShippedAndSortsByVotes() {
        var ideas = sample
        ideas.swapAt(0, 4) // not in the server's order any more
        XCTAssertEqual(FeedbackModel.ideas(ideas, filter: .top).map(\.id), ["mine", "top", "prog", "open"]) // own waiting idea first
    }

    func testTopKeepsTheServerOrderWhenVotesAreHidden() {
        let ideas = sample.map { i -> FeedbackItem in var i = i; i.votes = nil; return i }
        XCTAssertEqual(FeedbackModel.ideas(ideas, filter: .top).map(\.id), ["mine", "top", "prog", "open"]) // own waiting idea first
    }

    func testNewSortsByDate() {
        XCTAssertEqual(FeedbackModel.ideas(sample, filter: .new).map(\.id), ["mine", "ship", "open", "prog", "top"])
    }

    func testStatusChips() {
        XCTAssertEqual(FeedbackModel.ideas(sample, filter: .planned).map(\.id), ["top"])
        XCTAssertEqual(FeedbackModel.ideas(sample, filter: .inProgress).map(\.id), ["prog"])
        XCTAssertEqual(FeedbackModel.ideas(sample, filter: .shipped).map(\.id), ["ship"])
    }

    func testMyVotes() {
        XCTAssertEqual(FeedbackModel.ideas(sample, filter: .myVotes).map(\.id), ["prog", "mine"])
    }

    func testSearchNarrowsEveryChip() {
        XCTAssertEqual(FeedbackModel.ideas(sample, filter: .top, search: "  DARK ").map(\.id), ["prog"])
        XCTAssertEqual(FeedbackModel.ideas(sample, filter: .shipped, search: "dark"), [])
        XCTAssertEqual(FeedbackModel.ideas(sample, filter: .new, search: "e").map(\.id), ["mine", "ship", "open", "prog", "top"])
        XCTAssertEqual(FeedbackModel.ideas(sample, filter: .top, search: "nothing like this"), [])
    }

    func testChipTitles() {
        XCTAssertEqual(FeedbackFilter.allCases.map(\.title), ["Top", "New", "Planned", "In progress", "Shipped", "My votes"])
    }

    // MARK: Requests

    func testFetchesTheBoard() async throws {
        let core = try XCTUnwrap(Snag.current)
        XCTAssertNil(core.feedbackEnabled.get(), "nothing is fetched at SDK start")
        XCTAssertEqual(StubProtocol.requests("sdk/feedback").count, 0)
        let model = try await loadedModel()
        let r = try XCTUnwrap(StubProtocol.requests("sdk/feedback").first)
        XCTAssertEqual(r.method, "GET")
        XCTAssertEqual(r.headers["X-Snag-App-Key"], "pk_test_feedback")
        XCTAssertEqual(r.headers["X-Snag-User-Token"], "tok_1")
        XCTAssertEqual(model.ideas.map(\.id), ["fb_1", "fb_2"])
        XCTAssertEqual(model.issues.map(\.id), ["fb_9"])
        XCTAssertEqual(core.feedbackEnabled.get(), true)
    }

    func testBoardThatIsOffIsRemembered() async throws {
        FeedbackTests.boardAnswer.set(feedbackBoardJSON(enabled: false))
        let core = try XCTUnwrap(Snag.current)
        let model = FeedbackModel(core: core)
        await model.load()
        XCTAssertEqual(model.state, .off)
        XCTAssertEqual(core.feedbackEnabled.get(), false)
    }

    func testVoteAndUnvoteRequests() async throws {
        let model = try await loadedModel()
        await model.toggleVote("fb_1")
        var r = try XCTUnwrap(StubProtocol.requests("sdk/feedback/fb_1/vote").last)
        XCTAssertEqual(r.method, "POST")
        XCTAssertNil(r.body)
        XCTAssertEqual(model.ideas[0].voted, true)
        XCTAssertEqual(model.ideas[0].votes, 13) // the server's count
        await model.toggleVote("fb_1")
        r = try XCTUnwrap(StubProtocol.requests("sdk/feedback/fb_1/vote").last)
        XCTAssertEqual(r.method, "DELETE")
        XCTAssertEqual(model.ideas[0].voted, false)
        XCTAssertEqual(model.ideas[0].votes, 11)
        XCTAssertNil(model.voteError)
    }

    func testIHaveThisTooVotesOnTheIssue() async throws {
        let model = try await loadedModel()
        await model.toggleVote("fb_9")
        XCTAssertEqual(StubProtocol.requests("sdk/feedback/fb_9/vote").map(\.method), ["POST"])
        XCTAssertTrue(model.issues[0].voted)
    }

    func testSetVoteDoesNothingWhenAlreadyVoted() async throws {
        let model = try await loadedModel()
        await model.setVote("fb_2", to: true) // already voted: tapping a suggestion never takes a vote back
        XCTAssertEqual(StubProtocol.requests("sdk/feedback/fb_2/vote").count, 0)
        XCTAssertTrue(model.ideas[1].voted)
    }

    func testVoteIsShownAtOnceAndRolledBackOnFailure() async throws {
        let model = try await loadedModel()
        FeedbackTests.voteAnswer.set((404, nil))
        let hold = StubProtocol.Hold()
        StubProtocol.holds.set { $0.path == "sdk/feedback/fb_1/vote" ? hold : nil }
        let task = Task { await model.toggleVote("fb_1") }
        let arrived = await hold.waitUntilArrived()
        XCTAssertTrue(arrived)
        // The request is still waiting for its answer, and the row already shows the vote.
        XCTAssertEqual(model.ideas[0].voted, true)
        XCTAssertEqual(model.ideas[0].votes, 13)
        XCTAssertTrue(model.isVoting("fb_1"))
        await model.toggleVote("fb_1") // a second tap meanwhile is ignored
        hold.release()
        await task.value
        XCTAssertEqual(model.ideas[0].voted, false)
        XCTAssertEqual(model.ideas[0].votes, 12)
        XCTAssertEqual(model.voteError, FeedbackModel.voteFailed)
        XCTAssertFalse(model.isVoting("fb_1"))
        XCTAssertEqual(StubProtocol.requests("sdk/feedback/fb_1/vote").count, 1)
    }

    func testUnvoteIsRolledBackOnFailure() async throws {
        let model = try await loadedModel()
        FeedbackTests.voteAnswer.set((StubProtocol.unreachable, nil))
        await model.toggleVote("fb_2")
        XCTAssertEqual(model.ideas[1].voted, true)
        XCTAssertEqual(model.ideas[1].votes, 4)
        XCTAssertNotNil(model.voteError)
    }

    func testHiddenCountsStayHiddenAfterAVote() async throws {
        var board = feedbackBoardJSON(showVotes: false)
        board["ideas"] = [feedbackItemJSON(id: "fb_1", title: "Offline lessons", votes: NSNull())]
        FeedbackTests.boardAnswer.set(board)
        FeedbackTests.voteAnswer.set((200, ["id": "fb_1", "votes": NSNull(), "voted": true]))
        let model = try await loadedModel()
        XCTAssertFalse(model.showVotes)
        await model.toggleVote("fb_1")
        XCTAssertTrue(model.ideas[0].voted)
        XCTAssertNil(model.ideas[0].votes)
    }

    func testSubmitIdeaRequestAndConfirmation() async throws {
        let model = try await loadedModel()
        model.ideaTitle = "  Apple Watch app  "
        model.ideaDetails = " Log a session from the wrist. "
        XCTAssertTrue(model.canSendIdea)
        await model.sendIdea()
        let r = try XCTUnwrap(StubProtocol.requests("sdk/feedback/ideas").first)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.body?["title"] as? String, "Apple Watch app")
        XCTAssertEqual(r.body?["body"] as? String, "Log a session from the wrist.")
        XCTAssertEqual(r.body?.count, 2)
        XCTAssertEqual(model.ideaSent, "Sent. It appears for everyone once it is reviewed.")
        // The user's own pending idea is on the board at once.
        XCTAssertEqual(model.ideas.first?.id, "fb_new")
        XCTAssertEqual(model.ideas.first?.isPending, true)
        XCTAssertEqual(model.ideaTitle, "")
    }

    func testIdeaThatIsOpenStraightAwayJustSaysSent() async throws {
        FeedbackTests.ideaAnswer.set((201, feedbackItemJSON(id: "fb_new", title: "Apple Watch app", votes: 1, voted: true, mine: true)))
        let model = try await loadedModel()
        model.ideaTitle = "Apple Watch app"
        await model.sendIdea()
        XCTAssertEqual(model.ideaSent, "Sent.")
    }

    func testIdeaLimitsAndTooManyPending() async throws {
        let model = try await loadedModel()
        model.ideaTitle = "Hey "
        XCTAssertFalse(model.canSendIdea) // under 5 characters once trimmed
        await model.sendIdea()
        XCTAssertEqual(StubProtocol.requests("sdk/feedback/ideas").count, 0)
        model.ideaTitle = String(repeating: "a", count: 141)
        XCTAssertFalse(model.canSendIdea)
        model.ideaTitle = "Apple Watch app"
        model.ideaDetails = String(repeating: "a", count: 2001)
        XCTAssertFalse(model.canSendIdea)
        model.ideaDetails = ""
        FeedbackTests.ideaAnswer.set((429, ["error": ["code": "too_many_pending", "message": "Too many"]]))
        await model.sendIdea()
        XCTAssertNil(model.ideaSent)
        XCTAssertEqual(model.ideaError?.hasPrefix("You already have 5 ideas waiting for review"), true)
        XCTAssertEqual(model.ideaTitle, "Apple Watch app") // what was typed is kept
    }

    func testReportProblemRequest() async throws {
        let model = try await loadedModel()
        model.problemText = "short"
        XCTAssertFalse(model.canSendProblem)
        model.problemText = " The recording stops after ten seconds. "
        await model.sendProblem()
        XCTAssertEqual(StubProtocol.requests("sdk/attachments").count, 0)
        let r = try XCTUnwrap(StubProtocol.requests("sdk/feedback/problems").first)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.body?["body"] as? String, "The recording stops after ten seconds.")
        XCTAssertEqual(r.body?["attachment_ids"] as? [String], [])
        XCTAssertNotNil(UUID(uuidString: r.body?["client_id"] as? String ?? ""))
        let context = try XCTUnwrap(r.body?["context"] as? [String: String])
        XCTAssertEqual(context, ["app_version": "3.2.1", "os": "iOS 26.2", "device": "iPhone16,1", "locale": "en-US"])
        XCTAssertEqual(Set(r.body?.keys.map { $0 } ?? []), ["body", "attachment_ids", "client_id", "context"])
        XCTAssertEqual(model.problemSent, "Report sent. We'll reply in Messages.")
        XCTAssertEqual(model.problemText, "")
    }

    func testReportUploadsTheScreenshotFirstAndRetriesWithTheSameIds() async throws {
        let model = try await loadedModel()
        let failing = Locked(true)
        let base = StubProtocol.state.get().handler!
        StubProtocol.state.update { s in
            s.handler = { r in
                if r.path == "sdk/feedback/problems", failing.get() { return (StubProtocol.unreachable, nil) }
                return base(r)
            }
        }
        model.problemText = "The recording stops after ten seconds."
        model.screenshot = DraftAttachment(data: Data([1, 2, 3]), filename: "shot.jpg", mimeType: "image/jpeg")
        await model.sendProblem()
        XCTAssertNotNil(model.problemError)
        XCTAssertNil(model.problemSent)
        XCTAssertEqual(model.problemText, "The recording stops after ten seconds.")
        failing.set(false)
        await model.sendProblem()
        XCTAssertEqual(model.problemSent, "Report sent. We'll reply in Messages.")
        // One upload, and it came before the report.
        let paths = StubProtocol.requests.map(\.path).filter { $0 == "sdk/attachments" || $0 == "sdk/feedback/problems" }
        XCTAssertEqual(paths, ["sdk/attachments", "sdk/feedback/problems", "sdk/feedback/problems"])
        let reports = StubProtocol.requests("sdk/feedback/problems")
        XCTAssertEqual(reports[1].body?["attachment_ids"] as? [String], ["att_1"])
        XCTAssertEqual(reports[0].body?["client_id"] as? String, reports[1].body?["client_id"] as? String)
        XCTAssertNil(model.screenshot)
    }

    func testContextLeavesTheScreenOutWhenUnknown() throws {
        let data = try APIClient.encoder.encode(FeedbackContext(appVersion: "1.0", os: "iOS 26.2", device: "iPhone16,1", screen: nil, locale: "en-US"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(Set(json.keys), ["app_version", "os", "device", "locale"])
        let current = FeedbackContext.current()
        XCTAssertFalse(current.os.isEmpty)
        XCTAssertFalse(current.device.isEmpty)
    }

    func testNothingIsSentForAUserWhoLoggedOut() async throws {
        let model = try await loadedModel()
        let core = try XCTUnwrap(Snag.current)
        core.api.newIdentity() // logout or a user switch after the board was loaded
        await model.toggleVote("fb_1")
        XCTAssertEqual(StubProtocol.requests("sdk/feedback/fb_1/vote").count, 0)
    }
}
