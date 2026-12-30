import XCTest
@testable import Snag

/// Attempts, durations and "one ending per start" (backend docs/GAME_REPORTS.md).
final class GameLevelsTests: XCTestCase {
    private struct Sent: Equatable { let name: String; let props: [String: JSONValue]; let at: Date }

    private let storage = MemoryStorage()
    private let sent = Locked<[Sent]>([])
    private let wall = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    private let clock = Locked(1000.0)

    /// A tracker as a fresh process would make it.
    private func launch() -> LevelTracker {
        let sent = self.sent, wall = self.wall, clock = self.clock
        return LevelTracker(storage: storage, now: { wall.get() }, uptime: { clock.get() }) { n, p, at in
            sent.update { $0.append(Sent(name: n, props: p, at: at)) }
        }
    }

    private func pass(_ s: Double) {
        clock.update { $0 += s }
        wall.update { $0 = $0.addingTimeInterval(s) }
    }

    private var names: [String] { sent.get().map(\.name) }
    private func last(_ key: String) -> JSONValue? { sent.get().last?.props[key] }

    func testAttemptsCountPerLevelAndSurviveARelaunch() {
        var t = launch()
        t.start(1); t.end(1, "level_failed", [:])
        t.start(1); t.end(1, "level_completed", ["score": .int(900)])
        XCTAssertEqual(last("attempt"), .int(2))
        XCTAssertEqual(last("score"), .int(900))
        t.start(2)
        XCTAssertEqual(last("attempt"), .int(1))
        t.end(2, "level_failed", [:])
        t = launch(); t.recoverKilled()
        XCTAssertEqual(sent.get().count, 6, "nothing was open, so nothing is sent at launch")
        t.start(2)
        XCTAssertEqual(last("attempt"), .int(2))
    }

    func testOneEndingPerStart() {
        let t = launch()
        t.end(1, "level_completed", [:]) // never started
        t.start(1)
        t.end(2, "level_completed", [:]) // another level
        t.end(1, "level_completed", [:])
        t.end(1, "level_failed", [:])
        t.end(1, "level_quit", [:])
        XCTAssertEqual(names, ["level_started", "level_completed"])
    }

    func testStartingAnotherLevelQuitsTheOpenOne() {
        let t = launch()
        t.start(1); pass(12); t.start(1)
        XCTAssertEqual(names, ["level_started", "level_quit", "level_started"])
        XCTAssertEqual(sent.get()[1].props, ["level": .int(1), "attempt": .int(1), "duration_s": .number(12)])
        XCTAssertEqual(last("attempt"), .int(2))
    }

    func testDurationLeavesOutPausesAndBackground() {
        let t = launch()
        t.start(3); pass(10)
        t.pause(.game); pass(100)
        t.pause(.background); pass(1000) // backgrounded from the pause menu
        t.resume(.background); pass(50)  // still paused
        t.resume(.game); pass(5.26)
        t.end(3, "level_completed", [:])
        XCTAssertEqual(last("duration_s"), .number(15.3))
        XCTAssertEqual(names, ["level_started", "level_completed"], "going to the background isn't a quit")
        t.start(4); pass(2); t.end(4, "level_failed", [:])
        XCTAssertEqual(last("duration_s"), .number(2), "a new level starts with its clock running")
    }

    func testKilledMidLevelSendsQuitOnNextLaunch() {
        var t = launch()
        t.start(5); pass(20); t.pause(.background)
        let left = wall.get()
        pass(86_400)
        t = launch(); t.recoverKilled()
        XCTAssertEqual(sent.get().last, Sent(name: "level_quit", props: ["level": .int(5), "attempt": .int(1), "duration_s": .number(20)], at: left))
        t.recoverKilled(); t.end(5, "level_completed", [:])
        XCTAssertEqual(names, ["level_started", "level_quit"])
        // A crash before anything was saved: the time played isn't known, so none is claimed.
        t.start(5); pass(8)
        t = launch(); t.recoverKilled()
        XCTAssertEqual(sent.get().last?.props, ["level": .int(5), "attempt": .int(2)])
    }

    func testResetStartsTheNextPlayerFromAttemptOne() {
        let t = launch()
        t.start(1); t.reset()
        XCTAssertNil(storage.levelState)
        t.start(1)
        XCTAssertEqual(names, ["level_started", "level_started"])
        XCTAssertEqual(last("attempt"), .int(1))
        t.start(-1)
        XCTAssertEqual(names.count, 2)
    }

    func testStateSurvivesUserDefaults() throws {
        var s = LevelState()
        s.attempts = [1: 2, 40: 1]
        s.open = .init(level: 40, attempt: 1, seconds: 3.5, savedAt: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(try JSONDecoder().decode(LevelState.self, from: JSONEncoder().encode(s)), s)
    }

    func testPublicCallsReachTheServer() async throws {
        StubProtocol.reset { r in
            switch r.path {
            case "sdk/session": return (200, sessionJSON())
            case "sdk/events": return (202, ["accepted": 1])
            default: return (404, ["error": ["code": "not_found", "message": "nope"]])
            }
        }
        Snag.configure(appKey: "pk_test_levels", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600,
                                                                       observePurchases: false, collectAppleAdsAttribution: false),
                       storage: storage, urlSession: StubProtocol.session(), queueFile: .none)
        _ = await eventually { Snag.currentUser != nil }
        Snag.tutorialCompleted(seconds: 41.26)
        Snag.levelStarted(1); Snag.levelPaused(); Snag.levelResumed(); Snag.levelFailed(1, reason: "time_up")
        Snag.levelStarted(1); Snag.levelCompleted(1, score: 1200)
        Snag.levelStarted(2); Snag.levelQuit(2)
        Snag.flush()
        func events() -> [[String: Any]] { StubProtocol.requests("sdk/events").flatMap { ($0.body?["events"] as? [[String: Any]]) ?? [] } }
        _ = await eventually { events().contains { $0["name"] as? String == "level_quit" } }
        let got = events().filter { $0["name"] as? String != "app_opened" }
        XCTAssertEqual(got.compactMap { $0["name"] as? String },
                       ["tutorial_completed", "level_started", "level_failed", "level_started", "level_completed", "level_started", "level_quit"])
        let p = got.map { ($0["properties"] as? [String: Any]) ?? [:] }
        XCTAssertEqual(p[0]["duration_s"] as? Double, 41.3)
        XCTAssertEqual(p[2]["reason"] as? String, "time_up")
        XCTAssertEqual(p[4]["attempt"] as? Int, 2)
        XCTAssertEqual(p[4]["score"] as? Int, 1200)
    }
}
