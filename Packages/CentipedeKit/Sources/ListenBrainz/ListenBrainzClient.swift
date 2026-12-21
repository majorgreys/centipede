import Foundation
import os

private let log = Logger(subsystem: "io.github.majorgreys.centipede", category: "listenbrainz-client")

/// Read-only ListenBrainz client: top stats, recent listens, loved
/// recordings and the playing-now entry for one user. Every endpoint is
/// public; the token, when set, only raises the rate limit and is sent as
/// `Authorization: Token <token>`, nowhere else.
public actor ListenBrainzClient {
    private let config: ListenBrainzConfig
    private let spacer: RequestSpacer
    private let userAgent: String
    private let session: URLSession
    private let baseURL = URL(string: "https://api.listenbrainz.org")!

    public init(config: ListenBrainzConfig, spacer: RequestSpacer, userAgent: String, session: URLSession = .shared) {
        self.config = config
        self.spacer = spacer
        self.userAgent = userAgent
        self.session = session
    }

    /// `GET /1/stats/user/{user}/{kind}`. A 204 means the range isn't
    /// calculated yet: empty and `pending`.
    public func stats(_ kind: LBStatKind, range: ListenBrainzRange, count: Int) async throws -> LBStats {
        guard let json = try await get(["1", "stats", "user", config.username, kind.rawValue],
                                       query: [("range", range.rawValue), ("count", String(count))]) else {
            return LBStats(entries: [], pending: true)
        }
        guard let payload = json["payload"] as? [String: Any],
              let rows = payload[kind.rawValue] as? [[String: Any]] else {
            throw ListenBrainzError.invalidResponse
        }
        return LBStats(entries: rows.compactMap { LBStatEntry.decode($0, kind: kind) })
    }

    /// `GET /1/user/{user}/listens`, newest first.
    public func recentListens(count: Int) async throws -> [LBListen] {
        let json = try await get(["1", "user", config.username, "listens"], query: [("count", String(count))])
        return try listens(in: json)
    }

    /// `GET /1/feedback/user/{user}/get-feedback?score=1` with metadata.
    /// Rows ListenBrainz has no metadata for are dropped.
    public func lovedRecordings(count: Int) async throws -> [LBListen] {
        let json = try await get(["1", "feedback", "user", config.username, "get-feedback"],
                                 query: [("score", "1"), ("count", String(count)), ("metadata", "true")])
        guard let rows = json?["feedback"] as? [[String: Any]] else { throw ListenBrainzError.invalidResponse }
        return rows.compactMap { LBListen.decode($0, mbid: nonEmpty($0["recording_mbid"])) }
    }

    /// `GET /1/user/{user}/playing-now`; nil when nothing is playing.
    public func playingNow() async throws -> LBListen? {
        let json = try await get(["1", "user", config.username, "playing-now"], query: [])
        return try listens(in: json).first
    }

    // MARK: - HTTP plumbing

    private func listens(in json: [String: Any]?) throws -> [LBListen] {
        guard let payload = json?["payload"] as? [String: Any],
              let rows = payload["listens"] as? [[String: Any]] else {
            throw ListenBrainzError.invalidResponse
        }
        return rows.compactMap { LBListen.decode($0) }
    }

    /// nil for a 204. Path segments are percent-encoded individually, so a
    /// username can't add segments.
    private func get(_ segments: [String], query: [(String, String)]) async throws -> [String: Any]? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let path = segments.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }.joined(separator: "/")
        guard var comps = URLComponents(string: baseURL.absoluteString + "/" + path) else {
            throw ListenBrainzError.invalidResponse
        }
        if !query.isEmpty { comps.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = comps.url else { throw ListenBrainzError.invalidResponse }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = config.token, !token.isEmpty {
            request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        }

        await spacer.wait()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ListenBrainzError.invalidResponse }
        let endpoint = segments.dropFirst(3).joined(separator: "/")
        if http.statusCode == 204 { return nil }
        if http.statusCode == 429 {
            let retry = (http.value(forHTTPHeaderField: "X-RateLimit-Reset-In")).flatMap(Int.init)
            log.notice("listenbrainz \(endpoint, privacy: .public) -> 429, retry in \(retry ?? -1) s")
            throw ListenBrainzError.rateLimited(retryIn: retry)
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(http.statusCode) else {
            let message = (json?["error"] as? String) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            log.error("listenbrainz \(endpoint, privacy: .public) -> \(http.statusCode): \(message, privacy: .public)")
            throw ListenBrainzError.http(status: http.statusCode, message: message)
        }
        guard let json else { throw ListenBrainzError.invalidResponse }
        return json
    }
}
