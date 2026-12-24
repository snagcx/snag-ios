import XCTest
@testable import Snag

/// Measurements for docs/PERFORMANCE_BENCHMARKS.md. Skipped unless SNAG_BENCH=1 (they write files and take time).
final class BenchmarkTests: XCTestCase {
    private func requireBench() throws {
        guard ProcessInfo.processInfo.environment["SNAG_BENCH"] == "1" else { throw XCTSkip("Set SNAG_BENCH=1 to run") }
    }

    private func event(_ i: Int) -> QueuedEvent {
        QueuedEvent(id: UUID().uuidString.lowercased(), name: "screen_viewed",
                    properties: ["screen": .string("Settings"), "index": .int(i), "value": .number(4.99)],
                    timestamp: Date(), context: nil, owner: "anon_0123456789abcdef")
    }

    /// One queue write (encode + atomic file write), the cost paid on each track() while events are queued.
    func testQueueWriteCost() throws {
        try requireBench()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snag-bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var lines: [String] = []
        for n in [100, 1_000, 10_000] {
            let events = (0..<n).map(event)
            let url = dir.appendingPathComponent("q\(n).json")
            var times: [Double] = []
            var bytes = 0
            for _ in 0..<7 {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let data = try APIClient.encoder.encode(events)
                try data.write(to: url, options: [.atomic])
                times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                bytes = data.count
            }
            times.sort()
            let t0 = DispatchTime.now().uptimeNanoseconds
            _ = try APIClient.decoder.decode([QueuedEvent].self, from: Data(contentsOf: url))
            let load = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            lines.append(String(format: "%6d events: %8.1f KB, write median %7.2f ms (min %.2f, max %.2f), load %7.2f ms",
                                n, Double(bytes) / 1024, times[3], times[0], times[6], load))
        }
        print("BENCH\n" + lines.joined(separator: "\n"))
    }

    /// Main-thread cost of track() (synchronous part only: validation, sanitizing, handing to the queue).
    func testTrackCallCost() throws {
        try requireBench()
        StubProtocol.reset { _ in (StubProtocol.unreachable, nil) }
        Snag.configure(appKey: "pk_test_bench", options: SnagOptions(apiURL: URL(string: "https://api.test")!, flushInterval: 3600,
                                                                     flushAt: 100_000, maxQueuedEvents: 100_000,
                                                                     observePurchases: false, autoCapture: false),
                       storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .none)
        let n = 10_000
        let t0 = DispatchTime.now().uptimeNanoseconds
        for i in 0..<n { Snag.track("bench_event", properties: ["i": .int(i), "plan": "annual"]) }
        let us = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e3 / Double(n)
        print(String(format: "BENCH track(): %.2f µs per call over %d calls", us, n))
    }

    func testConfigureCost() throws {
        try requireBench()
        StubProtocol.reset { _ in (StubProtocol.unreachable, nil) }
        var times: [Double] = []
        for _ in 0..<9 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            Snag.configure(appKey: "pk_test_bench", options: SnagOptions(apiURL: URL(string: "https://api.test")!,
                                                                         observePurchases: false, autoCapture: false),
                           storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .none)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
        }
        times.sort()
        print(String(format: "BENCH configure(): median %.2f ms (min %.2f, max %.2f), 9 runs", times[4], times[0], times[8]))
    }

    func testConfigureWithASavedQueue() throws {
        try requireBench()
        StubProtocol.reset { _ in (StubProtocol.unreachable, nil) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snag-bench-q-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try APIClient.encoder.encode((0..<1_000).map(event)).write(to: url)
        var times: [Double] = []
        for _ in 0..<9 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            Snag.configure(appKey: "pk_test_bench", options: SnagOptions(apiURL: URL(string: "https://api.test")!,
                                                                         observePurchases: false, autoCapture: false),
                           storage: MemoryStorage(), urlSession: StubProtocol.session(), queueFile: .custom(url))
            times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
        }
        times.sort()
        print(String(format: "BENCH configure() with 1,000 saved events: median %.2f ms (min %.2f, max %.2f), 9 runs",
                     times[4], times[0], times[8]))
    }

}
