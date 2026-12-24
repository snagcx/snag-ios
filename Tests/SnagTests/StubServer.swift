import Foundation
@testable import Snag

/// URLProtocol stub: records requests and answers from a handler. One shared instance per test.
final class StubProtocol: URLProtocol {
    struct Recorded { let method: String; let path: String; let headers: [String: String]; let body: [String: Any]? }
    typealias Handler = (Recorded) -> (Int, Any?)

    static let state = Locked<(handler: Handler?, requests: [Recorded])>((nil, []))

    /// Extra response headers (e.g. Retry-After), decided per request and status.
    static let headers = Locked<(Recorded, Int) -> [String: String]>({ _, _ in [:] })
    /// Status code that makes the stub fail like an unreachable server instead of answering.
    static let unreachable = 0
    /// Answers non-API requests (e.g. images) with raw bytes. Status -1 never answers (a hung server).
    static let raw = Locked<((URLRequest) -> (Int, Data)?)?>(nil)

    /// Holds a request's response until the test releases it, to control the order responses arrive in.
    final class Hold: @unchecked Sendable {
        private let sem = DispatchSemaphore(value: 0)
        let arrived = DispatchSemaphore(value: 0)
        func release() { sem.signal() }
        func wait() { sem.wait() }
        /// Blocks (off the main thread) until the held request has reached the stub.
        func waitUntilArrived(timeout: TimeInterval = 3) async -> Bool {
            await withCheckedContinuation { c in
                DispatchQueue.global().async { c.resume(returning: self.arrived.wait(timeout: .now() + timeout) == .success) }
            }
        }
    }
    static let holds = Locked<((Recorded) -> Hold?)?>(nil)

    static func reset(_ handler: @escaping Handler) {
        state.set((handler, []))
        headers.set { _, _ in [:] }
        raw.set(nil)
        holds.set(nil)
    }
    static var requests: [Recorded] { state.get().requests }
    static func requests(_ path: String) -> [Recorded] { requests.filter { $0.path == path } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if let raw = Self.raw.get(), let (status, data) = raw(request) {
            if status < 0 { return }
            let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: [:])!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open(); var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
            stream.close(); bodyData = d
        }
        let body = bodyData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let rec = Recorded(method: request.httpMethod ?? "GET",
                           path: request.url!.path.replacingOccurrences(of: "/v1/", with: ""),
                           headers: request.allHTTPHeaderFields ?? [:], body: body)
        let handler = Self.state.update { s -> Handler? in s.requests.append(rec); return s.handler }
        if let hold = Self.holds.get()?(rec) {
            hold.arrived.signal()
            DispatchQueue.global().async { [self] in
                hold.wait()
                self.answer(rec, handler)
            }
            return
        }
        answer(rec, handler)
    }

    private func answer(_ rec: Recorded, _ handler: Handler?) {
        let (status, json) = handler?(rec) ?? (404, nil)
        if status == Self.unreachable {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let data = json.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let extra = Self.headers.get()(rec, status)
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"].merging(extra) { $1 })!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: c)
    }
}

func sessionJSON(token: String = "tok_1", userId: String? = nil, unread: Int = 0) -> [String: Any] {
    ["token": token, "device_id": "dev_1", "unread_count": unread,
     "settings": ["greeting": "Hi there", "team_name": "Stillwater"],
     "user": ["id": "eu_1", "user_id": userId as Any? ?? NSNull(), "anonymous": userId == nil, "email": "", "name": "",
              "avatar_url": "", "attributes": [:]]]
}

/// Polls until `condition` holds (the SDK works asynchronously by design).
func eventually(timeout: TimeInterval = 3, _ condition: @escaping () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return await condition()
}
