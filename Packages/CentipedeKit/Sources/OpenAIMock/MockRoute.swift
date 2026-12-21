import Foundation
import CentipedeCore
import OpenAIResponses

/// One scripted reply from `OpenAIMockServer`.
public enum MockResponse: Sendable {
    /// A JSON body with the given status.
    case json(status: Int, JSONValue, headers: [String: String] = [:])
    /// A `text/plain` body.
    case text(status: Int, String)
    /// A `text/event-stream` reply. Each element is the already-serialized
    /// JSON payload of one `data:` line; the frames are written in
    /// `chunkSize`-byte pieces (one write when nil), `delayMs` apart.
    /// `terminate: false` drops the connection after the last piece instead
    /// of ending the stream.
    case sse([String], chunkSize: Int? = nil, delayMs: Int = 0, terminate: Bool = true)
    /// Never answers. Closed when the server stops.
    case hang
    /// 302 with a `Location` header.
    case redirect(to: String)
}

/// A request the mock received, whether or not a route matched it.
public struct RecordedRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    /// Header names are lowercased.
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [String: String] = [:],
                headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    /// The body decoded as JSON; nil when it is not JSON.
    public var json: JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: body) }

    /// The body parsed as `application/x-www-form-urlencoded`
    /// (percent-decoded, `+` as space). Empty when it is not a form.
    public var form: [String: String] {
        guard let text = String(data: body, encoding: .utf8) else { return [:] }
        return Self.parseURLEncoded(text)
    }

    static func parseURLEncoded(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in text.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let k = parts.first else { continue }
            func decode(_ s: Substring) -> String {
                let spaced = s.replacingOccurrences(of: "+", with: " ")
                return spaced.removingPercentEncoding ?? spaced
            }
            out[decode(k)] = parts.count > 1 ? decode(parts[1]) : ""
        }
        return out
    }
}
