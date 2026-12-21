import Foundation

/// Answers every request from a table of canned responses keyed by URL path,
/// and records the requests. No request leaves the process.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Canned {
        var status: Int = 200
        var headers: [String: String] = [:]
        var body: String = ""
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var responses: [String: Canned] = [:]
    nonisolated(unsafe) private static var recorded: [URLRequest] = []

    static func reset(_ table: [String: Canned]) {
        lock.lock(); defer { lock.unlock() }
        responses = table
        recorded = []
    }

    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    static func session() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recorded.append(request)
        let canned = Self.responses[request.url?.path ?? ""] ?? Canned(status: 404, body: #"{"code":404,"error":"no stub"}"#)
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: canned.status,
                                       httpVersion: "HTTP/1.1", headerFields: canned.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(canned.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
